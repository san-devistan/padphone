import Foundation
import Observation
import os
import PadphoneCore

/// Debug: up to two virtual Pro Controllers driven by `TestPattern`s (the first presses ZL and circles the left stick,
/// the second L and the right stick), each with the identity chosen when it is added. Launch arguments add them at start:
/// `-padphoneTestControllers 2 -padphoneTestIdentity clone` (`-padphoneTestController YES` adds one).
@MainActor @Observable
final class TestController {
    /// Created once at launch: SwiftUI may build a scene's state more than once, and the launch arguments must add devices once.
    static let shared = TestController()

    private struct Running {
        let identity: ProControllerIdentity
        let pattern: TestPattern
        let controller: VirtualProController
        let task: Task<Void, Never>
    }

    static let patterns: [TestPattern] = [.first, .second]
    private static let identityKey = "padphoneTestIdentity"

    var identity: ProControllerIdentity {
        didSet { UserDefaults.standard.set(identity.rawValue, forKey: Self.identityKey) }
    }
    private(set) var error: String?
    private var running: [Running] = []

    var canAdd: Bool { running.count < Self.patterns.count }
    var isActive: Bool { !running.isEmpty }

    var status: [String] {
        if let error { return ["Not created: \(error)"] }
        if running.isEmpty { return ["No test controller"] }
        return running.map { r in
            let input = r.pattern == .first ? "ZL, left stick" : "L, right stick"
            return "\(r.identity.productName) \(String(format: "%04X:%04X", r.identity.vendorID, r.identity.productID)): \(input)"
        }
    }

    private init() {
        let defaults = UserDefaults.standard
        identity = defaults.string(forKey: Self.identityKey).flatMap(ProControllerIdentity.init(rawValue:)) ?? .proController
        let count = max(defaults.integer(forKey: "padphoneTestControllers"), defaults.bool(forKey: "padphoneTestController") ? 1 : 0)
        for _ in 0..<min(count, Self.patterns.count) { add() }
    }

    func add() {
        guard canAdd else { return }
        let index = running.count
        let pattern = Self.patterns[index]
        let controller: VirtualProController
        do {
            controller = try VirtualProController(identity: identity, macAddress: [0x02, 0x50, 0x41, 0x44, 0x00, UInt8(index + 1)])
        } catch {
            self.error = "\(error)"
            Logger(subsystem: "com.leocombaret.padphone", category: "ProController").error("test controller not created: \(String(describing: error), privacy: .public)")
            return
        }
        self.error = nil
        let task = Task {
            await controller.start()
            let clock = ContinuousClock()
            let start = clock.now
            while !Task.isCancelled {
                let elapsed = start.duration(to: clock.now)
                let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
                await controller.update(pattern.state(at: seconds))
                try? await Task.sleep(for: ProController.reportPeriod)
            }
        }
        running.append(Running(identity: identity, pattern: pattern, controller: controller, task: task))
    }

    func removeAll() {
        for r in running {
            r.task.cancel()
            r.controller.stop()
        }
        running = []
        error = nil
    }
}
