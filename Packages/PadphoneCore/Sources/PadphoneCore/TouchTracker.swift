/// Turns the screen's touches into a controller: any number at once, each sliding from button to button (the D-pad's
/// directions included), and one floating stick a side: a touch that lands in a stick's zone takes the stick, whose
/// base centers where it landed. Tapping a stick, then touching it again within `doubleTapWindow`, clicks it (L3, R3)
/// for as long as that second touch lasts.
public struct TouchTracker: Sendable {
    public typealias Point = SIMD2<Double>

    public static let doubleTapWindow = 0.3
    static let tapMaxDuration = 0.25
    static let tapMaxTravel = 0.3
    /// Radial, as a fraction of the base's radius: a resting thumb wobbles a point or two. nxnative then applies its
    /// own 7% (pad_pro.h), so this one only needs to absorb the wobble.
    public static let deadZone = 0.05

    private struct StickTouch {
        var side: ControllerState.StickSide
        var origin: Point
        var point: Point
        var began: Double
        var travel = 0.0
        var clicking: Bool
    }

    private enum Touch {
        case buttons(ControllerState.Buttons)
        case stick(StickTouch)
    }

    public private(set) var layout: ControllerLayout
    private var touches: [Int: Touch] = [:]
    private var lastTap: [ControllerState.StickSide: Double] = [:]

    public init(layout: ControllerLayout) {
        self.layout = layout
    }

    /// A new layout (rotation, settings) releases every touch.
    public mutating func reset(layout: ControllerLayout) {
        self.layout = layout
        touches = [:]
        lastTap = [:]
    }

    public mutating func began(_ id: Int, at p: Point, time: Double) {
        if let side = layout.stickZone(at: p), stickTouch(side) == nil {
            let clicking = lastTap[side].map { time - $0 <= Self.doubleTapWindow } ?? false
            lastTap[side] = nil
            touches[id] = .stick(StickTouch(side: side, origin: p, point: p, began: time, clicking: clicking))
            return
        }
        touches[id] = .buttons(layout.buttons(at: p) ?? [])
    }

    public mutating func moved(_ id: Int, to p: Point) {
        switch touches[id] {
        case .buttons:
            touches[id] = .buttons(layout.buttons(at: p) ?? [])
        case var .stick(stick):
            stick.point = p
            stick.travel = max(stick.travel, distance(p, stick.origin))
            touches[id] = .stick(stick)
        case nil:
            return
        }
    }

    /// The touch lifted or was cancelled.
    public mutating func ended(_ id: Int, time: Double) {
        guard let touch = touches.removeValue(forKey: id) else { return }
        guard case let .stick(stick) = touch else { return }
        let radius = layout.stick(stick.side).radius
        let isTap = !stick.clicking && time - stick.began <= Self.tapMaxDuration && stick.travel <= Self.tapMaxTravel * radius
        lastTap[stick.side] = isTap ? time : nil
    }

    // MARK: The controller

    public var buttons: ControllerState.Buttons {
        touches.values.reduce(into: []) { pressed, touch in
            switch touch {
            case let .buttons(b): pressed.formUnion(b)
            case let .stick(s) where s.clicking: pressed.insert(s.side == .left ? .leftStick : .rightStick)
            case .stick: break
            }
        }
    }

    public func stick(_ side: ControllerState.StickSide) -> ControllerState.Stick {
        guard let s = stickTouch(side) else { return .center }
        return Self.deflection(from: s.origin, to: s.point, radius: layout.stick(side).radius)
    }

    /// The controller the touches make, sensors aside.
    public var state: ControllerState {
        ControllerState(buttons: buttons, leftStick: stick(.left), rightStick: stick(.right))
    }

    /// Where to draw a stick's base: where its touch landed, or home.
    public func stickBase(_ side: ControllerState.StickSide) -> Point {
        stickTouch(side)?.origin ?? layout.stick(side).home
    }

    /// Where to draw a stick's knob: under the thumb, held inside the base.
    public func stickKnob(_ side: ControllerState.StickSide) -> Point {
        guard let s = stickTouch(side) else { return layout.stick(side).home }
        let v = s.point - s.origin
        let length = distance(s.point, s.origin)
        let radius = layout.stick(side).radius
        return length <= radius ? s.point : s.origin + v * (radius / length)
    }

    private func stickTouch(_ side: ControllerState.StickSide) -> StickTouch? {
        for touch in touches.values {
            if case let .stick(s) = touch, s.side == side { return s }
        }
        return nil
    }

    /// A thumb's offset from where it landed as a stick: full deflection at the base's edge, y up (the screen's is down),
    /// a radial dead zone with the rest rescaled so the stick still reaches 1.
    public static func deflection(from origin: Point, to p: Point, radius: Double) -> ControllerState.Stick {
        let length = distance(p, origin)
        let m = length / radius
        guard m > deadZone else { return .center }
        let magnitude = min(1, (m - deadZone) / (1 - deadZone))
        let direction = (p - origin) / length
        return ControllerState.Stick(x: direction.x * magnitude, y: -direction.y * magnitude)
    }
}

/// A light tap under the thumb as a button goes down, so the glass feels like keys.
public enum ButtonHaptics {
    /// The tap a button press plays: small and crisp, well under a rumble's onset.
    public enum Strength: String, CaseIterable, Sendable {
        case light
        case medium

        public var level: HapticLevel {
            switch self {
            case .light: HapticLevel(intensity: 0.5, sharpness: 0.9)
            case .medium: HapticLevel(intensity: 0.8, sharpness: 0.8)
            }
        }
    }

    /// Whether a change of the pressed buttons taps: a button that was up is now down. That covers a thumb sliding onto
    /// another button, or onto a new D-pad direction, and a stick click; releases and stick movement do not tap.
    public static func taps(from previous: ControllerState.Buttons, to current: ControllerState.Buttons) -> Bool {
        !current.subtracting(previous).isEmpty
    }
}
