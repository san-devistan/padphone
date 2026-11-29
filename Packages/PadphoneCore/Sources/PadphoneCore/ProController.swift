/// What a virtual controller says it is. Both speak the Pro Controller's protocol; hosts treat them differently.
public enum ProControllerIdentity: String, CaseIterable, Sendable {
    /// Nintendo's own IDs. GameController lists it as a Switch Pro Controller, so other Mac games see it too; nxnative then
    /// reads it through GameController and gets its gyro from report 0x30 only while it is the only Pro Controller
    /// (motion_pro.h:29-31): a second one has no gyro.
    case proController
    /// Vendor and product 0, as Pro Controller clones report (a PowerA NANO, nxnative PR #989, tests/t_pad_hid_mac.m:511).
    /// GameController ignores it (measured on macOS 26.7.3), so nxnative drives each one over raw HID by its descriptor,
    /// each with its own gyro, rumble and lights (pad_hid_mac.h:24-30). Apps using GameController do not see it.
    case clone

    public var vendorID: UInt32 {
        switch self {
        case .proController: 0x057E
        case .clone: 0
        }
    }

    public var productID: UInt32 {
        switch self {
        case .proController: 0x2009
        case .clone: 0
        }
    }

    /// nxnative names a pad by it; for the genuine IDs it must be GameController's vendorName, "Pro Controller", or nxnative
    /// does not match the two (pad_hid_mac.h:294).
    public var productName: String {
        switch self {
        case .proController: "Pro Controller"
        case .clone: "Padphone Pro Controller"
        }
    }

    public var manufacturer: String {
        switch self {
        case .proController: "Nintendo Co., Ltd."
        case .clone: "Padphone"
        }
    }
}

/// The Nintendo Switch Pro Controller's input reports, as hosts read a Bluetooth one.
/// Layouts: dekuNukem/Nintendo_Switch_Reverse_Engineering, bluetooth_hid_notes.md; nxnative's readers
/// (dm/host/pad_pro.h, pad_jc1.h, pad_hid.h) are the source of truth for what a host must get.
public enum ProController {
    /// Input reports 0x21 and 0x30, and output reports 0x01 and 0x10: the id and 48 bytes.
    public static let reportLength = 49
    /// Full mode pushes report 0x30 every 15 ms over Bluetooth (bluetooth_hid_notes.md: 60 Hz; nxnative motion_pro.h:22).
    public static let reportPeriod: Duration = .milliseconds(15)

    /// The Bluetooth Pro Controller's descriptor. nxnative drives a pad by Nintendo's protocol only when the descriptor
    /// declares input 0x3F with buttons, input 0x21, input 0x30 and output 0x01; rumble needs output 0x10 (pad_hid.h:37-46).
    public static let reportDescriptor: [UInt8] = [
        0x05, 0x01, 0x09, 0x05, 0xA1, 0x01,             // Generic Desktop, Game Pad, Collection (Application)
        0x06, 0x01, 0xFF,                               //   Usage Page (Vendor 0xFF01)
        0x85, 0x21, 0x09, 0x21, 0x75, 0x08, 0x95, 0x30, 0x81, 0x02,       // Input 0x21: subcommand reply, 48 bytes
        0x85, 0x30, 0x09, 0x30, 0x75, 0x08, 0x95, 0x30, 0x81, 0x02,       // Input 0x30: full report, 48 bytes
        0x85, 0x31, 0x09, 0x31, 0x75, 0x08, 0x96, 0x69, 0x01, 0x81, 0x02, // Input 0x31: NFC/IR, 361 bytes
        0x85, 0x32, 0x09, 0x32, 0x75, 0x08, 0x96, 0x69, 0x01, 0x81, 0x02, // Input 0x32
        0x85, 0x33, 0x09, 0x33, 0x75, 0x08, 0x96, 0x69, 0x01, 0x81, 0x02, // Input 0x33
        0x85, 0x3F,                                     //   Report ID (0x3F): simple report
        0x05, 0x09, 0x19, 0x01, 0x29, 0x10, 0x15, 0x00, 0x25, 0x01, 0x75, 0x01, 0x95, 0x10, 0x81, 0x02, // 16 buttons
        0x05, 0x01, 0x09, 0x39, 0x15, 0x00, 0x25, 0x07, 0x75, 0x04, 0x95, 0x01, 0x81, 0x42,             // Hat (null state)
        0x05, 0x09, 0x75, 0x04, 0x95, 0x01, 0x81, 0x01,                                                 // 4 bits padding
        0x05, 0x01, 0x09, 0x30, 0x09, 0x31, 0x09, 0x33, 0x09, 0x34,                                     // X, Y, Rx, Ry
        0x16, 0x00, 0x00, 0x27, 0xFF, 0xFF, 0x00, 0x00, 0x75, 0x10, 0x95, 0x04, 0x81, 0x02,             // 0...65535, 16 bits
        0x06, 0x01, 0xFF,                               //   Usage Page (Vendor 0xFF01)
        0x85, 0x01, 0x09, 0x01, 0x75, 0x08, 0x95, 0x30, 0x91, 0x02,       // Output 0x01: rumble + subcommand
        0x85, 0x10, 0x09, 0x10, 0x75, 0x08, 0x95, 0x30, 0x91, 0x02,       // Output 0x10: rumble only
        0x85, 0x11, 0x09, 0x11, 0x75, 0x08, 0x95, 0x30, 0x91, 0x02,       // Output 0x11: NFC/IR request
        0x85, 0x12, 0x09, 0x12, 0x75, 0x08, 0x95, 0x30, 0x91, 0x02,       // Output 0x12
        0xC0,                                           // End Collection
    ]

