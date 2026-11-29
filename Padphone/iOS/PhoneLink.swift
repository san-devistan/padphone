import Foundation
import Network
import os
import PadphoneCore

/// The phone's end of the wire, to one Mac, over every link it can get (`LinkKind`): cable, router Wi-Fi, peer-to-peer
/// Wi-Fi, Bluetooth. Each link says hello when it comes up and every second, and is probed with a ping 10 times a second;
/// `LinkPolicy` picks the one inputs go on. The Mac answers on the link the phone last sent an input on, so a switch keeps
/// the session: same slot, same controller.
///
/// It streams the controller while `isStreaming`: at once on any change of buttons or sticks, and at a steady 125 Hz
/// (the Pro Controller's ~8 ms cadence; half that on slower links, `LinkKind.inputTicks`) carrying the newest IMU samples. Everything
/// runs on the link's queue; events for the app are handed to `onEvent` there.
///
/// Launch argument (tests only): `-padphoneLinks bluetooth` (comma-separated `LinkKind`s) uses only those links.
nonisolated final class PhoneLink: @unchecked Sendable {
    enum Event: Sendable {
        case welcome(WireMessage.Welcome)
        case rumble(HDRumble)
        case playerLights(Int)
        /// The link inputs go on and its round trip, in seconds: on every switch and once a second.
        case link(LinkKind?, roundTrip: Double?)
        /// The fallback links wanted now; peer-to-peer Wi-Fi needs the app to browse for the Mac over AWDL.
        case fallbacks(Set<LinkKind>)
        /// The Mac said bye: it disconnected this phone or quit.
        case bye
        /// Nothing from the Mac on any link for `lostAfter`; the links keep trying.
        case lost
    }

    static let streamInterval = DispatchTimeInterval.microseconds(8_000)
    /// Samples older than this are not sent: when motion stops, the Mac soon reads the phone as lying still instead of
    /// turning on its last sample. Shorter stalls keep the last sample.
    static let sampleMaxAge = 0.25
    static let probeInterval = 0.1
    static let helloInterval = 1.0
    static let reportInterval = 1.0
    static let lostAfter = 3.0
    /// A UDP link up but unheard this long is opened again. It resolved the Mac's Bonjour service once, and the Mac may
    /// have restarted since, on another port under the same name.
    static let reopenAfter = 2.0

    static var allowedLinks: Set<LinkKind> { LinkKind.allowed(UserDefaults.standard.string(forKey: "padphoneLinks")) }

    private let queue = DispatchQueue(label: "com.leocombaret.padphone.link", qos: .userInteractive)
    private let log = Logger(subsystem: "com.leocombaret.padphone", category: "Link")
    private let onEvent: @Sendable (Event) -> Void

    // Confined to `queue`.
    private var hello: WireMessage
    private var policy: LinkPolicy
    private var transports: [LinkKind: PhoneTransport] = [:]
    private var probes: [LinkKind: LinkProbe] = [:]
    private var lastHello: [LinkKind: Double] = [:]
    private var opened: [LinkKind: Double] = [:]
    private var wifiPath: (endpoint: NWEndpoint, local: Bool)?
    private var p2pPath: (endpoint: NWEndpoint, interface: NWInterface)?
    private var state = ControllerState()
    private var samples: [IMUSample] = []
    private var sequence: UInt32 = 0
    private var sentSinceTick = false
    private var ticks = 0
    private var isStreaming = false
    private var lastHeard: Double
    private var isLost = false
    private var lastReport = -Double.infinity
    private var timers: [DispatchSourceTimer] = []
    private var isClosed = false

    init(hello: WireMessage.Hello, onEvent: @escaping @Sendable (Event) -> Void) {
        let now = ProcessInfo.processInfo.systemUptime
        self.hello = .hello(hello)
        self.onEvent = onEvent
        policy = LinkPolicy(allowed: Self.allowedLinks, at: now)
        lastHeard = now
    }

    func start() {
        queue.async {
            self.log.notice("links allowed: \(self.policy.allowed.sorted().map(\.rawValue), privacy: .public)")
            if self.policy.allowed.contains(.usb) { self.add(USBTransport(queue: self.queue, callbacks: self.callbacks(.usb))) }
            self.startTimers()
        }
    }

    /// Says bye on every link and closes them. The link is done.
    func close() {
        queue.async {
            self.isClosed = true
            self.timers.forEach { $0.cancel() }
            self.timers = []
            for transport in self.transports.values {
                if transport.isUp { transport.send(WireMessage.bye.datagram) }
                transport.stop()
            }
            self.transports = [:]
        }
    }

    /// Where the Mac's service is on the router's network, as Bonjour found it.
    func setWiFi(_ endpoint: NWEndpoint, local: Bool) {
        queue.async {
            guard !self.isClosed, self.policy.allowed.contains(.wifi), self.wifiPath?.endpoint != endpoint else { return }
            self.wifiPath = (endpoint, local)
            self.replace(.wifi, with: UDPTransport.wifi(endpoint, local: local, queue: self.queue, callbacks: self.callbacks(.wifi)))
        }
    }

    /// Where the Mac's service is over peer-to-peer Wi-Fi, as Bonjour found it on an AWDL interface.
    func setPeerToPeer(_ endpoint: NWEndpoint, interface: NWInterface) {
        queue.async {
            guard !self.isClosed, self.p2pPath?.endpoint != endpoint || self.p2pPath?.interface != interface else { return }
            self.p2pPath = (endpoint, interface)
            if self.transports[.p2p] != nil { self.remove(.p2p) }
            self.updateFallbacks()
        }
    }

    /// The name the next hellos carry.
    func rename(_ name: String) {
        queue.async {
            guard case let .hello(hello) = self.hello else { return }
            self.hello = .hello(.init(phone: hello.phone, name: name))
        }
    }

    /// Streams inputs while the controller screen is up.
    func setStreaming(_ on: Bool) {
        queue.async { self.isStreaming = on }
    }

    /// Buttons and sticks (motion comes as samples); sent at once when they changed.
    func update(_ state: ControllerState) {
        queue.async {
            var state = state
            state.motion = .resting
            guard state != self.state else { return }
            self.state = state
            self.sendInput()
        }
    }

    func add(_ sample: IMUSample) {
        queue.async {
            self.samples = Array((self.samples + [sample]).suffix(WireMessage.Input.maxSamples))
        }
    }

    // MARK: Queue

    private var now: Double { ProcessInfo.processInfo.systemUptime }

    private func callbacks(_ kind: LinkKind) -> TransportCallbacks {
        TransportCallbacks(
            onReceive: { [weak self] bytes in self?.handle(bytes, from: kind) },
            onChange: { [weak self] in self?.transportChanged(kind) })
    }

    private func add(_ transport: PhoneTransport) {
        transports[transport.kind] = transport
        probes[transport.kind] = LinkProbe()
        lastHello[transport.kind] = nil
        opened[transport.kind] = now
        transport.start()
    }

    private func replace(_ kind: LinkKind, with transport: PhoneTransport) {
        remove(kind)
        add(transport)
    }

    private func remove(_ kind: LinkKind) {
        transports.removeValue(forKey: kind)?.stop()
        probes[kind] = nil
    }

    private func transportChanged(_ kind: LinkKind) {
        guard let transport = transports[kind] else { return }
        log.notice("\(kind.rawValue, privacy: .public) \(transport.isUp ? "up" : "down", privacy: .public)")
        if transport.isUp { probe(kind, transport) }
        evaluate()
    }

    private func startTimers() {
        guard timers.isEmpty else { return }
        let stream = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        stream.schedule(deadline: .now(), repeating: Self.streamInterval, leeway: .microseconds(500))
        stream.setEventHandler { [weak self] in self?.streamTick() }
        let probe = DispatchSource.makeTimerSource(queue: queue)
        probe.schedule(deadline: .now() + Self.probeInterval, repeating: Self.probeInterval, leeway: .milliseconds(5))
        probe.setEventHandler { [weak self] in self?.probeTick() }
        timers = [stream, probe]
        timers.forEach { $0.resume() }
    }

    private func streamTick() {
        ticks &+= 1
        defer { sentSinceTick = false }
        guard !sentSinceTick else { return }   // a change just went out
        if ticks % (policy.active?.inputTicks ?? 1) != 0 { return }
        sendInput()
    }

    private func probeTick() {
        reopenSilentLinks(at: now)
        for (kind, transport) in transports where transport.isUp { probe(kind, transport) }
        evaluate()
        if !isLost, now - lastHeard > Self.lostAfter {
            isLost = true
            onEvent(.lost)
        }
        if now - lastReport >= Self.reportInterval { report() }
    }

    /// A hello when due (it binds the link to this phone on the Mac and keeps the session), and a ping to measure it.
    private func probe(_ kind: LinkKind, _ transport: PhoneTransport) {
        let now = self.now
        if now - (lastHello[kind] ?? -.infinity) >= Self.helloInterval {
            lastHello[kind] = now
            transport.send(hello.datagram)
        }
        let token = UInt64(now * 1_000_000)
        probes[kind, default: LinkProbe()].sent(token, at: now)
        transport.send(WireMessage.ping(token).datagram)
    }

    private func evaluate() {
        let now = self.now
        let health = transports.reduce(into: [LinkKind: LinkHealth]()) { health, entry in
            health[entry.key] = probes[entry.key, default: LinkProbe()].health(isUp: entry.value.isUp, at: now)
        }
        let previous = policy.active
        let previousFallbacks = policy.fallbacks
        let active = policy.update(health, at: now)
        if active != previous {
            let rtt = active.flatMap { health[$0]?.roundTrip }.map { String(format: "%.1f ms", $0 * 1000) } ?? "n/a"
            log.notice("link: \(previous?.rawValue ?? "none", privacy: .public) → \(active?.rawValue ?? "none", privacy: .public) (rtt \(rtt, privacy: .public))")
            report()
        }
        if policy.fallbacks != previousFallbacks {
            log.notice("fallbacks: \(self.policy.fallbacks.sorted().map(\.rawValue), privacy: .public)")
            onEvent(.fallbacks(policy.fallbacks))
        }
        updateFallbacks()
    }

    private func reopenSilentLinks(at now: Double) {
        for kind in [LinkKind.wifi, .p2p] {
            guard let transport = transports[kind], transport.isUp, let opened = opened[kind] else { continue }
            let silence = min(probes[kind]?.health(isUp: true, at: now).silence ?? .infinity, now - opened)
            guard silence > Self.reopenAfter else { continue }
            log.notice("\(kind.rawValue, privacy: .public): silent for \(String(format: "%.1f s", silence), privacy: .public), opening it again")
            if kind == .wifi, let path = wifiPath {
                replace(.wifi, with: UDPTransport.wifi(path.endpoint, local: path.local, queue: queue, callbacks: callbacks(.wifi)))
            } else {
                remove(kind)
                updateFallbacks()
            }
        }
    }

    /// Brings the fallback links up or down as the policy wants them; peer-to-peer once the Mac was found over AWDL.
    private func updateFallbacks() {
        for kind in [LinkKind.p2p, .bluetooth] {
            let wanted = policy.fallbacks.contains(kind) || policy.active == kind
            if !wanted, transports[kind] != nil {
                log.notice("\(kind.rawValue, privacy: .public): released")
                remove(kind)
            } else if wanted, transports[kind] == nil {
                switch kind {
                case .p2p:
                    guard let path = p2pPath else { continue }
                    add(UDPTransport.peerToPeer(path.endpoint, interface: path.interface, queue: queue, callbacks: callbacks(.p2p)))
                default:
                    add(BluetoothTransport(queue: queue, callbacks: callbacks(.bluetooth)))
                }
            }
        }
    }

    private func report() {
        lastReport = now
        let active = policy.active
        let health = active.flatMap { kind in probes[kind]?.health(isUp: true, at: now) }
        if let active, let health {
            let rtt = health.roundTrip.map { String(format: "%.1f ms", $0 * 1000) } ?? "n/a"
            let loss = health.loss.map { String(format: "%.0f%%", $0 * 100) } ?? "n/a"
            let up = transports.filter { $0.value.isUp }.keys.sorted().map(\.rawValue)
            log.notice("\(active.rawValue, privacy: .public): rtt \(rtt, privacy: .public), probe loss \(loss, privacy: .public); up \(up, privacy: .public)")
        }
        onEvent(.link(active, roundTrip: health?.roundTrip))
    }

    private func sendInput() {
        guard isStreaming, let kind = policy.active, let transport = transports[kind], transport.isUp else { return }
        sequence &+= 1
        sentSinceTick = true
        let oldest = UInt64(max(now - Self.sampleMaxAge, 0) * 1_000_000)
        samples.removeAll { $0.timestamp < oldest }
        let fitting = transport.maxMessageBytes.map(WireMessage.Input.samples(fitting:)) ?? WireMessage.Input.maxSamples
        let input = WireMessage.input(.init(sequence: sequence, buttons: state.buttons, leftStick: state.leftStick,
                                            rightStick: state.rightStick, motion: Array(samples.suffix(fitting))))
        transport.send(input.datagram)
    }

    private func handle(_ bytes: [UInt8], from kind: LinkKind) {
        let message: WireMessage
        do {
            message = try WireMessage(datagram: bytes)
        } catch {
            log.error("\(kind.rawValue, privacy: .public): message rejected: \(String(describing: error), privacy: .public)")
            return
        }
        let now = self.now
        lastHeard = now
        isLost = false
        probes[kind, default: LinkProbe()].heard(at: now)
        switch message {
        case let .pong(token):
            probes[kind]?.answered(token, at: now)
            transports[kind]?.answered(token, at: now)
        case let .ping(token):
            transports[kind]?.send(WireMessage.pong(token).datagram)
            transports[kind]?.stamped(token, at: now)
        case let .welcome(welcome): onEvent(.welcome(welcome))
        case let .rumble(rumble): onEvent(.rumble(rumble))
        case let .playerLights(player): onEvent(.playerLights(Int(player)))
        case .bye: onEvent(.bye)
        case .hello, .input: break   // a phone's messages: the Mac never sends them
        }
    }
}
