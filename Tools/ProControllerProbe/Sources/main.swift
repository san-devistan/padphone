// pro-probe: reads the virtual Pro Controller the way NX2Apple's engine (nxnative) does, without NX2Apple.
//
//   swift run --package-path Tools/ProControllerProbe pro-probe [all|info|gc|hid] [--seconds N]   (every Pro Controller found)
//
// info  IORegistry properties, nxnative's descriptor check (pad_hid.h:42-46) and its GameController hint (pad_hid_mac.h:403-414)
// gc    GameController's controllers: category, vendorName, profiles, motion; then live input for N seconds
// hid   nxnative's raw-HID handshake (pad_hid_mac.h:203-240, pad_jc1.h:51-63), report 0x30 decoded for N seconds,
//       then rumble as pad_hid_mac.h sends it (49-byte 0x10) and as haptics_apple.m sends it (0x48 then 64-byte 0x10)
//
// Every decoder below is a port of nxnative's C (file:line given), not PadphoneCore's code.

import Foundation
import GameController
import IOKit.hid

setvbuf(stdout, nil, _IOLBF, 0)
let arguments = Array(CommandLine.arguments.dropFirst())
let command = arguments.first { !$0.hasPrefix("--") && Double($0) == nil } ?? "all"
let seconds = arguments.firstIndex(of: "--seconds").flatMap { Double(arguments[$0 + 1]) } ?? 6

func say(_ s: String) { print(String(format: "[%8.3f] ", Date().timeIntervalSince(startDate)) + s) }
let startDate = Date()
func hex<C: Collection>(_ bytes: C) -> String where C.Element == UInt8 { bytes.map { String(format: "%02X", $0) }.joined(separator: " ") }
func runLoop(for interval: Double) { RunLoop.main.run(until: Date().addingTimeInterval(interval)) }

// MARK: - Finding the device (pad_hid_mac.h:378-415, 551-554)

func property(_ d: IOHIDDevice, _ key: String) -> Any? { IOHIDDeviceGetProperty(d, key as CFString) }
func registryID(_ d: IOHIDDevice) -> UInt64 { var id: UInt64 = 0; IORegistryEntryGetRegistryEntryID(IOHIDDeviceGetService(d), &id); return id }

func findProControllers() -> [IOHIDDevice] {
    let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
    IOHIDManagerSetDeviceMatchingMultiple(manager, [   // as nxnative matches (pad_hid_mac.h:551-554)
        [kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop, kIOHIDDeviceUsageKey: kHIDUsage_GD_GamePad],
        [kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop, kIOHIDDeviceUsageKey: kHIDUsage_GD_Joystick],
        [kIOHIDVendorIDKey: 0x057E, kIOHIDProductIDKey: 0x2009],
    ] as CFArray)
    let devices = (IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice>) ?? []
    // One device a registry entry: a Pro Controller meets two of the dictionaries, once each (pad_hid_mac.h:371-373)
    let byEntry = Dictionary(devices.map { (registryID($0), $0) }, uniquingKeysWith: { first, _ in first })
    return byEntry.values.filter { property($0, "GCSyntheticDevice") as? Bool != true && (property($0, "Product") as? String == "Pro Controller" || ninBits($0) & Nin.proto == Nin.proto) }
        .sorted { registryID($0) < registryID($1) }
}

/// pad_hid.h:40-46
enum Nin { static let simple = 1, reply = 2, full = 4, subcommand = 8, rumble = 16, proto = 15 }
func ninBits(_ d: IOHIDDevice) -> Int {
    let elements = (IOHIDDeviceCopyMatchingElements(d, nil, IOOptionBits(kIOHIDOptionsTypeNone)) as? [IOHIDElement]) ?? []
    return elements.reduce(0) { bits, e in
        let id = IOHIDElementGetReportID(e), page = IOHIDElementGetUsagePage(e)
        if IOHIDElementGetType(e) == kIOHIDElementTypeOutput { return bits | (id == 0x01 ? Nin.subcommand : id == 0x10 ? Nin.rumble : 0) }
        return bits | (id == 0x3F && page == 9 ? Nin.simple : id == 0x21 ? Nin.reply : id == 0x30 ? Nin.full : 0)
    }
}

