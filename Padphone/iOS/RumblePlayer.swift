import CoreHaptics
import Foundation
import Observation
import os
import PadphoneCore

/// The phone's Taptic Engine: the Mac's rumble, rendered by `RumbleRenderer`, and button taps.
///
/// One engine runs while the phone plays. Rumble is one long-lived looping continuous event whose intensity and
/// sharpness follow each rumble message, plus a transient on top at onsets: games rumble in bursts of 100–500 ms, too
/// short to spend on making a player or starting the engine. Silence mutes the continuous event and only `idleStop` of
/// quiet stops it. With no rumble for `RumbleRenderer.watchdog` (the Mac repeats one that is on), it mutes, so a lost
/// silence cannot leave it buzzing.
///
/// Button taps play on their own prepared players on the same engine, so they add no setup to a press and play on top
/// of rumble without stopping it.
@MainActor @Observable
final class RumblePlayer {
    /// The continuous event's base sharpness; the sharpness control adds to it.
    private static let baseSharpness: Float = 0.5
    /// Quiet this long stops the continuous player, to spare the battery between rounds.
    private static let idleStop = 10.0

    let isSupported = CHHapticEngine.capabilitiesForHardware().supportsHaptics
    /// The engine's state, for Settings.
    private(set) var status: String
    /// The last rumble level played, for Settings.
    private(set) var lastLevel: HapticLevel?
    private(set) var lastError: String?

    @ObservationIgnored private let log = Logger(subsystem: "com.leocombaret.padphone", category: "Rumble")
    @ObservationIgnored private var renderer = RumbleRenderer()
    @ObservationIgnored private var engine: CHHapticEngine?
    @ObservationIgnored private var isRunning = false
    @ObservationIgnored private var continuous: CHHapticAdvancedPatternPlayer?
    @ObservationIgnored private var taps: [ButtonHaptics.Strength: CHHapticPatternPlayer] = [:]
    @ObservationIgnored private var mute: Task<Void, Never>?
    @ObservationIgnored private var idle: Task<Void, Never>?

    init() {
        status = isSupported ? "Not started" : "This iPhone has no haptics"
    }

    /// Starts the engine and makes the button taps' players ahead of the first press or rumble.
    func prepare() {
        guard isSupported, startedEngine() != nil else { return }
        for strength in ButtonHaptics.Strength.allCases { _ = tapPlayer(strength) }
    }

    /// One rumble message from the Mac.
    func rumble(_ rumble: HDRumble, strength: Double) {
        guard isSupported else { return }
        let frame = renderer.render(rumble, strength: strength, at: ProcessInfo.processInfo.systemUptime)
        mute?.cancel()
        guard let level = frame.continuous else {
            silence()
            return
        }
        if let tap = frame.transient { playTransient(tap) }
        guard let player = runningContinuous() else { return }
        send(level, to: player)
        lastLevel = level
        idle?.cancel()
        mute = Task { [weak self] in
            try? await Task.sleep(for: .seconds(RumbleRenderer.watchdog))
            guard !Task.isCancelled, let self else { return }
            renderer.reset()
            silence()
        }
    }

    /// A button went down. Plays on its own player: it never stops the rumble.
    func buttonTap(_ strength: ButtonHaptics.Strength) {
        guard isSupported, let player = tapPlayer(strength) else { return }
        do {
            try player.start(atTime: CHHapticTimeImmediate)
        } catch {
            fail("button tap", error)
            engineLost("stopped while playing")
        }
    }

    /// A hit, then half a second of engine rumble, apart from any game: whether this phone can buzz at all.
    func test() {
        guard isSupported, let engine = startedEngine() else { return }
        do {
            let events = [
                Self.transient(HapticLevel(intensity: 1, sharpness: 0.8), at: 0),
                CHHapticEvent(eventType: .hapticContinuous, parameters: Self.parameters(HapticLevel(intensity: 0.85, sharpness: 0.35)),
                              relativeTime: 0.15, duration: 0.5),
            ]
            try engine.makePlayer(with: CHHapticPattern(events: events, parameters: [])).start(atTime: CHHapticTimeImmediate)
            log.notice("test rumble played")
        } catch {
            fail("test rumble", error)
        }
    }

    /// Stops the rumble at once: the phone disconnected.
    func stop() {
        mute?.cancel()
        idle?.cancel()
        renderer.reset()
        guard let continuous else { return }
        try? continuous.stop(atTime: CHHapticTimeImmediate)
        self.continuous = nil
        log.notice("rumble player stopped")
    }

