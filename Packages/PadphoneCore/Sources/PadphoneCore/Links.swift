/// A way between a phone and the Mac, best first. Every link carries the same `WireMessage`s.
public enum LinkKind: String, CaseIterable, Comparable, Sendable, CustomStringConvertible {
    /// The Lightning or USB-C cable, through usbmuxd.
    case usb
    /// The router's Wi-Fi: UDP over the LAN.
    case wifi
    /// Bluetooth LE.
    case bluetooth
    /// Peer-to-peer Wi-Fi (AWDL), when phone and Mac share no network: the last resort (`isLastResort`).
    case p2p

    public static func < (a: LinkKind, b: LinkKind) -> Bool {
        allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)!
    }

    public var description: String {
        switch self {
        case .usb: "Cable"
        case .wifi: "Wi-Fi"
        case .p2p: "Peer-to-peer Wi-Fi"
        case .bluetooth: "Bluetooth"
        }
    }

    /// Kept up whenever they are there: cheap, and no harm to the others.
    public var isPrimary: Bool { self == .usb || self == .wifi }

    /// Used only while no other link is alive, however it does. Peer-to-peer Wi-Fi delivers inputs to the Mac in a few
    /// ms, but each message to the phone waits for the phone's next AWDL window: 5 to 300 ms, about 80 on average. Its
    /// smoothed round trip keeps crossing `LinkPolicy.maxRoundTrip`, so judged by its health it would come and go.
    public var isLastResort: Bool { self == Self.allCases.last }

    /// The phone sends an input every this many stream ticks (125 Hz at 1). Peer-to-peer Wi-Fi and Bluetooth carry fewer
    /// packets: half rate there, still three IMU samples an input (a Pro Controller's 66 Hz).
    public var inputTicks: Int { isPrimary ? 1 : 2 }

    /// The links a comma-separated list names ("usb,wifi"), or all of them when it names none: the
    /// `-padphoneLinks` launch argument, for tests.
    public static func allowed(_ list: String?) -> Set<LinkKind> {
        let kinds = Set((list ?? "").split(separator: ",").compactMap { LinkKind(rawValue: $0.trimmingCharacters(in: .whitespaces)) })
        return kinds.isEmpty ? Set(allCases) : kinds
    }
}

/// The link as people read it: on the phone's status pill and in its Settings, and in the Mac's menu.
public enum LinkReadout {
    /// "7.2 ms" under 10 ms, "52 ms" from there, "– ms" before a round trip is known.
    public static func roundTrip(ms: Double?) -> String {
        guard let ms else { return "– ms" }
        return String(format: ms < 10 ? "%.1f ms" : "%.0f ms", ms)
    }

    /// "Wi-Fi · 7.2 ms", just "Wi-Fi" before a round trip is known, or "Not connected" without a link.
    public static func connection(_ kind: LinkKind?, roundTripMs: Double?) -> String {
        guard let kind else { return "Not connected" }
        guard roundTripMs != nil else { return kind.description }
        return "\(kind) · \(roundTrip(ms: roundTripMs))"
    }
}

/// How one link is doing, as `LinkPolicy` judges it.
public struct LinkHealth: Equatable, Sendable {
    /// The transport is connected (it may still be silent).
    public var isUp: Bool
    /// Seconds since anything came from the Mac on it; infinity before anything did.
    public var silence: Double
    /// Smoothed round trip of its probes, in seconds.
    public var roundTrip: Double?
    /// Probes lost among the last ones answered or timed out, 0...1.
    public var loss: Double?

    public init(isUp: Bool, silence: Double, roundTrip: Double? = nil, loss: Double? = nil) {
        self.isUp = isUp
        self.silence = silence
        self.roundTrip = roundTrip
        self.loss = loss
    }

    /// Up and heard lately.
    public var isAlive: Bool { isUp && silence <= LinkPolicy.silence }

    /// Alive, quick and not dropping much.
    public var isHealthy: Bool {
        isAlive && (roundTrip ?? 0) <= LinkPolicy.maxRoundTrip && (loss ?? 0) <= LinkPolicy.maxLoss
    }
}

/// A link's probes (pings the phone sends on it, which the Mac answers on the same link), measured.
public struct LinkProbe: Sendable {
    /// Probes kept for the loss.
    static let history = 20
    /// A probe unanswered this long counts as lost.
    static let answerTimeout = 0.5
    /// Weight of the newest round trip in the smoothed one: one slow probe does not make a link unhealthy.
    static let smoothing = 0.25

    private var lastHeard: Double?
    private var roundTrip: Double?
    private var probes: [(token: UInt64, sentAt: Double, answered: Bool)] = []

