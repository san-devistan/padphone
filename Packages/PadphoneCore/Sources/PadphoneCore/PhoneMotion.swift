/// A phone's motion sensors read as a Pro Controller's, for a phone held in landscape like a controller: its screen is the
/// controller's face and the picture's top edge its shoulder buttons.
///
/// Frames:
/// - CoreMotion's device frame: x to the screen's right in portrait, y to its top, z out of the screen. Its acceleration
///   (gravity plus user acceleration) points along gravity: lying face up reads (0, 0, -1).
/// - The Pro Controller's sensor frame (`ControllerState.Motion`): x toward the shoulder buttons, y toward the left grip,
///   z out of the face. Its accelerometer reads specific force: lying face up reads (0, 0, 1).
///
/// nxnative's `motion_phone_to_switch` (motion_fusion.h:130) maps the phone to the Switch frame (x right of the picture,
/// y to its top, z toward the player); nxnative's Pro Controller reader takes switch = (-y, x, z) of the sensor's axes
/// (pad_jc1.h, motion_pro.h). Composed, landscape right is the identity and landscape left a half turn about z.
public enum PhoneMotion {
    /// The two landscapes, as UIInterfaceOrientation names them.
    public enum Orientation: Sendable {
        /// The home indicator on the right: the phone's top edge to the left.
        case landscapeRight
        /// The home indicator on the left: the phone's top edge to the right.
        case landscapeLeft
    }

    /// A vector in CoreMotion's device axes, in the controller's. A proper rotation, so it serves rates and accelerations alike.
    public static func controllerAxes(_ v: SIMD3<Double>, _ orientation: Orientation) -> SIMD3<Double> {
        switch orientation {
        case .landscapeRight: v
        case .landscapeLeft: [-v.x, -v.y, v.z]
        }
    }

    /// One CoreMotion reading as a wire sample.
    /// - Parameters:
    ///   - seconds: CoreMotion's timestamp (seconds since boot).
    ///   - acceleration: gravity plus user acceleration, in g, CoreMotion's sign.
    ///   - rotationRate: radians per second.
    public static func sample(seconds: Double, acceleration: SIMD3<Double>, rotationRate: SIMD3<Double>,
                              orientation: Orientation) -> IMUSample {
        IMUSample(
            timestamp: UInt64(max(seconds, 0) * 1_000_000),
            acceleration: SIMD3<Float>(-controllerAxes(acceleration, orientation)),
            rotationRate: SIMD3<Float>(controllerAxes(rotationRate, orientation))
        )
    }

    /// A synthetic state's motion (the test pattern's) as a wire sample.
    public static func sample(seconds: Double, motion: ControllerState.Motion) -> IMUSample {
        IMUSample(
            timestamp: UInt64(max(seconds, 0) * 1_000_000),
            acceleration: SIMD3<Float>(motion.acceleration),
            rotationRate: SIMD3<Float>(motion.rotationRate * (.pi / 180))
        )
    }
}

/// The motion samples a virtual controller has yet to report. Report 0x30 carries three, 5 ms apart, every 15 ms: the
/// phone samples at 200 Hz, so about three arrive between reports. Each report takes the newest three and drops older
/// ones (a burst after a network stall must not add lag), and repeats the newest when fewer came.
public struct MotionQueue: Sendable {
    public static let perReport = 3
    /// The newest sample seen, reported again while none arrives.
    public private(set) var latest: ControllerState.Motion
    private var queued: [ControllerState.Motion] = []

    public init(latest: ControllerState.Motion = .resting) {
        self.latest = latest
    }

    public mutating func append(_ samples: [ControllerState.Motion]) {
        guard let last = samples.last else { return }
        queued = Array((queued + samples).suffix(Self.perReport))
        latest = last
    }

    /// Three samples for the next report, oldest first.
    public mutating func next() -> [ControllerState.Motion] {
        defer { queued = [] }
        return queued + Array(repeating: latest, count: Self.perReport - queued.count)
    }
}

/// The host's player lights (subcommand 0x30's byte: bits 0-3 steady, 4-7 flashing) as a player number.
public enum PlayerLights {
    /// The console's patterns for players 1...8 (nxnative jc1_led_pattern, pad_jc1.h:297).
    static let patterns: [UInt8] = [0x01, 0x03, 0x07, 0x0F, 0x09, 0x05, 0x0D, 0x06]

    /// 1...8, or 0 for any other pattern: all four flashing before the controller joins, or off.
    public static func player(pattern: UInt8) -> Int {
        guard pattern & 0xF0 == 0, let index = patterns.firstIndex(of: pattern) else { return 0 }
        return index + 1
    }
}
