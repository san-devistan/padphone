import Foundation
import Testing
@testable import PadphoneCore

/// iPhones in landscape: screen size and safe-area insets in points (top, left, bottom, right).
struct Screen: Sendable, CustomTestStringConvertible {
    var name: String
    var size: SIMD2<Double>
    var insets: ControllerLayout.Insets
    var testDescription: String { name }

    static let all: [Screen] = [
        Screen(name: "iPhone SE", size: [667, 375], insets: .init(top: 0, left: 0, bottom: 0, right: 0)),
        Screen(name: "iPhone 17e", size: [844, 390], insets: .init(top: 0, left: 47, bottom: 21, right: 47)),
        Screen(name: "iPhone 17 Pro", size: [874, 402], insets: .init(top: 0, left: 62, bottom: 21, right: 62)),
        Screen(name: "iPhone Air", size: [912, 420], insets: .init(top: 0, left: 62, bottom: 21, right: 62)),
        Screen(name: "iPhone 17 Pro Max", size: [956, 440], insets: .init(top: 0, left: 62, bottom: 21, right: 62)),
        Screen(name: "iPhone 15 Pro", size: [852, 393], insets: .init(top: 0, left: 59, bottom: 21, right: 59)),
    ]

    static var layouts: [(Screen, ControllerLayout.Size, Bool)] {
        all.flatMap { screen in ControllerLayout.Size.allCases.flatMap { size in [false, true].map { (screen, size, $0) } } }
    }
}

struct ControllerLayoutTests {
    typealias Point = SIMD2<Double>

    enum Drawn: CustomStringConvertible {
        case rect(String, ControllerLayout.Rect)
        case circle(String, ControllerLayout.Circle)
        var description: String {
            switch self {
            case let .rect(name, _), let .circle(name, _): name
            }
        }
        var frame: ControllerLayout.Rect {
            switch self {
            case let .rect(_, r): r
            case let .circle(_, c): c.frame
            }
        }
    }

    static func drawn(_ l: ControllerLayout) -> [Drawn] {
        l.buttons.map { $0.shape == .circle ? .circle($0.label, circle($0.frame)) : .rect($0.label, $0.frame) }
            + l.face.map { .circle($0.label, circle($0.frame)) }
            + [.circle("D-pad", l.dpad),
               .circle("left stick", .init(center: l.leftStick.home, radius: l.leftStick.radius)),
               .circle("right stick", .init(center: l.rightStick.home, radius: l.rightStick.radius)),
               .rect("status", l.status)]
    }

    static func circle(_ r: ControllerLayout.Rect) -> ControllerLayout.Circle { .init(center: r.center, radius: r.width / 2) }

    /// The gap between two shapes; negative when they overlap.
    static func gap(_ a: Drawn, _ b: Drawn) -> Double {
        switch (a, b) {
        case let (.circle(_, p), .circle(_, q)):
            return distance(p.center, q.center) - p.radius - q.radius
        case let (.rect(_, r), .circle(_, c)), let (.circle(_, c), .rect(_, r)):
            let nearest: Point = [min(max(c.center.x, r.minX), r.maxX), min(max(c.center.y, r.minY), r.maxY)]
            return distance(nearest, c.center) - c.radius
        case let (.rect(_, r), .rect(_, q)):
            return max(max(r.minX, q.minX) - min(r.maxX, q.maxX), max(r.minY, q.minY) - min(r.maxY, q.maxY))
        }
    }

    @Test(arguments: Screen.layouts)
    func everythingDrawnIsInsideTheSafeArea(_ screen: Screen, _ size: ControllerLayout.Size, _ leftHanded: Bool) {
        let l = ControllerLayout(screen: screen.size, insets: screen.insets, size: size, leftHanded: leftHanded)
        for element in Self.drawn(l) {
            #expect(l.safe.contains(element.frame), "\(element) \(element.frame) outside \(l.safe)")
        }
    }

    @Test(arguments: Screen.layouts)
    func nothingOverlaps(_ screen: Screen, _ size: ControllerLayout.Size, _ leftHanded: Bool) {
        let l = ControllerLayout(screen: screen.size, insets: screen.insets, size: size, leftHanded: leftHanded)
        let elements = Self.drawn(l)
        for i in elements.indices {
            for j in elements.indices where j > i {
                #expect(Self.gap(elements[i], elements[j]) >= 6 * l.scale, "\(elements[i]) and \(elements[j]): gap \(Self.gap(elements[i], elements[j]))")
            }
        }
    }