    private func silence() {
        guard let continuous else { return }
        send(HapticLevel(intensity: 0, sharpness: Double(Self.baseSharpness)), to: continuous)
        idle?.cancel()
        idle = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.idleStop))
            guard !Task.isCancelled else { return }
            self?.stop()
        }
    }

    private func send(_ level: HapticLevel, to player: CHHapticAdvancedPatternPlayer) {
        do {
            try player.sendParameters([
                CHHapticDynamicParameter(parameterID: .hapticIntensityControl, value: Float(level.intensity), relativeTime: 0),
                CHHapticDynamicParameter(parameterID: .hapticSharpnessControl, value: Float(level.sharpness) - Self.baseSharpness, relativeTime: 0),
            ], atTime: CHHapticTimeImmediate)
        } catch {
            fail("haptic parameters", error)
            continuous = nil
        }
    }

    /// A rumble onset's tap: rare enough (at most every `RumbleRenderer.tapSpacing`) for a player of its own each time.
    private func playTransient(_ level: HapticLevel) {
        guard let engine = startedEngine() else { return }
        do {
            let pattern = try CHHapticPattern(events: [Self.transient(level, at: 0)], parameters: [])
            try engine.makePlayer(with: pattern).start(atTime: CHHapticTimeImmediate)
        } catch {
            fail("rumble tap", error)
        }
    }

    private func runningContinuous() -> CHHapticAdvancedPatternPlayer? {
        if let continuous { return continuous }
        guard let engine = startedEngine() else { return nil }
        do {
            let event = CHHapticEvent(eventType: .hapticContinuous, parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: 1),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: Self.baseSharpness),
            ], relativeTime: 0, duration: 30)   // a continuous event's longest; it loops
            let player = try engine.makeAdvancedPlayer(with: CHHapticPattern(events: [event], parameters: []))
            player.loopEnabled = true
            try player.start(atTime: CHHapticTimeImmediate)
            continuous = player
            log.notice("rumble player started")
            return player
        } catch {
            fail("rumble player", error)
            return nil
        }
    }

    private func tapPlayer(_ strength: ButtonHaptics.Strength) -> CHHapticPatternPlayer? {
        if let player = taps[strength] { return player }
        guard let engine = startedEngine() else { return nil }
        do {
            let player = try engine.makePlayer(with: CHHapticPattern(events: [Self.transient(strength.level, at: 0)], parameters: []))
            taps[strength] = player
            return player
        } catch {
            fail("button tap player", error)
            return nil
        }
    }

    private func startedEngine() -> CHHapticEngine? {
        if isRunning, let engine { return engine }
        do {
            let engine = try self.engine ?? makeEngine()
            try engine.start()
            isRunning = true
            status = "Running"
            log.notice("haptic engine running")
            return engine
        } catch {
            fail("haptic engine", error)
            return nil
        }
    }

    private func makeEngine() throws -> CHHapticEngine {
        let engine = try CHHapticEngine()
        engine.playsHapticsOnly = true
        // After a reset (the haptic server restarted) or a stop (the app was interrupted or suspended), the players are
        // gone: the next rumble or press starts the engine and makes new ones.
        engine.resetHandler = { [weak self] in
            DispatchQueue.main.async { self?.engineLost("reset by the system") }
        }
        engine.stoppedHandler = { [weak self] reason in
            DispatchQueue.main.async { self?.engineLost("stopped by the system (reason \(reason.rawValue))") }
        }
        self.engine = engine
        return engine
    }

    private func engineLost(_ why: String) {
        isRunning = false
        continuous = nil
        taps = [:]
        renderer.reset()
        status = why.prefix(1).uppercased() + why.dropFirst()
        log.notice("haptic engine \(why, privacy: .public)")
    }

    private func fail(_ what: String, _ error: Error) {
        lastError = "\(what): \(error.localizedDescription)"
        log.error("\(what, privacy: .public): \(String(describing: error), privacy: .public)")
    }

    private static func parameters(_ level: HapticLevel) -> [CHHapticEventParameter] {
        [CHHapticEventParameter(parameterID: .hapticIntensity, value: Float(level.intensity)),
         CHHapticEventParameter(parameterID: .hapticSharpness, value: Float(level.sharpness))]
    }

    private static func transient(_ level: HapticLevel, at time: TimeInterval) -> CHHapticEvent {
        CHHapticEvent(eventType: .hapticTransient, parameters: parameters(level), relativeTime: time)
    }
}
