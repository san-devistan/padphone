import Foundation
import Testing
@testable import PadphoneCore

// Reports are read back the way nxnative reads them (dm/host/pad_pro.h, pad_jc1.h, pad_hid.h), ported below,
// so these tests check the encoders against the reader rather than against themselves.

struct ProControllerDescriptorTests {
    @Test func reportSizesMatchTheBluetoothProController() {
        let sizes = DescriptorWalker(ProController.reportDescriptor).bits
        #expect(sizes[.init(output: false, id: 0x21)] == 48 * 8)
        #expect(sizes[.init(output: false, id: 0x30)] == 48 * 8)
        #expect(sizes[.init(output: false, id: 0x3F)] == 11 * 8)
        #expect(sizes[.init(output: true, id: 0x01)] == 48 * 8)
        #expect(sizes[.init(output: true, id: 0x10)] == 48 * 8)
    }

    @Test func declaresNintendosProtocolAsNxnativeTellsIt() {
        // pad_hid.h:42-46: input 0x3F with a button-page element, input 0x21 and 0x30, output 0x01; output 0x10 for rumble.
        let walker = DescriptorWalker(ProController.reportDescriptor)
        #expect(walker.pages[.init(output: false, id: 0x3F)]?.contains(0x09) == true)
        #expect(walker.bits.keys.contains(.init(output: false, id: 0x21)))
        #expect(walker.bits.keys.contains(.init(output: false, id: 0x30)))
        #expect(walker.bits.keys.contains(.init(output: true, id: 0x01)))
        #expect(walker.bits.keys.contains(.init(output: true, id: 0x10)))
    }

    @Test func isOneGamePadApplicationCollection() {
        let d = ProController.reportDescriptor
        #expect(Array(d.prefix(6)) == [0x05, 0x01, 0x09, 0x05, 0xA1, 0x01])
        #expect(DescriptorWalker(d).depth == 0)
    }
}

struct ProControllerReportTests {
    @Test func fullReportCarriesButtonsWhereNxnativeReadsThem() {
        // pad_pro.h:60-69, byte and bit for each button.
        let table: [(ControllerState.Buttons, Int, UInt8)] = [
            (.y, 3, 0x01), (.x, 3, 0x02), (.b, 3, 0x04), (.a, 3, 0x08), (.r, 3, 0x40), (.zr, 3, 0x80),
            (.minus, 4, 0x01), (.plus, 4, 0x02), (.rightStick, 4, 0x04), (.leftStick, 4, 0x08), (.home, 4, 0x10), (.capture, 4, 0x20),
            (.down, 5, 0x01), (.up, 5, 0x02), (.right, 5, 0x04), (.left, 5, 0x08), (.l, 5, 0x40), (.zl, 5, 0x80),
        ]
        for (button, byte, bit) in table {
            let r = ProController.fullReport(state: ControllerState(buttons: button), timer: 0)
            #expect(r[byte] == bit, "\(button)")
            #expect(r[3...5].reduce(0) { $0 + $1.nonzeroBitCount } == 1)
        }
    }

    @Test func fullReportIsFortyNineBytesWithTheTimer() {
        let r = ProController.fullReport(state: ControllerState(), timer: 7)
        #expect(r.count == 49)
        #expect(r[0] == 0x30)
        #expect(r[1] == 7)
    }

    @Test(arguments: [(0.0, 0.0), (1, 1), (-1, -1), (0.5, -0.25), (2, -3)])
    func sticksDecodeThroughTheAdvertisedCalibration(x: Double, y: Double) {
        let state = ControllerState(leftStick: .init(x: x, y: y), rightStick: .init(x: -x, y: y))
        let r = ProController.fullReport(state: state, timer: 0)
        let left = NxStickCalibration(spiReply: spiReply(0x603D, 0x12), right: false)
        let right = NxStickCalibration(spiReply: spiReply(0x603D, 0x12), right: true)
        let raw = nxRawSticks(r)
        let tolerance = 1.0 / Double(ProController.stickReach)
        #expect(abs(left.normalized(raw[0], axis: 0) - min(max(x, -1), 1)) <= tolerance)
        #expect(abs(left.normalized(raw[1], axis: 1) - min(max(y, -1), 1)) <= tolerance)
        #expect(abs(right.normalized(raw[2], axis: 0) - min(max(-x, -1), 1)) <= tolerance)
        #expect(abs(right.normalized(raw[3], axis: 1) - min(max(y, -1), 1)) <= tolerance)
    }

