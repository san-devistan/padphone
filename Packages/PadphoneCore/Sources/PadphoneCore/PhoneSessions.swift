import Foundation

/// The Mac's phones, without I/O: what each message, tick and click does, as effects for the adapters to carry out.
/// Time comes in as seconds on a monotonic clock. Phones are keyed by their UUID; a link is the adapter's number for one
/// way to a phone (a UDP endpoint, a cable tunnel, a Bluetooth connection), which a hello binds to its phone.
///
/// - A new phone waits for approval ("Allow" on the Mac); allowed UUIDs are the caller's to persist (`allowed`).
/// - An allowed phone heard within `controllerTimeout` has a virtual controller (`controllers`). Quiet longer, it loses it;
///   back within `slotHold`, it gets the same slot; quiet longer than that, it is forgotten.
/// - A phone may be bound to several links at once. It sends its inputs on one (`activeLink`), which the rumble, the
///   player lights and the Mac's pings follow; a ping is answered on the link it came on, so the phone can measure each.
///   Switching links keeps the session: same slot, same controller, same player.
/// - Inputs silent for `inputSilence` release every button and center the sticks, until the next input.
public struct PhoneSessions: Sendable {
    /// Long enough for a phone to move to a link it had to set up first (peer-to-peer Wi-Fi, Bluetooth).
    public static let controllerTimeout = 3.0
    /// The phone streams inputs about 125 times a second: a gap this long is a lost link, not a still thumb.
    public static let inputSilence = 0.25
    public static let slotHold = 30.0
    /// Pings come once a second on average, at irregular gaps (`pingGap`).
    public static let pingInterval = 1.0
    public static let statsInterval = 1.0
    /// The host may send one rumble and expect it to last, but the phone stops after `RumbleRenderer.watchdog` without
    /// one, so that a lost "silent" cannot leave it buzzing. So a rumble that is on is sent again this often.
    public static let rumbleRepeat = 0.1

    public enum Approval: Equatable, Sendable {
        case pending, allowed, denied
    }

    public struct Phone: Identifiable, Equatable, Sendable {
        public let id: UUID
        public fileprivate(set) var name: String
        public fileprivate(set) var approval: Approval
        /// 1...; allowed phones only, kept `slotHold` after it goes quiet.
        public fileprivate(set) var slot: Int?
        /// Heard within `controllerTimeout`.
        public fileprivate(set) var isConnected = true
        /// The player the host's lights show, 1...8; 0 for none.
        public fileprivate(set) var player = 0
        /// The pings' round trip, in seconds, smoothed as the phone smooths its own (`LinkProbe`).
        public fileprivate(set) var roundTrip: Double?
        /// Inputs lost over the last stats window, 0...1; nil before one is known.
        public fileprivate(set) var loss: Double?
        /// Inputs a second over the last stats window.
        public fileprivate(set) var inputRate = 0.0
        /// No input for `inputSilence`, or none yet: its controller is released.
        public fileprivate(set) var isStalled = true
        /// The link it last sent an input on (or said hello on, before any), where the Mac sends to it.
        public var activeLink: Int { link }

        fileprivate var link: Int
        fileprivate var lastHeard: Double
        fileprivate var lastInput: Double
        fileprivate var lastSequence: UInt32?
        fileprivate var lastSampleTime: UInt64?
        fileprivate var lastPing = -Double.infinity
        fileprivate var pings = 0
        fileprivate var rumble: HDRumble?
        fileprivate var rumbleSentAt = -Double.infinity
        fileprivate var window: Window

        fileprivate var welcome: WireMessage {
            let status: WireMessage.Welcome.Status = switch approval {
            case .pending: .pending
            case .allowed: .accepted
            case .denied: .denied
            }
            return .welcome(.init(status: status, slot: UInt8(slot ?? 0), player: UInt8(player)))
        }
    }

