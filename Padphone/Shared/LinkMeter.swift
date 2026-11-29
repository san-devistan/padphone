import Foundation
import Network

/// One UDP link's traffic over a second, for diagnosing a link that lags: messages sent and handed to the network
/// (`contentProcessed`), sends still outstanding, how long handing over took, messages received, the one-way delay
/// trend from the other side's ping timestamps (both clocks are uptime, so the value carries an unknown offset; only
/// its change over time means something) and the gap between those pings, and the spread of this side's own round
/// trips. Logged once a second while `padphoneLinkStats` is on.
nonisolated struct LinkMeter {
    static var isOn: Bool { UserDefaults.standard.bool(forKey: "padphoneLinkStats") }

    private(set) var outstanding = 0
    private var sent = 0
    private var completed = 0
    private var maxOutstanding = 0
    private var completionSum = 0.0
    private var completionMax = 0.0
    private var received = 0
    private var oneWayMin: Double?
    private var lastToken: UInt64?
    private var pingPeriod: Double?
    private var roundTrips: [Double] = []

    mutating func didSend() {
        sent += 1
        outstanding += 1
        maxOutstanding = max(maxOutstanding, outstanding)
    }

    mutating func didComplete(after seconds: Double) {
        completed += 1
        outstanding -= 1
        completionSum += seconds
        completionMax = max(completionMax, seconds)
    }

    mutating func didReceive() {
        received += 1
    }

    /// A ping from the other side, sent at `token` µs of its uptime, arrived at `now` s of ours.
    mutating func stamped(_ token: UInt64, at now: Double) {
        let delay = now - Double(token) / 1_000_000
        oneWayMin = min(oneWayMin ?? delay, delay)
        if let lastToken { pingPeriod = (Double(token) - Double(lastToken)) / 1_000_000 }   // UDP may reorder
        lastToken = token
    }

    /// A pong to our own ping, sent at `token` µs of our uptime.
    mutating func answered(_ token: UInt64, at now: Double) {
        roundTrips.append(now - Double(token) / 1_000_000)
    }

    /// The second's line, and a fresh second.
    mutating func line() -> String {
        let average = completed > 0 ? completionSum / Double(completed) * 1000 : 0
        let oneWay = oneWayMin.map { String(format: "%.1f", $0 * 1000) } ?? "-"
        var text = String(format: "sent %d, handed over %d (avg %.2f ms, max %.2f ms), outstanding %d (max %d), received %d, one-way %@ ms",
                          sent, completed, average, completionMax * 1000, outstanding, maxOutstanding, received, oneWay)
        if let pingPeriod { text += String(format: ", ping period %.1f ms", pingPeriod * 1000) }
        if let low = roundTrips.min(), let high = roundTrips.max() {
            let mean = roundTrips.reduce(0, +) / Double(roundTrips.count)
            text += String(format: ", rtt min/avg/max %.0f/%.0f/%.0f ms (%d)", low * 1000, mean * 1000, high * 1000, roundTrips.count)
        }
        self = LinkMeter(outstanding: outstanding, lastToken: lastToken)
        return text
    }

    private init(outstanding: Int, lastToken: UInt64?) {
        self.outstanding = outstanding
        self.lastToken = lastToken
    }

    init() {}

    /// The interfaces a connection's path uses, and its local and remote ends.
    static func path(of connection: NWConnection) -> String {
        guard let path = connection.currentPath else { return "no path" }
        let interfaces = path.availableInterfaces.map { "\($0.name)(\($0.type))" }.joined(separator: ",")
        return "\(path.status) via [\(interfaces)] \(path.localEndpoint.map { "\($0)" } ?? "?") → \(path.remoteEndpoint.map { "\($0)" } ?? "?")"
    }
}