    @Test func motionReadsExactlyInBothNxnativeReaders() {
        let motion = ControllerState.Motion(acceleration: [0.25, -0.5, 1], rotationRate: [100, -250, 1999])
        let r = ProController.fullReport(state: ControllerState(motion: motion), timer: 0)
        let raw = NxImuCalibration(spiReply: spiReply(0x6020, 0x18))
        for sample in 0..<3 {
            let v = (0..<6).map { Double(Int16(bitPattern: UInt16(r[13 + 12 * sample + 2 * $0]) | UInt16(r[14 + 12 * sample + 2 * $0]) << 8)) }
            for axis in 0..<3 {
                // The passive reader, used when GameController lists the pad: fixed 1/4096 g and 0.070 deg/s (motion_pro.h:45)
                #expect(abs(v[axis] / 4096 - motion.acceleration[axis]) < 0.001)
                #expect(abs(v[3 + axis] * 0.070 - motion.rotationRate[axis]) < 0.1)
                // The raw-HID reader, from the advertised calibration (pad_jc1.h:82-100)
                #expect(abs(v[axis] * raw.accelScale - motion.acceleration[axis]) < 0.001)
                #expect(abs(v[3 + axis] * raw.gyroScale - motion.rotationRate[axis]) < 0.1)
            }
        }
    }

    @Test func restingMotionIsNeverAnAllZeroSensorBlock() {
        let r = ProController.fullReport(state: ControllerState(), timer: 0)
        #expect(r[13...].contains { $0 != 0 })
    }

    @Test func simpleReportUsesNintendosButtonNumberingHatAndAxes() {
        let state = ControllerState(buttons: [.b, .capture, .up, .right], leftStick: .init(x: 1, y: 1))
        let r = ProController.simpleReport(state: state)
        #expect(r.count == 12)
        #expect(r[0] == 0x3F)
        #expect(UInt16(r[1]) | UInt16(r[2]) << 8 == 1 << 0 | 1 << 13)   // usage 1 B, usage 14 Capture (pad_hid.h:73-74)
        #expect(r[3] == 1)                                             // up-right
        #expect(UInt16(r[4]) | UInt16(r[5]) << 8 == 0xFFFF)            // x right
        #expect(UInt16(r[6]) | UInt16(r[7]) << 8 == 0x0001)            // HID y grows downward
        #expect(ProController.simpleReport(state: ControllerState())[3] == 8)
    }
}

struct ProControllerResponderTests {
    static let mac: [UInt8] = [0x02, 0x50, 0x41, 0x44, 0x00, 0x01]

    @Test func answersNxnativesWholeHandshake() {
        // pad_jc1.h:51-63, then the player lights (pad_hid_mac.h:206).
        var responder = ProControllerResponder(macAddress: Self.mac)
        let steps: [(UInt8, [UInt8])] = [
            (0x02, []), (0x03, [0x30]), (0x40, [1]), (0x48, [1]),
            (0x10, [0x20, 0x60, 0, 0, 0x18]), (0x10, [0x3D, 0x60, 0, 0, 0x12]), (0x10, [0x10, 0x80, 0, 0, 0x16]),
            (0x30, [0x01]),
        ]
        for (counter, (sub, arg)) in steps.enumerated() {
            let response = responder.respond(to: nxOutputReport(counter: UInt8(counter), sub: sub, arg: arg), state: ControllerState())
            #expect(response.replies.count == 1)
            let reply = response.replies[0]
            #expect(reply.count == 49)
            #expect(nxReplySub(reply) == Int(sub))
            #expect(response.rumble?.isSilent == true)
        }
        #expect(responder.inputMode == .full)
        #expect(responder.imuEnabled)
        #expect(responder.vibrationEnabled)
        #expect(responder.playerLights == 0x01)
    }

