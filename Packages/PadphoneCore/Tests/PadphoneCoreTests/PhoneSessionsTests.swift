import Foundation
import Testing
@testable import PadphoneCore

struct PhoneSessionsTests {
    static let a = UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!
    static let b = UUID(uuidString: "00000000-0000-0000-0000-00000000000B")!

    static func hello(_ id: UUID, _ name: String = "iPhone") -> WireMessage { .hello(.init(phone: id, name: name)) }
    static func input(_ sequence: UInt32, buttons: ControllerState.Buttons = [], samples: [UInt64] = []) -> WireMessage {
        .input(.init(sequence: sequence, buttons: buttons, leftStick: .init(x: 0.5, y: -0.25), rightStick: .center,
                     motion: samples.map(sample)))
    }
    /// A sample whose gyro z tells its timestamp.
    static func sample(_ timestamp: UInt64) -> IMUSample {
        IMUSample(timestamp: timestamp, acceleration: [0, 0, 1], rotationRate: [0, 0, Float(timestamp)])
    }
    static func turnRates(_ motion: [ControllerState.Motion]) -> [UInt64] {
        motion.map { UInt64(($0.rotationRate.z * .pi / 180).rounded()) }
    }
    static func welcome(_ status: WireMessage.Welcome.Status, slot: UInt8, player: UInt8 = 0) -> WireMessage {
        .welcome(.init(status: status, slot: slot, player: player))
    }

    // MARK: Approval

    @Test func newPhoneWaitsForApprovalWithoutAController() {
        var s = PhoneSessions(allowed: [])
        #expect(s.receive(Self.hello(Self.a, "Léo"), from: 1, at: 0) == [.send(Self.welcome(.pending, slot: 0), to: 1)])
        #expect(s.phones.map(\.name) == ["Léo"])
        #expect(s.phone(Self.a)?.approval == .pending)
        #expect(s.controllers.isEmpty)
        #expect(s.receive(Self.input(1, buttons: .a), from: 1, at: 0.01).isEmpty)
    }

    @Test func allowingGivesASlotAControllerAndTellsThePhone() {
        var s = PhoneSessions(allowed: [])
        _ = s.receive(Self.hello(Self.a), from: 1, at: 0)
        #expect(s.allow(Self.a) == [.send(Self.welcome(.accepted, slot: 1), to: 1)])
        #expect(s.allowed == [Self.a])
        #expect(s.controllers == [Self.a: 1])
    }

    @Test func rememberedPhoneIsAcceptedAtOnce() {
        var s = PhoneSessions(allowed: [Self.a])
        #expect(s.receive(Self.hello(Self.a), from: 1, at: 0) == [.send(Self.welcome(.accepted, slot: 1), to: 1)])
        #expect(s.controllers == [Self.a: 1])
    }

    @Test func deniedPhoneStaysDeniedForTheRun() {
        var s = PhoneSessions(allowed: [Self.a])
        _ = s.receive(Self.hello(Self.a), from: 1, at: 0)
        #expect(s.deny(Self.a) == [.send(Self.welcome(.denied, slot: 0), to: 1)])
        #expect(s.allowed.isEmpty)
        #expect(s.controllers.isEmpty)
        _ = s.tick(at: 40)   // forgotten after 30 s of silence
        #expect(s.phones.isEmpty)
        #expect(s.receive(Self.hello(Self.a), from: 2, at: 41) == [.send(Self.welcome(.denied, slot: 0), to: 2)])
    }

    @Test func disconnectSaysByeAndFreesTheSlotButKeepsTheApproval() {
        var s = PhoneSessions(allowed: [Self.a])
        _ = s.receive(Self.hello(Self.a), from: 1, at: 0)
        #expect(s.disconnect(Self.a) == [.send(.bye, to: 1)])
        #expect(s.phones.isEmpty)
        #expect(s.allowed == [Self.a])
    }

    // MARK: Slots and timeouts

    @Test func slotsAreTheLowestFree() {
        var s = PhoneSessions(allowed: [Self.a, Self.b])
        _ = s.receive(Self.hello(Self.a), from: 1, at: 0)
        _ = s.receive(Self.hello(Self.b), from: 2, at: 0)
        #expect(s.controllers == [Self.a: 1, Self.b: 2])
        _ = s.disconnect(Self.a)
        let c = UUID()
        _ = s.allow(c)   // unknown: nothing
        _ = s.receive(Self.hello(c), from: 3, at: 1)
        _ = s.allow(c)
        #expect(s.controllers[c] == 1)
    }

    @Test func quietPhoneLosesItsControllerAfterThreeSeconds() {
        var s = PhoneSessions(allowed: [Self.a])
        _ = s.receive(Self.hello(Self.a), from: 1, at: 0)
        _ = s.tick(at: 2.9)
        #expect(s.controllers == [Self.a: 1])
        _ = s.tick(at: 3.1)
        #expect(s.controllers.isEmpty)
        #expect(s.phone(Self.a)?.isConnected == false)
    }