func info(_ d: IOHIDDevice) {
    say("device registry 0x\(String(registryID(d), radix: 16))")
    for key in ["Product", "Manufacturer", "VendorID", "ProductID", "Transport", "HIDVirtualDevice", "GCSyntheticDevice", "SerialNumber",
                "PrimaryUsagePage", "PrimaryUsage", "MaxInputReportSize", "MaxOutputReportSize", "LocationID"] {
        let v = property(d, key)
        let shown = (key == "VendorID" || key == "ProductID") ? (v as? Int).map { String(format: "0x%04X", $0) } ?? "nil" : v.map { "\($0)" } ?? "nil"
        say("  \(key) = \(shown)")
    }
    let nin = ninBits(d)
    say("  nxnative descriptor check (pad_hid.h:42): bits 0x\(String(nin, radix: 16)) -> Nintendo protocol \((nin & Nin.proto) == Nin.proto ? "YES" : "NO"), rumble report \((nin & Nin.rumble) != 0 ? "YES" : "NO")")
    let hint = GCController.supportsHIDDevice(d)
    let virtual = (property(d, "HIDVirtualDevice") as? Bool) == true
    say("  GCController.supportsHIDDevice = \(hint)  (nxnative gc_hint)")
    if !hint {
        say("  nxnative path: read as raw HID at once (hidpad_use)")
    } else {
        say("  nxnative path: \(virtual ? "virtual" : "physical") 057E -> \(virtual ? "waits 2 s for a GCController whose vendorName is \"\(property(d, "Product") ?? "")\"; without one, raw HID" : "read through GameController")")
    }
}

// MARK: - nxnative's protocol, ported

/// jc1_output_report (pad_jc1.h:39-46)
let neutralRumble: [UInt8] = [0x00, 0x01, 0x40, 0x40, 0x00, 0x01, 0x40, 0x40]
func outputReport(counter: UInt8, sub: UInt8, arg: [UInt8], length: Int = 49) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: length)
    out[0] = 0x01; out[1] = counter & 0x0F
    out.replaceSubrange(2..<10, with: neutralRumble)
    out[10] = sub
    out.replaceSubrange(11..<11 + arg.count, with: arg)
    return out
}

/// jc1_handshake_report (pad_jc1.h:51-63): step 0...6; nil past the last
func handshakeReport(step: Int, counter: UInt8) -> (UInt8, [UInt8])? {
    let subs: [UInt8] = [0x02, 0x03, 0x40, 0x48, 0x10, 0x10, 0x10]
    let spi: [(UInt32, UInt8)] = [(0x6020, 0x18), (0x603D, 0x12), (0x8010, 0x16)]
    guard (0..<subs.count).contains(step) else { return nil }
    var arg: [UInt8] = []
    if step == 1 { arg = [0x30] } else if step == 2 || step == 3 { arg = [1] } else if step >= 4 {
        let (a, n) = spi[step - 4]
        arg = [UInt8(a & 0xFF), UInt8(a >> 8 & 0xFF), UInt8(a >> 16 & 0xFF), UInt8(a >> 24), n]
    }
    return (subs[step], outputReport(counter: counter, sub: subs[step], arg: arg))
}

/// jc1_reply_sub (pad_jc1.h:65)
func replySub(_ r: [UInt8]) -> Int { r.count >= 15 && r[0] == 0x21 && r[13] & 0x80 != 0 ? Int(r[14]) : -1 }
func s16(_ r: [UInt8], _ i: Int) -> Int16 { Int16(bitPattern: UInt16(r[i]) | UInt16(r[i + 1]) << 8) }

/// jc1_cal, jc1_parse_cal (pad_jc1.h:75-100)
struct ImuCal {
    var accelScale: [Float] = [1 / 4096, 1 / 4096, 1 / 4096], gyroScale: [Float] = [0.061, 0.061, 0.061], gyroOrigin: [Float] = [0, 0, 0], have = false
    mutating func parse(_ r: [UInt8]) -> Bool {
        guard r.count >= 20 + 0x18, r[0] == 0x21, r[13] == 0x90, r[14] == 0x10 else { return false }
        let address = UInt32(r[15]) | UInt32(r[16]) << 8 | UInt32(r[17]) << 16 | UInt32(r[18]) << 24
        guard address == 0x6020, r[19] >= 0x18 else { return false }
        for i in 0..<3 {
            let accelOrigin = Float(s16(r, 20 + 2 * i)), accelCoeff = Float(s16(r, 26 + 2 * i))
            let origin = Float(s16(r, 32 + 2 * i)), gyroCoeff = Float(s16(r, 38 + 2 * i))
            if abs(accelCoeff - accelOrigin) > 1 { accelScale[i] = 4 / (accelCoeff - accelOrigin) }
            let denom = gyroCoeff - origin
            if abs(denom) > 1 { let a = 816 / denom, s = 936 / denom; gyroScale[i] = abs(a - 0.061) <= abs(s - 0.061) ? a : s }
            gyroOrigin[i] = origin
        }
        have = true
        return true
    }
}

