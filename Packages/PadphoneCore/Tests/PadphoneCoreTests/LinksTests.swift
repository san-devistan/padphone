import Foundation
import Testing
@testable import PadphoneCore

struct LinkPolicyTests {
    static func up(rtt: Double = 0.005, loss: Double = 0) -> LinkHealth {
        LinkHealth(isUp: true, silence: 0.05, roundTrip: rtt, loss: loss)
    }
    static let silent = LinkHealth(isUp: true, silence: 0.3, roundTrip: 0.005, loss: 0)
    static let down = LinkHealth(isUp: false, silence: .infinity)

    @Test func theFirstLinkHeardIsUsedAtOnce() {
        var policy = LinkPolicy(at: 0)
        #expect(policy.update([.wifi: Self.down], at: 0.1) == nil)
        #expect(policy.update([.bluetooth: Self.up(rtt: 0.04)], at: 0.2) == .bluetooth)
    }

    @Test func aBetterLinkTakesOverOnceHealthyForASecond() {
        var policy = LinkPolicy(at: 0)
        policy.update([.wifi: Self.up()], at: 0)
        #expect(policy.update([.wifi: Self.up(), .usb: Self.up()], at: 1) == .wifi)
        #expect(policy.update([.wifi: Self.up(), .usb: Self.up()], at: 1.9) == .wifi)
        #expect(policy.update([.wifi: Self.up(), .usb: Self.up()], at: 2.0) == .usb)
    }

    @Test func aLinkThatComesAndGoesNeverTakesOver() {
        var policy = LinkPolicy(at: 0)
        policy.update([.wifi: Self.up()], at: 0)
        for step in 0..<40 {
            let t = Double(step) * 0.1
            let usb = step % 8 < 6 ? Self.up() : Self.up(loss: 0.5)   // healthy 0.6 s, then not, again and again
            #expect(policy.update([.wifi: Self.up(), .usb: usb], at: t) == .wifi)
        }
    }

    @Test func aSilentActiveLinkFailsOverAtOnce() {
        var policy = LinkPolicy(at: 0)
        policy.update([.usb: Self.up(), .wifi: Self.up()], at: 0)
        #expect(policy.update([.usb: Self.up(), .wifi: Self.up()], at: 5) == .usb)
        // Unplugged: 0.25 s of silence, Wi-Fi takes over on the next update, without waiting a second
        #expect(policy.update([.usb: Self.silent, .wifi: Self.up()], at: 5.3) == .wifi)
        // Plugged back: the cable wins again only after a healthy second
        #expect(policy.update([.usb: Self.up(), .wifi: Self.up()], at: 6) == .wifi)
        #expect(policy.update([.usb: Self.up(), .wifi: Self.up()], at: 7) == .usb)
    }

    @Test func aDownLinkFailsOverToTheBestAliveEvenIfUnhealthy() {
        var policy = LinkPolicy(at: 0)
        policy.update([.wifi: Self.up()], at: 0)
        #expect(policy.update([.wifi: Self.down, .bluetooth: Self.up(rtt: 0.3)], at: 1) == .bluetooth)
    }

    @Test func withNothingAliveTheActiveLinkStays() {
        var policy = LinkPolicy(at: 0)
        policy.update([.wifi: Self.up()], at: 0)
        #expect(policy.update([.wifi: Self.silent], at: 1) == .wifi)
    }

    @Test func anUnhealthyActiveLinkGivesWayToAHealthyOne() {
        var policy = LinkPolicy(at: 0)
        policy.update([.wifi: Self.up()], at: 0)
        policy.update([.wifi: Self.up(loss: 0.4), .bluetooth: Self.up(rtt: 0.03)], at: 1)
        #expect(policy.active == .wifi)   // still alive: Bluetooth must prove itself first
        #expect(policy.update([.wifi: Self.up(loss: 0.4), .bluetooth: Self.up(rtt: 0.03)], at: 2) == .bluetooth)
    }

    @Test func onlyAllowedLinksAreUsed() {
        var policy = LinkPolicy(allowed: [.bluetooth], at: 0)
        #expect(policy.update([.wifi: Self.up(), .bluetooth: Self.up(rtt: 0.03)], at: 0) == .bluetooth)
        #expect(policy.update([.wifi: Self.up(), .bluetooth: Self.up(rtt: 0.03)], at: 5) == .bluetooth)
    }

