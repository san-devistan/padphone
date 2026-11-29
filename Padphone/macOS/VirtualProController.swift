import CoreHID
import Foundation
import os
import PadphoneCore
import Synchronization

/// One virtual Switch Pro Controller on this Mac: a CoreHID device that answers the host through
/// `ProControllerResponder` and pushes the current state every 15 ms. Removing the last reference removes the device.
@MainActor
final class VirtualProController {
    /// What the host asked of the controller, for the phone behind it.
    nonisolated enum Event: Sendable {
        case rumble(HDRumble)
        case playerLights(UInt8)
    }

    nonisolated enum Failure: Error, CustomStringConvertible {
        case deviceNotCreated

        var description: String {
            "HIDVirtualDevice(properties:) returned nil (macOS gave no reason; see `log show --predicate 'process == \"Padphone\"'`)"
        }
    }

    private let device: HIDVirtualDevice
    private let link: ProControllerLink
    private var streaming: Task<Void, Never>?

    /// `onEvent` is called on the device's delegate, off the main actor, when the host changes the rumble or the lights.
    init(identity: ProControllerIdentity, macAddress: [UInt8], onEvent: @escaping @Sendable (Event) -> Void = { _ in }) throws(Failure) {
        let serial = macAddress.map { String(format: "%02X", $0) }.joined()
        let properties = HIDVirtualDevice.Properties(
            descriptor: Data(ProController.reportDescriptor),
            vendorID: identity.vendorID,
            productID: identity.productID,
            product: identity.productName,
            manufacturer: identity.manufacturer,
            serialNumber: serial
        )
        guard let device = HIDVirtualDevice(properties: properties) else { throw .deviceNotCreated }
        self.device = device
        self.link = ProControllerLink(responder: ProControllerResponder(macAddress: macAddress), name: serial, onEvent: onEvent)
    }

    func start() async {
        await device.activate(delegate: link)
        link.log.notice("\(self.link.name, privacy: .public): virtual Pro Controller active, \(self.device.description, privacy: .public)")
        let device = device, link = link
        streaming = Task.detached(priority: .userInitiated) {
            let clock = ContinuousClock()
            var next = clock.now
            var failures = 0
            while !Task.isCancelled {
                do {
                    for report in await link.nextReports() {
                        try await device.dispatchInputReport(data: Data(report), timestamp: .now)
                    }
                } catch {
                    failures += 1
                    if failures == 1 || failures % 1000 == 0 {
                        link.log.error("\(link.name, privacy: .public): input report not sent (\(failures) so far): \(String(describing: error), privacy: .public)")
                    }
                }
                next += ProController.reportPeriod
                try? await Task.sleep(until: next, tolerance: .milliseconds(1), clock: clock)
            }
        }
    }

    /// The state to report from the next report on, its motion as the one sample. Callable from any thread.
    nonisolated func update(_ state: ControllerState) {
        update(state, motion: [state.motion])
    }

    /// Buttons and sticks from `state`, with new motion samples, oldest first (none: the last one holds).
    nonisolated func update(_ state: ControllerState, motion: [ControllerState.Motion]) {
        link.input.withLock { input in
            input.motion.append(motion)
            input.state = state
            input.state.motion = input.motion.latest
        }
    }

    func stop() {
        streaming?.cancel()
        streaming = nil
        link.log.notice("\(self.link.name, privacy: .public): virtual Pro Controller removed")
    }
}