/// pad_pro (pad_pro.h:13-89)
struct ProSticks {
    var seen = false, cal = [0, 0], rest = [0, 0, 0, 0], reach = [[Int]](repeating: [0, 0], count: 4)

    /// pad_pro_spi_reply (pad_pro.h:42-58): the sticks it set, as bits
    mutating func spiReply(_ r: [UInt8]) -> Int {
        guard r.count >= 20, r[0] == 0x21, r[13] & 0x80 != 0, r[14] == 0x10 else { return 0 }
        let addr = UInt32(r[15]) | UInt32(r[16]) << 8 | UInt32(r[17]) << 16 | UInt32(r[18]) << 24, n = Int(r[19])
        guard r.count >= 20 + n else { return 0 }
        let d = Array(r[20...]).map(Int.init)
        var set = 0
        for stick in 0..<2 {
            var at: Int?, kind = 0
            if addr == 0x8010, n >= 22, d[11 * stick] == 0xB2, d[11 * stick + 1] == 0xA1 { at = 11 * stick + 2; kind = 2 }
            if addr == 0x603D, n >= 18, cal[stick] < 2 { at = 9 * stick; kind = 1 }
            guard let at else { continue }
            var v = [Int](repeating: 0, count: 6)
            for i in 0..<3 { v[2 * i] = (d[at + 3 * i + 1] << 8 & 0xF00) | d[at + 3 * i]; v[2 * i + 1] = d[at + 3 * i + 2] << 4 | d[at + 3 * i + 1] >> 4 }
            let o = stick == 1 ? [0, 1, 2] : [1, 2, 0]
            let c = [v[2 * o[0]], v[2 * o[0] + 1], v[2 * o[1]], v[2 * o[1] + 1], v[2 * o[2]], v[2 * o[2] + 1]]
            let sane = (0..<2).allSatisfy { a in abs(c[a] - 2048) <= 500 && (1...2).allSatisfy { k in (400...2048).contains(c[2 * k + a]) } }
            guard sane else { continue }
            for a in 0..<2 { rest[2 * stick + a] = c[a]; reach[2 * stick + a] = [c[2 + a], c[4 + a]] }
            cal[stick] = kind; set |= 1 << stick
        }
        if set != 0 { seen = true }
        return set
    }

    mutating func axis(_ a: Int, _ raw: Int) -> Int {
        let v = raw - rest[a], mag = abs(v), side = v > 0 ? 1 : 0
        if mag > reach[a][side] && cal[a / 2] == 0 { reach[a][side] = mag }
        let r = reach[a][side], dead = r * 7 / 100
        if mag <= dead { return 0 }
        let out = min((mag - dead) * 32767 / (r - dead), 32767)
        return v < 0 ? -out : out
    }

    /// pad_pro_decode (pad_pro.h:79-89)
    mutating func decode(_ r: [UInt8]) -> (buttons: [String], sticks: [Int])? {
        guard r.count >= 12, r[0] == 0x30 else { return nil }
        let raw = [Int(r[6]) | (Int(r[7]) & 0x0F) << 8, Int(r[7]) >> 4 | Int(r[8]) << 4, Int(r[9]) | (Int(r[10]) & 0x0F) << 8, Int(r[10]) >> 4 | Int(r[11]) << 4]
        if !seen { seen = true; for a in 0..<4 { rest[a] = abs(raw[a] - 2048) <= 500 ? raw[a] : 2048; reach[a] = [1200, 1200] } }
        let map: [(Int, UInt8, String)] = [(3, 0x01, "Y"), (3, 0x02, "X"), (3, 0x04, "B"), (3, 0x08, "A"), (3, 0x40, "R"), (3, 0x80, "ZR"),
                                           (4, 0x01, "-"), (4, 0x02, "+"), (4, 0x04, "RS"), (4, 0x08, "LS"), (4, 0x10, "Home"), (4, 0x20, "Capture"),
                                           (5, 0x01, "Down"), (5, 0x02, "Up"), (5, 0x04, "Right"), (5, 0x08, "Left"), (5, 0x40, "L"), (5, 0x80, "ZL")]
        return (map.filter { r[$0.0] & $0.1 != 0 }.map(\.2), (0..<4).map { axis($0, raw[$0]) })
    }
}