    // MARK: Sticks

    /// Sticks are 12 bits a axis. The factory calibration in SPI flash (ProControllerFlash) says the same center and reach,
    /// so a host that reads it decodes these values back. Nintendo's own sanity check wants a reach of at least 0x542
    /// (spi_flash_notes.md, "Analog stick factory and user calibration"); nxnative wants 400...2048 (pad_pro.h:33).
    public static let stickCenter = 0x800
    public static let stickReach = 0x600

    static func stickRaw(_ value: Double) -> Int {
        let v = min(max(value, -1), 1)
        return stickCenter + Int((v * Double(stickReach)).rounded())
    }

    /// Two 12-bit values in three bytes: x low byte, x high nibble | y low nibble, y high byte (pad_pro.h:81).
    static func packStick(_ stick: ControllerState.Stick) -> [UInt8] {
        pack12(stickRaw(stick.x), stickRaw(stick.y))
    }

    static func pack12(_ x: Int, _ y: Int) -> [UInt8] {
        [UInt8(x & 0xFF), UInt8((x >> 8) & 0x0F | (y & 0x0F) << 4), UInt8((y >> 4) & 0xFF)]
    }

    // MARK: Motion

    /// Counts per g: accel coefficient 0x4000 over a ±8 g range (imu_sensor_notes.md; nxnative 4 / (coeff - origin), pad_jc1.h:90).
    public static let accelCountsPerG = 4096.0
    /// Gyro counts are 0.070 deg/s, the LSM6DS3's ±2000 dps sensitivity: nxnative's passive reader, used when GameController
    /// lists the pad, takes that fixed scale and ignores the calibration (motion_pro.h:2-3, 45).
    public static let gyroCountsPerDegree = 1 / 0.070
    /// The factory gyro coefficient advertised at 0x6020. Nintendo's default is 13371 (0x343B), which nxnative's raw-HID
    /// reader turns into 816 / 13371 = 0.061 deg/s, the one of its two candidates nearest 0.061 (pad_jc1.h:91-94): 13% slow.
    /// With 11657 it picks 816 / 11657 = 0.0700 (936 / 11657 = 0.080 is farther), so both nxnative readers are exact.
    /// A reader that uses 936 / coefficient, dekuNukem's formula, reads 15% fast.
    public static let gyroCoefficient = 11657

    static func int16(_ value: Double) -> Int16 {
        Int16(min(max(value.rounded(), Double(Int16.min)), Double(Int16.max)))
    }

    /// One 12-byte sample: accel x, y, z, then gyro x, y, z, int16 little-endian (imu_sensor_notes.md).
    static func imuSample(_ motion: ControllerState.Motion) -> [UInt8] {
        let a = motion.acceleration * accelCountsPerG
        let g = motion.rotationRate * gyroCountsPerDegree
        return [a.x, a.y, a.z, g.x, g.y, g.z].flatMap { le16(int16($0)) }
    }

    static func le16(_ value: Int16) -> [UInt8] {
        let u = UInt16(bitPattern: value)
        return [UInt8(u & 0xFF), UInt8(u >> 8)]
    }

    // MARK: Reports

    /// Byte 2: battery full, a Pro Controller, not USB powered (bluetooth_hid_notes.md, "Standard input report format").
    static let batteryAndConnection: UInt8 = 0x80
    /// Byte 12: the vibrator input report; 0x70 is one of the documented values.
    static let vibratorReport: UInt8 = 0x70