    @Test func backWithinThirtySecondsGetsTheSameSlot() {
        var s = PhoneSessions(allowed: [Self.a, Self.b])
        _ = s.receive(Self.hello(Self.a), from: 1, at: 0)
        _ = s.tick(at: 3.5)
        _ = s.receive(Self.hello(Self.b), from: 2, at: 4)   // takes slot 2: slot 1 is held
        _ = s.receive(Self.input(1), from: 1, at: 20)       // same socket, inputs alone bring it back
        #expect(s.controllers == [Self.a: 1, Self.b: 2])
    }

    @Test func quietForThirtySecondsIsForgotten() {
        var s = PhoneSessions(allowed: [Self.a, Self.b])
        _ = s.receive(Self.hello(Self.a), from: 1, at: 0)
        _ = s.tick(at: 30.5)
        #expect(s.phones.isEmpty)
        _ = s.receive(Self.hello(Self.b), from: 2, at: 31)
        #expect(s.controllers == [Self.b: 1])
        #expect(s.receive(Self.input(5), from: 1, at: 31).isEmpty)   // the old socket is no one's
    }

    @Test func byeDropsTheControllerAtOnce() {
        var s = PhoneSessions(allowed: [Self.a])
        _ = s.receive(Self.hello(Self.a), from: 1, at: 0)
        _ = s.receive(.bye, from: 1, at: 0.5)
        #expect(s.controllers.isEmpty)
        #expect(s.phone(Self.a)?.slot == 1)
    }

    // MARK: Inputs

    @Test func inputDrivesTheControllerWithOnlyNewSamples() {
        var s = PhoneSessions(allowed: [Self.a])
        _ = s.receive(Self.hello(Self.a), from: 1, at: 0)
        guard case let .drive(id, state, first) = s.receive(Self.input(1, buttons: .zl, samples: [10, 20, 30]), from: 1, at: 0.01).first else {
            Issue.record("no drive"); return
        }
        #expect(id == Self.a)
        #expect(state.buttons == .zl)
        #expect(abs(state.leftStick.x - 0.5) < 1e-9 && abs(state.leftStick.y + 0.25) < 1e-9)
        #expect(Self.turnRates(first) == [10, 20, 30])
        guard case let .drive(_, _, second) = s.receive(Self.input(2, samples: [20, 30, 40]), from: 1, at: 0.02).first else {
            Issue.record("no drive"); return
        }
        #expect(Self.turnRates(second) == [40])
        guard case let .drive(_, _, none) = s.receive(Self.input(3, samples: [20, 30, 40]), from: 1, at: 0.03).first else {
            Issue.record("no drive"); return
        }
        #expect(none.isEmpty)   // nothing new: the last sample holds
    }

    @Test func noSamplesReadAsLyingStill() {
        var s = PhoneSessions(allowed: [Self.a])
        _ = s.receive(Self.hello(Self.a), from: 1, at: 0)
        _ = s.receive(Self.input(1, samples: [50]), from: 1, at: 0.01)
        guard case let .drive(_, _, motion) = s.receive(Self.input(2), from: 1, at: 0.02).first else {
            Issue.record("no drive"); return
        }
        #expect(motion == [.resting])
        guard case let .drive(_, _, again) = s.receive(Self.input(3, samples: [40]), from: 1, at: 0.03).first else {
            Issue.record("no drive"); return
        }
        #expect(Self.turnRates(again) == [40])   // motion back on: its clock starts over
    }

    @Test func staleAndDuplicateInputsAreDropped() {
        var s = PhoneSessions(allowed: [Self.a])
        _ = s.receive(Self.hello(Self.a), from: 1, at: 0)
        #expect(s.receive(Self.input(5), from: 1, at: 0.01).count == 1)
        #expect(s.receive(Self.input(5), from: 1, at: 0.02).isEmpty)
        #expect(s.receive(Self.input(4), from: 1, at: 0.03).isEmpty)
        #expect(s.receive(Self.input(6), from: 1, at: 0.04).count == 1)
    }

    @Test func sequenceWrapsAround() {
        #expect(PhoneSessions.isNewer(0, than: .max))
        #expect(!PhoneSessions.isNewer(.max, than: 0))
        #expect(PhoneSessions.isNewer(2, than: 1))
    }

    @Test func aNewSocketStartsTheSequenceOver() {
        var s = PhoneSessions(allowed: [Self.a])
        _ = s.receive(Self.hello(Self.a), from: 1, at: 0)
        _ = s.receive(Self.input(500, samples: [900]), from: 1, at: 0.01)
        _ = s.receive(Self.hello(Self.a), from: 2, at: 1)   // the app restarted
        guard case let .drive(_, _, motion) = s.receive(Self.input(0, samples: [5]), from: 2, at: 1.01).first else {
            Issue.record("no drive"); return
        }
        #expect(Self.turnRates(motion) == [5])
    }