/// jc1_input's scaling and frame for a Pro Controller, read with the left Joy-Con's axes (pad_jc1.h:154-199, pad_hid_mac.h:249).
/// Left out: its learned rest offset and sample clock, which only refine a correct reading.
func motionSamples(_ r: [UInt8], _ cal: ImuCal) -> [(acc: [Float], rot: [Float])]? {
    guard r.count >= 49, r[0] == 0x30 else { return nil }
    let v = (0..<3).map { k in (0..<6).map { Float(s16(r, 13 + 12 * k + 2 * $0)) } }
    guard v.joined().contains(where: { $0 != 0 }) else { return [] }   // all zero: the sensor is off
    let deg = Float.pi / 180
    return v.map { s in
        let ax = s[0] * cal.accelScale[0], ay = s[1] * cal.accelScale[1], az = s[2] * cal.accelScale[2]
        let gx = (s[3] - cal.gyroOrigin[0]) * cal.gyroScale[0], gy = (s[4] - cal.gyroOrigin[1]) * cal.gyroScale[1], gz = (s[5] - cal.gyroOrigin[2]) * cal.gyroScale[2]
        return ([ay, -ax, -az], [-gy * deg, gx * deg, gz * deg])
    }
}

/// pro_motion_decode (motion_pro.h:33-53): nxnative's passive reader, used when GameController lists the pad.
/// Fixed scales, no calibration; rest learning left out as above.
func passiveMotionSamples(_ r: [UInt8]) -> [(acc: [Float], rot: [Float])]? {
    guard r.count >= 49, r[0] == 0x30 else { return nil }
    let v = (0..<3).map { k in (0..<6).map { Float(s16(r, 13 + 12 * k + 2 * $0)) } }
    guard v.joined().contains(where: { $0 != 0 }) else { return [] }
    let g: Float = 1 / 4096, rad: Float = 0.070 * .pi / 180
    return v.map { s in ([s[1] * g, -s[0] * g, -s[2] * g], [-s[4] * rad, s[3] * rad, s[5] * rad]) }
}

/// jc1_rumble_encode (pad_jc1.h:307-328)
func rumbleEncode(lowHz: Float, lowAmp: Float, highHz: Float, highAmp: Float) -> [UInt8] {
    func freq(_ hz: Float, _ lo: Int, _ hi: Int) -> Int { min(max(Int(lrintf(32 * log2f(hz / 10))), lo), hi) }
    func ampOf(_ e: Int) -> Float { e <= 0 ? 0 : e < 16 ? exp2f(Float(e) / 4) / 120 : e < 32 ? exp2f(Float(e) / 16) / 17 : exp2f(Float(e) / 32) / 8.7 }
    func amp(_ a: Float) -> Int {
        guard a >= ampOf(1) * 0.70710678 else { return 0 }
        var lo = 1, hi = 100
        while lo < hi { let mid = (lo + hi + 1) / 2; if ampOf(mid) <= a { lo = mid } else { hi = mid - 1 } }
        return lo < 100 && a * a > ampOf(lo) * ampOf(lo + 1) ? lo + 1 : lo
    }
    let hf = (freq(highHz, 0x61, 0xDF) - 0x60) * 4, lf = freq(lowHz, 0x41, 0xBF) - 0x40, eh = amp(highAmp), el = amp(lowAmp)
    return [UInt8(hf & 0xFF), UInt8(2 * eh + (hf >> 8)), UInt8(lf | (el & 1) << 7), UInt8((el >> 1) + 0x40)]
}

// MARK: - Raw HID session (pad_hid_mac.h)

