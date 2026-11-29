/// The phone's controller screen, in points from the top-left of the landscape screen, laid out like a Switch Pro
/// Controller: on the left the left stick, the D-pad below it and inward, ZL and L along the top edge, - and Capture;
/// on the right A B X Y (A right, B bottom, X top, Y left), the right stick below and inward, R and ZR along the top
/// edge, + and Home. Left-handed swaps the two clusters (sticks, D-pad, face buttons); shoulders and the middle stay.
///
/// The left stick and the face buttons, used most, are the biggest and sit where the thumbs rest; the D-pad and the
/// right stick sit inward, under - and Capture and under + and Home.
///
/// Drawn elements stay inside the safe area (clear of the Dynamic Island and the corners). Touch areas reach the screen's
/// edges: a stick's zone is where a touch takes the stick, which then floats to where the touch landed.
public struct ControllerLayout: Equatable, Sendable {
    public typealias Point = SIMD2<Double>

    public struct Insets: Equatable, Sendable {
        public var top, left, bottom, right: Double
        public init(top: Double, left: Double, bottom: Double, right: Double) {
            self.top = top; self.left = left; self.bottom = bottom; self.right = right
        }
    }

    public enum Size: String, CaseIterable, Sendable {
        case small, medium, large
        var scale: Double {
            switch self {
            case .small: 0.85
            case .medium: 1
            // More would crowd the D-pad and the right stick into the bigger left stick and face buttons on a 19.5:9 phone.
        case .large: 1.1
            }
        }
    }

    public struct Rect: Equatable, Sendable {
        public var minX, minY, maxX, maxY: Double
        public init(minX: Double, minY: Double, maxX: Double, maxY: Double) {
            self.minX = minX; self.minY = minY; self.maxX = maxX; self.maxY = maxY
        }
        init(center: Point, width: Double, height: Double) {
            self.init(minX: center.x - width / 2, minY: center.y - height / 2, maxX: center.x + width / 2, maxY: center.y + height / 2)
        }
        public var width: Double { maxX - minX }
        public var height: Double { maxY - minY }
        public var center: Point { [(minX + maxX) / 2, (minY + maxY) / 2] }
        public func contains(_ p: Point) -> Bool { p.x >= minX && p.x <= maxX && p.y >= minY && p.y <= maxY }
        public func contains(_ r: Rect) -> Bool { r.minX >= minX && r.maxX <= maxX && r.minY >= minY && r.maxY <= maxY }
        func outset(by d: Double) -> Rect { Rect(minX: minX - d, minY: minY - d, maxX: maxX + d, maxY: maxY + d) }
    }

    public struct Button: Equatable, Sendable {
        public enum Shape: Sendable { case circle, capsule }
        public var button: ControllerState.Buttons
        public var label: String
        public var frame: Rect
        public var shape: Shape
        /// The drawn frame plus a margin for imprecise thumbs.
        var hitFrame: Rect
    }

    /// A round area: the D-pad, the face buttons' diamond, a stick's base.
    public struct Circle: Equatable, Sendable {
        public var center: Point
        public var radius: Double
        public func contains(_ p: Point) -> Bool { distance(p, center) <= radius }
        public var frame: Rect { Rect(center: center, width: 2 * radius, height: 2 * radius) }
    }

    public struct Stick: Equatable, Sendable {
        /// Where the base rests while untouched.
        public var home: Point
        /// The base's radius: a touch this far from where it landed is full deflection.
        public var radius: Double
        /// Where a touch must land to take the stick.
        public var zone: Rect
    }

    public let screen: Point
    public let safe: Rect
    /// The elements' scale: the size setting, shrunk to fit a small screen.
    public let scale: Double
    /// ZL, L, R, ZR, then -, Capture, +, Home.
    public let buttons: [Button]
    /// A, B, X, Y.
    public let face: [Button]
    /// A touch in it presses the nearest face button.
    public let faceArea: Circle
    public let dpad: Circle
    public let leftStick: Stick
    public let rightStick: Stick
    /// Top middle: the player number and link, which open the settings.
    public let status: Rect

