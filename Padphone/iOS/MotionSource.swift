import CoreMotion
import Foundation
import PadphoneCore
import Synchronization

/// The phone's gyro and accelerometer at up to 200 Hz, as Pro Controller samples for how the picture is turned.
/// CoreMotion's device motion: its rotation rate is bias-corrected, and gravity plus user acceleration is the
/// accelerometer's reading. Hardware may cap the rate below 200 Hz.
nonisolated final class MotionSource: @unchecked Sendable {
    static let rate = 200.0

    private let manager = CMMotionManager()
    private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInteractive
        return queue
    }()
    /// Set from the main thread as the screen turns, read on the motion queue.
    let orientation = Mutex(PhoneMotion.Orientation.landscapeRight)

    var isAvailable: Bool { manager.isDeviceMotionAvailable }

    func start(_ handler: @escaping @Sendable (IMUSample) -> Void) {
        guard isAvailable, !manager.isDeviceMotionActive else { return }
        manager.deviceMotionUpdateInterval = 1 / Self.rate
        manager.startDeviceMotionUpdates(using: .xArbitraryZVertical, to: queue) { [weak self] motion, _ in
            guard let self, let motion else { return }
            let g = motion.gravity, u = motion.userAcceleration, r = motion.rotationRate
            handler(PhoneMotion.sample(seconds: motion.timestamp,
                                       acceleration: [g.x + u.x, g.y + u.y, g.z + u.z],
                                       rotationRate: [r.x, r.y, r.z],
                                       orientation: orientation.withLock { $0 }))
        }
    }

    func stop() {
        manager.stopDeviceMotionUpdates()
    }
}

/// Debug: `-padphoneSyntheticInput YES` drives the link with `TestPattern.first` instead of touch and sensors, through
/// the real network path, for end-to-end tests. Samples come at 200 Hz like the sensors; buttons and sticks at 60 Hz
/// like touches.
nonisolated final class SyntheticInput: @unchecked Sendable {
    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: "padphoneSyntheticInput") }

    private let queue = DispatchQueue(label: "com.leocombaret.padphone.synthetic", qos: .userInteractive)
    private var timer: DispatchSourceTimer?

    func start(state: @escaping @Sendable (ControllerState) -> Void, sample: @escaping @Sendable (IMUSample) -> Void) {
        guard timer == nil else { return }
        let start = ProcessInfo.processInfo.systemUptime
        var tick = 0
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(5), leeway: .microseconds(500))
        timer.setEventHandler {
            let now = ProcessInfo.processInfo.systemUptime
            let pattern = TestPattern.first.state(at: now - start)
            sample(PhoneMotion.sample(seconds: now, motion: pattern.motion))
            tick += 1
            if tick % 3 == 0 { state(pattern) }
        }
        timer.resume()
        self.timer = timer
    }

    func stop() {
        timer?.cancel()
        timer = nil
    }
}
