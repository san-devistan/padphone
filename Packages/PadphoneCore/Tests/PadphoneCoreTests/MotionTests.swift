import Foundation
import Testing
@testable import PadphoneCore

/// The frames, as `PhoneMotion` documents them. CoreMotion: x to the screen's right in portrait, y to its top, z out of
/// the screen; acceleration along gravity (face up reads (0, 0, -1)). Pro Controller: x toward the shoulder buttons,
/// y toward the left grip, z out of the face; acceleration as specific force (face up reads (0, 0, 1)).
struct PhoneMotionTests {
    static let orientations: [PhoneMotion.Orientation] = [.landscapeRight, .landscapeLeft]

    @Test(arguments: orientations)
    func lyingFaceUpReadsAsTheControllerAtRest(_ o: PhoneMotion.Orientation) {
        let s = PhoneMotion.sample(seconds: 1, acceleration: [0, 0, -1], rotationRate: .zero, orientation: o)
        #expect(s.acceleration == [0, 0, 1])
        #expect(s.motion == .resting)
    }

    @Test func pictureUpIsTowardTheShoulderButtons() {
        // Standing on its long edge, picture upright: gravity pulls toward the picture's bottom, the controller's -x.
        // Landscape right: the phone's top edge is on the left, so its right edge (+x) is the picture's top.
        let right = PhoneMotion.sample(seconds: 0, acceleration: [-1, 0, 0], rotationRate: .zero, orientation: .landscapeRight)
        #expect(right.acceleration == [1, 0, 0])
        // Landscape left: the phone's top edge is on the right, so its left edge (-x) is the picture's top.
        let left = PhoneMotion.sample(seconds: 0, acceleration: [1, 0, 0], rotationRate: .zero, orientation: .landscapeLeft)
        #expect(left.acceleration == [1, 0, 0])
    }

    @Test func pictureLeftIsTowardTheLeftGrip() {
        // Standing on the picture's right end: gravity toward the picture's right, the controller's -y (y is toward the left grip).
        // Landscape right: the phone's top edge (+y) is the picture's left, so gravity reads -y in CoreMotion's sign.
        let right = PhoneMotion.sample(seconds: 0, acceleration: [0, -1, 0], rotationRate: .zero, orientation: .landscapeRight)
        #expect(right.acceleration == [0, 1, 0])
        let left = PhoneMotion.sample(seconds: 0, acceleration: [0, 1, 0], rotationRate: .zero, orientation: .landscapeLeft)
        #expect(left.acceleration == [0, 1, 0])
    }

    @Test(arguments: orientations)
    func turningTheScreenCounterclockwiseIsPositiveZ(_ o: PhoneMotion.Orientation) {
        // About the screen's normal, both frames agree whichever way the picture is turned.
        let s = PhoneMotion.sample(seconds: 0, acceleration: [0, 0, -1], rotationRate: [0, 0, 2], orientation: o)
        #expect(s.rotationRate == [0, 0, 2])
    }

    @Test(arguments: orientations)
    func mapIsAProperRotation(_ o: PhoneMotion.Orientation) {
        let x = PhoneMotion.controllerAxes([1, 0, 0], o), y = PhoneMotion.controllerAxes([0, 1, 0], o), z = PhoneMotion.controllerAxes([0, 0, 1], o)
        let cross = SIMD3(x.y * y.z - x.z * y.y, x.z * y.x - x.x * y.z, x.x * y.y - x.y * y.x)
        #expect(cross == z)   // right-handed in, right-handed out: rates keep their sign
    }

    @Test func nxnativeReadsTheConsoleFrameOfMotionPhoneToSwitch() {
        // nxnative maps a phone to the Switch frame with motion_phone_to_switch (motion_fusion.h:130), and reads a Pro
        // Controller's sensor into the same frame as switch = (-y, x, z) (pad_jc1.h; motion_pro.h:45). Both must agree.
        func phoneToSwitch(_ orientation: Int, _ v: SIMD3<Double>) -> SIMD3<Double> {
            orientation == 3 ? [-v.y, v.x, v.z] : [v.y, -v.x, v.z]
        }
        func sensorToSwitch(_ v: SIMD3<Double>) -> SIMD3<Double> { [-v.y, v.x, v.z] }
        for (o, ui) in [(PhoneMotion.Orientation.landscapeRight, 3), (.landscapeLeft, 4)] {
            for v: SIMD3<Double> in [[1, 0, 0], [0, 1, 0], [0, 0, 1], [0.3, -0.7, 0.2]] {
                #expect(sensorToSwitch(PhoneMotion.controllerAxes(v, o)) == phoneToSwitch(ui, v))
            }
        }
    }

    @Test func timestampIsMicroseconds() {
        #expect(PhoneMotion.sample(seconds: 12.5, acceleration: .zero, rotationRate: .zero, orientation: .landscapeRight).timestamp == 12_500_000)
    }