    @Test func inputFromAnUnknownSocketIsIgnored() {
        var s = PhoneSessions(allowed: [Self.a])
        #expect(s.receive(Self.input(1), from: 9, at: 0).isEmpty)
    }

    // MARK: Stats

    @Test func measuresLossAndRateOverEachSecond() {
        var s = PhoneSessions(allowed: [Self.a])
        _ = s.receive(Self.hello(Self.a), from: 1, at: 0)
        // 125 sequences in the second, every fifth one lost: 100 arrive
        for n in 1...125 where n % 5 != 0 { _ = s.receive(Self.input(UInt32(n)), from: 1, at: Double(n) / 125.5) }
        _ = s.tick(at: 1)
        let phone = s.phone(Self.a)
        #expect(phone?.inputRate == 100)
        #expect(abs((phone?.loss ?? -1) - 0.2) < 0.01)
    }

    @Test func pingIsAnsweredAndPongGivesTheRoundTrip() {
        var s = PhoneSessions(allowed: [Self.a])
        _ = s.receive(Self.hello(Self.a), from: 1, at: 10)
        let effects = s.tick(at: 10.2)
        guard case let .send(.ping(token), to: 1) = effects.first else { Issue.record("no ping: \(effects)"); return }
        #expect(s.tick(at: 10.5).isEmpty)   // one a second
        _ = s.receive(.pong(token), from: 1, at: 10.212)
        #expect(abs((s.phone(Self.a)?.roundTrip ?? 0) - 0.012) < 1e-6)
        #expect(s.receive(.ping(77), from: 1, at: 11) == [.send(.pong(77), to: 1)])
    }