/// The controller's protocol state. CoreHID calls it with each report the host sends; it never touches the device itself.
actor ProControllerLink: HIDVirtualDeviceDelegate {
    nonisolated struct UnsupportedRequest: Error {}

    /// What the controller reports, set from any thread without waiting for the actor: a phone's inputs arrive at
    /// 125 Hz and must neither queue up nor overtake one another.
    nonisolated struct Input: Sendable {
        var state = ControllerState()
        var motion = MotionQueue()
    }

    nonisolated let log = Logger(subsystem: "com.leocombaret.padphone", category: "ProController")
    nonisolated let name: String
    nonisolated let input = Mutex(Input())
    private let onEvent: @Sendable (VirtualProController.Event) -> Void
    private var responder: ProControllerResponder
    private var lastRumble: HDRumble?
    private var pendingReplies: [[UInt8]] = []

    init(responder: ProControllerResponder, name: String, onEvent: @escaping @Sendable (VirtualProController.Event) -> Void) {
        self.responder = responder
        self.name = name
        self.onEvent = onEvent
    }

    private var state: ControllerState { input.withLock { $0.state } }

    /// The replies the host's last reports asked for, then the report of the current mode with the motion samples
    /// that came since the last one.
    func nextReports() -> [[UInt8]] {
        defer { pendingReplies = [] }
        let (state, motion) = input.withLock { ($0.state, $0.motion.next()) }
        return pendingReplies + [responder.streamReport(state: state, motion: motion)]
    }

    func hidVirtualDevice(_ device: HIDVirtualDevice, receivedSetReportRequestOfType type: HIDReportType, id: HIDReportID?,
                          data: Data) async throws {
        let report = [UInt8](data)
        log.debug("\(self.name, privacy: .public): set \(String(describing: type), privacy: .public) report id \(id?.description ?? "none", privacy: .public): \(report.hex, privacy: .public)")
        let mode = responder.inputMode
        let lights = responder.playerLights
        let response = responder.respond(to: report, state: state)

        if response.request != .rumble {
            let replies = response.replies.map { "0x" + $0.prefix(1).hex + " " + $0.dropFirst(13).prefix(2).hex }
            log.notice("\(self.name, privacy: .public): \(response.request.description, privacy: .public) -> \(replies.isEmpty ? "no reply" : replies.joined(separator: ", "), privacy: .public)")
        }
        if responder.inputMode != mode {
            log.notice("\(self.name, privacy: .public): input mode 0x\(String(self.responder.inputMode.rawValue, radix: 16), privacy: .public)")
        }
        if responder.playerLights != lights {
            log.notice("\(self.name, privacy: .public): player lights 0x\(String(self.responder.playerLights, radix: 16), privacy: .public)")
            onEvent(.playerLights(responder.playerLights))
        }
        if let rumble = response.rumble, rumble != lastRumble {
            lastRumble = rumble
            log.notice("\(self.name, privacy: .public): rumble \(rumble.summary, privacy: .public)")
            onEvent(.rumble(rumble))
        } else if response.rumble == nil, response.request == .rumble {
            log.error("\(self.name, privacy: .public): rumble bytes not in HD rumble's encoding: \(report.hex, privacy: .public)")
        }

        // Sent by the stream loop, in the next 15 ms slot as a Bluetooth controller does. Not from here: CoreHID holds the
        // device's queue until this returns (sampled: __IOHIDUserDeviceQueueCallback in a semaphore wait), so awaiting
        // dispatchInputReport here deadlocks the device.
        pendingReplies += response.replies
    }

    func hidVirtualDevice(_ device: HIDVirtualDevice, receivedGetReportRequestOfType type: HIDReportType, id: HIDReportID?,
                          maxSize: Int) async throws -> Data {
        log.notice("\(self.name, privacy: .public): get \(String(describing: type), privacy: .public) report id \(id?.description ?? "none", privacy: .public), max \(maxSize): unsupported")
        throw UnsupportedRequest()
    }
}

private extension Collection<UInt8> {
    nonisolated var hex: String { map { String(format: "%02X", $0) }.joined(separator: " ") }
}

private extension HDRumble {
    nonisolated var summary: String {
        isSilent ? "silent" : "left \(left.summary), right \(right.summary)"
    }
}

private extension HDRumbleSample {
    nonisolated var summary: String {
        String(format: "high %.0f Hz x %.3f, low %.0f Hz x %.3f", highFrequency, highAmplitude, lowFrequency, lowAmplitude)
    }
}