    /// Inputs counted for loss and rate: `base` is the last sequence before the window began.
    fileprivate struct Window: Equatable, Sendable {
        var start: Double
        var base: UInt32?
        var received = 0
    }

    public enum Effect: Equatable, Sendable {
        case send(WireMessage, to: Int)
        /// Drive the phone's virtual controller: its buttons and sticks, and the motion samples not seen before, oldest
        /// first (none: the last one holds). An input without samples (motion off, or no sensors) reads as lying still,
        /// so the controller never keeps turning on a sample from before.
        case drive(UUID, ControllerState, motion: [ControllerState.Motion])
    }

    public private(set) var phones: [Phone] = []
    public private(set) var allowed: Set<UUID>
    /// Every link a hello bound, to its phone.
    private var links: [Int: UUID] = [:]
    /// Denied for as long as the app runs: their hellos get a denial instead of a new approval request.
    private var denied: Set<UUID> = []

    public init(allowed: Set<UUID>) {
        self.allowed = allowed
    }

    /// The phones that should have a virtual controller now, by slot.
    public var controllers: [UUID: Int] {
        var result: [UUID: Int] = [:]
        for phone in phones where phone.approval == .allowed && phone.isConnected {
            if let slot = phone.slot { result[phone.id] = slot }
        }
        return result
    }

    public func phone(_ id: UUID) -> Phone? {
        phones.first { $0.id == id }
    }

    // MARK: Datagrams

    public mutating func receive(_ message: WireMessage, from link: Int, at now: Double) -> [Effect] {
        switch message {
        case let .hello(hello):
            return [.send(greet(hello, link: link, at: now), to: link)]
        case let .input(input):
            return self.input(input, link: link, at: now)
        case .bye:
            update(link: link) { Self.lose(&$0) }
            return []
        case let .ping(token):
            update(link: link) { $0.lastHeard = now }
            return links[link] == nil ? [] : [.send(.pong(token), to: link)]
        case let .pong(token):
            update(link: link) { phone in
                phone.lastHeard = now
                let rtt = now - Self.seconds(token)
                guard rtt >= 0, rtt < Self.slotHold else { return }
                phone.roundTrip = phone.roundTrip.map { $0 + LinkProbe.smoothing * (rtt - $0) } ?? rtt
            }
            return []
        case .welcome, .rumble, .playerLights:
            return []   // the Mac's own messages: a phone never sends them
        }
    }

    private mutating func greet(_ hello: WireMessage.Hello, link: Int, at now: Double) -> WireMessage {
        let isNewLink = links[link] != hello.phone
        links[link] = hello.phone
        guard let index = phones.firstIndex(where: { $0.id == hello.phone }) else {
            let approval: Approval = allowed.contains(hello.phone) ? .allowed : denied.contains(hello.phone) ? .denied : .pending
            var phone = Phone(id: hello.phone, name: hello.name, approval: approval, link: link, lastHeard: now, lastInput: now,
                              window: Window(start: now))
            if approval == .allowed { phone.slot = freeSlot() }
            phones.append(phone)
            return phone.welcome
        }
        if isNewLink {
            // Another link, or the app restarted and its sequence starts over: take the next input whatever its number.
            phones[index].lastSequence = nil
            phones[index].lastSampleTime = nil
            phones[index].window = Window(start: now)
        }
        // Back after going quiet, or its link closed: the Mac answers where it hears it. Otherwise inputs move it.
        if !phones[index].isConnected || links[phones[index].link] != hello.phone {
            phones[index].link = link
        }
        phones[index].name = hello.name
        phones[index].lastHeard = now
        phones[index].isConnected = true
        if phones[index].approval == .allowed, phones[index].slot == nil { phones[index].slot = freeSlot() }
        return phones[index].welcome
    }