    @Test func theRoundTripIsSmoothedLikeThePhones() throws {
        var s = PhoneSessions(allowed: [Self.a])
        _ = s.receive(Self.hello(Self.a), from: 1, at: 0)
        var rtts: [Double] = []
        for (t, rtt) in [(0.0, 0.01), (2.0, 0.21)] {
            guard case let .send(.ping(token), _) = try #require(s.tick(at: t).first) else { Issue.record("no ping"); return }
            _ = s.receive(.pong(token), from: 1, at: t + rtt)
            rtts.append(try #require(s.phone(Self.a)?.roundTrip))
        }
        #expect(abs(rtts[0] - 0.01) < 1e-6)
        #expect(abs(rtts[1] - 0.06) < 1e-6)   // one slow pong moves it a quarter of the way
    }

    /// A steady cadence near a multiple of a periodic delay samples it at a slowly sliding phase: on peer-to-peer Wi-Fi the
    /// round trip climbed for half a minute and fell back. Irregular gaps sample every phase of AWDL's 1.049 s schedule.
    @Test func pingsComeAboutOnceASecondAtIrregularGaps() {
        let gaps = (1...120).map(PhoneSessions.pingGap)
        #expect(gaps.allSatisfy { (0.5..<1.5).contains($0) })
        #expect(abs(gaps.reduce(0, +) / Double(gaps.count) - 1) < 0.02)
        let awdlCycle = 4 * 256 * 1.024e-3
        var t = 0.0
        var phases = [Int](repeating: 0, count: 4)
        for gap in gaps {
            t += gap
            phases[Int(t.truncatingRemainder(dividingBy: awdlCycle) / awdlCycle * 4)] += 1
        }
        #expect(phases.allSatisfy { $0 >= 20 })   // each quarter of the schedule gets its share of the 120 pings
    }

    // MARK: Host feedback

    @Test func rumbleIsForwardedAndRepeatedUntilSilent() {
        var s = PhoneSessions(allowed: [Self.a])
        _ = s.receive(Self.hello(Self.a), from: 1, at: 0)
        _ = s.tick(at: 0)   // the first ping
        let rumble = WireMessageTests.rumble
        #expect(s.hostRumble(rumble, for: Self.a, at: 0.5) == [.send(.rumble(rumble), to: 1)])
        #expect(s.tick(at: 0.55).isEmpty)
        #expect(s.tick(at: 0.61) == [.send(.rumble(rumble), to: 1)])
        #expect(s.hostRumble(.silent, for: Self.a, at: 0.65) == [.send(.rumble(.silent), to: 1)])
        #expect(s.tick(at: 0.9).isEmpty)
    }

    @Test func playerLightsBecomeAPlayerNumberSentOnChange() {
        var s = PhoneSessions(allowed: [Self.a])
        _ = s.receive(Self.hello(Self.a), from: 1, at: 0)
        #expect(s.hostLights(0xF0, for: Self.a).isEmpty)   // no player yet: already 0
        #expect(s.hostLights(0x07, for: Self.a) == [.send(.playerLights(player: 3), to: 1)])
        #expect(s.hostLights(0x07, for: Self.a).isEmpty)
        #expect(s.receive(Self.hello(Self.a), from: 1, at: 0.5) == [.send(Self.welcome(.accepted, slot: 1, player: 3), to: 1)])
    }

    @Test func farewellSaysByeToConnectedPhones() {
        var s = PhoneSessions(allowed: [Self.a])
        _ = s.receive(Self.hello(Self.a), from: 1, at: 0)
        _ = s.receive(Self.hello(Self.b), from: 2, at: 0)
        _ = s.tick(at: 3.5)
        _ = s.receive(Self.hello(Self.b), from: 2, at: 3.5)
        _ = s.receive(Self.hello(Self.b), from: 3, at: 3.5)   // and on a second link
        #expect(s.farewell() == [.send(.bye, to: 2), .send(.bye, to: 3)])
    }

    // MARK: Links

    @Test func aSecondLinkKeepsTheSessionAndInputsMoveWhereTheMacSends() {
        var s = PhoneSessions(allowed: [Self.a])
        let rumble = WireMessageTests.rumble
        _ = s.receive(Self.hello(Self.a), from: 1, at: 0)
        _ = s.receive(Self.input(1), from: 1, at: 0.01)
        _ = s.hostLights(0x03, for: Self.a)
        // The phone brings up another link: same slot and player, and the Mac keeps sending on the first
        #expect(s.receive(Self.hello(Self.a), from: 2, at: 0.1) == [.send(Self.welcome(.accepted, slot: 1, player: 2), to: 2)])
        #expect(s.hostRumble(rumble, for: Self.a, at: 0.12) == [.send(.rumble(rumble), to: 1)])
        // Pings are answered on the link they came on
        #expect(s.receive(.ping(7), from: 2, at: 0.13) == [.send(.pong(7), to: 2)])
        // Inputs moved: the rumble follows, the controller stays
        #expect(s.receive(Self.input(2), from: 2, at: 0.14).count == 1)
        #expect(s.tick(at: 0.25).contains(.send(.rumble(rumble), to: 2)))
        #expect(s.phone(Self.a)?.activeLink == 2)
        #expect(s.controllers == [Self.a: 1])
        #expect(s.phone(Self.a)?.player == 2)
        // A late input from the first link is older: dropped
        #expect(s.receive(Self.input(1), from: 1, at: 0.26).isEmpty)
    }

    @Test func aClosedLinkHandsOverToAnotherOfThePhones() {
        var s = PhoneSessions(allowed: [Self.a])
        _ = s.receive(Self.hello(Self.a), from: 1, at: 0)
        _ = s.receive(Self.hello(Self.a), from: 2, at: 0)
        _ = s.receive(Self.input(1), from: 1, at: 0.01)
        s.linkClosed(1)
        #expect(s.phone(Self.a)?.activeLink == 2)
        #expect(s.receive(Self.input(2), from: 1, at: 0.02).isEmpty)   // no one's now
        #expect(s.receive(.ping(3), from: 1, at: 0.03).isEmpty)
    }

    @Test func silentInputsReleaseTheControllerOnce() {
        var s = PhoneSessions(allowed: [Self.a])
        _ = s.receive(Self.hello(Self.a), from: 1, at: 0)
        _ = s.tick(at: 0.1)   // the first ping
        #expect(s.tick(at: 0.4).isEmpty)   // no input yet: nothing to release
        _ = s.receive(Self.input(1, buttons: .a), from: 1, at: 0.5)
        #expect(s.tick(at: 0.7).isEmpty)
        #expect(s.tick(at: 0.8) == [.drive(Self.a, ControllerState(), motion: [.resting])])
        #expect(s.phone(Self.a)?.isStalled == true)
        #expect(s.tick(at: 0.9).isEmpty)
        #expect(s.controllers == [Self.a: 1])   // still connected: it may come back on another link
        _ = s.receive(Self.input(2, buttons: .a), from: 1, at: 1)
        #expect(s.phone(Self.a)?.isStalled == false)
    }
}

struct PlayerLightsTests {
    @Test func consolePatternsAreThePlayers() {
        #expect([0x01, 0x03, 0x07, 0x0F, 0x09, 0x05, 0x0D, 0x06].map { PlayerLights.player(pattern: $0) } == Array(1...8))
    }

    @Test func flashingOrOffIsNoPlayer() {
        #expect(PlayerLights.player(pattern: 0xF0) == 0)
        #expect(PlayerLights.player(pattern: 0x00) == 0)
        #expect(PlayerLights.player(pattern: 0x11) == 0)
    }
}