    // Sizes at scale 1, in points, designed for a 750 × 381 pt safe area (iPhone 17 Pro in landscape).
    static let designSafeSize: Point = [750, 381]
    static let shoulderSize: Point = [96, 44]
    static let shoulderTop = 8.0
    static let faceDiameter = 70.0
    static let faceOffset = 66.0
    static let smallDiameter = 40.0
    static let leftStickRadius = 74.0
    static let rightStickRadius = 60.0
    static let dpadRadius = 80.0
    /// The outer clusters' centers (left stick, or face buttons) from the safe area's left and top edges.
    static let upperCenter: Point = [106, 180]
    /// The inner clusters' centers (D-pad, or right stick) from the middle and the safe area's bottom edge.
    static let lowerCenter: Point = [94, 84]
    /// - and Capture from the middle (+ and Home mirror them).
    static let minusOffset: Point = [-72, 80]
    static let captureOffset: Point = [-44, 140]
    static let statusSize: Point = [150, 30]
    static let statusTop = 11.0
    /// The left stick's zone stops this far short of the middle, clear of - and Capture.
    static let middleHalfWidth = 100.0
    static let hitMargin = 10.0

    public init(screen: Point, insets: Insets, size: Size, leftHanded: Bool) {
        let safe = Rect(minX: insets.left, minY: insets.top, maxX: screen.x - insets.right, maxY: screen.y - insets.bottom)
        let s = size.scale * min(1, safe.width / Self.designSafeSize.x, safe.height / Self.designSafeSize.y)
        let mid = (safe.minX + safe.maxX) / 2
        func mirror(_ p: Point) -> Point { [safe.minX + safe.maxX - p.x, p.y] }
        func mirror(_ r: Rect) -> Rect { Rect(minX: safe.minX + safe.maxX - r.maxX, minY: r.minY, maxX: safe.minX + safe.maxX - r.minX, maxY: r.maxY) }

        let upperLeft: Point = [safe.minX + Self.upperCenter.x * s, safe.minY + Self.upperCenter.y * s]
        let lowerLeft: Point = [mid - Self.lowerCenter.x * s, safe.maxY - Self.lowerCenter.y * s]

        func round(_ button: ControllerState.Buttons, _ label: String, _ center: Point, _ diameter: Double) -> Button {
            let frame = Rect(center: center, width: diameter, height: diameter)
            return Button(button: button, label: label, frame: frame, shape: .circle, hitFrame: frame.outset(by: Self.hitMargin * s))
        }
        func shoulder(_ button: ControllerState.Buttons, _ label: String, index: Int) -> Button {
            let gap = 10 * s
            let minX = safe.minX + Double(index) * (Self.shoulderSize.x * s + gap)
            let frame = Rect(minX: minX, minY: safe.minY + Self.shoulderTop * s, maxX: minX + Self.shoulderSize.x * s,
                             maxY: safe.minY + (Self.shoulderTop + Self.shoulderSize.y) * s)
            // Side by side shoulders split the gap between them.
            let hit = Rect(minX: frame.minX - gap / 2, minY: frame.minY - 8 * s, maxX: frame.maxX + gap / 2, maxY: frame.maxY + 8 * s)
            return Button(button: button, label: label, frame: frame, shape: .capsule, hitFrame: hit)
        }

        let zl = shoulder(.zl, "ZL", index: 0), l = shoulder(.l, "L", index: 1)
        var r = l, zr = zl
        r.button = .r; r.label = "R"; r.frame = mirror(l.frame); r.hitFrame = mirror(l.hitFrame)
        zr.button = .zr; zr.label = "ZR"; zr.frame = mirror(zl.frame); zr.hitFrame = mirror(zl.hitFrame)
        let minus: Point = [mid + Self.minusOffset.x * s, safe.minY + Self.minusOffset.y * s]
        let capture: Point = [mid + Self.captureOffset.x * s, safe.minY + Self.captureOffset.y * s]
        buttons = [
            zl, l, r, zr,
            round(.minus, "−", minus, Self.smallDiameter * s), round(.capture, "Capture", capture, Self.smallDiameter * s),
            round(.plus, "+", mirror(minus), Self.smallDiameter * s), round(.home, "Home", mirror(capture), Self.smallDiameter * s),
        ]

        // The left stick and D-pad on the left, unless left-handed.
        let faceCenter = leftHanded ? upperLeft : mirror(upperLeft)
        let dpadCenter = leftHanded ? mirror(lowerLeft) : lowerLeft
        let o = Self.faceOffset * s
        face = [
            round(.a, "A", faceCenter + [o, 0], Self.faceDiameter * s),
            round(.b, "B", faceCenter + [0, o], Self.faceDiameter * s),
            round(.x, "X", faceCenter + [0, -o], Self.faceDiameter * s),
            round(.y, "Y", faceCenter + [-o, 0], Self.faceDiameter * s),
        ]
        faceArea = Circle(center: faceCenter, radius: o + (Self.faceDiameter / 2 + 14) * s)
        dpad = Circle(center: dpadCenter, radius: Self.dpadRadius * s)

        // A stick's zone: its side of the screen, under the shoulders. The left stick's stops short of the middle; the
        // right stick's reaches in to its base and starts at the face buttons' middle, so a thumb that misses a face
        // button above it does not turn the camera.
        let below = safe.minY + (Self.shoulderTop + Self.shoulderSize.y + 4) * s
        let upperInner = Self.middleHalfWidth * s, lowerInner = (Self.lowerCenter.x - Self.rightStickRadius) * s
        let upperZone = leftHanded
            ? Rect(minX: mid + upperInner, minY: below, maxX: screen.x, maxY: screen.y)
            : Rect(minX: 0, minY: below, maxX: mid - upperInner, maxY: screen.y)
        let lowerZone = leftHanded
            ? Rect(minX: 0, minY: faceCenter.y, maxX: mid - lowerInner, maxY: screen.y)
            : Rect(minX: mid + lowerInner, minY: faceCenter.y, maxX: screen.x, maxY: screen.y)
        leftStick = Stick(home: leftHanded ? mirror(upperLeft) : upperLeft, radius: Self.leftStickRadius * s, zone: upperZone)
        rightStick = Stick(home: leftHanded ? lowerLeft : mirror(lowerLeft), radius: Self.rightStickRadius * s, zone: lowerZone)
        status = Rect(center: [mid, safe.minY + (Self.statusTop + Self.statusSize.y / 2) * s],
                      width: Self.statusSize.x * s, height: Self.statusSize.y * s)

        self.screen = screen
        self.safe = safe
        self.scale = s
    }

