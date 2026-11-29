import Foundation
import Network
import Observation
import os
import PadphoneCore
import SwiftUI
import UIKit

/// The phone app: finds Macs, connects to one, turns touches and sensors into inputs for it, and plays its rumble.
///
/// Launch arguments (tests only): `-padphoneSyntheticInput YES` connects to the first Mac found and sends
/// `TestPattern.first` instead of touches and sensors.
@MainActor @Observable
final class PadModel {
    static let shared = PadModel()

    enum Status: Equatable {
        case connecting
        case pending
        case denied
        case playing
        case lost
    }

    // Connect screen
    private(set) var macs: [MacBrowser.Mac] = []
    /// The Mac this phone is connected to; nil on the connect screen.
    private(set) var mac: MacBrowser.Mac?
    /// Why the phone is back on the connect screen.
    private(set) var notice: String?

    // Controller screen
    private(set) var status = Status.connecting
    private(set) var slot = 0
    private(set) var player = 0
    private(set) var roundTripMs: Double?
    /// The link inputs go on; nil until the Mac answers on one.
    private(set) var linkKind: LinkKind?
    private(set) var tracker: TouchTracker
    /// The Taptic Engine playing the Mac's rumble; Settings shows its state.
    let haptics = RumblePlayer()
    /// Rumble messages from the Mac since the app started, and the last one: Settings shows them.
    private(set) var rumblesReceived = 0
    private(set) var lastRumble: HDRumble?
    var layout: ControllerLayout { tracker.layout }
    let isSynthetic = SyntheticInput.isEnabled
    var showsSettings = false

    // Settings
    var name: String {
        didSet {
            UserDefaults.standard.set(name, forKey: Keys.name)
            link?.rename(phoneName)
        }
    }
    var gyro: Bool {
        didSet {
            UserDefaults.standard.set(gyro, forKey: Keys.gyro)
            restartInputs()
        }
    }
    /// 0...`RumbleRenderer.maxStrength`.
    var rumbleStrength: Double {
        didSet { UserDefaults.standard.set(rumbleStrength, forKey: Keys.rumbleStrength) }
    }
    var buttonHaptics: Bool {
        didSet { UserDefaults.standard.set(buttonHaptics, forKey: Keys.buttonHaptics) }
    }
    var buttonHapticsStrength: ButtonHaptics.Strength {
        didSet { UserDefaults.standard.set(buttonHapticsStrength.rawValue, forKey: Keys.buttonHapticsStrength) }
    }
    var layoutSize: ControllerLayout.Size {
        didSet {
            UserDefaults.standard.set(layoutSize.rawValue, forKey: Keys.layoutSize)
            relayout()
        }
    }
    var leftHanded: Bool {
        didSet {
            UserDefaults.standard.set(leftHanded, forKey: Keys.leftHanded)
            relayout()
        }
    }

    private enum Keys {
        static let phoneID = "padphonePhoneID"
        static let name = "padphoneName"
        static let gyro = "padphoneGyro"
        static let rumbleStrength = "padphoneRumbleStrength"
        static let buttonHaptics = "padphoneButtonHaptics"
        static let buttonHapticsStrength = "padphoneButtonHapticsStrength"
        static let layoutSize = "padphoneLayoutSize"
        static let leftHanded = "padphoneLeftHanded"
        static let lastMac = "padphoneLastMac"
    }

    @ObservationIgnored private let log = Logger(subsystem: "com.leocombaret.padphone", category: "Phone")
    @ObservationIgnored private let phoneID: UUID
    @ObservationIgnored private let browser = MacBrowser(peerToPeer: false)
    /// Only while there is no session yet, or it needs peer-to-peer Wi-Fi: AWDL makes router Wi-Fi jittery.
    @ObservationIgnored private let p2pBrowser = MacBrowser(peerToPeer: true)
    @ObservationIgnored private var wifiMacs: [MacBrowser.Mac] = []
    @ObservationIgnored private var p2pMacs: [MacBrowser.Mac] = []
    @ObservationIgnored private var linkFallbacks: Set<LinkKind> = []
    @ObservationIgnored private let motion = MotionSource()
    @ObservationIgnored private let synthetic = SyntheticInput()
    @ObservationIgnored private var link: PhoneLink?
    /// Off once the user or the Mac ended a connection: the phone waits for a tap.
    @ObservationIgnored private var autoConnect = true
    /// The buttons last sent: a tap plays for each one that goes down.
    @ObservationIgnored private var sentButtons: ControllerState.Buttons = []
    @ObservationIgnored private var screen: (size: SIMD2<Double>, insets: ControllerLayout.Insets) =
        ([874, 402], .init(top: 0, left: 62, bottom: 21, right: 62))

