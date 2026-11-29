import Foundation
import Network
import os
import PadphoneCore

/// The Mac's end of the wire: every link to a phone, numbered here, whatever carries it.
/// - UDP: an `NWListener` advertised over Bonjour as `_padphone._udp`, on router Wi-Fi and peer-to-peer Wi-Fi (AWDL); each
///   remote endpoint is a link.
/// - The cable: `USBLinks`, through usbmuxd.
/// - Bluetooth LE: `BluetoothLinks`, while `setBluetoothScanning` asks for it.
///
/// Messages are decoded on the server's queue and handed to `onMessage` there; `onLink` tells each link's kind when it
/// opens or is known better, and nil once it closed.
///
/// Launch argument (tests only): `-padphoneLinks wifi,usb` (comma-separated `LinkKind`s) leaves the cable or Bluetooth
/// out when not named; UDP is always on.
nonisolated final class PadphoneServer: @unchecked Sendable {
    enum State: Equatable, Sendable {
        case starting
        case ready(port: UInt16)
        case failed(String)
    }

    /// A UDP link silent this long is closed. Longer than `PhoneSessions.slotHold`, so the sessions forget the phone first.
    static let idleLinkTimeout = 60.0

    private struct Link {
        var kind: LinkKind
        let send: ([UInt8]) -> Void
        let close: () -> Void
        var lastHeard = Date()
    }

    private let queue = DispatchQueue(label: "com.leocombaret.padphone.server", qos: .userInteractive)
    private let log = Logger(subsystem: "com.leocombaret.padphone", category: "Server")
    private let onMessage: @Sendable (WireMessage, Int) -> Void
    private let onLink: @Sendable (Int, LinkKind?) -> Void
    private let onState: @Sendable (State) -> Void

    // Confined to `queue`.
    private var listener: NWListener?
    private var links: [Int: Link] = [:]
    private var nextLink = 1
    private var rejected = 0
    private var usb: USBLinks?
    private var bluetooth: BluetoothLinks?

    init(onMessage: @escaping @Sendable (WireMessage, Int) -> Void, onLink: @escaping @Sendable (Int, LinkKind?) -> Void,
         onState: @escaping @Sendable (State) -> Void) {
        self.onMessage = onMessage
        self.onLink = onLink
        self.onState = onState
    }

    /// UDP on router Wi-Fi and peer-to-peer Wi-Fi: the phone only uses AWDL when it shares no network with the Mac, as
    /// AWDL makes router Wi-Fi jittery. Interactive voice is the lowest-latency service class.
    static var parameters: NWParameters {
        let parameters = NWParameters.udp
        parameters.includePeerToPeer = true
        parameters.serviceClass = .interactiveVoice
        return parameters
    }

    func start() {
        queue.async {
            self.listen()
            self.scheduleIdleSweep()
            let allowed = LinkKind.allowed(UserDefaults.standard.string(forKey: "padphoneLinks"))
            if allowed.contains(.usb) {
                let usb = USBLinks(queue: self.queue, server: self)
                usb.start()
                self.usb = usb
            }
            if allowed.contains(.bluetooth) { self.bluetooth = BluetoothLinks(queue: self.queue, server: self) }
        }
    }

    /// Bluetooth costs radio time Wi-Fi shares: scan for phones only while one may need it.
    func setBluetoothScanning(_ on: Bool) {
        queue.async { self.bluetooth?.setScanning(on) }
    }

    func send(_ message: WireMessage, to link: Int) {
        let bytes = message.datagram
        queue.async { self.links[link]?.send(bytes) }
    }

    /// Waits until everything sent so far is handed on, then closes every link: for quitting.
    func stop() {
        queue.sync {
            links.values.forEach { $0.close() }
            links = [:]
            listener?.cancel()
            listener = nil
            usb?.stop()
            bluetooth?.stop()
        }
    }

    // MARK: Links, for the transports (on the queue)

    func open(_ kind: LinkKind, send: @escaping ([UInt8]) -> Void, close: @escaping () -> Void) -> Int {
        let link = nextLink
        nextLink += 1
        links[link] = Link(kind: kind, send: send, close: close)
        onLink(link, kind)
        return link
    }

    func setKind(_ kind: LinkKind, of link: Int) {
        guard links[link]?.kind != kind, links[link] != nil else { return }
        links[link]?.kind = kind
        log.notice("link \(link) is \(kind.rawValue, privacy: .public)")
        onLink(link, kind)
    }

    func received(_ bytes: [UInt8], on link: Int) {
        guard links[link] != nil else { return }
        links[link]?.lastHeard = Date()
        do {
            onMessage(try WireMessage(datagram: bytes), link)
        } catch {
            rejected += 1
            if rejected == 1 || rejected % 100 == 0 {
                log.error("link \(link): message rejected (\(self.rejected) so far): \(String(describing: error), privacy: .public)")
            }
        }
    }

    func closed(_ link: Int) {
        guard let entry = links.removeValue(forKey: link) else { return }
        log.notice("link \(link) (\(entry.kind.rawValue, privacy: .public)) closed")
        onLink(link, nil)
    }

    // MARK: UDP

    private func listen() {
        let listener: NWListener
        do {
            listener = try NWListener(using: Self.parameters)
        } catch {
            log.error("listener not created: \(String(describing: error), privacy: .public)")
            onState(.failed("\(error)"))
            return
        }
        listener.service = NWListener.Service(type: PadphoneProtocol.bonjourServiceType)
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            guard let self else { return }
            switch state {
            case .ready:
                let port = listener?.port?.rawValue ?? 0
                log.notice("listening on UDP port \(port), advertised as \(PadphoneProtocol.bonjourServiceType, privacy: .public)")
                onState(.ready(port: port))
            case let .failed(error):
                log.error("listener failed: \(String(describing: error), privacy: .public)")
                onState(.failed("\(error)"))
            default:
                break
            }
        }
        listener.serviceRegistrationUpdateHandler = { [weak self] change in
            if case let .add(endpoint) = change { self?.log.notice("Bonjour: registered \(String(describing: endpoint), privacy: .public)") }
        }
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        listener.start(queue: queue)
        self.listener = listener
    }

    private func accept(_ connection: NWConnection) {
        let link = open(Self.kind(of: connection),
                        send: { connection.send(content: Data($0), completion: .idempotent) },
                        close: { connection.cancel() })
        log.notice("link \(link): \(String(describing: connection.endpoint), privacy: .public)")
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self, let connection else { return }
            switch state {
            case .ready: setKind(Self.kind(of: connection), of: link)
            case .failed, .cancelled: closed(link)
            default: break
            }
        }
        connection.start(queue: queue)
        receive(on: connection, link: link)
    }

    /// Peer-to-peer when it comes over an AWDL interface.
    private static func kind(of connection: NWConnection) -> LinkKind {
        var names = (connection.currentPath?.availableInterfaces ?? []).map(\.name)
        if case let .hostPort(host, _) = connection.endpoint, case let .ipv6(address) = host, let interface = address.interface {
            names.append(interface.name)
        }
        return names.contains { $0.hasPrefix("awdl") || $0.hasPrefix("llw") } ? .p2p : .wifi
    }

    private func receive(on connection: NWConnection, link: Int) {
        connection.receiveMessage { [weak self] data, _, _, error in
            guard let self else { return }
            if let data, !data.isEmpty { received([UInt8](data), on: link) }
            if let error {
                log.notice("link \(link) closed: \(String(describing: error), privacy: .public)")
                connection.cancel()
                return
            }
            receive(on: connection, link: link)
        }
    }

    private func scheduleIdleSweep() {
        queue.asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self, listener != nil else { return }
            for (link, entry) in links where entry.kind == .wifi || entry.kind == .p2p {
                guard Date().timeIntervalSince(entry.lastHeard) > Self.idleLinkTimeout else { continue }
                entry.close()
                closed(link)
            }
            scheduleIdleSweep()
        }
    }
}
