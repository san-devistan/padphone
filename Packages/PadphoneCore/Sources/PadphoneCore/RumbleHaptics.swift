import Foundation

/// HD rumble on a phone's one actuator: a Core Haptics event's intensity and sharpness, each 0...1.
public struct HapticLevel: Equatable, Sendable {
    public var intensity: Double
    public var sharpness: Double

    public init(intensity: Double, sharpness: Double) {
        self.intensity = intensity
        self.sharpness = sharpness
    }
}

/// What the Taptic Engine plays for one rumble message: the continuous event underneath (nil: muted), and a tap to
/// play on top of it now, if any.
public struct HapticFrame: Equatable, Sendable {
    public var continuous: HapticLevel?
    public var transient: HapticLevel?

    public init(continuous: HapticLevel?, transient: HapticLevel?) {
        self.continuous = continuous
        self.transient = transient
    }

    public static let silent = HapticFrame(continuous: nil, transient: nil)
}

/// HD rumble rendered as crisp iPhone haptics rather than a faint copy of it. A Joy-Con's resonant actuator makes an
/// amplitude of 0.1 plain; a Taptic Engine continuous event at intensity 0.1 is not felt at all, and games mostly send
/// 0.1–0.6 (Smash Bros: 100–500 ms bursts, peaks of 0.6). So:
/// - intensity starts at a floor where any rumble is clearly felt and reaches 1 at a game's usual peak;
/// - sharpness never goes mushy: the low band is heavy, the high band sharp;
/// - a rumble's onset, and a sharp rise in it, add a transient tap, as an impact feels on a DualSense; the continuous
///   event carries it only while it lasts and is muted at silence.
public struct RumbleRenderer: Sendable {
    /// Below this amplitude (after strength) the rumble is silent: fade-out tails a Joy-Con barely moves for, which the
    /// floor would otherwise turn into felt buzzes.
    public static let threshold = 0.05
    /// The intensity of the faintest rumble played, at 100% strength.
    public static let floor = 0.45
    /// The amplitude that plays at full intensity: about the strongest a game sends (Smash Bros peaks at 0.596).
    public static let fullAmplitude = 0.6
    /// Rumble strength is 0...2: below 1 it scales what is played down, above 1 it scales the amplitude up into the curve,
    /// so more of the range plays at full intensity.
    public static let maxStrength = 2.0
    /// A rise this large (in amplitude) from one message to the next taps, as an onset does.
    public static let tapRise = 0.15
    /// Taps at most this often, in seconds: a rumble's messages come every 15 ms.
    public static let tapSpacing = 0.05
    /// The phone mutes when no rumble came for this long: the Mac repeats one that is on every `PhoneSessions.rumbleRepeat`.
    public static let watchdog = 0.3

    /// HD rumble's frequency range, low band's bottom to high band's top (dekuNukem rumble_data_table.md).
    static let lowestHz = 40.9
    static let highestHz = 1252.0
    /// Sharpness ranges: the low band 0.3 (heavy, never mushy) to 0.6, the high band 0.5 to 1.
    static let lowBandSharpness = 0.3...0.6
    static let highBandSharpness = 0.5...1.0

    private var previous = 0.0
    private var lastTap = -Double.infinity

    public init() {}

    /// The frame for one rumble message at `seconds` on a monotonic clock.
    public mutating func render(_ rumble: HDRumble, strength: Double, at seconds: Double) -> HapticFrame {
        guard let (amplitude, level) = Self.level(rumble, strength: strength) else {
            previous = 0
            return .silent
        }
        defer { previous = amplitude }
        guard amplitude - previous >= Self.tapRise || previous == 0, seconds - lastTap >= Self.tapSpacing else {
            return HapticFrame(continuous: level, transient: nil)
        }
        lastTap = seconds
        let tap = HapticLevel(intensity: min(1, level.intensity + 0.2), sharpness: min(1, level.sharpness + 0.3))
        return HapticFrame(continuous: level, transient: tap)
    }

    /// Forget the last rumble: the next one is an onset. For a mute without a silent message (the watchdog, a disconnect).
    public mutating func reset() {
        previous = 0
    }

    /// The amplitude after strength, and the continuous level, for a rumble; nil when it is silent.
    static func level(_ rumble: HDRumble, strength: Double) -> (amplitude: Double, level: HapticLevel)? {
        let gain = min(max(strength, 0), maxStrength)
        let bands = [rumble.left, rumble.right].flatMap {
            [(amplitude: $0.lowAmplitude, sharpness: sharpness($0.lowFrequency, in: lowBandSharpness)),
             (amplitude: $0.highAmplitude, sharpness: sharpness($0.highFrequency, in: highBandSharpness))]
        }
        let amplitude = min((bands.map(\.amplitude).max() ?? 0) * max(gain, 1), 1)
        guard gain > 0, amplitude >= threshold else { return nil }
        // A square root: perceived strength grows fast at first, then flattens.
        let curve = min(1, (amplitude / fullAmplitude).squareRoot())
        let intensity = (floor + (1 - floor) * curve) * min(gain, 1)
        let weight = bands.reduce(0) { $0 + $1.amplitude }
        let sharpness = bands.reduce(0) { $0 + $1.amplitude * $1.sharpness } / weight
        return (amplitude, HapticLevel(intensity: intensity, sharpness: sharpness))
    }

    /// Where `hz` sits in HD rumble's range on a log scale, placed in `range`.
    static func sharpness(_ hz: Double, in range: ClosedRange<Double>) -> Double {
        let t = min(max(log2(hz / lowestHz) / log2(highestHz / lowestHz), 0), 1)
        return range.lowerBound + t * (range.upperBound - range.lowerBound)
    }
}