final class HidSession {
    let device: IOHIDDevice, label: String
    let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 512)
    let out = DispatchQueue(label: "probe.out")   // as g_hidpad_out: output reports in order, off the run loop
    var counter: UInt8 = 0
    var asks = 0, answered = 0, talks = false, steps = 0, full = false, joined = false, lights: UInt8?
    var imu = ImuCal(), sticks = ProSticks()
    // What the decode saw
    var reports: [UInt8: Int] = [:], fullReports = 0, firstFull: Date?, lastTimer: UInt8?, repeatedTimers = 0
    var presses = 0, held = false, stickMin = [Int.max, Int.max, Int.max, Int.max], stickMax = [Int.min, Int.min, Int.min, Int.min]
    var gyroZMin = Float.infinity, gyroZMax = -Float.infinity, accSum: [Float] = [0, 0, 0], motionSamplesSeen = 0, zeroImuReports = 0
    var passiveZMin = Float.infinity, passiveZMax = -Float.infinity, passiveAccSum: [Float] = [0, 0, 0]
    var lastPrint = Date.distantPast, writeFailures: [String] = []

    init(_ device: IOHIDDevice, label: String) { self.device = device; self.label = label }
    func log(_ s: String) { say("[\(label)] " + s) }

    func open() -> Bool {
        let r = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone))
        guard r == kIOReturnSuccess else { log("IOHIDDeviceOpen failed: 0x\(String(UInt32(bitPattern: r), radix: 16))"); return false }
        IOHIDDeviceScheduleWithRunLoop(device, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        IOHIDDeviceRegisterInputReportCallback(device, buffer, 512, { ctx, result, _, type, _, report, length in
            guard result == kIOReturnSuccess, type == kIOHIDReportTypeInput, length > 0 else { return }
            Unmanaged<HidSession>.fromOpaque(ctx!).takeUnretainedValue().handle(Array(UnsafeBufferPointer(start: report, count: length)))
        }, Unmanaged.passUnretained(self).toOpaque())
        return true
    }

    func write(_ bytes: [UInt8], _ what: String) {
        let device = device
        out.async {
            let t = Date()
            let r = IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, CFIndex(bytes[0]), bytes, bytes.count)
            let ms = Date().timeIntervalSince(t) * 1000
            DispatchQueue.main.async {
                if r != kIOReturnSuccess { self.writeFailures.append("\(what): 0x\(String(UInt32(bitPattern: r), radix: 16))"); self.log("  SetReport \(what) FAILED 0x\(String(UInt32(bitPattern: r), radix: 16))") }
                else if ms > 20 { self.log(String(format: "  SetReport %@ took %.1f ms", what, ms)) }
            }
        }
    }

    func send(sub: UInt8, arg: [UInt8]) {
        write(outputReport(counter: counter, sub: sub, arg: arg), String(format: "sub 0x%02X", sub)); counter &+= 1
    }

    /// hidpad_nin_ask (pad_hid_mac.h:214-225)
    func ask(tries: Int = 1) {
        asks += 1; steps = 0
        let ask = asks
        let (_, report) = handshakeReport(step: 0, counter: counter)!; counter &+= 1
        log("-> device info (subcommand 0x02), try \(tries)")
        write(report, "device info")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            guard self.answered < ask, self.asks == ask else { return }
            if tries < 3 { self.ask(tries: tries + 1); return }
            self.log("FAIL: no answer to device info after 3 tries (nxnative would read report 0x3F only, no motion or rumble)")
        }
    }

    /// hidpad_nin_step (pad_hid_mac.h:203-212): steps 1...6 every 60 ms, then the lights
    func step() {
        guard steps > 0 else { return }
        let index = 8 - steps; steps -= 1
        if let (sub, report) = handshakeReport(step: index, counter: counter) {
            counter &+= 1
            log(String(format: "-> subcommand 0x%02X %@", sub, hex(report[11..<16])))
            write(report, String(format: "sub 0x%02X", sub))
        } else {
            setLights(joined ? 0x01 : 0xF0)   // jc1_led_pattern: player 1 once joined, else all four flashing (pad_hid_mac.h:206)
        }
        if steps > 0 { DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { self.step() }; return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            if !self.full { self.log("FAIL: answers subcommands but no report 0x30 within 1 s of the handshake") }
        }
    }

    func setLights(_ pattern: UInt8) {
        guard lights != pattern else { return }
        lights = pattern
        log(String(format: "-> player lights 0x%02X", pattern))
        send(sub: 0x30, arg: [pattern])
    }

    func handle(_ r: [UInt8]) {
        reports[r[0], default: 0] += 1
        switch r[0] {
        case 0x21: reply(r)
        case 0x30:
            if !full && r.count >= 49 { full = true; firstFull = Date(); log("<- first report 0x30 (\(r.count) bytes): in full mode") }
            if full { decode(r) }
        case 0x3F: if full { log("<- report 0x3F while in full mode (nxnative re-handshakes)") }
        default: break
        }
    }

    /// hidpad_nin_reply (pad_hid_mac.h:226-240)
    func reply(_ r: [UInt8]) {
        let sub = replySub(r)
        log(String(format: "<- 0x21 ack 0x%02X sub 0x%02X data %@", r[13], r[14], hex(r[15..<min(r.count, 27)])))
        if sub == 0x02 {
            answered = asks
            let type = r[17]
            log(String(format: "   device info: firmware %d.%02X, type %d (%@), MAC %@", r[15], r[16], type, type == 3 ? "Pro Controller" : "other", hex(r[19..<25])))
            if !talks { talks = true; steps = 7; DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { self.step() } }
            return
        }
        if imu.parse(r) {
            log(String(format: "   IMU factory calibration: accel scale %.6f g/count, gyro scale %.5f deg/s/count, gyro origin %.0f %.0f %.0f",
                       imu.accelScale[0], imu.gyroScale[0], imu.gyroOrigin[0], imu.gyroOrigin[1], imu.gyroOrigin[2]))
            return
        }
        let set = sticks.spiReply(r)
        for k in 0..<2 where set >> k & 1 == 1 {
            log("   \(k == 1 ? "right" : "left") stick \(sticks.cal[k] == 2 ? "user" : "factory") calibration: rest \(sticks.rest[2 * k]) \(sticks.rest[2 * k + 1]), reach \(sticks.reach[2 * k]) \(sticks.reach[2 * k + 1])")
        }
        if r[14] == 0x10 && set == 0 && !(r[15] == 0x20 && r[16] == 0x60) { log("   SPI read with no calibration nxnative uses (as expected for 0x8010 without user calibration)") }
    }

    func decode(_ r: [UInt8]) {
        fullReports += 1
        if let last = lastTimer, last == r[1] { repeatedTimers += 1 }
        lastTimer = r[1]
        guard let (buttons, st) = sticks.decode(r) else { return }
        let pressed = buttons.contains("ZL") || buttons.contains("L")   // the test patterns' buttons
        if pressed && !held {   // joins as player 1 at its first press (front_mac.m:667); lights wait for the handshake's end (pad_hid_mac.h:168)
            presses += 1; joined = true
            if steps == 0 { setLights(0x01) }
        }
        held = pressed
        for i in 0..<4 { stickMin[i] = min(stickMin[i], st[i]); stickMax[i] = max(stickMax[i], st[i]) }
        for s in passiveMotionSamples(r) ?? [] {
            passiveZMin = min(passiveZMin, s.rot[2]); passiveZMax = max(passiveZMax, s.rot[2])
            for i in 0..<3 { passiveAccSum[i] += s.acc[i] }
        }
        guard let samples = motionSamples(r, imu) else { return }
        if samples.isEmpty { zeroImuReports += 1 }
        for s in samples {
            motionSamplesSeen += 1
            gyroZMin = min(gyroZMin, s.rot[2]); gyroZMax = max(gyroZMax, s.rot[2])
            for i in 0..<3 { accSum[i] += s.acc[i] }
        }
        if Date().timeIntervalSince(lastPrint) >= 0.25, let s = samples.last {
            lastPrint = Date()
            log(String(format: "   0x30 t=%3d buttons [%@] L(%6d,%6d) R(%6d,%6d) acc(%.2f %.2f %.2f) g rot(%.2f %.2f %.2f) rad/s",
                       r[1], buttons.joined(separator: " "), st[0], st[1], st[2], st[3], s.acc[0], s.acc[1], s.acc[2], s.rot[0], s.rot[1], s.rot[2]))
        }
    }

    func summary() {
        let span = firstFull.map { Date().timeIntervalSince($0) } ?? 0
        log("SUMMARY raw HID")
        log("  input reports by id: " + reports.sorted { $0.key < $1.key }.map { String(format: "0x%02X: %d", $0.key, $0.value) }.joined(separator: ", "))
        log(String(format: "  0x30: %d reports in %.1f s = %.1f Hz; repeated timer bytes: %d; all-zero IMU blocks: %d", fullReports, span, span > 0 ? Double(fullReports) / span : 0, repeatedTimers, zeroImuReports))
        log("  ZL/L presses seen: \(presses); left stick x \(stickMin[0])...\(stickMax[0]), y \(stickMin[1])...\(stickMax[1]); right stick x \(stickMin[2])...\(stickMax[2]), y \(stickMin[3])...\(stickMax[3]) (of ±32767)")
        let n = Float(max(motionSamplesSeen, 1))
        log(String(format: "  raw-HID reader (pad_jc1.h): gyro z %.1f...%.1f deg/s; mean gravity (%.3f %.3f %.3f) g over %d samples", gyroZMin * 180 / .pi, gyroZMax * 180 / .pi, accSum[0] / n, accSum[1] / n, accSum[2] / n, motionSamplesSeen))
        log(String(format: "  passive reader (motion_pro.h): gyro z %.1f...%.1f deg/s; mean acc (%.3f %.3f %.3f) g", passiveZMin * 180 / .pi, passiveZMax * 180 / .pi, passiveAccSum[0] / n, passiveAccSum[1] / n, passiveAccSum[2] / n))
        log("  output report failures: \(writeFailures.isEmpty ? "none" : writeFailures.joined(separator: "; "))")
    }

    /// hidpad_rumble_tick (pad_hid_mac.h:184-195): a 49-byte report 0x10 every 15 ms while it buzzes, then three of silence
    func rumbleRawPath(left: [UInt8], right: [UInt8], reports n: Int) {
        log("-> raw-HID rumble: \(n) x 0x10 [\(hex(left)) | \(hex(right))] every 15 ms, then 3 silent (49 bytes)")
        for i in 0..<(n + 3) {
            let on = i < n
            var r = [UInt8](repeating: 0, count: 49)
            r[0] = 0x10; r[1] = counter & 0x0F; counter &+= 1
            r.replaceSubrange(2..<10, with: on ? left + right : neutralRumble)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.015 * Double(i)) { self.write(r, "rumble 0x10/49") }
        }
    }

    /// pro_route and pro_send (haptics_apple.m:555-575, 336-344): subcommand 0x48 then 0x10 reports, 64 bytes off Bluetooth
    func rumbleGameControllerPath(left: [UInt8], right: [UInt8], reports n: Int) {
        let length = (property(device, "Transport") as? String) == "Bluetooth" ? 49 : 64
        log("-> GameController-path rumble: subcommand 0x48 in \(length) bytes, then \(n) x 0x10 [\(hex(left)) | \(hex(right))], then neutral")
        write(outputReport(counter: 0, sub: 0x48, arg: [1], length: length), "sub 0x48/\(length)")
        for i in 0...n {
            var r = [UInt8](repeating: 0, count: length)
            r[0] = 0x10; r[1] = UInt8(i + 1) & 0x0F
            r.replaceSubrange(2..<10, with: i < n ? left + right : neutralRumble)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.03 * Double(i + 1)) { self.write(r, "rumble 0x10/\(length)") }
        }
    }
}