    @Test func deviceInfoSaysProControllerWithItsMac() {
        var responder = ProControllerResponder(macAddress: Self.mac)
        let reply = responder.respond(to: nxOutputReport(counter: 0, sub: 0x02, arg: []), state: ControllerState()).replies[0]
        #expect(reply[13] == 0x82)
        #expect(Array(reply[15..<27]) == [0x03, 0x48, 0x03, 0x02] + Self.mac + [0x01, 0x01])
    }

    @Test func spiReadsEchoTheRequestAsNxnativeParsesIt() {
        // pad_jc1.h:83-85: ack exactly 0x90, subcommand 0x10, address at 15, length at 19, data from 20.
        let reply = spiReply(0x6020, 0x18)
        #expect(reply[13] == 0x90)
        #expect(reply[14] == 0x10)
        #expect(Array(reply[15..<20]) == [0x20, 0x60, 0, 0, 0x18])
        #expect(Array(reply[20..<44]) == ProControllerFlash.imuFactoryCalibration)
    }

    @Test func factoryStickCalibrationPassesNxnativesSanityCheck() {
        for right in [false, true] {
            let cal = NxStickCalibration(spiReply: spiReply(0x603D, 0x12), right: right)
            // pad_pro.h:33-39
            #expect(cal.rest.allSatisfy { abs($0 - 2048) <= 500 })
            #expect((cal.below + cal.above).allSatisfy { (400...2048).contains($0) })
            // spi_flash_notes.md: a Pro Controller's reach is at least 0x542 (0x4D5 for x above)
            #expect((cal.below + cal.above).allSatisfy { $0 >= 0x542 })
        }
    }

    @Test func noUserCalibrationIsAdvertised() {
        let sticks = spiReply(0x8010, 0x16)
        #expect(!(sticks[20] == 0xB2 && sticks[21] == 0xA1))
        #expect(!(sticks[31] == 0xB2 && sticks[32] == 0xA1))
        let imu = spiReply(0x8026, 0x1A)
        #expect(!(imu[20] == 0xB2 && imu[21] == 0xA1))
    }

    @Test func colorsAndDeviceTypeAreInFlash() {
        #expect(ProControllerFlash.read(address: 0x6012, length: 1) == [0x03])
        #expect(ProControllerFlash.read(address: 0x6050, length: 6) == [0x32, 0x32, 0x32, 0xFF, 0xFF, 0xFF])
        #expect(ProControllerFlash.read(address: 0x5000, length: 4) == [0xFF, 0xFF, 0xFF, 0xFF])
        #expect(ProControllerFlash.read(address: 0x6000, length: 0x40).count == ProControllerFlash.maxReadLength)
    }

    @Test func inputModeSwitchesTheStreamedReport() {
        var responder = ProControllerResponder(macAddress: Self.mac)
        #expect(responder.streamReport(state: ControllerState())[0] == 0x30)
        _ = responder.respond(to: nxOutputReport(counter: 0, sub: 0x03, arg: [0x3F]), state: ControllerState())
        #expect(responder.streamReport(state: ControllerState())[0] == 0x3F)
        _ = responder.respond(to: nxOutputReport(counter: 1, sub: 0x03, arg: [0x30]), state: ControllerState())
        #expect(responder.streamReport(state: ControllerState())[0] == 0x30)
    }

    @Test func timerNeverRepeatsBetweenConsecutiveReports() {
        var responder = ProControllerResponder(macAddress: Self.mac)
        var last: UInt8?
        for i in 0..<600 {
            let r = i % 7 == 0
                ? responder.respond(to: nxOutputReport(counter: 0, sub: 0x00, arg: []), state: ControllerState()).replies[0]
                : responder.streamReport(state: ControllerState())
            #expect(r[1] != last)
            last = r[1]
        }
    }