    @Test func fallbacksComeUpOnlyWithoutAHealthyCableOrWiFi() {
        var policy = LinkPolicy(at: 0)
        policy.update([:], at: 1)
        #expect(policy.fallbacks.isEmpty)   // the grace for Wi-Fi to answer
        policy.update([:], at: 1.5)
        #expect(policy.fallbacks == [.p2p, .bluetooth])

        var onWiFi = LinkPolicy(at: 0)
        for step in 0...100 { onWiFi.update([.wifi: Self.up()], at: Double(step) * 0.1) }
        #expect(onWiFi.fallbacks.isEmpty)
        // Wi-Fi goes silent: both fallbacks come up together
        onWiFi.update([.wifi: Self.silent], at: 10.3)
        #expect(onWiFi.fallbacks == [.p2p, .bluetooth])
        // Back: the fallbacks stay until Wi-Fi has been healthy for five seconds
        onWiFi.update([.wifi: Self.up(), .p2p: Self.up()], at: 11)
        onWiFi.update([.wifi: Self.up(), .p2p: Self.up()], at: 15.9)
        #expect(onWiFi.fallbacks == [.p2p, .bluetooth])
        onWiFi.update([.wifi: Self.up(), .p2p: Self.up()], at: 16)
        #expect(onWiFi.fallbacks.isEmpty)
        #expect(onWiFi.active == .wifi)
    }

    @Test func fallbacksAreLimitedToTheAllowedLinks() {
        var policy = LinkPolicy(allowed: [.wifi, .bluetooth], at: 0)
        policy.update([:], at: 2)
        #expect(policy.fallbacks == [.bluetooth])
    }

    @Test func aLaunchArgumentNamesTheAllowedLinks() {
        #expect(LinkKind.allowed("bluetooth") == [.bluetooth])
        #expect(LinkKind.allowed(" usb, wifi ,bogus") == [.usb, .wifi])
        #expect(LinkKind.allowed(nil) == Set(LinkKind.allCases))
        #expect(LinkKind.allowed("bogus") == Set(LinkKind.allCases))
    }

    @Test func linksRankCableWiFiBluetoothPeerToPeer() {
        #expect(LinkKind.allCases.sorted() == [.usb, .wifi, .bluetooth, .p2p])
        #expect(LinkKind.usb < .wifi && LinkKind.bluetooth < .p2p)
        #expect(LinkKind.allCases.filter(\.isLastResort) == [.p2p])
    }

    // MARK: Peer-to-peer Wi-Fi, the last resort

    /// Its round trip as measured: about 80 ms, with spikes to 300 ms.
    static func p2p(_ step: Int) -> LinkHealth { up(rtt: [0.06, 0.09, 0.3, 0.12, 0.05][step % 5]) }

    @Test func peerToPeerIsUsedOnlyWhenNothingElseIsAlive() {
        var policy = LinkPolicy(at: 0)
        policy.update([.wifi: Self.up()], at: 0)
        // Wi-Fi drops: a slow Bluetooth beats a quick peer-to-peer
        #expect(policy.update([.wifi: Self.down, .bluetooth: Self.up(rtt: 0.3), .p2p: Self.up(rtt: 0.01)], at: 1) == .bluetooth)
        // Bluetooth drops too: peer-to-peer at once
        #expect(policy.update([.wifi: Self.down, .bluetooth: Self.silent, .p2p: Self.up(rtt: 0.01)], at: 2) == .p2p)
    }

    @Test func peerToPeerNeverTakesOverFromALinkThatIsAlive() {
        var policy = LinkPolicy(at: 0)
        policy.update([.bluetooth: Self.up(rtt: 0.03)], at: 0)
        for step in 1...50 {
            let bluetooth = Self.up(rtt: 0.03, loss: step % 4 == 0 ? 0 : 0.4)   // mostly lossy, now and then fine
            #expect(policy.update([.bluetooth: bluetooth, .p2p: Self.up(rtt: 0.01)], at: Double(step) * 0.1) == .bluetooth)
        }
    }

    @Test func peerToPeerStaysWhateverItsRoundTripUntilABetterLinkIsHealthyForASecond() {
        var policy = LinkPolicy(at: 0)
        for step in 0..<50 {
            #expect(policy.update([.p2p: Self.p2p(step)], at: Double(step) * 0.1) == .p2p)
        }
        // Bluetooth comes back, but lossy: no switch
        for step in 50..<70 {
            #expect(policy.update([.p2p: Self.p2p(step), .bluetooth: Self.up(loss: 0.4)], at: Double(step) * 0.1) == .p2p)
        }
        // Healthy: it takes over after the usual second
        #expect(policy.update([.p2p: Self.p2p(70), .bluetooth: Self.up()], at: 7.0) == .p2p)
        #expect(policy.update([.p2p: Self.p2p(79), .bluetooth: Self.up()], at: 7.9) == .p2p)
        #expect(policy.update([.p2p: Self.p2p(80), .bluetooth: Self.up()], at: 8.0) == .bluetooth)
    }

