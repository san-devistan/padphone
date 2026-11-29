import Foundation

/// A synthetic controller for checking a virtual controller end to end: one button held for 0.5 s every 2 s,
/// one stick in a slow circle, and a sine on gyro z, lying face up. Two variants tell two controllers apart.
/// The buttons are shoulder buttons that confirm nothing in a game's menus: A, B or + would walk them, even into
/// online play. Any button joins a raw HID pad (front_mac.m:667); GameController's pads join at connection.
public struct TestPattern: Equatable, Sendable {
    public enum Stick: Sendable { case left, right }

    public var button: ControllerState.Buttons
    public var stick: Stick

    /// ZL, left stick.
    public static let first = TestPattern(button: .zl, stick: .left)
    /// L, right stick.
    public static let second = TestPattern(button: .l, stick: .right)

    public static let pressPeriod = 2.0
    public static let pressLength = 0.5
    public static let circlePeriod = 4.0
    public static let circleRadius = 0.8
    public static let gyroPeriod = 3.0
    /// Large enough that nxnative never learns it as a still gyro's offset (pad_jc1.h:106-123).
    public static let gyroAmplitude = 90.0

    /// The state `seconds` after the pattern started.
    public func state(at seconds: Double) -> ControllerState {
        let pressed = seconds.truncatingRemainder(dividingBy: Self.pressPeriod) < Self.pressLength
        let angle = 2 * Double.pi * seconds / Self.circlePeriod
        let circle = ControllerState.Stick(x: Self.circleRadius * cos(angle), y: Self.circleRadius * sin(angle))
        let gyroZ = Self.gyroAmplitude * sin(2 * Double.pi * seconds / Self.gyroPeriod)
        return ControllerState(
            buttons: pressed ? button : [],
            leftStick: stick == .left ? circle : .center,
            rightStick: stick == .right ? circle : .center,
            motion: .init(acceleration: [0, 0, 1], rotationRate: [0, 0, gyroZ])
        )
    }
}
