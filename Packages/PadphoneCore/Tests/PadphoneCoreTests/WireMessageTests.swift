import Foundation
import Testing
@testable import PadphoneCore

struct WireMessageTests {
    static let phone = UUID(uuidString: "6F1C2B8A-3D4E-4F50-9A1B-2C3D4E5F6071")!
    static let sample = IMUSample(timestamp: 123_456_789, acceleration: [0.25, -0.5, 1], rotationRate: [0.125, -3.5, 7])
    static let rumble = HDRumble(
        left: HDRumbleSample(highFrequency: 320, highAmplitude: 0.5, lowFrequency: 160, lowAmplitude: 0.25),
        right: HDRumbleSample(highFrequency: 1000, highAmplitude: 0, lowFrequency: 80, lowAmplitude: 1))

    static let fullInput = WireMessage.input(.init(sequence: 42, buttons: [.a, .zl, .up, .capture], leftStick: .init(x: 1, y: -1),
                                                   rightStick: .init(x: 0, y: 0), motion: [sample, sample, sample]))

    static let messages: [WireMessage] = [
        .hello(.init(phone: phone, name: "Léo's iPhone")),
        fullInput,
        .input(.init(sequence: .max, buttons: [], leftStick: .center, rightStick: .center, motion: [])),
        .bye,
        .ping(0xDEAD_BEEF_CAFE),
        .pong(7),
        .welcome(.init(status: .accepted, slot: 3, player: 2)),
        .welcome(.init(status: .pending, slot: 0, player: 0)),
        .rumble(rumble),
        .playerLights(player: 4),
    ]

    @Test(arguments: messages)
    func roundTrips(_ message: WireMessage) throws {
        #expect(try WireMessage(datagram: message.datagram) == message)
    }

    @Test func startsWithMagicVersionThenType() {
        #expect(Array(WireMessage.bye.datagram) == [0xB1, 0x03])
        #expect(WireMessage.ping(1).datagram.prefix(2) == [0xB1, 0x04])
    }

    @Test func inputIsLittleEndianWithItsDocumentedSize() {
        let input = WireMessage.input(.init(sequence: 0x0102_0304, buttons: .b, leftStick: .init(x: 1, y: 0), rightStick: .center,
                                           motion: [Self.sample]))
        let d = input.datagram
        #expect(d.count == 2 + 4 + 4 + 8 + 1 + 32)
        #expect(Array(d[2..<6]) == [0x04, 0x03, 0x02, 0x01])
        #expect(Array(d[6..<10]) == [0x02, 0, 0, 0])
        #expect(Array(d[10..<12]) == [0xFF, 0x7F])   // 32767
    }

    @Test func sticksQuantizeTo1Over32767AndClamp() throws {
        let sent = WireMessage.input(.init(sequence: 1, buttons: [], leftStick: .init(x: 0.3, y: -2), rightStick: .init(x: 0.123456, y: 5),
                                          motion: []))
        guard case let .input(got) = try WireMessage(datagram: sent.datagram) else { Issue.record("not an input"); return }
        #expect(abs(got.leftStick.x - 0.3) <= 0.5 / 32767)
        #expect(got.leftStick.y == -1)
        #expect(abs(got.rightStick.x - 0.123456) <= 0.5 / 32767)
        #expect(got.rightStick.y == 1)
    }

    @Test func helloNameIsCutToSixtyFourBytesOnACharacterBoundary() throws {
        let long = String(repeating: "é", count: 40)   // 80 bytes
        let sent = WireMessage.hello(.init(phone: Self.phone, name: long))
        guard case let .hello(got) = try WireMessage(datagram: sent.datagram) else { Issue.record("not a hello"); return }
        #expect(got.name == String(repeating: "é", count: 32))
    }

    @Test func onlyTheNewestThreeSamplesAreSent() throws {
        let samples = (0..<5).map { IMUSample(timestamp: UInt64($0), acceleration: .zero, rotationRate: .zero) }
        let sent = WireMessage.input(.init(sequence: 1, buttons: [], leftStick: .center, rightStick: .center, motion: samples))
        guard case let .input(got) = try WireMessage(datagram: sent.datagram) else { Issue.record("not an input"); return }
        #expect(got.motion.map(\.timestamp) == [2, 3, 4])
    }