    @Test func usbCommandsAnswerAsTheProControllerDoes() {
        var responder = ProControllerResponder(macAddress: Self.mac)
        let status = responder.respond(to: [0x80, 0x01], state: ControllerState()).replies
        #expect(status.count == 1)
        #expect(Array(status[0].prefix(10)) == [0x81, 0x01, 0x00, 0x03] + Self.mac.reversed())
        #expect(responder.respond(to: [0x80, 0x02], state: ControllerState()).replies.first?.prefix(2) == [0x81, 0x02])
        #expect(responder.respond(to: [0x80, 0x03], state: ControllerState()).replies.first?.prefix(2) == [0x81, 0x03])
        #expect(responder.respond(to: [0x80, 0x04], state: ControllerState()).replies.isEmpty)
    }

    @Test func rumbleReportIsDecoded() {
        var responder = ProControllerResponder(macAddress: Self.mac)
        let left = nxRumbleEncode(high: 320, highAmp: 0.5, low: 160, lowAmp: 0.25)
        let right = nxRumbleEncode(high: 1000, highAmp: 1, low: 80, lowAmp: 0)
        let response = responder.respond(to: [0x10, 0x00] + left + right, state: ControllerState())
        #expect(response.request == .rumble)
        #expect(response.replies.isEmpty)
        let rumble = try! #require(response.rumble)
        #expect(abs(rumble.left.highFrequency - 320) < 320 * 0.02)
        #expect(abs(rumble.left.highAmplitude - 0.5) < 0.5 * 0.05)
        #expect(abs(rumble.left.lowFrequency - 160) < 160 * 0.02)
        #expect(abs(rumble.left.lowAmplitude - 0.25) < 0.25 * 0.05)
        #expect(abs(rumble.right.highFrequency - 1000) < 1000 * 0.02)
        #expect(abs(rumble.right.highAmplitude - 1) < 0.05)
        #expect(abs(rumble.right.lowFrequency - 80) < 80 * 0.02)
        #expect(rumble.right.lowAmplitude == 0)
        #expect(!rumble.isSilent)
    }

    @Test func neutralRumbleIsSilentAtTheDefaultFrequencies() {
        let rumble = try! #require(HDRumble([0x00, 0x01, 0x40, 0x40, 0x00, 0x01, 0x40, 0x40]))
        #expect(rumble.isSilent)
        #expect(rumble.left == .silent)
    }

    @Test func undecodableRumbleBytesAreNotGuessed() {
        #expect(HDRumbleSample([0x00, 0x01, 0x40, 0x3F]) == nil)
    }

    @Test func shortAndForeignReportsAreNamed() {
        var responder = ProControllerResponder(macAddress: Self.mac)
        #expect(responder.respond(to: [0x01, 0x00], state: ControllerState()).request == .malformed(length: 2))
        #expect(responder.respond(to: [], state: ControllerState()).request == .malformed(length: 0))
        #expect(responder.respond(to: [0x12, 0x00], state: ControllerState()).request == .unsupported(reportID: 0x12))
    }

    @Test func aSixtyFourByteUsbStyleReportIsAnsweredToo() {
        // haptics_apple.m:563 sends subcommand 0x48 in 64 bytes when the transport is not Bluetooth.
        var responder = ProControllerResponder(macAddress: Self.mac)
        var report = nxOutputReport(counter: 0, sub: 0x48, arg: [1])
        report += [UInt8](repeating: 0, count: 64 - report.count)
        #expect(nxReplySub(responder.respond(to: report, state: ControllerState()).replies[0]) == 0x48)
    }
}

struct ProControllerIdentityTests {
    @Test func genuineIdsAreNintendosWithGameControllersName() {
        #expect(ProControllerIdentity.proController.vendorID == 0x057E)
        #expect(ProControllerIdentity.proController.productID == 0x2009)
        #expect(ProControllerIdentity.proController.productName == "Pro Controller")
    }

    @Test func cloneIsNeitherNintendosVendorNorAnotherOneGameControllerKnows() {
        // nxnative trusts GameController for physical Microsoft, Sony and Nintendo pads (pad_hid_mac.h:297)
        let clone = ProControllerIdentity.clone
        #expect(![0x045E, 0x054C, 0x057E].contains(clone.vendorID))
        #expect(clone.vendorID == 0 && clone.productID == 0)
    }
}