    public init() {}

    public mutating func sent(_ token: UInt64, at now: Double) {
        probes.append((token, now, false))
        if probes.count > Self.history { probes.removeFirst(probes.count - Self.history) }
    }

    /// Anything arrived on the link.
    public mutating func heard(at now: Double) {
        lastHeard = now
    }

    public mutating func answered(_ token: UInt64, at now: Double) {
        heard(at: now)
        guard let index = probes.firstIndex(where: { $0.token == token && !$0.answered }) else { return }
        probes[index].answered = true
        let rtt = now - probes[index].sentAt
        roundTrip = roundTrip.map { $0 + Self.smoothing * (rtt - $0) } ?? rtt
    }

    public func health(isUp: Bool, at now: Double) -> LinkHealth {
        let settled = probes.filter { $0.answered || now - $0.sentAt >= Self.answerTimeout }
        let loss = settled.isEmpty ? nil : Double(settled.filter { !$0.answered }.count) / Double(settled.count)
        return LinkHealth(isUp: isUp, silence: lastHeard.map { now - $0 } ?? .infinity, roundTrip: roundTrip, loss: loss)
    }
}

/// Which link a phone sends on, from how each one is doing; without I/O. Time comes in as seconds on a monotonic clock.
///
/// - The first link heard is used at once; a better one takes over once it has been healthy for `settle`, so a link
///   that comes and goes does not make the phone flap.
/// - When the active link goes silent for `silence` (or down), the best one alive takes over at once.
/// - An active link that is alive but unhealthy (slow, lossy) gives way to any link healthy for `settle`.
/// - The last resort (`LinkKind.isLastResort`) never counts as healthy: it is used only while no other link is alive,
///   never takes over from one, and stays until a better link is healthy for `settle` or it goes silent.
/// - Bluetooth and peer-to-peer Wi-Fi (`fallbacks`) are only kept up while no cable or router Wi-Fi is healthy: AWDL
///   makes router Wi-Fi jittery. While they are up, both are, so a failover between them needs no connection setup.
public struct LinkPolicy: Sendable {
    /// A link silent this long is dead: the phone probes every link about 10 times a second.
    public static let silence = 0.25
    /// A better link takes over once healthy this long.
    public static let settle = 1.0
    public static let maxRoundTrip = 0.15
    public static let maxLoss = 0.2
    /// Cable and router Wi-Fi get this long, from the start, before the fallbacks come up.
    public static let grace = 1.5
    /// The fallbacks go down once cable or router Wi-Fi has been healthy this long.
    public static let release = 5.0

    public let allowed: Set<LinkKind>
    public private(set) var active: LinkKind?
    /// The fallback links to keep up now.
    public private(set) var fallbacks: Set<LinkKind> = []

    private let startedAt: Double
    private var healthySince: [LinkKind: Double] = [:]

    public init(allowed: Set<LinkKind> = Set(LinkKind.allCases), at now: Double) {
        self.allowed = allowed
        startedAt = now
    }

    /// The link to send on, given every link's health now.
    @discardableResult
    public mutating func update(_ links: [LinkKind: LinkHealth], at now: Double) -> LinkKind? {
        for kind in LinkKind.allCases {
            if allowed.contains(kind), !kind.isLastResort, links[kind]?.isHealthy == true {
                healthySince[kind] = healthySince[kind] ?? now
            } else {
                healthySince[kind] = nil
            }
        }
        chooseActive(links, at: now)
        updateFallbacks(at: now)
        return active
    }

    private mutating func chooseActive(_ links: [LinkKind: LinkHealth], at now: Double) {
        let alive = LinkKind.allCases.filter { allowed.contains($0) && links[$0]?.isAlive == true }
        let stable = LinkKind.allCases.filter { healthySince[$0].map { now - $0 >= Self.settle } ?? false }
        guard let current = active, alive.contains(current) else {
            active = alive.first { healthySince[$0] != nil } ?? alive.first ?? active
            return
        }
        if let better = stable.first(where: { $0 < current }) {
            active = better
        } else if healthySince[current] == nil, let healthy = stable.first {
            active = healthy
        }
    }

    private mutating func updateFallbacks(at now: Double) {
        let primaryHealthyFor = healthySince.filter { $0.key.isPrimary }.map { now - $0.value }.max()
        if fallbacks.isEmpty {
            guard now - startedAt >= Self.grace, primaryHealthyFor == nil else { return }
            fallbacks = allowed.filter { !$0.isPrimary }
        } else if let healthyFor = primaryHealthyFor, healthyFor >= Self.release {
            fallbacks = []
        }
    }
}

