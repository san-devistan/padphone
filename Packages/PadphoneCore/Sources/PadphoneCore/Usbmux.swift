import Foundation

/// The usbmuxd protocol (version 1, plist messages), as peertalk speaks it. A client says Listen on one socket to hear
/// devices come and go, and Connect on a fresh socket to turn that socket into a TCP tunnel to a port on a device.
///
/// A message is a 16-byte header (total length, version 1, type 8 for plist, tag; u32 little-endian each), then an XML
/// property list.
public enum Usbmux {
    public static let socketPath = "/var/run/usbmuxd"
    static let headerSize = 16
    static let maxLength = 1 << 20

    public enum Event: Equatable, Sendable {
        /// A device on a USB cable. Devices usbmuxd reaches over the network are left out: they are not a cable.
        case attached(device: Int, serial: String)
        case detached(device: Int)
        /// The answer to Listen or Connect: 0 is success; Connect gets 3 when nothing listens on the port.
        case result(Int)
    }

    public enum Failure: Error, Equatable {
        case badHeader
        case badPlist
    }

    public static func listen(tag: UInt32 = 1) -> [UInt8] {
        message(["MessageType": "Listen"], tag: tag)
    }

    public static func connect(device: Int, port: UInt16, tag: UInt32 = 1) -> [UInt8] {
        // The port in network byte order, read as a little-endian integer: what usbmuxd expects.
        message(["MessageType": "Connect", "DeviceID": device, "PortNumber": Int(port.byteSwapped)], tag: tag)
    }

    static func message(_ fields: [String: Any], tag: UInt32) -> [UInt8] {
        var plist = fields
        plist["ClientVersionString"] = "padphone"
        plist["ProgName"] = "Padphone"
        let body = try! PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        var bytes: [UInt8] = []
        for value in [UInt32(headerSize + body.count), 1, 8, tag] {
            withUnsafeBytes(of: value.littleEndian) { bytes.append(contentsOf: $0) }
        }
        return bytes + body
    }

    /// Cuts usbmuxd's replies out of what its socket delivers.
    public struct Reader: Sendable {
        private var buffer: [UInt8] = []
        private let stopsAtResult: Bool

        /// `stopsAtResult` for a Connect socket: what follows the result is the tunnel's, not usbmuxd's.
        public init(stopsAtResult: Bool = false) {
            self.stopsAtResult = stopsAtResult
        }

        /// The events completed by `bytes`; messages of other kinds are skipped.
        public mutating func append(_ bytes: some Collection<UInt8>) throws(Failure) -> [Event] {
            buffer.append(contentsOf: bytes)
            var events: [Event] = []
            while buffer.count >= headerSize {
                let length = Int(Self.u32(buffer, at: 0))
                guard length >= headerSize, length <= maxLength else { throw .badHeader }
                guard buffer.count >= length else { break }
                let body = Data(buffer[headerSize..<length])
                buffer.removeFirst(length)
                guard let plist = try? PropertyListSerialization.propertyList(from: body, format: nil) as? [String: Any] else {
                    throw .badPlist
                }
                guard let event = Self.event(plist) else { continue }
                events.append(event)
                if stopsAtResult, case .result = event { break }
            }
            return events
        }

        /// The bytes after the last whole message: once Connect succeeded, the start of the tunnel's stream.
        public mutating func takeRemainder() -> [UInt8] {
            defer { buffer = [] }
            return buffer
        }

        static func u32(_ bytes: [UInt8], at offset: Int) -> UInt32 {
            (0..<4).reduce(0) { $0 | UInt32(bytes[offset + $1]) << (8 * $1) }
        }

        static func event(_ plist: [String: Any]) -> Event? {
            switch plist["MessageType"] as? String {
            case "Result":
                return (plist["Number"] as? Int).map(Event.result)
            case "Attached":
                guard let properties = plist["Properties"] as? [String: Any], properties["ConnectionType"] as? String == "USB",
                      let device = plist["DeviceID"] as? Int ?? properties["DeviceID"] as? Int else { return nil }
                return .attached(device: device, serial: properties["SerialNumber"] as? String ?? "")
            case "Detached":
                return (plist["DeviceID"] as? Int).map { .detached(device: $0) }
            default:
                return nil
            }
        }
    }
}
