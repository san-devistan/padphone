import Foundation
import Network
import os
import PadphoneCore

/// The Macs running Padphone, found over Bonjour (`_padphone._udp`): on the router's network, or over peer-to-peer Wi-Fi
/// (AWDL) when `peerToPeer`. Browsing peer-to-peer wakes AWDL, which makes router Wi-Fi jittery: only do it when needed.
nonisolated final class MacBrowser: @unchecked Sendable {
    struct Mac: Identifiable, Equatable, Sendable {
        /// The Bonjour service name: the Mac's name.
        var id: String { name }
        var name: String
        var endpoint: NWEndpoint
        /// Advertised on a loopback interface: the Mac is this machine, as for an app in the Simulator.
        var isLocal: Bool
        /// The AWDL interface it was found on, browsing peer-to-peer.
        var peerToPeer: NWInterface?
    }

    private let peerToPeer: Bool
    private let queue = DispatchQueue(label: "com.leocombaret.padphone.browser")
    private let log = Logger(subsystem: "com.leocombaret.padphone", category: "Browser")
    private var browser: NWBrowser?

    init(peerToPeer: Bool) {
        self.peerToPeer = peerToPeer
    }

    var isRunning: Bool { browser != nil }

    /// `onChange` is called on the main queue with every Mac found, one per name; browsing peer-to-peer, only those found
    /// over AWDL.
    func start(onChange: @escaping @MainActor ([Mac]) -> Void) {
        guard browser == nil else { return }
        let parameters = NWParameters.udp
        parameters.includePeerToPeer = peerToPeer
        parameters.prohibitedInterfaceTypes = [.cellular]
        let browser = NWBrowser(for: .bonjour(type: PadphoneProtocol.bonjourServiceType, domain: nil), using: parameters)
        let peerToPeer = self.peerToPeer
        let label = peerToPeer ? "p2p browser" : "browser"
        browser.stateUpdateHandler = { [log] state in
            log.notice("\(label, privacy: .public): \(String(describing: state), privacy: .public)")
        }
        browser.browseResultsChangedHandler = { [log] results, _ in
            log.notice("\(label, privacy: .public) found \(results.map { "\($0.endpoint) on \($0.interfaces.map(\.name))" }, privacy: .public)")
            var macs: [Mac] = []
            for result in results {
                guard case let .service(name, _, _, _) = result.endpoint, !macs.contains(where: { $0.name == name }) else { continue }
                let awdl = result.interfaces.first { $0.name.hasPrefix("awdl") || $0.name.hasPrefix("llw") }
                if peerToPeer, awdl == nil { continue }
                macs.append(Mac(name: name, endpoint: result.endpoint, isLocal: result.interfaces.contains { $0.type == .loopback },
                                peerToPeer: peerToPeer ? awdl : nil))
            }
            macs.sort { $0.name < $1.name }
            DispatchQueue.main.async { onChange(macs) }
        }
        browser.start(queue: queue)
        self.browser = browser
    }

    func stop() {
        browser?.cancel()
        browser = nil
    }
}