// MARK: - GameController

final class GameControllerWatch {
    var lastPrint: [ObjectIdentifier: Date] = [:]

    func start() {
        GCController.shouldMonitorBackgroundEvents = true
        NotificationCenter.default.addObserver(forName: .GCControllerDidConnect, object: nil, queue: .main) { n in
            if let c = n.object as? GCController { say("GC connected: \(c.vendorName ?? "nil") (\(c.productCategory))") }
        }
        NotificationCenter.default.addObserver(forName: .GCControllerDidDisconnect, object: nil, queue: .main) { n in
            if let c = n.object as? GCController { say("GC disconnected: \(c.vendorName ?? "nil")") }
        }
    }

    func list() {
        let controllers = GCController.controllers()
        say("GCController.controllers(): \(controllers.count)")
        for c in controllers {
            say("  vendorName \(c.vendorName ?? "nil"), productCategory \(c.productCategory), extendedGamepad \(c.extendedGamepad != nil ? "yes" : "no"), attachedToDevice \(c.isAttachedToDevice)")
            if let m = c.motion {
                say("    motion: yes, rotationRate \(m.hasRotationRate), attitude \(m.hasAttitude), gravity+userAccel \(m.hasGravityAndUserAcceleration), requires activation \(m.sensorsRequireManualActivation)")
            } else {
                say("    motion: no")
            }
            say("    haptics localities: \(c.haptics.map { $0.supportedLocalities.map(\.rawValue).sorted().joined(separator: ", ") } ?? "none"), battery \(c.battery.map { "\($0.batteryLevel)" } ?? "none")")
            say("    nxnative: hidpad_gc_listed(\"Pro Controller\") \(c.extendedGamepad != nil && c.vendorName == "Pro Controller"), Pro category match \(c.productCategory == "Switch Pro Controller")")
        }
    }