    private init() {
        let defaults = UserDefaults.standard
        if let saved = defaults.string(forKey: Keys.phoneID).flatMap(UUID.init(uuidString:)) {
            phoneID = saved
        } else {
            phoneID = UUID()
            defaults.set(phoneID.uuidString, forKey: Keys.phoneID)
        }
        name = defaults.string(forKey: Keys.name) ?? UIDevice.current.name
        gyro = defaults.object(forKey: Keys.gyro) as? Bool ?? true
        rumbleStrength = defaults.object(forKey: Keys.rumbleStrength) as? Double ?? 1
        buttonHaptics = defaults.object(forKey: Keys.buttonHaptics) as? Bool ?? true
        buttonHapticsStrength = defaults.string(forKey: Keys.buttonHapticsStrength).flatMap(ButtonHaptics.Strength.init(rawValue:)) ?? .light
        layoutSize = defaults.string(forKey: Keys.layoutSize).flatMap(ControllerLayout.Size.init(rawValue:)) ?? .medium
        leftHanded = defaults.bool(forKey: Keys.leftHanded)
        tracker = TouchTracker(layout: ControllerLayout(screen: [874, 402], insets: .init(top: 0, left: 62, bottom: 21, right: 62),
                                                        size: .medium, leftHanded: false))
        relayout()
        startBrowsing()
    }

    private var phoneName: String {
        WireMessage.Hello.fittingName(name.isEmpty ? UIDevice.current.name : name)
    }

    // MARK: Connecting

    func connect(to mac: MacBrowser.Mac) {
        disconnect()
        log.notice("connecting to \(mac.name, privacy: .public)")
        UserDefaults.standard.set(mac.name, forKey: Keys.lastMac)
        autoConnect = true
        notice = nil
        status = .connecting
        slot = 0
        player = 0
        roundTripMs = nil
        linkKind = nil
        linkFallbacks = []
        self.mac = mac
        let link = PhoneLink(hello: .init(phone: phoneID, name: phoneName)) { [weak self] event in
            DispatchQueue.main.async { self?.handle(event) }
        }
        self.link = link
        link.start()
        link.setStreaming(true)
        feedLink()
        updatePeerToPeerBrowsing()
        startInputs()
        UIApplication.shared.isIdleTimerDisabled = true
    }

    /// Back to the connect screen, saying bye to the Mac.
    func disconnect() {
        guard let link else { return }
        log.notice("disconnecting")
        link.close()
        self.link = nil
        mac = nil
        linkKind = nil
        linkFallbacks = []
        updatePeerToPeerBrowsing()
        stopInputs()
        haptics.stop()
        tracker.reset(layout: tracker.layout)
        UIApplication.shared.isIdleTimerDisabled = false
    }

    /// The user left the controller: stay on the connect screen until they pick a Mac.
    func leave() {
        autoConnect = false
        disconnect()
    }

    func scenePhaseChanged(_ phase: ScenePhase) {
        switch phase {
        case .active:
            startBrowsing()
        case .background:
            disconnect()
            browser.stop()
            p2pBrowser.stop()
        default:
            break
        }
    }

    private func startBrowsing() {
        browser.start { [weak self] macs in
            guard let self else { return }
            wifiMacs = macs
            macsChanged()
        }
        updatePeerToPeerBrowsing()
    }

    private func updatePeerToPeerBrowsing() {
        let wanted = link == nil || linkKind == nil || linkFallbacks.contains(.p2p)
        if wanted, !p2pBrowser.isRunning {
            p2pBrowser.start { [weak self] macs in
                guard let self else { return }
                p2pMacs = macs
                macsChanged()
            }
        } else if !wanted, p2pBrowser.isRunning {
            p2pBrowser.stop()
            p2pMacs = []
        }
    }

    /// One entry per Mac, found on the router's network or over peer-to-peer Wi-Fi.
    private func macsChanged() {
        macs = (wifiMacs + p2pMacs.filter { mac in !wifiMacs.contains { $0.name == mac.name } }).sorted { $0.name < $1.name }
        feedLink()
        autoConnectIfPossible()
    }