struct TestPatternTests {
    @Test func pressesItsButtonForHalfASecondEveryTwoSeconds() {
        #expect(TestPattern.first.state(at: 0.2).buttons == .zl)
        #expect(TestPattern.first.state(at: 0.7).buttons == [])
        #expect(TestPattern.first.state(at: 2.3).buttons == .zl)
        #expect(TestPattern.second.state(at: 0.2).buttons == .l)
    }

    @Test func neverPressesAButtonThatConfirmsInMenus() {
        let confirming: ControllerState.Buttons = [.a, .b, .x, .y, .plus, .minus, .home, .capture]
        for pattern in [TestPattern.first, .second] {
            for tenth in 0..<100 { #expect(pattern.state(at: Double(tenth) / 10).buttons.isDisjoint(with: confirming)) }
        }
    }

    @Test func circlesItsStickAndSwingsGyroZ() {
        let first = TestPattern.first.state(at: 1.3), second = TestPattern.second.state(at: 1.3)
        #expect(abs(hypot(first.leftStick.x, first.leftStick.y) - TestPattern.circleRadius) < 1e-9)
        #expect(first.rightStick == .center)
        #expect(second.rightStick == first.leftStick)
        #expect(second.leftStick == .center)
        #expect(TestPattern.first.state(at: TestPattern.gyroPeriod / 4).motion.rotationRate.z == TestPattern.gyroAmplitude)
        #expect(first.motion.acceleration == [0, 0, 1])
    }
}

// MARK: - nxnative's reader, ported

/// jc1_output_report (pad_jc1.h:39-46): id, counter, neutral rumble, subcommand, argument; 49 bytes.
func nxOutputReport(counter: UInt8, sub: UInt8, arg: [UInt8]) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: 49)
    out[0] = 0x01
    out[1] = counter & 0x0F
    out.replaceSubrange(2..<10, with: [0x00, 0x01, 0x40, 0x40, 0x00, 0x01, 0x40, 0x40])
    out[10] = sub
    out.replaceSubrange(11..<11 + arg.count, with: arg)
    return out
}

/// jc1_reply_sub (pad_jc1.h:65)
func nxReplySub(_ r: [UInt8]) -> Int { r.count >= 15 && r[0] == 0x21 && r[13] & 0x80 != 0 ? Int(r[14]) : -1 }

func spiReply(_ address: UInt32, _ length: UInt8) -> [UInt8] {
    var responder = ProControllerResponder(macAddress: ProControllerResponderTests.mac)
    let arg = [UInt8(address & 0xFF), UInt8(address >> 8 & 0xFF), UInt8(address >> 16 & 0xFF), UInt8(address >> 24), length]
    return responder.respond(to: nxOutputReport(counter: 0, sub: 0x10, arg: arg), state: ControllerState()).replies[0]
}

/// pad_pro_decode's raw values (pad_pro.h:81)
func nxRawSticks(_ r: [UInt8]) -> [Int] {
    let b = r.map(Int.init)
    return [b[6] | (b[7] & 0x0F) << 8, b[7] >> 4 | b[8] << 4, b[9] | (b[10] & 0x0F) << 8, b[10] >> 4 | b[11] << 4]
}

/// pad_pro_cal_decode (pad_pro.h:26-32) from a reply to the 0x603D read
struct NxStickCalibration {
    var rest: [Int], below: [Int], above: [Int]

    init(spiReply r: [UInt8], right: Bool) {
        let d = Array(r[20 + (right ? 9 : 0)..<29 + (right ? 9 : 0)]).map(Int.init)
        var v = [Int](repeating: 0, count: 6)
        for i in 0..<3 {
            v[2 * i] = (d[3 * i + 1] << 8 & 0xF00) | d[3 * i]
            v[2 * i + 1] = d[3 * i + 2] << 4 | d[3 * i + 1] >> 4
        }
        let order = right ? [0, 1, 2] : [1, 2, 0]   // where rest, below and above sit
        rest = [v[2 * order[0]], v[2 * order[0] + 1]]
        below = [v[2 * order[1]], v[2 * order[1] + 1]]
        above = [v[2 * order[2]], v[2 * order[2] + 1]]
    }