    /// Bytes 3...5: right buttons (Y X B A SR SL R ZR), shared (- + RS LS Home Capture), left (Down Up Right Left SR SL L ZL).
    static func buttonBytes(_ b: ControllerState.Buttons) -> [UInt8] {
        func bits(_ pairs: [(ControllerState.Buttons, UInt8)]) -> UInt8 {
            pairs.reduce(0) { b.contains($1.0) ? $0 | $1.1 : $0 }
        }
        return [
            bits([(.y, 0x01), (.x, 0x02), (.b, 0x04), (.a, 0x08), (.r, 0x40), (.zr, 0x80)]),
            bits([(.minus, 0x01), (.plus, 0x02), (.rightStick, 0x04), (.leftStick, 0x08), (.home, 0x10), (.capture, 0x20)]),
            bits([(.down, 0x01), (.up, 0x02), (.right, 0x04), (.left, 0x08), (.l, 0x40), (.zl, 0x80)]),
        ]
    }

    /// Bytes 0...12 shared by reports 0x21 and 0x30.
    static func standardHeader(id: UInt8, timer: UInt8, state: ControllerState) -> [UInt8] {
        [id, timer, batteryAndConnection] + buttonBytes(state.buttons)
            + packStick(state.leftStick) + packStick(state.rightStick) + [vibratorReport]
    }

    /// Report 0x30, standard full mode: the header, then three IMU samples 5 ms apart (the newest last). One state
    /// gives one sample, so it is repeated; nxnative drops a report whose timer byte repeats the last one (pad_jc1.h:158).
    public static func fullReport(state: ControllerState, timer: UInt8) -> [UInt8] {
        fullReport(state: state, motion: [state.motion, state.motion, state.motion], timer: timer)
    }

    /// Report 0x30 with three distinct IMU samples, oldest first (`MotionQueue` picks them).
    public static func fullReport(state: ControllerState, motion: [ControllerState.Motion], timer: UInt8) -> [UInt8] {
        precondition(motion.count == 3, "report 0x30 carries three IMU samples")
        return standardHeader(id: 0x30, timer: timer, state: state) + motion.flatMap(imuSample)
    }

    /// Report 0x21: the header, then the ack byte, the subcommand it answers and its data, padded to 49 bytes.
    public static func subcommandReply(state: ControllerState, timer: UInt8, ack: UInt8, subcommand: UInt8, data: [UInt8]) -> [UInt8] {
        let report = standardHeader(id: 0x21, timer: timer, state: state) + [ack, subcommand] + data.prefix(reportLength - 15)
        return report + [UInt8](repeating: 0, count: reportLength - report.count)
    }

    /// Report 0x3F, simple HID mode: 16 buttons (B A Y X L R ZL ZR - + LS RS Home Capture), a hat (0 up, clockwise, 8 none)
    /// and four 16-bit axes, y down (pad_hid.h:73-74, and the descriptor above).
    public static func simpleReport(state: ControllerState) -> [UInt8] {
        let order: [ControllerState.Buttons] = [.b, .a, .y, .x, .l, .r, .zl, .zr, .minus, .plus, .leftStick, .rightStick, .home, .capture]
        let mask = order.enumerated().reduce(UInt16(0)) { state.buttons.contains($1.element) ? $0 | 1 << $1.offset : $0 }
        func axis(_ v: Double) -> [UInt8] {
            let u = UInt16(0x8000 + Int((min(max(v, -1), 1) * 0x7FFF).rounded()))
            return [UInt8(u & 0xFF), UInt8(u >> 8)]
        }
        return [0x3F, UInt8(mask & 0xFF), UInt8(mask >> 8), hat(state.buttons)]
            + axis(state.leftStick.x) + axis(-state.leftStick.y) + axis(state.rightStick.x) + axis(-state.rightStick.y)
    }

    static func hat(_ b: ControllerState.Buttons) -> UInt8 {
        let dx = (b.contains(.right) ? 1 : 0) - (b.contains(.left) ? 1 : 0)
        let dy = (b.contains(.up) ? 1 : 0) - (b.contains(.down) ? 1 : 0)
        switch (dx, dy) {
        case (0, 1): return 0
        case (1, 1): return 1
        case (1, 0): return 2
        case (1, -1): return 3
        case (0, -1): return 4
        case (-1, -1): return 5
        case (-1, 0): return 6
        case (-1, 1): return 7
        default: return 8
        }
    }
}
