/// Answers what a host sends a Pro Controller, as the controller would: subcommands in output report 0x01
/// (replies in input report 0x21), HD rumble in reports 0x01 and 0x10, and the USB 0x80 commands (replies in 0x81).
/// It also picks the report to stream: 0x30 unless the host asked for the simple report 0x3F.
public struct ProControllerResponder: Sendable {
    public enum InputMode: UInt8, Sendable {
        case full = 0x30
        case simple = 0x3F
    }

    public enum Request: Equatable, Sendable, CustomStringConvertible {
        case subcommand(UInt8, argument: [UInt8])
        case rumble
        case usbCommand(UInt8)
        case unsupported(reportID: UInt8)
        case malformed(length: Int)

        public var description: String {
            switch self {
            case let .subcommand(id, argument): "subcommand 0x\(hex(id)) [\(argument.prefix(8).map(hex).joined(separator: " "))]"
            case .rumble: "rumble"
            case let .usbCommand(id): "USB command 0x80 0x\(hex(id))"
            case let .unsupported(id): "unsupported output report 0x\(hex(id))"
            case let .malformed(length): "malformed output report (\(length) bytes)"
            }
        }
    }

    public struct Response: Equatable, Sendable {
        public var request: Request
        /// The rumble the report carries (reports 0x01, 0x10 and 0x11 always carry one, often silent).
        public var rumble: HDRumble?
        /// Input reports to send back, in order.
        public var replies: [[UInt8]]
    }

    /// Reported big-endian by subcommand 0x02 and little-endian by USB command 0x80 0x01.
    public let macAddress: [UInt8]
    public private(set) var inputMode = InputMode.full
    public private(set) var playerLights: UInt8 = 0
    public private(set) var imuEnabled = false
    public private(set) var vibrationEnabled = false
    private var timer: UInt8 = 0

    /// USB reports are 64 bytes (USB-HID-Notes.md).
    static let usbReplyLength = 64

    public init(macAddress: [UInt8]) {
        precondition(macAddress.count == 6, "a MAC address is 6 bytes")
        self.macAddress = macAddress
    }

    /// The report to push now: 0x30 in full mode, 0x3F in simple mode.
    public mutating func streamReport(state: ControllerState) -> [UInt8] {
        streamReport(state: state, motion: [state.motion, state.motion, state.motion])
    }

    /// The same, with the three IMU samples report 0x30 carries, oldest first.
    public mutating func streamReport(state: ControllerState, motion: [ControllerState.Motion]) -> [UInt8] {
        switch inputMode {
        case .full: ProController.fullReport(state: state, motion: motion, timer: nextTimer())
        case .simple: ProController.simpleReport(state: state)
        }
    }

    public mutating func respond(to report: [UInt8], state: ControllerState) -> Response {
        guard let id = report.first else { return Response(request: .malformed(length: 0), replies: []) }
        let minimum: Int
        switch id {
        case 0x01: minimum = 11   // id, counter, 8 rumble bytes, subcommand
        case 0x10, 0x11: minimum = 10
        case 0x80: minimum = 2
        default: return Response(request: .unsupported(reportID: id), replies: [])
        }
        guard report.count >= minimum else { return Response(request: .malformed(length: report.count), replies: []) }
        // A short report reads as its declared 49 bytes with zeros after, as HID pads it.
        let r = report + [UInt8](repeating: 0, count: max(0, ProController.reportLength - report.count))

        switch id {
        case 0x01:
            let argument = Array(r[11...])
            return Response(request: .subcommand(r[10], argument: argument), rumble: HDRumble(Array(r[2..<10])),
                            replies: [subcommandReply(r[10], argument: argument, state: state)])
        case 0x80:
            return Response(request: .usbCommand(r[1]), replies: usbReply(r[1]).map { [$0] } ?? [])
        default:
            return Response(request: .rumble, rumble: HDRumble(Array(r[2..<10])), replies: [])
        }
    }

    private mutating func nextTimer() -> UInt8 {
        defer { timer &+= 1 }
        return timer
    }

    /// Ack byte 0x80, plus the type of data when there is some (bluetooth_hid_notes.md, byte 13); data per
    /// bluetooth_hid_subcommands_notes.md. Every subcommand nxnative sends (pad_jc1.h:51-63) is answered here.
    private mutating func subcommandReply(_ id: UInt8, argument a: [UInt8], state: ControllerState) -> [UInt8] {
        var ack: UInt8 = 0x80
        var data: [UInt8] = []
        switch id {
        case 0x02:   // Device info: firmware 3.72, Pro Controller, MAC, colors from SPI
            ack = 0x82
            data = [0x03, 0x48, 0x03, 0x02] + macAddress + [0x01, 0x01]
        case 0x03:   // Input report mode
            if let mode = InputMode(rawValue: a[0]) { inputMode = mode }
        case 0x04:   // Trigger buttons elapsed time: seven uint16, never pressed
            ack = 0x83
            data = [UInt8](repeating: 0, count: 14)
        case 0x10:   // SPI flash read: address LE, length; echoed, then the bytes
            ack = 0x90
            let address = UInt32(a[0]) | UInt32(a[1]) << 8 | UInt32(a[2]) << 16 | UInt32(a[3]) << 24
            let bytes = ProControllerFlash.read(address: address, length: Int(a[4]))
            data = Array(a[0..<4]) + [UInt8(bytes.count)] + bytes
        case 0x11, 0x12:   // SPI write and erase: write protected
            data = [0x01]
        case 0x30:   // Player lights
            playerLights = a[0]
        case 0x31:   // Get player lights
            ack = 0xB0
            data = [playerLights]
        case 0x40:   // Enable IMU
            imuEnabled = a[0] != 0
        case 0x48:   // Enable vibration
            vibrationEnabled = a[0] != 0
        case 0x50:   // Regulated voltage, uint16 LE in mV
            ack = 0xD0
            data = [0x83, 0x06]
        default:     // Everything else is acknowledged with no data
            break
        }
        return ProController.subcommandReply(state: state, timer: nextTimer(), ack: ack, subcommand: id, data: data)
    }

    /// 0x80 0x01 answers its connection status, type and MAC; 0x02 (handshake) and 0x03 (baud rate) answer alone;
    /// 0x04 / 0x05 (USB only, timeouts) and the rest answer nothing (USB-HID-Notes.md).
    private func usbReply(_ command: UInt8) -> [UInt8]? {
        let report: [UInt8]
        switch command {
        case 0x01: report = [0x81, 0x01, 0x00, 0x03] + macAddress.reversed()
        case 0x02, 0x03: report = [0x81, command]
        default: return nil
        }
        return report + [UInt8](repeating: 0, count: Self.usbReplyLength - report.count)
    }
}

func hex(_ byte: UInt8) -> String {
    let digits = Array("0123456789ABCDEF")
    return String([digits[Int(byte >> 4)], digits[Int(byte & 0x0F)]])
}