    /// A touch presses at most one thing: the buttons' hit frames, the face buttons' area and the D-pad's stay apart.
    @Test(arguments: Screen.layouts)
    func hitRegionsDoNotOverlap(_ screen: Screen, _ size: ControllerLayout.Size, _ leftHanded: Bool) {
        let l = ControllerLayout(screen: screen.size, insets: screen.insets, size: size, leftHanded: leftHanded)
        let regions = l.buttons.map { Drawn.rect($0.label, $0.hitFrame) }
            + [.circle("face area", l.faceArea),
               .circle("D-pad", .init(center: l.dpad.center, radius: l.dpad.radius + ControllerLayout.hitMargin * l.scale))]
        for i in regions.indices {
            for j in regions.indices where j > i {
                #expect(Self.gap(regions[i], regions[j]) >= -1e-9, "\(regions[i]) and \(regions[j]): gap \(Self.gap(regions[i], regions[j]))")
            }
        }
    }

    @Test(arguments: Screen.layouts)
    func everyTargetIsThumbSized(_ screen: Screen, _ size: ControllerLayout.Size, _ leftHanded: Bool) {
        let l = ControllerLayout(screen: screen.size, insets: screen.insets, size: size, leftHanded: leftHanded)
        for b in l.buttons + l.face {
            #expect(b.hitFrame.width >= 44 && b.hitFrame.height >= 44, "\(b.label): \(b.hitFrame)")
        }
        #expect(l.face.allSatisfy { $0.frame.width >= 40 })
        #expect(l.leftStick.radius >= 44 && l.dpad.radius >= 60)
    }

    @Test(arguments: Screen.layouts)
    func eachButtonPressesItselfAndSticksRestInTheirZones(_ screen: Screen, _ size: ControllerLayout.Size, _ leftHanded: Bool) {
        let l = ControllerLayout(screen: screen.size, insets: screen.insets, size: size, leftHanded: leftHanded)
        for b in l.buttons + l.face {
            #expect(l.buttons(at: b.frame.center) == b.button, "\(b.label)")
        }
        #expect(l.stickZone(at: l.leftStick.home) == .left)
        #expect(l.stickZone(at: l.rightStick.home) == .right)
        #expect(l.buttons(at: l.dpad.center) == [])
    }

    @Test func proControllerArrangement() {
        let s = Screen.all[2]
        let l = ControllerLayout(screen: s.size, insets: s.insets, size: .medium, leftHanded: false)
        func center(_ b: ControllerState.Buttons) -> Point { (l.buttons + l.face).first { $0.button == b }!.frame.center }
        // A right, B bottom, X top, Y left
        #expect(center(.a).x > center(.b).x && center(.a).x > center(.x).x && center(.a).x > center(.y).x)
        #expect(center(.b).y > center(.a).y && center(.x).y < center(.a).y && center(.y).x < center(.x).x)
        // Left stick above the D-pad and outward; right stick below the face buttons and inward
        #expect(l.leftStick.home.y < l.dpad.center.y && l.leftStick.home.x < l.dpad.center.x)
        #expect(l.rightStick.home.y > l.faceArea.center.y && l.rightStick.home.x < l.faceArea.center.x)
        // The D-pad under - and Capture, the right stick under + and Home
        #expect(abs(l.dpad.center.x - center(.capture).x) < l.dpad.radius && l.dpad.center.y > center(.capture).y)
        #expect(abs(l.rightStick.home.x - center(.home).x) < l.rightStick.radius && l.rightStick.home.y > center(.home).y)
        // The most used, the left stick and the face buttons, are the biggest: about a fifth over the right stick and
        // the face buttons' first size
        #expect(l.leftStick.radius >= 1.2 * l.rightStick.radius)
        #expect(l.face.allSatisfy { $0.frame.width >= 1.2 * 58 * l.scale })
        // Shoulders along the top: ZL L on the left, R ZR on the right
        #expect(center(.zl).x < center(.l).x && center(.l).x < center(.r).x && center(.r).x < center(.zr).x)
        #expect([ControllerState.Buttons.zl, .l, .r, .zr].allSatisfy { center($0).y < l.faceArea.center.y - l.faceArea.radius })
        // - and Capture left of the middle, + and Home right of it
        let mid = s.size.x / 2
        #expect(center(.minus).x < mid && center(.capture).x < mid && center(.plus).x > mid && center(.home).x > mid)
    }

