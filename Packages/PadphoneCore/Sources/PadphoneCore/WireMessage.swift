import Foundation

/// One UDP datagram between a phone and the Mac. Byte 0 is `PadphoneProtocol.magic | version`, byte 1 the type, then the
/// type's fields, little-endian, and nothing after them. Decoding rejects anything else: another magic or version, an
/// unknown type, a short or long datagram, or a field out of range.
///
/// | Type | Byte | Direction | Fields |
/// | --- | --- | --- | --- |
/// | hello | 0x01 | phone → Mac | phone UUID (16), name length (1), UTF-8 name (≤ 64) |
/// | input | 0x02 | phone → Mac | sequence u32, buttons u32, 4 stick axes i16, sample count u8 (≤ 3), samples |
/// | bye | 0x03 | both | — |
/// | ping | 0x04 | both | token u64 |
/// | pong | 0x05 | both | the ping's token u64 |
/// | welcome | 0x10 | Mac → phone | status u8, slot u8, player u8 |
/// | rumble | 0x11 | Mac → phone | left then right: low Hz, low amplitude, high Hz, high amplitude, f32 each |
/// | playerLights | 0x12 | Mac → phone | player u8 (0: none) |
///
/// An IMU sample is a timestamp u64 (µs, the phone's monotonic clock), acceleration x y z f32 (g) and rotation rate
/// x y z f32 (rad/s), in the Pro Controller's sensor axes (`PhoneMotion`).
public enum WireMessage: Equatable, Sendable {
    case hello(Hello)
    case input(Input)
    case bye
    case ping(UInt64)
    case pong(UInt64)
    case welcome(Welcome)
    /// HD rumble as the host sent it, decoded to linear amplitudes (`HDRumbleSample`).
    case rumble(HDRumble)
    /// The player the host's lights show, 1...8; 0 when they show none.
    case playerLights(player: UInt8)

    public struct Hello: Equatable, Sendable {
        public static let maxNameBytes = 64
        /// Stable across launches: the Mac remembers approval by it.
        public var phone: UUID
        public var name: String

        public init(phone: UUID, name: String) {
            self.phone = phone
            self.name = name
        }

        /// The name cut to `maxNameBytes` of UTF-8 on a character boundary, as a hello must carry it.
        public static func fittingName(_ name: String) -> String {
            var fitted = ""
            for character in name where fitted.utf8.count + String(character).utf8.count <= maxNameBytes {
                fitted.append(character)
            }
            return fitted
        }
    }

    /// The phone's whole controller at one instant: a lost one costs nothing, the next replaces it.
    public struct Input: Equatable, Sendable {
        public static let maxSamples = 3
        /// An input's bytes before its samples, and each sample's.
        static let headerBytes = 19
        static let sampleBytes = 32

        /// The most samples an input of at most `bytes` can carry, up to `maxSamples`; for links with small messages.
        public static func samples(fitting bytes: Int) -> Int {
            min(maxSamples, max(0, (bytes - headerBytes) / sampleBytes))
        }
        /// Counts up by one per input on one connection, so the Mac can drop stale ones and measure loss.
        public var sequence: UInt32
        public var buttons: ControllerState.Buttons
        /// Each axis -1...1, quantized to 1/32767 on the wire.
        public var leftStick: ControllerState.Stick
        public var rightStick: ControllerState.Stick
        /// The newest IMU samples, oldest first; empty when motion is off.
        public var motion: [IMUSample]

        public init(sequence: UInt32, buttons: ControllerState.Buttons, leftStick: ControllerState.Stick,
                    rightStick: ControllerState.Stick, motion: [IMUSample]) {
            self.sequence = sequence
            self.buttons = buttons
            self.leftStick = leftStick
            self.rightStick = rightStick
            self.motion = motion
        }
    }

    public struct Welcome: Equatable, Sendable {
        public enum Status: UInt8, Sendable {
            case pending = 0
            case accepted = 1
            case denied = 2
        }

        public var status: Status
        /// The Mac's slot for this phone, 1...; 0 until accepted. A phone back within 30 s gets the same one.
        public var slot: UInt8
        /// As `playerLights`.
        public var player: UInt8

        public init(status: Status, slot: UInt8, player: UInt8) {
            self.status = status
            self.slot = slot
            self.player = player
        }
    }

    enum Kind: UInt8 {
        case hello = 0x01, input = 0x02, bye = 0x03, ping = 0x04, pong = 0x05
        case welcome = 0x10, rumble = 0x11, playerLights = 0x12
    }