    func normalized(_ raw: Int, axis: Int) -> Double {
        let v = raw - rest[axis]
        return Double(v) / Double(v < 0 ? below[axis] : above[axis])
    }
}

/// jc1_parse_cal (pad_jc1.h:82-100) from a reply to the 0x6020 read
struct NxImuCalibration {
    var accelScale: Double, gyroScale: Double

    init(spiReply r: [UInt8]) {
        func s16(_ i: Int) -> Double { Double(Int16(bitPattern: UInt16(r[20 + i]) | UInt16(r[21 + i]) << 8)) }
        accelScale = 4 / (s16(6) - s16(0))
        let denom = s16(18) - s16(12)
        let accurate = 816 / denom, saturationFree = 936 / denom
        gyroScale = abs(accurate - 0.061) <= abs(saturationFree - 0.061) ? accurate : saturationFree
    }
}

/// jc1_rumble_encode with jc1_freq_code and jc1_amp_code (pad_jc1.h:307-328)
func nxRumbleEncode(high: Double, highAmp: Double, low: Double, lowAmp: Double) -> [UInt8] {
    func freqCode(_ hz: Double, _ lo: Int, _ hi: Int) -> Int { min(max(Int((32 * log2(hz / 10)).rounded()), lo), hi) }
    func ampOf(_ e: Int) -> Double { e <= 0 ? 0 : e < 16 ? pow(2, Double(e) / 4) / 120 : e < 32 ? pow(2, Double(e) / 16) / 17 : pow(2, Double(e) / 32) / 8.7 }
    func ampCode(_ a: Double) -> Int {
        guard a >= ampOf(1) * 0.70710678 else { return 0 }
        var lo = 1, hi = 100
        while lo < hi { let mid = (lo + hi + 1) / 2; if ampOf(mid) <= a { lo = mid } else { hi = mid - 1 } }
        return lo < 100 && a * a > ampOf(lo) * ampOf(lo + 1) ? lo + 1 : lo
    }
    let hf = (freqCode(high, 0x61, 0xDF) - 0x60) * 4, lf = freqCode(low, 0x41, 0xBF) - 0x40
    let eh = ampCode(highAmp), el = ampCode(lowAmp)
    return [UInt8(hf & 0xFF), UInt8(2 * eh + (hf >> 8)), UInt8(lf | (el & 1) << 7), UInt8((el >> 1) + 0x40)]
}

// MARK: - A HID report descriptor walker: bits per report, usage pages per report, collection depth

struct DescriptorWalker {
    struct Report: Hashable { var output: Bool; var id: UInt8 }
    var bits: [Report: Int] = [:]
    var pages: [Report: Set<UInt32>] = [:]
    var depth = 0

    init(_ d: [UInt8]) {
        var i = 0, size = 0, count = 0, id: UInt8 = 0, page: UInt32 = 0
        while i < d.count {
            let prefix = d[i], length = [0, 1, 2, 4][Int(prefix & 0x03)]
            let value = (0..<length).reduce(UInt32(0)) { $0 | UInt32(d[i + 1 + $1]) << (8 * $1) }
            switch prefix & 0xFC {
            case 0x04: page = value                       // Usage Page
            case 0x74: size = Int(value)                  // Report Size
            case 0x94: count = Int(value)                 // Report Count
            case 0x84: id = UInt8(value)                  // Report ID
            case 0xA0: depth += 1                         // Collection
            case 0xC0: depth -= 1                         // End Collection
            case 0x80, 0x90:                              // Input, Output
                let report = Report(output: prefix & 0xFC == 0x90, id: id)
                bits[report, default: 0] += size * count
                pages[report, default: []].insert(page)
            default: break
            }
            i += 1 + length
        }
    }
}
