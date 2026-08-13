import CoreMedia
import Foundation

/// An exact rational frame rate — 30000/1001, not 29.97.
///
/// Everything on a timeline is an `Int64` frame count at the sequence rate.
/// Floating-point seconds only appear at the boundaries (AVFoundation, UI
/// labels), which is what keeps long edits from drifting.
struct FrameRate: Codable, Hashable {
    var numerator: Int32
    var denominator: Int32

    init(_ numerator: Int32, _ denominator: Int32) {
        precondition(numerator > 0 && denominator > 0, "frame rate must be positive")
        self.numerator = numerator
        self.denominator = denominator
    }

    var fps: Double { Double(numerator) / Double(denominator) }

    /// True for the NTSC rates that need drop-frame timecode to stay in step
    /// with wall clock. Only 29.97 and 59.94 drop; 23.976 conventionally does not.
    var usesDropFrame: Bool {
        denominator == 1001 && (numerator == 30000 || numerator == 60000)
    }

    /// Frames dropped at each minute boundary (2 for 29.97, 4 for 59.94).
    var dropCount: Int64 {
        guard usesDropFrame else { return 0 }
        return numerator == 30000 ? 2 : 4
    }

    /// Nominal integer frames per second, rounded up — 30 for 29.97, 24 for 23.976.
    /// This is the count timecode is expressed in.
    var timecodeBase: Int64 { Int64((fps).rounded()) }

    func time(forFrame frame: Int64) -> CMTime {
        CMTime(value: frame * Int64(denominator), timescale: numerator)
    }

    func frame(forTime time: CMTime) -> Int64 {
        guard time.isValid, time.isNumeric else { return 0 }
        return Int64((time.seconds * fps).rounded())
    }

    func frames(forSeconds seconds: Double) -> Int64 {
        Int64((seconds * fps).rounded())
    }

    func seconds(forFrames frames: Int64) -> Double {
        Double(frames) / fps
    }

    /// Converts a frame index from another rate, preserving wall-clock position.
    func converting(_ frame: Int64, from other: FrameRate) -> Int64 {
        guard other != self else { return frame }
        return Int64((Double(frame) * fps / other.fps).rounded())
    }

    static let fps23_976 = FrameRate(24000, 1001)
    static let fps24     = FrameRate(24, 1)
    static let fps25     = FrameRate(25, 1)
    static let fps29_97  = FrameRate(30000, 1001)
    static let fps30     = FrameRate(30, 1)
    static let fps50     = FrameRate(50, 1)
    static let fps59_94  = FrameRate(60000, 1001)
    static let fps60     = FrameRate(60, 1)

    static let presets: [FrameRate] = [
        .fps23_976, .fps24, .fps25, .fps29_97, .fps30, .fps50, .fps59_94, .fps60
    ]

    var displayName: String {
        switch self {
        case .fps23_976: return "23.976"
        case .fps29_97:  return "29.97"
        case .fps59_94:  return "59.94"
        default:
            let f = fps
            return f == f.rounded() ? String(Int(f)) : String(format: "%.3f", f)
        }
    }
}

/// SMPTE timecode formatting, including drop-frame renumbering.
enum Timecode {
    /// Formats a frame count as `HH:MM:SS:FF` (`;FF` for drop-frame).
    static func string(frames: Int64, rate: FrameRate) -> String {
        let base = max(rate.timecodeBase, 1)
        let negative = frames < 0
        var count = abs(frames)

        if rate.usesDropFrame {
            count = dropFrameRenumber(count, base: base, drop: rate.dropCount)
        }

        let f = count % base
        let totalSeconds = count / base
        let s = totalSeconds % 60
        let m = (totalSeconds / 60) % 60
        let h = totalSeconds / 3600
        let separator = rate.usesDropFrame ? ";" : ":"

        return String(format: "%@%02d:%02d:%02d%@%02d",
                      negative ? "-" : "", h, m, s, separator, f)
    }

    /// Parses `HH:MM:SS:FF`, `MM:SS:FF`, `SS:FF`, or a bare frame count.
    /// Returns nil if any component is non-numeric.
    static func parse(_ text: String, rate: FrameRate) -> Int64? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }

        let negative = trimmed.hasPrefix("-")
        let body = negative ? String(trimmed.dropFirst()) : trimmed
        let parts = body.split(whereSeparator: { $0 == ":" || $0 == ";" }).map(String.init)
        guard parts.count <= 4 else { return nil }

        var values: [Int64] = []
        for part in parts {
            guard let value = Int64(part) else { return nil }
            values.append(value)
        }
        // Right-align into [h, m, s, f].
        while values.count < 4 { values.insert(0, at: 0) }

        let base = max(rate.timecodeBase, 1)
        let (h, m, s, f) = (values[0], values[1], values[2], values[3])
        var count = ((h * 60 + m) * 60 + s) * base + f

        if rate.usesDropFrame {
            count = dropFrameDenumber(h: h, m: m, s: s, f: f, base: base, drop: rate.dropCount)
        }
        return negative ? -count : count
    }

    /// Real frame index -> drop-frame label index.
    ///
    /// Drop-frame skips `drop` labels at the top of every minute except every
    /// tenth, so the label count runs slightly ahead of the real frame count.
    private static func dropFrameRenumber(_ frames: Int64, base: Int64, drop: Int64) -> Int64 {
        let framesPer10Min = base * 60 * 10 - drop * 9
        let framesPerMin = base * 60 - drop

        let tenMinBlocks = frames / framesPer10Min
        var remainder = frames % framesPer10Min

        // The first minute of each 10-minute block drops nothing.
        var dropped = tenMinBlocks * drop * 9
        if remainder >= base * 60 {
            remainder -= base * 60
            let minutes = remainder / framesPerMin
            dropped += drop * (minutes + 1)
        }
        return frames + dropped
    }

    /// Drop-frame label components -> real frame index.
    private static func dropFrameDenumber(h: Int64, m: Int64, s: Int64, f: Int64,
                                          base: Int64, drop: Int64) -> Int64 {
        let totalMinutes = h * 60 + m
        let labelled = ((h * 60 + m) * 60 + s) * base + f
        // Every minute drops, except every tenth.
        let dropped = drop * (totalMinutes - totalMinutes / 10)
        return labelled - dropped
    }
}