    @Test func leftHandedSwapsTheClusters() {
        let s = Screen.all[2]
        let right = ControllerLayout(screen: s.size, insets: s.insets, size: .medium, leftHanded: false)
        let left = ControllerLayout(screen: s.size, insets: s.insets, size: .medium, leftHanded: true)
        #expect(left.faceArea.center.x < s.size.x / 2 && left.leftStick.home.x > s.size.x / 2)
        #expect(left.dpad.center.x > s.size.x / 2 && left.rightStick.home.x < s.size.x / 2)
        #expect(left.buttons == right.buttons)   // shoulders and the middle stay
        #expect(left.face.first { $0.button == .a }!.frame.center.x > left.face.first { $0.button == .y }!.frame.center.x)
    }

    @Test func dpadHasEightEqualSectorsAndADeadCenter() {
        let r = 80.0
        #expect(ControllerLayout.dpadDirection([0, -60], radius: r) == .up)
        #expect(ControllerLayout.dpadDirection([60, 0], radius: r) == .right)
        #expect(ControllerLayout.dpadDirection([0, 60], radius: r) == .down)
        #expect(ControllerLayout.dpadDirection([-60, 0], radius: r) == .left)
        #expect(ControllerLayout.dpadDirection([40, -40], radius: r) == [.up, .right])
        #expect(ControllerLayout.dpadDirection([-40, 40], radius: r) == [.down, .left])
        #expect(ControllerLayout.dpadDirection([60, -20], radius: r) == .right)   // 18° off: still a cardinal
        #expect(ControllerLayout.dpadDirection([60, -30], radius: r) == [.up, .right])   // 27°: diagonal
        #expect(ControllerLayout.dpadDirection([10, -10], radius: r) == [])
    }

    @Test func smallScreenScalesDown() {
        let se = Screen.all[0], pro = Screen.all[2]
        #expect(ControllerLayout(screen: se.size, insets: se.insets, size: .medium, leftHanded: false).scale < 0.95)
        #expect(ControllerLayout(screen: pro.size, insets: pro.insets, size: .medium, leftHanded: false).scale == 1)
        #expect(ControllerLayout(screen: pro.size, insets: pro.insets, size: .large, leftHanded: false).scale == 1.1)
    }
}

struct TouchTrackerTests {
    typealias Point = SIMD2<Double>
    static let screen = Screen.all[2]
    static let layout = ControllerLayout(screen: screen.size, insets: screen.insets, size: .medium, leftHanded: false)

    static func center(_ b: ControllerState.Buttons) -> Point { (layout.buttons + layout.face).first { $0.button == b }!.frame.center }

    @Test func pressAndRelease() {
        var t = TouchTracker(layout: Self.layout)
        t.began(1, at: Self.center(.a), time: 0)
        #expect(t.buttons == .a)
        t.ended(1, time: 0.1)
        #expect(t.buttons == [])
    }

    @Test func slidingMovesThePressFromButtonToButton() {
        var t = TouchTracker(layout: Self.layout)
        t.began(1, at: Self.center(.x), time: 0)
        t.moved(1, to: Self.center(.a))
        #expect(t.buttons == .a)
        t.moved(1, to: Self.layout.dpad.center + [0, -60])   // far off, onto the D-pad: it slides there too
        #expect(t.buttons == .up)
        t.moved(1, to: [Self.screen.size.x / 2, Self.screen.size.y - 5])   // onto nothing
        #expect(t.buttons == [])
    }

    @Test func everythingAtOnce() {
        var t = TouchTracker(layout: Self.layout)
        let stick = Self.layout.leftStick.home
        t.began(1, at: stick, time: 0)
        t.began(2, at: Self.center(.zr), time: 0)
        t.began(3, at: Self.center(.b), time: 0)
        t.began(4, at: Self.layout.rightStick.home, time: 0)
        t.moved(1, to: stick + [Self.layout.leftStick.radius, 0])
        t.moved(4, to: Self.layout.rightStick.home + [0, -Self.layout.rightStick.radius * 2])
        #expect(t.buttons == [.zr, .b])
        #expect(t.stick(.left) == .init(x: 1, y: 0))
        #expect(abs(t.stick(.right).y - 1) < 1e-9 && abs(t.stick(.right).x) < 1e-9)
    }