    /// Where the session's Mac is, on each network it was found on.
    private func feedLink() {
        guard let link, let name = mac?.name else { return }
        if let wifi = wifiMacs.first(where: { $0.name == name }) { link.setWiFi(wifi.endpoint, local: wifi.isLocal) }
        if let p2p = p2pMacs.first(where: { $0.name == name }), let interface = p2p.peerToPeer {
            link.setPeerToPeer(p2p.endpoint, interface: interface)
        }
    }

    private func autoConnectIfPossible() {
        guard link == nil, autoConnect else { return }
        let last = UserDefaults.standard.string(forKey: Keys.lastMac)
        guard let mac = isSynthetic ? macs.first : macs.first(where: { $0.name == last }) else { return }
        connect(to: mac)
    }

    private func handle(_ event: PhoneLink.Event) {
        guard link != nil else { return }   // a closed link's last words
        switch event {
        case let .welcome(welcome):
            status = switch welcome.status {
            case .pending: .pending
            case .accepted: .playing
            case .denied: .denied
            }
            slot = Int(welcome.slot)
            player = Int(welcome.player)
            if status == .playing { haptics.prepare() } else { haptics.stop() }
        case let .rumble(r):
            rumblesReceived += 1
            if r != lastRumble {
                lastRumble = r
                log.notice("rumble received: left \(r.left.lowFrequency, format: .fixed(precision: 0)) Hz × \(r.left.lowAmplitude, format: .fixed(precision: 3)) / \(r.left.highFrequency, format: .fixed(precision: 0)) Hz × \(r.left.highAmplitude, format: .fixed(precision: 3)), right \(r.right.lowFrequency, format: .fixed(precision: 0)) Hz × \(r.right.lowAmplitude, format: .fixed(precision: 3)) / \(r.right.highFrequency, format: .fixed(precision: 0)) Hz × \(r.right.highAmplitude, format: .fixed(precision: 3))")
            }
            haptics.rumble(r, strength: rumbleStrength)
        case let .playerLights(player):
            log.notice("player \(player)")
            self.player = player
        case let .link(kind, roundTrip):
            if kind != linkKind { log.notice("on \(kind?.description ?? "no link", privacy: .public)") }
            linkKind = kind
            roundTripMs = roundTrip.map { $0 * 1000 }
            updatePeerToPeerBrowsing()
        case let .fallbacks(kinds):
            linkFallbacks = kinds
            updatePeerToPeerBrowsing()
        case .bye:
            disconnect()
            autoConnect = false
            notice = "Disconnected by the Mac."
        case .lost:
            status = .lost
            haptics.stop()
        }
    }

    // MARK: Inputs

    private func startInputs() {
        guard let link else { return }
        if isSynthetic {
            synthetic.start(state: { link.update($0) }, sample: { link.add($0) })
            return
        }
        if gyro {
            motion.start { link.add($0) }
        }
    }

    private func stopInputs() {
        synthetic.stop()
        motion.stop()
    }

    private func restartInputs() {
        stopInputs()
        startInputs()
    }

    // MARK: Touches

    func touchesBegan(_ touches: [(id: Int, point: SIMD2<Double>)], time: Double) {
        for t in touches { tracker.began(t.id, at: t.point, time: time) }
        sendTouches()
    }

    func touchesMoved(_ touches: [(id: Int, point: SIMD2<Double>)]) {
        for t in touches { tracker.moved(t.id, to: t.point) }
        sendTouches()
    }

    func touchesEnded(_ ids: [Int], time: Double) {
        for id in ids { tracker.ended(id, time: time) }
        sendTouches()
    }

    private func sendTouches() {
        guard !isSynthetic else { return }
        let state = tracker.state
        link?.update(state)
        // After the input is out: a tap never delays it.
        if buttonHaptics, status == .playing, ButtonHaptics.taps(from: sentButtons, to: state.buttons) {
            haptics.buttonTap(buttonHapticsStrength)
        }
        sentButtons = state.buttons
    }

    // MARK: Screen

    func screenChanged(size: SIMD2<Double>, insets: ControllerLayout.Insets, orientation: PhoneMotion.Orientation) {
        motion.orientation.withLock { $0 = orientation }
        guard size != screen.size || insets != screen.insets else { return }
        screen = (size, insets)
        relayout()
    }

    private func relayout() {
        tracker.reset(layout: ControllerLayout(screen: screen.size, insets: screen.insets, size: layoutSize, leftHanded: leftHanded))
        sendTouches()
    }
}