    @Test func testPatternSampleKeepsItsMotionInRadians() {
        let state = TestPattern.first.state(at: TestPattern.gyroPeriod / 4)
        let s = PhoneMotion.sample(seconds: 1, motion: state.motion)
        #expect(abs(Double(s.rotationRate.z) - TestPattern.gyroAmplitude * .pi / 180) < 1e-5)
        #expect(abs(s.motion.rotationRate.z - TestPattern.gyroAmplitude) < 1e-3)
    }
}

struct MotionQueueTests {
    static func m(_ z: Double) -> ControllerState.Motion { .init(acceleration: [0, 0, 1], rotationRate: [0, 0, z]) }

    @Test func threeNewSamplesFillAReport() {
        var q = MotionQueue()
        q.append([Self.m(1), Self.m(2), Self.m(3)])
        #expect(q.next() == [Self.m(1), Self.m(2), Self.m(3)])
    }

    @Test func fewerRepeatTheNewestAndNoneRepeatsTheLast() {
        var q = MotionQueue()
        #expect(q.next() == [.resting, .resting, .resting])
        q.append([Self.m(1)])
        q.append([Self.m(2)])
        #expect(q.next() == [Self.m(1), Self.m(2), Self.m(2)])
        #expect(q.next() == [Self.m(2), Self.m(2), Self.m(2)])
    }

    @Test func aBurstKeepsOnlyTheNewestThree() {
        var q = MotionQueue()
        q.append([Self.m(1), Self.m(2)])
        q.append([Self.m(3), Self.m(4), Self.m(5)])
        #expect(q.next() == [Self.m(3), Self.m(4), Self.m(5)])
    }

    @Test func reportCarriesTheThreeSamplesOldestFirst() {
        let samples = [Self.m(10), Self.m(20), Self.m(30)]
        let r = ProController.fullReport(state: ControllerState(), motion: samples, timer: 1)
        #expect(r.count == ProController.reportLength)
        for (k, sample) in samples.enumerated() {
            let gz = Int16(bitPattern: UInt16(r[13 + 12 * k + 10]) | UInt16(r[13 + 12 * k + 11]) << 8)
            #expect(abs(Double(gz) * 0.070 - sample.rotationRate.z) < 0.05)
        }
    }

    @Test func oneStateReportIsTheSameAsItsMotionThrice() {
        let state = ControllerState(buttons: .a, motion: Self.m(42))
        #expect(ProController.fullReport(state: state, timer: 3) == ProController.fullReport(state: state, motion: [Self.m(42), Self.m(42), Self.m(42)], timer: 3))
    }
}

struct RumbleRendererTests {
    static func side(lowAmp: Double = 0, lowHz: Double = 160, highAmp: Double = 0, highHz: Double = 320) -> HDRumbleSample {
        HDRumbleSample(highFrequency: highHz, highAmplitude: highAmp, lowFrequency: lowHz, lowAmplitude: lowAmp)
    }
    static func rumble(lowAmp: Double = 0, lowHz: Double = 160, highAmp: Double = 0, highHz: Double = 320) -> HDRumble {
        let s = side(lowAmp: lowAmp, lowHz: lowHz, highAmp: highAmp, highHz: highHz)
        return HDRumble(left: s, right: s)
    }
    /// The two rumbles Smash Bros sent on NX2Apple, as the Mac decoded them.
    static let smashPeak = rumble(lowAmp: 0.596, lowHz: 80, highAmp: 0.240, highHz: 160)
    static let smashMid = rumble(lowAmp: 0.404, lowHz: 80, highAmp: 0.056, highHz: 160)

    static func level(_ r: HDRumble, strength: Double = 1) -> HapticLevel? { RumbleRenderer.level(r, strength: strength)?.level }

    @Test func silenceAndFadeOutTailsPlayNothing() {
        var renderer = RumbleRenderer()
        #expect(renderer.render(.silent, strength: 1, at: 0) == .silent)
        #expect(renderer.render(Self.rumble(lowAmp: 0.047), strength: 1, at: 0.1) == .silent)   // below the threshold
        #expect(renderer.render(Self.smashPeak, strength: 0, at: 0.2) == .silent)
    }

    @Test func aWeakRumbleIsClearlyFelt() throws {
        let weak = try #require(Self.level(Self.rumble(lowAmp: 0.06)))
        #expect(weak.intensity >= RumbleRenderer.floor && weak.intensity < 0.7)
        for amplitude in [0.1, 0.159, 0.25] {
            #expect(try #require(Self.level(Self.rumble(lowAmp: amplitude))).intensity >= 0.6, "\(amplitude)")
        }
    }

    @Test func gamePeaksPlayAtFull() throws {
        #expect(try #require(Self.level(Self.smashPeak)).intensity > 0.99)
        #expect(try #require(Self.level(Self.rumble(highAmp: 1.4))).intensity == 1)   // codes past 100 clamp
    }

    @Test func smashRumblesMapAsReported() throws {
        // As reported: before, intensity was the amplitude, sharpness 0.25 and 0.22.
        let peak = try #require(Self.level(Self.smashPeak)), mid = try #require(Self.level(Self.smashMid))
        #expect(abs(peak.intensity - 0.998) < 0.001 && abs(peak.sharpness - 0.457) < 0.001)
        #expect(abs(mid.intensity - 0.901) < 0.001 && abs(mid.sharpness - 0.400) < 0.001)
    }