    func watchInput() {
        for (index, c) in GCController.controllers().enumerated() {
            let id = ObjectIdentifier(c), name = "\(c.vendorName ?? "?") #\(index + 1)"
            c.extendedGamepad?.valueChangedHandler = { pad, element in
                for (button, label) in [(pad.leftTrigger, "ZL"), (pad.leftShoulder, "L")] where element == button { say("  GC \(name) \(label) \(button.isPressed ? "down" : "up")"); return }
                if Date().timeIntervalSince(self.lastPrint[id] ?? .distantPast) < 0.5 { return }
                self.lastPrint[id] = Date()
                say(String(format: "  GC %@ left stick (%.2f, %.2f) right (%.2f, %.2f)", name, pad.leftThumbstick.xAxis.value, pad.leftThumbstick.yAxis.value,
                           pad.rightThumbstick.xAxis.value, pad.rightThumbstick.yAxis.value))
            }
            if let m = c.motion {
                if m.sensorsRequireManualActivation { m.sensorsActive = true }
                var last = Date.distantPast
                m.valueChangedHandler = { m in
                    if Date().timeIntervalSince(last) < 0.5 { return }
                    last = Date()
                    say(String(format: "  GC %@ rotationRate (%.2f %.2f %.2f) rad/s gravity (%.2f %.2f %.2f)", name, m.rotationRate.x, m.rotationRate.y, m.rotationRate.z,
                               m.gravity.x, m.gravity.y, m.gravity.z))
                }
            }
        }
    }
}