    // MARK: Rejections

    @Test func rejectsEmptyForeignAndOtherVersions() {
        #expect(throws: WireError.empty) { try WireMessage(datagram: []) }
        #expect(throws: WireError.notPadphone(0x50)) { try WireMessage(datagram: [0x50, 0x03]) }
        #expect(throws: WireError.unsupportedVersion(2)) { try WireMessage(datagram: [0xB2, 0x03]) }
        #expect(throws: WireError.unsupportedVersion(0)) { try WireMessage(datagram: [0xB0, 0x03]) }
        #expect(throws: WireError.unknownType(0x7F)) { try WireMessage(datagram: [0xB1, 0x7F]) }
        #expect(throws: WireError.truncated) { try WireMessage(datagram: [0xB1]) }
    }

    @Test(arguments: messages.filter { $0 != .bye })
    func rejectsEveryTruncation(_ message: WireMessage) {
        let d = message.datagram
        for length in 2..<d.count {
            #expect(throws: WireError.self) { try WireMessage(datagram: d.prefix(length)) }
        }
    }

    @Test(arguments: messages)
    func rejectsTrailingBytes(_ message: WireMessage) {
        #expect(throws: WireError.trailingBytes(1)) { try WireMessage(datagram: message.datagram + [0]) }
    }

    @Test func rejectsOutOfRangeFields() {
        var unknownButton = WireMessage.input(.init(sequence: 1, buttons: [], leftStick: .center, rightStick: .center, motion: [])).datagram
        unknownButton[8] = 0x04   // bit 18
        #expect(throws: WireError.self) { try WireMessage(datagram: unknownButton) }

        var minAxis = WireMessage.input(.init(sequence: 1, buttons: [], leftStick: .center, rightStick: .center, motion: [])).datagram
        minAxis[10] = 0x00; minAxis[11] = 0x80
        #expect(throws: WireError.self) { try WireMessage(datagram: minAxis) }

        var fourSamples = WireMessage.input(.init(sequence: 1, buttons: [], leftStick: .center, rightStick: .center, motion: [])).datagram
        fourSamples[fourSamples.count - 1] = 4
        #expect(throws: WireError.self) { try WireMessage(datagram: fourSamples + [UInt8](repeating: 0, count: 128)) }

        var nan = WireMessage.input(.init(sequence: 1, buttons: [], leftStick: .center, rightStick: .center, motion: [Self.sample])).datagram
        nan.replaceSubrange(27..<31, with: withUnsafeBytes(of: Float.nan.bitPattern.littleEndian, Array.init))
        #expect(throws: WireError.self) { try WireMessage(datagram: nan) }

        #expect(throws: WireError.self) { try WireMessage(datagram: [0xB1, 0x10, 3, 1, 0]) }   // welcome status 3
        #expect(throws: WireError.self) { try WireMessage(datagram: [0xB1, 0x12, 9]) }         // player 9
        #expect(throws: WireError.self) { try WireMessage(datagram: [0xB1, 0x01] + [UInt8](repeating: 1, count: 16) + [65] + [UInt8](repeating: 0x41, count: 65)) }
        #expect(throws: WireError.self) { try WireMessage(datagram: [0xB1, 0x01] + [UInt8](repeating: 1, count: 16) + [1, 0xFF]) }   // not UTF-8

        var negativeRumble = WireMessage.rumble(Self.rumble).datagram
        negativeRumble.replaceSubrange(6..<10, with: withUnsafeBytes(of: Float(-0.5).bitPattern.littleEndian, Array.init))
        #expect(throws: WireError.self) { try WireMessage(datagram: negativeRumble) }
    }

    @Test func imuSampleBecomesDegreesPerSecond() {
        let motion = IMUSample(timestamp: 0, acceleration: [0, 0, 1], rotationRate: [.pi, 0, -.pi / 2]).motion
        #expect(motion.acceleration == [0, 0, 1])
        #expect(abs(motion.rotationRate.x - 180) < 1e-4)
        #expect(abs(motion.rotationRate.z + 90) < 1e-4)
    }
}