    @Test func stickFloatsToWhereTheThumbLands() {
        var t = TouchTracker(layout: Self.layout)
        let landing = Self.layout.leftStick.home + [-20, 25]
        t.began(1, at: landing, time: 0)
        #expect(t.stick(.left) == .center)
        #expect(t.stickBase(.left) == landing)
        let r = Self.layout.leftStick.radius
        t.moved(1, to: landing + [0, -r / 2])
        #expect(abs(t.stick(.left).y - (0.5 - TouchTracker.deadZone) / (1 - TouchTracker.deadZone)) < 1e-9)
        t.moved(1, to: landing + [3 * r, 0])
        #expect(t.stick(.left) == .init(x: 1, y: 0))
        #expect(t.stickKnob(.left) == landing + [r, 0])
        t.ended(1, time: 1)
        #expect(t.stick(.left) == .center)
        #expect(t.stickBase(.left) == Self.layout.leftStick.home)
    }

    @Test func deadZoneAbsorbsAWobble() {
        #expect(TouchTracker.deflection(from: [100, 100], to: [102, 101], radius: 60) == .center)
        let d = TouchTracker.deflection(from: [100, 100], to: [100, 160], radius: 60)
        #expect(d.x == 0 && d.y == -1)
    }

    @Test func aStickTouchKeepsTheStickAnywhere() {
        var t = TouchTracker(layout: Self.layout)
        t.began(1, at: Self.layout.leftStick.home, time: 0)
        t.moved(1, to: Self.center(.zl))   // over a button: still the stick, no ZL
        #expect(t.buttons == [])
        #expect(t.stick(.left) != .center)
    }

    @Test func aSecondTouchInTheZoneDoesNotStealTheStick() {
        var t = TouchTracker(layout: Self.layout)
        let home = Self.layout.leftStick.home
        t.began(1, at: home, time: 0)
        t.began(2, at: home + [30, 30], time: 0.1)
        t.moved(2, to: home + [60, 60])
        #expect(t.stickBase(.left) == home)
        #expect(t.stick(.left) == .center)
    }

    @Test func doubleTapAndHoldClicksTheStick() {
        var t = TouchTracker(layout: Self.layout)
        let home = Self.layout.rightStick.home
        t.began(1, at: home, time: 0)
        t.ended(1, time: 0.1)
        t.began(2, at: home + [5, 5], time: 0.3)
        #expect(t.buttons == .rightStick)
        t.moved(2, to: home + [40, 5])   // a clicked stick still moves
        #expect(t.stick(.right).x > 0.5)
        t.ended(2, time: 1)
        #expect(t.buttons == [])
    }

    @Test func slowOrDraggedTapsDoNotClick() {
        var t = TouchTracker(layout: Self.layout)
        let home = Self.layout.leftStick.home
        t.began(1, at: home, time: 0)
        t.ended(1, time: 0.5)   // held too long
        t.began(2, at: home, time: 0.6)
        #expect(t.buttons == [])
        t.ended(2, time: 0.65)
        t.began(3, at: home, time: 1.2)   // tapped, but too late
        #expect(t.buttons == [])
        t.moved(3, to: home + [40, 0])
        t.ended(3, time: 1.25)            // quick but dragged
        t.began(4, at: home, time: 1.3)
        #expect(t.buttons == [])
    }

    @Test func missingAboveTheRightStickTurnsNothing() {
        var t = TouchTracker(layout: Self.layout)
        let area = Self.layout.faceArea
        t.began(1, at: area.center + [area.radius + 4, -10], time: 0)   // right of A, beyond its margin
        #expect(t.buttons == [] && t.stick(.right) == .center && t.stickBase(.right) == Self.layout.rightStick.home)
    }

    @Test func newLayoutReleasesEverything() {
        var t = TouchTracker(layout: Self.layout)
        t.began(1, at: Self.center(.a), time: 0)
        t.began(2, at: Self.layout.leftStick.home, time: 0)
        t.reset(layout: ControllerLayout(screen: Self.screen.size, insets: Self.screen.insets, size: .large, leftHanded: true))
        #expect(t.state == ControllerState())
        t.moved(1, to: .zero)
        #expect(t.buttons == [])
    }
}