// MARK: - Main

let devices = findProControllers()
say("Pro Controller HID devices (non-synthetic, named Pro Controller or with Nintendo's descriptor): \(devices.count)")
guard !devices.isEmpty else {
    say("FAIL: no Pro Controller HID device; is Padphone running with a test controller?")
    exit(1)
}

if command == "all" || command == "info" { devices.forEach(info) }

if command == "all" || command == "gc" {
    let gc = GameControllerWatch()
    gc.start()
    runLoop(for: 2.5)   // nxnative waits 2 s (HIDPAD_GC_WAIT) for GameController to list a virtual pad
    gc.list()
    if command == "gc" { gc.watchInput(); runLoop(for: seconds); gc.list() }
}

if command == "all" || command == "hid" {
    // One session a device, as nxnative keeps one hid_pad a device (pad_hid_mac.h:45-58)
    let sessions = devices.enumerated().map { HidSession($1, label: "pad \($0 + 1) \(property($1, "Product") ?? "?")") }
    guard sessions.allSatisfy({ $0.open() }) else { exit(1) }
    sessions.forEach { $0.ask() }
    runLoop(for: 1.6 + seconds)
    sessions.forEach { $0.summary() }
    for s in sessions {
        s.rumbleRawPath(left: rumbleEncode(lowHz: 160, lowAmp: 0.5, highHz: 320, highAmp: 0.5), right: rumbleEncode(lowHz: 100, lowAmp: 0.8, highHz: 600, highAmp: 0.3), reports: 20)
        runLoop(for: 0.8)
        s.rumbleGameControllerPath(left: rumbleEncode(lowHz: 200, lowAmp: 0.25, highHz: 400, highAmp: 0.25), right: rumbleEncode(lowHz: 80, lowAmp: 1, highHz: 1000, highAmp: 0), reports: 10)
        runLoop(for: 0.8)
    }
    say("rumble sent; Padphone logs what it decoded: log show --last 2m --predicate 'subsystem == \"com.leocombaret.padphone\"' | grep rumble")
    for s in sessions { s.log("output report failures: \(s.writeFailures.isEmpty ? "none" : s.writeFailures.joined(separator: "; "))") }
}