    // MARK: Hit testing

    /// What a touch at `p` presses, the D-pad and the face buttons included; sticks aside (`stickZone(at:)`).
    /// Nil when it is on no button: a touch that slides off one releases it.
    public func buttons(at p: Point) -> ControllerState.Buttons? {
        if let hit = buttons.first(where: { $0.hitFrame.contains(p) }) { return hit.button }
        if faceArea.contains(p) {
            return face.min { distance($0.frame.center, p) < distance($1.frame.center, p) }?.button
        }
        if Circle(center: dpad.center, radius: dpad.radius + Self.hitMargin * scale).contains(p) {
            return Self.dpadDirection(p - dpad.center, radius: dpad.radius)
        }
        return nil
    }

    /// The stick whose zone `p` is in, unless a button is there.
    public func stickZone(at p: Point) -> ControllerState.StickSide? {
        guard buttons(at: p) == nil else { return nil }
        if leftStick.zone.contains(p) { return .left }
        if rightStick.zone.contains(p) { return .right }
        return nil
    }

    public func stick(_ side: ControllerState.StickSide) -> Stick {
        side == .left ? leftStick : rightStick
    }

    /// The D-pad's center quarter presses nothing; outside it, eight equal sectors, diagonals pressing two directions.
    static func dpadDirection(_ v: Point, radius: Double) -> ControllerState.Buttons {
        let length = (v * v).sum().squareRoot()
        guard length >= radius / 4 else { return [] }
        let threshold = length * 0.38268343   // sin(22.5°)
        var b: ControllerState.Buttons = []
        if v.x > threshold { b.insert(.right) }
        if v.x < -threshold { b.insert(.left) }
        if v.y > threshold { b.insert(.down) }   // screen y grows downward
        if v.y < -threshold { b.insert(.up) }
        return b
    }
}

extension ControllerState {
    public enum StickSide: Sendable, CaseIterable {
        case left, right
    }
}

func distance(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double {
    let d = a - b
    return (d * d).sum().squareRoot()
}
