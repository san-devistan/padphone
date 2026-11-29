import Foundation

/// One actuator's HD rumble sample: a high and a low band, each a frequency and an amplitude
/// (dekuNukem rumble_data_table.md; encoded by nxnative's jc1_rumble_encode, pad_jc1.h:302-328).
public struct HDRumbleSample: Equatable, Sendable {
    public var highFrequency: Double   // Hz, 81.7...1252
    public var highAmplitude: Double   // 0...1 (1.0 is code 100; codes up to 127 go past it)
    public var lowFrequency: Double    // Hz, 40.9...626
    public var lowAmplitude: Double

    public static let silent = HDRumbleSample(highFrequency: 320, highAmplitude: 0, lowFrequency: 160, lowAmplitude: 0)

    public init(highFrequency: Double, highAmplitude: Double, lowFrequency: Double, lowAmplitude: Double) {
        self.highFrequency = highFrequency
        self.highAmplitude = highAmplitude
        self.lowFrequency = lowFrequency
        self.lowAmplitude = lowAmplitude
    }

    public var isSilent: Bool { highAmplitude == 0 && lowAmplitude == 0 }

    /// Four bytes: the high frequency's low 8 bits; the high amplitude code times 2 plus the frequency's 9th bit;
    /// the low frequency plus the low amplitude code's lowest bit in bit 7; the rest of the low amplitude code plus 0x40.
    /// Nil for bytes outside that encoding (the low amplitude byte below 0x40).
    public init?(_ b: [UInt8]) {
        guard b.count == 4, b[3] >= 0x40 else { return nil }
        let hf = Int(b[0]) | Int(b[1] & 0x01) << 8
        let highAmp = Int(b[1] >> 1)
        let lowAmp = Int(b[3] - 0x40) << 1 | Int(b[2] >> 7)
        highFrequency = Self.frequency(code: hf / 4 + 0x60)
        highAmplitude = Self.amplitude(code: highAmp)
        lowFrequency = Self.frequency(code: Int(b[2] & 0x7F) + 0x40)
        lowAmplitude = Self.amplitude(code: lowAmp)
    }

    /// Frequency code c is round(32 log2(f / 10 Hz)).
    static func frequency(code: Int) -> Double { 10 * pow(2, Double(code) / 32) }

    /// The table's three log scales (nxnative jc1_amp_of, pad_jc1.h:313).
    static func amplitude(code e: Int) -> Double {
        let x = Double(e)
        switch e {
        case ...0: return 0
        case 1..<16: return pow(2, x / 4) / 120
        case 16..<32: return pow(2, x / 16) / 17
        default: return pow(2, x / 32) / 8.7
        }
    }
}

/// The 8 rumble bytes that output reports 0x01 and 0x10 carry at bytes 2...9: the left actuator, then the right.
public struct HDRumble: Equatable, Sendable {
    public var left: HDRumbleSample
    public var right: HDRumbleSample

    public static let silent = HDRumble(left: .silent, right: .silent)

    public init(left: HDRumbleSample, right: HDRumbleSample) {
        self.left = left
        self.right = right
    }

    public init?(_ bytes: [UInt8]) {
        guard bytes.count == 8,
              let left = HDRumbleSample(Array(bytes[0..<4])),
              let right = HDRumbleSample(Array(bytes[4..<8])) else { return nil }
        self.left = left
        self.right = right
    }

    public var isSilent: Bool { left.isSilent && right.isSilent }
}
