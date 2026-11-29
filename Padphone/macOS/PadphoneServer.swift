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
    /// UDP links' traffic, while `LinkMeter.isOn`.
    private var meters: [Int: (connection: NWConnection, meter: LinkMeter)] = [:]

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
            if LinkMeter.isOn { self.scheduleMeterLog() }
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
        let link = newLink()
        open(link, kind, send: send, close: close)
        return link
    }

    private func newLink() -> Int {
        defer { nextLink += 1 }
        return nextLink
    }

    private func open(_ link: Int, _ kind: LinkKind, send: @escaping ([UInt8]) -> Void, close: @escaping () -> Void) {
        links[link] = Link(kind: kind, send: send, close: close)
        onLink(link, kind)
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
            let message = try WireMessage(datagram: bytes)
            if meters[link] != nil {
                meters[link]?.meter.didReceive()
                if case let .ping(token) = message { meters[link]?.meter.stamped(token, at: ProcessInfo.processInfo.systemUptime) }
            }
            onMessage(message, link)
        } catch {
            rejected += 1
            if rejected == 1 || rejected % 100 == 0 {
                log.error("link \(link): message rejected (\(self.rejected) so far): \(String(describing: error), privacy: .public)")
            }
        }
    }

    func closed(_ link: Int) {
        meters[link] = nil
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
        let link = newLink()
        open(link, Self.kind(of: connection),
             send: { [weak self] bytes in self?.send(bytes, on: connection, link: link) },
             close: { connection.cancel() })
        if LinkMeter.isOn { meters[link] = (connection, LinkMeter()) }
        log.notice("link \(link): \(String(describing: connection.endpoint), privacy: .public)")
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self, let connection else { return }
            switch state {
            case .ready:
                log.notice("link \(link) ready: \(LinkMeter.path(of: connection), privacy: .public)")
                setKind(Self.kind(of: connection), of: link)
            case .failed, .cancelled: closed(link)
            default: break
            }
        }
        connection.pathUpdateHandler = { [weak self, weak connection] _ in
            guard let self, let connection else { return }
            log.notice("link \(link) path: \(LinkMeter.path(of: connection), privacy: .public)")
        }
        connection.start(queue: queue)
        receive(on: connection, link: link)
    }

    private func send(_ bytes: [UInt8], on connection: NWConnection, link: Int) {
        guard meters[link] != nil else {
            connection.send(content: Data(bytes), completion: .idempotent)
            return
        }
        let sentAt = ProcessInfo.processInfo.systemUptime
        meters[link]?.meter.didSend()
        connection.send(content: Data(bytes), completion: .contentProcessed { [weak self] _ in
            self?.meters[link]?.meter.didComplete(after: ProcessInfo.processInfo.systemUptime - sentAt)
        })
    }

    private func scheduleMeterLog() {
        queue.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self else { return }
            for link in meters.keys.sorted() {
                guard let kind = links[link]?.kind, let connection = meters[link]?.connection,
                      let line = meters[link]?.meter.line() else { continue }
                log.notice("link \(link) \(kind.rawValue, privacy: .public) meter: \(line, privacy: .public); \(LinkMeter.path(of: connection), privacy: .public)")
            }
            scheduleMeterLog()
        }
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