    // MARK: Encoding

    public var datagram: [UInt8] {
        var w = ByteWriter()
        w.u8(PadphoneProtocol.magic | PadphoneProtocol.version)
        switch self {
        case let .hello(h):
            w.u8(Kind.hello.rawValue)
            w.uuid(h.phone)
            let name = Array(Hello.fittingName(h.name).utf8)
            w.u8(UInt8(name.count))
            w.bytes(name)
        case let .input(i):
            w.u8(Kind.input.rawValue)
            w.u32(i.sequence)
            w.u32(i.buttons.rawValue)
            for axis in [i.leftStick.x, i.leftStick.y, i.rightStick.x, i.rightStick.y] {
                w.i16(Int16((min(max(axis, -1), 1) * 32767).rounded()))
            }
            let samples = i.motion.suffix(Input.maxSamples)
            w.u8(UInt8(samples.count))
            for s in samples {
                w.u64(s.timestamp)
                for v in [s.acceleration, s.rotationRate] { w.f32(v.x); w.f32(v.y); w.f32(v.z) }
            }
        case .bye:
            w.u8(Kind.bye.rawValue)
        case let .ping(token):
            w.u8(Kind.ping.rawValue)
            w.u64(token)
        case let .pong(token):
            w.u8(Kind.pong.rawValue)
            w.u64(token)
        case let .welcome(welcome):
            w.u8(Kind.welcome.rawValue)
            w.u8(welcome.status.rawValue)
            w.u8(welcome.slot)
            w.u8(welcome.player)
        case let .rumble(r):
            w.u8(Kind.rumble.rawValue)
            for side in [r.left, r.right] {
                for v in [side.lowFrequency, side.lowAmplitude, side.highFrequency, side.highAmplitude] { w.f32(Float(v)) }
            }
        case let .playerLights(player):
            w.u8(Kind.playerLights.rawValue)
            w.u8(player)
        }
        return w.out
    }

    // MARK: Decoding

    public init(datagram: some Collection<UInt8>) throws(WireError) {
        var r = ByteReader(Array(datagram))
        guard !r.isAtEnd else { throw .empty }
        let header = try r.u8()
        guard header & 0xF0 == PadphoneProtocol.magic else { throw .notPadphone(header) }
        guard header & 0x0F == PadphoneProtocol.version else { throw .unsupportedVersion(header & 0x0F) }
        let type = try r.u8()
        guard let kind = Kind(rawValue: type) else { throw .unknownType(type) }

        switch kind {
        case .hello:
            let phone = try r.uuid()
            let length = Int(try r.u8())
            guard length <= Hello.maxNameBytes else { throw .invalid("name of \(length) bytes") }
            guard let name = String(validating: try r.bytes(length), as: UTF8.self) else { throw .invalid("name is not UTF-8") }
            self = .hello(Hello(phone: phone, name: name))
        case .input:
            let sequence = try r.u32()
            let rawButtons = try r.u32()
            guard rawButtons & ~ControllerState.Buttons.all.rawValue == 0 else { throw .invalid("unknown buttons 0x\(String(rawButtons, radix: 16))") }
            var axes: [Double] = []
            for _ in 0..<4 {
                let raw = try r.i16()
                guard raw != .min else { throw .invalid("stick axis -32768") }
                axes.append(Double(raw) / 32767)
            }
            let count = Int(try r.u8())
            guard count <= Input.maxSamples else { throw .invalid("\(count) IMU samples") }
            var samples: [IMUSample] = []
            for _ in 0..<count {
                let timestamp = try r.u64()
                let a = SIMD3(try r.f32(), try r.f32(), try r.f32())
                let g = SIMD3(try r.f32(), try r.f32(), try r.f32())
                guard (0..<3).allSatisfy({ a[$0].isFinite && g[$0].isFinite }) else { throw .invalid("IMU sample not finite") }
                samples.append(IMUSample(timestamp: timestamp, acceleration: a, rotationRate: g))
            }
            self = .input(Input(sequence: sequence, buttons: ControllerState.Buttons(rawValue: rawButtons),
                                leftStick: .init(x: axes[0], y: axes[1]), rightStick: .init(x: axes[2], y: axes[3]), motion: samples))
        case .bye:
            self = .bye
        case .ping:
            self = .ping(try r.u64())
        case .pong:
            self = .pong(try r.u64())
        case .welcome:
            let rawStatus = try r.u8()
            guard let status = Welcome.Status(rawValue: rawStatus) else { throw .invalid("welcome status \(rawStatus)") }
            self = .welcome(Welcome(status: status, slot: try r.u8(), player: try r.u8()))
        case .rumble:
            var sides: [HDRumbleSample] = []
            for _ in 0..<2 {
                let v = [try r.f32(), try r.f32(), try r.f32(), try r.f32()].map(Double.init)
                guard v.allSatisfy({ $0.isFinite && $0 >= 0 }), v[0] > 0, v[2] > 0 else { throw .invalid("rumble \(v)") }
                sides.append(HDRumbleSample(highFrequency: v[2], highAmplitude: v[3], lowFrequency: v[0], lowAmplitude: v[1]))
            }
            self = .rumble(HDRumble(left: sides[0], right: sides[1]))
        case .playerLights:
            let player = try r.u8()
            guard player <= 8 else { throw .invalid("player \(player)") }
            self = .playerLights(player: player)
        }
        guard r.isAtEnd else { throw .trailingBytes(r.remaining) }
    }
}