    @Test func peerToPeerGoingSilentFallsBackToAnyLinkAlive() {
        var policy = LinkPolicy(at: 0)
        policy.update([.p2p: Self.up()], at: 0)
        policy.update([.p2p: Self.up(), .bluetooth: Self.up(loss: 0.4)], at: 1)
        #expect(policy.active == .p2p)
        // A gap between AWDL windows longer than the silence: the lossy Bluetooth still works, so it takes over
        #expect(policy.update([.p2p: Self.silent, .bluetooth: Self.up(loss: 0.4)], at: 1.3) == .bluetooth)
        #expect(policy.update([.p2p: Self.up(), .bluetooth: Self.up(loss: 0.4)], at: 5) == .bluetooth)
    }
}

struct LinkProbeTests {
    @Test func roundTripIsSmoothed() throws {
        var probe = LinkProbe()
        probe.sent(1, at: 0)
        probe.answered(1, at: 0.01)
        #expect(abs(try #require(probe.health(isUp: true, at: 0.01).roundTrip) - 0.01) < 1e-9)
        probe.sent(2, at: 0.1)
        probe.answered(2, at: 0.15)   // one slow probe moves it a quarter of the way
        #expect(abs(try #require(probe.health(isUp: true, at: 0.15).roundTrip) - 0.02) < 1e-9)
    }

    @Test func unansweredProbesCountAsLostOnceTimedOut() throws {
        var probe = LinkProbe()
        for n in 0..<10 { probe.sent(UInt64(n), at: Double(n) * 0.1) }
        for n in 0..<10 where n % 2 == 0 { probe.answered(UInt64(n), at: Double(n) * 0.1 + 0.01) }
        // At 1.0 s, the unanswered 7 and 9 may still be on their way: 3 lost of the 8 settled
        #expect(abs(try #require(probe.health(isUp: true, at: 1.0).loss) - 0.375) < 1e-9)
        #expect(abs(try #require(probe.health(isUp: true, at: 2.0).loss) - 0.5) < 1e-9)
    }

    @Test func silenceCountsFromTheLastMessageHeard() {
        var probe = LinkProbe()
        #expect(probe.health(isUp: true, at: 5).silence == .infinity)
        #expect(!probe.health(isUp: true, at: 5).isAlive)
        probe.heard(at: 5)
        #expect(probe.health(isUp: true, at: 5.2).isAlive)
        #expect(!probe.health(isUp: true, at: 5.3).isAlive)
        #expect(!probe.health(isUp: false, at: 5.1).isAlive)
    }

    @Test func duplicatePongsCountOnce() throws {
        var probe = LinkProbe()
        probe.sent(1, at: 0)
        probe.answered(1, at: 0.01)
        probe.answered(1, at: 0.4)
        #expect(abs(try #require(probe.health(isUp: true, at: 1).roundTrip) - 0.01) < 1e-9)
    }
}

struct StreamFrameTests {
    @Test func framesSurviveAnyChunking() throws {
        let messages = [WireMessage.ping(42).datagram, WireMessageTests.fullInput.datagram, WireMessage.bye.datagram]
        let stream = messages.flatMap(StreamFrame.frame)
        for chunk in [1, 2, 3, 7, 64, stream.count] {
            var deframer = StreamDeframer()
            var out: [[UInt8]] = []
            var offset = 0
            while offset < stream.count {
                out += try deframer.append(stream[offset ..< min(offset + chunk, stream.count)])
                offset += chunk
            }
            #expect(out == messages, "chunks of \(chunk)")
        }
    }

    @Test func aBadLengthBreaksTheStream() {
        var deframer = StreamDeframer()
        #expect(throws: StreamFrameError.badLength(0)) { try deframer.append([0, 0, 1]) }
        var long = StreamDeframer()
        #expect(throws: StreamFrameError.badLength(0x2000)) { try long.append([0x20, 0x00]) }
    }

    @Test func lengthIsBigEndian() {
        #expect(StreamFrame.frame(Array(repeating: 7, count: 300)).prefix(2) == [0x01, 0x2C])
    }
}

struct UsbmuxTests {
    static func plist(_ bytes: [UInt8]) throws -> [String: Any] {
        try #require(try PropertyListSerialization.propertyList(from: Data(bytes.dropFirst(16)), format: nil) as? [String: Any])
    }

    static func reply(_ plist: [String: Any]) -> [UInt8] {
        Usbmux.message(plist, tag: 1)
    }