    private mutating func input(_ input: WireMessage.Input, link: Int, at now: Double) -> [Effect] {
        // No hello on this link yet: the phone sends one on each link as it comes up, and every second.
        guard let id = links[link], let index = phones.firstIndex(where: { $0.id == id }) else { return [] }
        phones[index].link = link
        phones[index].lastHeard = now
        phones[index].lastInput = now
        phones[index].isStalled = false
        phones[index].isConnected = true
        if let last = phones[index].lastSequence, !Self.isNewer(input.sequence, than: last) { return [] }
        if phones[index].lastSequence == nil, phones[index].window.received == 0 {
            phones[index].window.base = input.sequence &- 1
        }
        phones[index].lastSequence = input.sequence
        phones[index].window.received += 1
        guard phones[index].approval == .allowed else { return [] }

        let state = ControllerState(buttons: input.buttons, leftStick: input.leftStick, rightStick: input.rightStick)
        guard !input.motion.isEmpty else {
            phones[index].lastSampleTime = nil
            return [.drive(phones[index].id, state, motion: [.resting])]
        }
        var fresh = input.motion
        if let seen = phones[index].lastSampleTime { fresh = fresh.filter { $0.timestamp > seen } }
        if let newest = fresh.last { phones[index].lastSampleTime = newest.timestamp }
        return [.drive(phones[index].id, state, motion: fresh.map(\.motion))]
    }

    // MARK: Time

    public mutating func tick(at now: Double) -> [Effect] {
        var effects: [Effect] = []
        phones.removeAll { now - $0.lastHeard > Self.slotHold }
        let known = Set(phones.map(\.id))
        links = links.filter { known.contains($0.value) }
        for index in phones.indices {
            if phones[index].isConnected, now - phones[index].lastHeard > Self.controllerTimeout { Self.lose(&phones[index]) }
            if now - phones[index].window.start >= Self.statsInterval { Self.closeWindow(&phones[index], at: now) }
            let phone = phones[index]
            guard phone.isConnected, phone.approval == .allowed else { continue }
            if !phone.isStalled, now - phone.lastInput > Self.inputSilence {
                phones[index].isStalled = true
                effects.append(.drive(phone.id, ControllerState(), motion: [.resting]))
            }
            if now - phone.lastPing >= Self.pingGap(phone.pings) {
                phones[index].lastPing = now
                phones[index].pings += 1
                effects.append(.send(.ping(Self.token(now)), to: phone.link))
            }
            if let rumble = phone.rumble, now - phone.rumbleSentAt >= Self.rumbleRepeat {
                phones[index].rumbleSentAt = now
                effects.append(.send(.rumble(rumble), to: phone.link))
            }
        }
        return effects
    }

    private static func closeWindow(_ phone: inout Phone, at now: Double) {
        let window = phone.window
        phone.inputRate = Double(window.received) / (now - window.start)
        if let base = window.base, let last = phone.lastSequence {
            let expected = Int(last &- base)
            phone.loss = expected > 0 ? max(0, 1 - Double(window.received) / Double(expected)) : nil
        }
        phone.window = Window(start: now, base: phone.lastSequence)
    }

    /// Gone quiet or said bye: no controller, so no player and no rumble, until it is heard again.
    private static func lose(_ phone: inout Phone) {
        phone.isConnected = false
        phone.isStalled = true
        phone.player = 0
        phone.rumble = nil
        phone.inputRate = 0
    }

    // MARK: The user

    public mutating func allow(_ id: UUID) -> [Effect] {
        guard let index = phones.firstIndex(where: { $0.id == id }) else { return [] }
        allowed.insert(id)
        denied.remove(id)
        phones[index].approval = .allowed
        if phones[index].slot == nil { phones[index].slot = freeSlot() }
        return [.send(phones[index].welcome, to: phones[index].link)]
    }

    public mutating func deny(_ id: UUID) -> [Effect] {
        guard let index = phones.firstIndex(where: { $0.id == id }) else { return [] }
        allowed.remove(id)
        denied.insert(id)
        phones[index].approval = .denied
        phones[index].slot = nil
        phones[index].player = 0
        phones[index].rumble = nil
        return [.send(phones[index].welcome, to: phones[index].link)]
    }