public enum WireError: Error, Equatable, Sendable {
    case empty
    /// Byte 0 does not carry `PadphoneProtocol.magic`.
    case notPadphone(UInt8)
    case unsupportedVersion(UInt8)
    case unknownType(UInt8)
    /// Shorter than its type needs.
    case truncated
    case trailingBytes(Int)
    case invalid(String)
}

/// One motion sample as the phone measured it, in the Pro Controller's sensor axes (`ControllerState.Motion`'s).
public struct IMUSample: Equatable, Sendable {
    /// Microseconds on the phone's monotonic clock.
    public var timestamp: UInt64
    /// In g, as an accelerometer reads it (specific force): lying face up reads (0, 0, 1).
    public var acceleration: SIMD3<Float>
    /// In radians per second, right-handed.
    public var rotationRate: SIMD3<Float>

    public init(timestamp: UInt64, acceleration: SIMD3<Float>, rotationRate: SIMD3<Float>) {
        self.timestamp = timestamp
        self.acceleration = acceleration
        self.rotationRate = rotationRate
    }

    /// The same sample as a Pro Controller report carries it (degrees per second).
    public var motion: ControllerState.Motion {
        ControllerState.Motion(acceleration: SIMD3<Double>(acceleration), rotationRate: SIMD3<Double>(rotationRate) * (180 / .pi))
    }
}

extension ControllerState.Buttons {
    /// Every button the protocol knows.
    public static let all = ControllerState.Buttons(rawValue: (1 << 18) - 1)
}

struct ByteWriter {
    var out: [UInt8] = []
    mutating func u8(_ v: UInt8) { out.append(v) }
    mutating func bytes(_ v: [UInt8]) { out += v }
    mutating func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { out += $0 } }
    mutating func u64(_ v: UInt64) { withUnsafeBytes(of: v.littleEndian) { out += $0 } }
    mutating func i16(_ v: Int16) { withUnsafeBytes(of: v.littleEndian) { out += $0 } }
    mutating func f32(_ v: Float) { u32(v.bitPattern) }
    mutating func uuid(_ v: UUID) { withUnsafeBytes(of: v.uuid) { out += $0 } }
}

struct ByteReader {
    private let bytes: [UInt8]
    private var index = 0
    init(_ bytes: [UInt8]) { self.bytes = bytes }

    var isAtEnd: Bool { index == bytes.count }
    var remaining: Int { bytes.count - index }

    mutating func bytes(_ count: Int) throws(WireError) -> [UInt8] {
        guard remaining >= count else { throw .truncated }
        defer { index += count }
        return Array(bytes[index..<index + count])
    }

    mutating func u8() throws(WireError) -> UInt8 { try bytes(1)[0] }
    mutating func u32() throws(WireError) -> UInt32 { try bytes(4).reversed().reduce(0) { $0 << 8 | UInt32($1) } }
    mutating func u64() throws(WireError) -> UInt64 { try bytes(8).reversed().reduce(0) { $0 << 8 | UInt64($1) } }
    mutating func i16() throws(WireError) -> Int16 { Int16(bitPattern: try bytes(2).reversed().reduce(0) { $0 << 8 | UInt16($1) }) }
    mutating func f32() throws(WireError) -> Float { Float(bitPattern: try u32()) }

    mutating func uuid() throws(WireError) -> UUID {
        let b = try bytes(16)
        return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7], b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
    }
}