    @Test func connectCarriesThePortInNetworkOrder() throws {
        let bytes = Usbmux.connect(device: 5, port: 52_301, tag: 2)
        #expect(Usbmux.Reader.u32(bytes, at: 0) == UInt32(bytes.count))
        #expect(Usbmux.Reader.u32(bytes, at: 4) == 1 && Usbmux.Reader.u32(bytes, at: 8) == 8 && Usbmux.Reader.u32(bytes, at: 12) == 2)
        let plist = try Self.plist(bytes)
        #expect(plist["MessageType"] as? String == "Connect")
        #expect(plist["DeviceID"] as? Int == 5)
        #expect(plist["PortNumber"] as? Int == 0x4DCC)   // 52301 is 0xCC4D
    }

    @Test func listenIsAPlistMessage() throws {
        #expect(try Self.plist(Usbmux.listen())["MessageType"] as? String == "Listen")
    }

    @Test func readsResultsAndCablesComingAndGoing() throws {
        let stream = Self.reply(["MessageType": "Result", "Number": 0])
            + Self.reply(["MessageType": "Attached", "DeviceID": 3,
                          "Properties": ["ConnectionType": "USB", "DeviceID": 3, "SerialNumber": "00000000-0000000000000001"]])
            + Self.reply(["MessageType": "Attached", "DeviceID": 4, "Properties": ["ConnectionType": "Network", "DeviceID": 4]])
            + Self.reply(["MessageType": "Paired", "DeviceID": 3])
            + Self.reply(["MessageType": "Detached", "DeviceID": 3])
        var reader = Usbmux.Reader()
        var events: [Usbmux.Event] = []
        for byte in stream { events += try reader.append([byte]) }
        #expect(events == [.result(0), .attached(device: 3, serial: "00000000-0000000000000001"), .detached(device: 3)])
    }

    @Test func theTunnelStartsRightAfterTheConnectResult() throws {
        var reader = Usbmux.Reader(stopsAtResult: true)
        let tunnel = StreamFrame.frame(WireMessage.ping(1).datagram)
        #expect(try reader.append(Self.reply(["MessageType": "Result", "Number": 0]) + tunnel) == [.result(0)])
        #expect(reader.takeRemainder() == tunnel)
    }

    @Test func aBadHeaderIsAnError() {
        var reader = Usbmux.Reader()
        #expect(throws: Usbmux.Failure.badHeader) { try reader.append([UInt8](repeating: 0, count: 16)) }
    }
}

struct InputFittingTests {
    @Test func samplesFitTheLinksMessageSize() {
        for bytes in [20, 50, 51, 82, 83, 104, 114, 115, 182, 512] {
            let n = WireMessage.Input.samples(fitting: bytes)
            var input = WireMessageTests.fullInput
            if case var .input(i) = input { i.motion = Array(i.motion.prefix(n)); input = .input(i) }
            #expect(input.datagram.count <= bytes, "\(bytes) bytes: \(n) samples")
            #expect(n == WireMessage.Input.maxSamples || input.datagram.count + 32 > bytes)
        }
        #expect(WireMessage.Input.samples(fitting: 115) == 3)
        #expect(WireMessage.Input.samples(fitting: 101) == 2)
    }
}

struct InputRateTests {
    @Test func cableAndWiFiStreamAtFullRatePeerToPeerAndBluetoothAtHalf() {
        #expect(LinkKind.allCases.map(\.inputTicks) == [1, 1, 2, 2])
    }
}

struct LinkReadoutTests {
    @Test func showsTheLinkAndItsRoundTrip() {
        #expect(LinkReadout.connection(.wifi, roundTripMs: 7.24) == "Wi-Fi · 7.2 ms")
        #expect(LinkReadout.connection(.bluetooth, roundTripMs: 52.4) == "Bluetooth · 52 ms")
        #expect(LinkReadout.connection(.p2p, roundTripMs: 12) == "Peer-to-peer Wi-Fi · 12 ms")
        #expect(LinkReadout.connection(.usb, roundTripMs: 0.8) == "Cable · 0.8 ms")
    }

    @Test func dropsAnUnknownRoundTrip() {
        #expect(LinkReadout.connection(.wifi, roundTripMs: nil) == "Wi-Fi")
        #expect(LinkReadout.roundTrip(ms: nil) == "– ms")
    }

    @Test func saysWhenThereIsNoLink() {
        #expect(LinkReadout.connection(nil, roundTripMs: nil) == "Not connected")
        #expect(LinkReadout.connection(nil, roundTripMs: 7) == "Not connected")
    }

    @Test func keepsOneDecimalOnlyUnderTenMilliseconds() {
        #expect(LinkReadout.roundTrip(ms: 9.94) == "9.9 ms")
        #expect(LinkReadout.roundTrip(ms: 10.4) == "10 ms")
    }
}
