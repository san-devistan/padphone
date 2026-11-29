import CoreHID
import Foundation
import os
import PadphoneCore

/// One virtual Switch Pro Controller on this Mac: a CoreHID device that answers the host through
/// `ProControllerResponder` and pushes the current state every 15 ms. Removing the last reference removes the device.
@MainActor
final class VirtualProController {
    nonisolated enum Failure: Error, CustomStringConvertible {
        case deviceNotCreated

        var description: String {
            "HIDVirtualDevice(properties:) returned nil (macOS gave no reason; see `log show --predicate 'process == \"Padphone\"'`)"
        }
    }

    private let device: HIDVirtualDevice
    private let link: ProControllerLink
    private var streaming: Task<Void, Never>?

    init(identity: ProControllerIdentity, macAddress: [UInt8]) throws(Failure) {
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
        self.link = ProControllerLink(responder: ProControllerResponder(macAddress: macAddress), name: serial)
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

    func update(_ state: ControllerState) async {
        await link.update(state)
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

    nonisolated let log = Logger(subsystem: "com.leocombaret.padphone", category: "ProController")
    nonisolated let name: String
    private var responder: ProControllerResponder
    private var state = ControllerState()
    private var lastRumble: HDRumble?
    private var pendingReplies: [[UInt8]] = []

    init(responder: ProControllerResponder, name: String) {
        self.responder = responder
        self.name = name
    }

    func update(_ state: ControllerState) {
        self.state = state
    }

    /// The replies the host's last reports asked for, then the report of the current mode.
    func nextReports() -> [[UInt8]] {
        defer { pendingReplies = [] }
        return pendingReplies + [responder.streamReport(state: state)]
    }

    func hidVirtualDevice(_ device: HIDVirtualDevice, receivedSetReportRequestOfType type: HIDReportType, id: HIDReportID?,
                          data: Data) async throws {
        let report = [UInt8](data)
        log.debug("\(self.name, privacy: .public): set \(String(describing: type), privacy: .public) report id \(id?.description ?? "none", privacy: .public): \(report.hex, privacy: .public)")
        let mode = responder.inputMode
        let response = responder.respond(to: report, state: state)

        if response.request != .rumble {
            let replies = response.replies.map { "0x" + $0.prefix(1).hex + " " + $0.dropFirst(13).prefix(2).hex }
            log.notice("\(self.name, privacy: .public): \(response.request.description, privacy: .public) -> \(replies.isEmpty ? "no reply" : replies.joined(separator: ", "), privacy: .public)")
        }
        if responder.inputMode != mode {
            log.notice("\(self.name, privacy: .public): input mode 0x\(String(self.responder.inputMode.rawValue, radix: 16), privacy: .public)")
        }
        if let rumble = response.rumble, rumble != lastRumble {
            lastRumble = rumble
            log.notice("\(self.name, privacy: .public): rumble \(rumble.summary, privacy: .public)")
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