    @Test func lowBandIsHeavyButNeverMushyHighBandIsSharp() throws {
        let lowest = try #require(Self.level(Self.rumble(lowAmp: 0.5, lowHz: 40.9)))
        let highest = try #require(Self.level(Self.rumble(highAmp: 0.5, highHz: 1252)))
        #expect(abs(lowest.sharpness - 0.3) < 1e-9)
        #expect(highest.sharpness == 1)
        let low160 = try #require(Self.level(Self.rumble(lowAmp: 0.5, lowHz: 160)))
        let high160 = try #require(Self.level(Self.rumble(highAmp: 0.5, highHz: 160)))
        #expect(high160.sharpness > low160.sharpness)
    }

    @Test func anOnsetTapsAndASustainedRumbleIsContinuous() throws {
        var renderer = RumbleRenderer()
        let onset = renderer.render(Self.smashMid, strength: 1, at: 10)
        let tap = try #require(onset.transient), body = try #require(onset.continuous)
        #expect(tap.intensity >= body.intensity && tap.sharpness > body.sharpness)
        let held = renderer.render(Self.smashMid, strength: 1, at: 10.015)
        #expect(held.transient == nil && held.continuous == body)
        #expect(renderer.render(.silent, strength: 1, at: 10.2) == .silent)
        #expect(renderer.render(Self.smashMid, strength: 1, at: 10.4).transient != nil)   // after silence: an onset again
    }

    @Test func aSharpRiseTapsButNotTooOften() {
        var renderer = RumbleRenderer()
        _ = renderer.render(Self.rumble(lowAmp: 0.2), strength: 1, at: 0)
        #expect(renderer.render(Self.rumble(lowAmp: 0.3), strength: 1, at: 0.1).transient == nil)    // a small rise
        #expect(renderer.render(Self.rumble(lowAmp: 0.5), strength: 1, at: 0.2).transient != nil)    // +0.2
        _ = renderer.render(Self.rumble(lowAmp: 0.1), strength: 1, at: 0.215)
        #expect(renderer.render(Self.rumble(lowAmp: 0.4), strength: 1, at: 0.23).transient == nil)   // 30 ms after a tap
    }

    @Test func resetMakesTheNextRumbleAnOnset() {
        var renderer = RumbleRenderer()
        _ = renderer.render(Self.smashMid, strength: 1, at: 0)
        renderer.reset()
        #expect(renderer.render(Self.smashMid, strength: 1, at: 1).transient != nil)
    }

    @Test func strengthScalesDownBelowOneAndSaturatesAboveIt() throws {
        let full = try #require(Self.level(Self.smashMid)).intensity
        #expect(abs(try #require(Self.level(Self.smashMid, strength: 0.5)).intensity - full / 2) < 1e-9)
        #expect(try #require(Self.level(Self.rumble(lowAmp: 0.3), strength: 1)).intensity < 0.9)
        #expect(try #require(Self.level(Self.rumble(lowAmp: 0.3), strength: 2)).intensity == 1)   // 0.3 × 2 reaches the peak
        #expect(Self.level(Self.rumble(lowAmp: 0.03), strength: 2) != nil)                        // and faint ones are felt
    }

    @Test func bothActuatorsCount() throws {
        let level = try #require(RumbleRenderer.level(HDRumble(left: .silent, right: Self.side(highAmp: 0.6)), strength: 1))
        #expect(level.level.intensity > 0.99)
    }
}

struct ButtonHapticsTests {
    @Test func aButtonGoingDownTaps() {
        #expect(ButtonHaptics.taps(from: [], to: .a))
        #expect(ButtonHaptics.taps(from: .zl, to: [.zl, .b]))       // a second thumb
        #expect(ButtonHaptics.taps(from: .x, to: .a))               // sliding onto another button
        #expect(ButtonHaptics.taps(from: .up, to: [.up, .right]))   // sliding onto a diagonal
        #expect(ButtonHaptics.taps(from: [], to: .leftStick))       // a stick click
    }

    @Test func releasesAndHoldsDoNotTap() {
        #expect(!ButtonHaptics.taps(from: .a, to: []))
        #expect(!ButtonHaptics.taps(from: [.a, .b], to: .a))
        #expect(!ButtonHaptics.taps(from: .a, to: .a))   // unchanged, as when only a stick moves
    }

    @Test func touchesThatOnlyMoveASticksDoNotTap() {
        let screen = Screen.all[2]
        var tracker = TouchTracker(layout: ControllerLayout(screen: screen.size, insets: screen.insets, size: .medium, leftHanded: false))
        let home = tracker.layout.leftStick.home
        tracker.began(1, at: home, time: 0)
        let before = tracker.buttons
        tracker.moved(1, to: home + [50, -20])
        #expect(!ButtonHaptics.taps(from: before, to: tracker.buttons))
    }
}