    /// Sends the phone back to its connect screen and forgets its slot; it stays allowed.
    public mutating func disconnect(_ id: UUID) -> [Effect] {
        guard let index = phones.firstIndex(where: { $0.id == id }) else { return [] }
        phones.remove(at: index)
        let byes = links(of: id).map { Effect.send(.bye, to: $0) }
        links = links.filter { $0.value != id }
        return byes
    }

    /// A bye to every phone heard from, on each of its links, as the Mac app quits.
    public func farewell() -> [Effect] {
        phones.filter(\.isConnected).flatMap { links(of: $0.id) }.map { .send(.bye, to: $0) }
    }

    // MARK: Links

    /// The adapter closed a link. A phone that was sending on it is answered on another of its links until its next input.
    public mutating func linkClosed(_ link: Int) {
        guard let id = links.removeValue(forKey: link), let index = phones.firstIndex(where: { $0.id == id }),
              phones[index].link == link, let other = links(of: id).last else { return }
        phones[index].link = other
    }

    private func links(of id: UUID) -> [Int] {
        links.filter { $0.value == id }.map(\.key).sorted()
    }

    // MARK: The host

    /// The rumble the host sent the phone's virtual controller.
    public mutating func hostRumble(_ rumble: HDRumble, for id: UUID, at now: Double) -> [Effect] {
        guard let index = phones.firstIndex(where: { $0.id == id }), phones[index].isConnected else { return [] }
        phones[index].rumble = rumble.isSilent ? nil : rumble
        phones[index].rumbleSentAt = now
        return [.send(.rumble(rumble), to: phones[index].link)]
    }

    /// The player lights the host set on the phone's virtual controller.
    public mutating func hostLights(_ pattern: UInt8, for id: UUID) -> [Effect] {
        guard let index = phones.firstIndex(where: { $0.id == id }) else { return [] }
        let player = PlayerLights.player(pattern: pattern)
        guard player != phones[index].player else { return [] }
        phones[index].player = player
        return [.send(.playerLights(player: UInt8(player)), to: phones[index].link)]
    }

    // MARK: Helpers

    private mutating func update(link: Int, _ change: (inout Phone) -> Void) {
        guard let id = links[link], let index = phones.firstIndex(where: { $0.id == id }) else { return }
        change(&phones[index])
    }

    private func freeSlot() -> Int {
        let taken = Set(phones.compactMap(\.slot))
        return (1...).first { !taken.contains($0) }!
    }

    /// Sequence numbers wrap: a newer one is less than half the range ahead.
    static func isNewer(_ sequence: UInt32, than last: UInt32) -> Bool {
        Int32(bitPattern: sequence &- last) > 0
    }

    /// The wait before ping `count`: 0.5 to 1.5 times `pingInterval`, stepped by the golden ratio so no two gaps repeat.
    /// At a steady cadence, pings sample a periodic delay at a slowly sliding phase. On peer-to-peer Wi-Fi a message to
    /// the phone waits up to ~300 ms for the phone's next AWDL window, on a schedule repeating every 4 × 256 TU (1.049 s);
    /// pings every ~1.045 s (once a second, on 50 ms ticks) waited a few ms longer each time, so their round trip climbed
    /// from 5 to 270 ms over half a minute, dropped and climbed again, while other messages waited no longer than before.
    static func pingGap(_ count: Int) -> Double {
        pingInterval * (0.5 + (Double(count) * 0.618_033_988_749_895).truncatingRemainder(dividingBy: 1))
    }

    /// A ping's token is the time it was sent, in microseconds.
    static func token(_ seconds: Double) -> UInt64 { UInt64(max(seconds, 0) * 1_000_000) }
    static func seconds(_ token: UInt64) -> Double { Double(token) / 1_000_000 }
}
