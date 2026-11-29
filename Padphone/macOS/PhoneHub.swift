import AppKit
import Foundation
import Observation
import os
import PadphoneCore

/// The Mac's phones: carries out `PhoneSessions`' effects over `PadphoneServer`, keeps one `VirtualProController` per
/// approved, connected phone, and sends the host's rumble and player lights back to it.
///
/// Launch arguments (tests only): `-padphoneAutoApprove YES` allows every new phone without a click.
@MainActor @Observable
final class PhoneHub {
    /// Created once at launch, as the menu's scene may be built more than once.
    static let shared = PhoneHub()

    /// A phone as the menu shows it.
    struct Row: Identifiable, Equatable {
        let id: UUID
        var name: String
        var approval: PhoneSessions.Approval
        var slot: Int?
        var player: Int
        var isConnected: Bool
        var hasController: Bool
        var roundTripMs: Double?
        var lossPercent: Double?
        var inputRate: Double
        /// The link it sends inputs on.
        var link: LinkKind?
    }

    enum Access: Equatable {
        case granted
        case missing
    }

    private(set) var rows: [Row] = []
    private(set) var serverState = PadphoneServer.State.starting
    private(set) var access: Access
    /// Why the last virtual controller was not created.
    private(set) var controllerError: String?

    var identity: ProControllerIdentity {
        didSet {
            guard identity != oldValue else { return }
            UserDefaults.standard.set(identity.rawValue, forKey: Self.identityKey)
            // A controller's identity is fixed when it is created: replace them all.
            for id in controllers.keys { removeController(id) }
            reconcile()
        }
    }

    private static let identityKey = "padphoneIdentity"
    private static let allowedKey = "padphoneAllowedPhones"
    /// A virtual controller that could not be created is tried again this often.
    private static let retryInterval = 2.0
    /// Without any phone this long, scan for one over Bluetooth.
    private static let lonelyScan = 10.0

    @ObservationIgnored private let log = Logger(subsystem: "com.leocombaret.padphone", category: "Phones")
    @ObservationIgnored private var sessions: PhoneSessions
    @ObservationIgnored private var controllers: [UUID: VirtualProController] = [:]
    @ObservationIgnored private var lastFailure = -Double.infinity
    @ObservationIgnored private var server: PadphoneServer?
    @ObservationIgnored private let autoApprove = UserDefaults.standard.bool(forKey: "padphoneAutoApprove")
    @ObservationIgnored private var loggedStats: [UUID: Double] = [:]
    /// Every open link's kind, by number.
    @ObservationIgnored private var linkKinds: [Int: LinkKind] = [:]
    @ObservationIgnored private var isScanning = false
    @ObservationIgnored private lazy var lastPhone = now

    private init() {
        let defaults = UserDefaults.standard
        identity = defaults.string(forKey: Self.identityKey).flatMap(ProControllerIdentity.init(rawValue:)) ?? .proController
        let allowed = (defaults.stringArray(forKey: Self.allowedKey) ?? []).compactMap(UUID.init(uuidString:))
        sessions = PhoneSessions(allowed: Set(allowed))
        access = ControllerAccess.isGranted ? .granted : .missing

        let server = PadphoneServer(
            onMessage: { [weak self] message, link in
                // In arrival order: a Task per message could reorder them.
                DispatchQueue.main.async { self?.receive(message, from: link) }
            },
            onLink: { [weak self] link, kind in
                DispatchQueue.main.async { self?.linkChanged(link, kind) }
            },
            onState: { [weak self] state in
                DispatchQueue.main.async { self?.serverState = state }
            })
        self.server = server
        server.start()

        Task { [weak self] in
            while let self {
                self.tick()
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.quit() }
        }
    }

    private var now: Double { ProcessInfo.processInfo.systemUptime }

    // MARK: Menu actions

    func allow(_ id: UUID) {
        log.notice("\(id, privacy: .public): allowed")
        perform(sessions.allow(id))
        UserDefaults.standard.set(sessions.allowed.map(\.uuidString).sorted(), forKey: Self.allowedKey)
    }

    func deny(_ id: UUID) {
        log.notice("\(id, privacy: .public): denied")
        perform(sessions.deny(id))
        UserDefaults.standard.set(sessions.allowed.map(\.uuidString).sorted(), forKey: Self.allowedKey)
    }

    func disconnect(_ id: UUID) {
        log.notice("\(id, privacy: .public): disconnected from the Mac")
        perform(sessions.disconnect(id))
    }

    func openAccessSettings() {
        NSWorkspace.shared.open(ControllerAccess.settingsURL)
    }

    // MARK: Events

    private func receive(_ message: WireMessage, from link: Int) {
        if case let .hello(hello) = message, sessions.phone(hello.phone) == nil {
            log.notice("link \(link): hello from \(hello.name, privacy: .public) \(hello.phone, privacy: .public)")
        }
        perform(sessions.receive(message, from: link, at: now))
        if case let .hello(hello) = message, autoApprove, sessions.phone(hello.phone)?.approval == .pending {
            allow(hello.phone)
        }
    }

