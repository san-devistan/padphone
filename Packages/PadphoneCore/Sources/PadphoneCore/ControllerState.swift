/// What one controller shows the Mac at an instant: buttons, sticks and motion.
public struct ControllerState: Equatable, Sendable {
    /// Buttons by their Switch Pro Controller labels.
    public struct Buttons: OptionSet, Hashable, Sendable {
        public let rawValue: UInt32
        public init(rawValue: UInt32) { self.rawValue = rawValue }

        public static let a = Buttons(rawValue: 1 << 0)
        public static let b = Buttons(rawValue: 1 << 1)
        public static let x = Buttons(rawValue: 1 << 2)
        public static let y = Buttons(rawValue: 1 << 3)
        public static let l = Buttons(rawValue: 1 << 4)
        public static let r = Buttons(rawValue: 1 << 5)
        public static let zl = Buttons(rawValue: 1 << 6)
        public static let zr = Buttons(rawValue: 1 << 7)
        public static let minus = Buttons(rawValue: 1 << 8)
        public static let plus = Buttons(rawValue: 1 << 9)
        public static let leftStick = Buttons(rawValue: 1 << 10)
        public static let rightStick = Buttons(rawValue: 1 << 11)
        public static let home = Buttons(rawValue: 1 << 12)
        public static let capture = Buttons(rawValue: 1 << 13)
        public static let up = Buttons(rawValue: 1 << 14)
        public static let down = Buttons(rawValue: 1 << 15)
        public static let left = Buttons(rawValue: 1 << 16)
        public static let right = Buttons(rawValue: 1 << 17)
    }

    /// A stick's deflection, each axis -1...1, y up. Values outside are clamped when encoded.
    public struct Stick: Equatable, Sendable {
        public var x: Double
        public var y: Double
        public init(x: Double, y: Double) { self.x = x; self.y = y }
        public static let center = Stick(x: 0, y: 0)
    }

    /// One motion sample in the controller's own sensor axes (the Pro Controller's are the left Joy-Con's,
    /// dekuNukem imu_sensor_notes.md): x toward the shoulder buttons, y toward the left grip, z out of the face.
    public struct Motion: Equatable, Sendable {
        /// In g, as an accelerometer reads it (specific force): lying face up reads (0, 0, 1).
        public var acceleration: SIMD3<Double>
        /// In degrees per second, right-handed about the same axes.
        public var rotationRate: SIMD3<Double>
        public init(acceleration: SIMD3<Double>, rotationRate: SIMD3<Double>) {
            self.acceleration = acceleration
            self.rotationRate = rotationRate
        }
        /// Lying still, face up. Never all zero: nxnative reads an all-zero sensor block as the sensor being off (pad_jc1.h jc1_input).
        public static let resting = Motion(acceleration: [0, 0, 1], rotationRate: .zero)
    }

    public var buttons: Buttons
    public var leftStick: Stick
    public var rightStick: Stick
    public var motion: Motion

    public init(buttons: Buttons = [], leftStick: Stick = .center, rightStick: Stick = .center, motion: Motion = .resting) {
        self.buttons = buttons
        self.leftStick = leftStick
        self.rightStick = rightStick
        self.motion = motion
    }
}