    private func tick() {
        perform(sessions.tick(at: now))
        logStats()
    }

    private func linkChanged(_ link: Int, _ kind: LinkKind?) {
        if let kind {
            linkKinds[link] = kind
        } else {
            linkKinds[link] = nil
            sessions.linkClosed(link)
        }
        refreshRows()
    }

    private func hostEvent(_ event: VirtualProController.Event, for id: UUID) {
        switch event {
        case let .rumble(rumble): perform(sessions.hostRumble(rumble, for: id, at: now))
        case let .playerLights(pattern): perform(sessions.hostLights(pattern, for: id))
        }
    }

    private func quit() {
        perform(sessions.farewell())
        server?.stop()
    }

    // MARK: Effects

    private func perform(_ effects: [PhoneSessions.Effect]) {
        for effect in effects {
            switch effect {
            case let .send(message, link):
                server?.send(message, to: link)
            case let .drive(id, state, motion):
                controllers[id]?.update(state, motion: motion)
            }
        }
        reconcile()
        refreshRows()
    }

    /// Creates and removes virtual controllers to match the sessions.
    private func reconcile() {
        let wanted = sessions.controllers
        for id in controllers.keys where wanted[id] == nil { removeController(id) }
        for (id, slot) in wanted where controllers[id] == nil {
            guard now - lastFailure >= Self.retryInterval else { return }
            createController(id, slot: slot)
        }
    }

    private func createController(_ id: UUID, slot: Int) {
        if !ControllerAccess.isGranted {
            ControllerAccess.request()
        }
        // The slot in the address: a phone back within 30 s is the same controller to the host.
        let address: [UInt8] = [0x02, 0x50, 0x41, 0x44, 0x50, UInt8(truncatingIfNeeded: slot)]
        do {
            let controller = try VirtualProController(identity: identity, macAddress: address) { [weak self] event in
                DispatchQueue.main.async { self?.hostEvent(event, for: id) }
            }
            controllers[id] = controller
            Task { await controller.start() }
            access = .granted
            controllerError = nil
            log.notice("\(id, privacy: .public): virtual \(self.identity.productName, privacy: .public) created for slot \(slot)")
        } catch {
            lastFailure = now
            access = ControllerAccess.isGranted ? .granted : .missing
            controllerError = "\(error)"
            log.error("\(id, privacy: .public): virtual controller not created: \(String(describing: error), privacy: .public)")
        }
    }

    private func removeController(_ id: UUID) {
        controllers.removeValue(forKey: id)?.stop()
        log.notice("\(id, privacy: .public): virtual controller removed")
    }

    private func refreshRows() {
        let rows = sessions.phones.map { phone in
            Row(id: phone.id, name: phone.name, approval: phone.approval, slot: phone.slot, player: phone.player,
                isConnected: phone.isConnected, hasController: controllers[phone.id] != nil,
                roundTripMs: phone.roundTrip.map { $0 * 1000 }, lossPercent: phone.loss.map { $0 * 100 }, inputRate: phone.inputRate,
                link: linkKinds[phone.activeLink])
        }
        if rows != self.rows { self.rows = rows }
        updateScanning()
    }

    /// Scans for phones over Bluetooth while an allowed phone does not stream fine over cable or router Wi-Fi, or after
    /// `lonelyScan` without any: not at launch, as the first scan asks for Bluetooth access while a phone is likely on its
    /// way over Wi-Fi.
    private func updateScanning() {
        let phones = sessions.phones.filter { $0.approval == .allowed }
        if !phones.isEmpty { lastPhone = now }
        let troubled = phones.contains { phone in
            !phone.isConnected || phone.isStalled || linkKinds[phone.activeLink]?.isPrimary != true
        }
        let scan = troubled || (phones.isEmpty && now - lastPhone >= Self.lonelyScan)
        guard isScanning != scan else { return }
        isScanning = scan
        log.notice("bluetooth scan \(scan ? "on" : "off", privacy: .public)")
        server?.setBluetoothScanning(scan)
    }

    /// One line a second a connected phone, for the logs: `log stream --predicate 'subsystem == "com.leocombaret.padphone"'`.
    private func logStats() {
        for phone in sessions.phones where phone.isConnected && phone.approval == .allowed {
            guard now - (loggedStats[phone.id] ?? 0) >= PhoneSessions.statsInterval else { continue }
            loggedStats[phone.id] = now
            let rtt = phone.roundTrip.map { String(format: "%.1f ms", $0 * 1000) } ?? "n/a"
            let loss = phone.loss.map { String(format: "%.1f%%", $0 * 100) } ?? "n/a"
            let link = linkKinds[phone.activeLink]?.rawValue ?? "none"
            log.notice("\(phone.name, privacy: .public): \(link, privacy: .public), rtt \(rtt, privacy: .public), \(phone.inputRate, format: .fixed(precision: 1)) inputs/s, loss \(loss, privacy: .public), player \(phone.player)")
        }
    }
}
