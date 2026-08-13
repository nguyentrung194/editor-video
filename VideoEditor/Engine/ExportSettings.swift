import AVFoundation
import Foundation

struct ExportSettings {
    enum Codec: String, CaseIterable, Identifiable {
        case h264
        case hevc
        case proRes422
        case proRes4444

        var id: String { rawValue }

        var displayName: String {
            switch self {
            case .h264:       return "H.264"
            case .hevc:       return "HEVC (H.265)"
            case .proRes422:  return "Apple ProRes 422"
            case .proRes4444: return "Apple ProRes 4444"
            }
        }

        var avCodec: AVVideoCodecType {
            switch self {
            case .h264:       return .h264
            case .hevc:       return .hevc
            case .proRes422:  return .proRes422
            case .proRes4444: return .proRes4444
            }
        }

        /// ProRes is constant-quality; a bitrate control would be ignored.
        var usesBitrate: Bool {
            self == .h264 || self == .hevc
        }
    }

    enum Container: String, CaseIterable, Identifiable {
        case quickTime
        case mp4

        var id: String { rawValue }
        var displayName: String { self == .quickTime ? "QuickTime (.mov)" : "MPEG-4 (.mp4)" }
        var fileType: AVFileType { self == .quickTime ? .mov : .mp4 }
        var fileExtension: String { self == .quickTime ? "mov" : "mp4" }
    }

    var codec: Codec = .h264
    var container: Container = .quickTime
    var width: Int = 1920
    var height: Int = 1080
    var frameRate: FrameRate = .fps29_97
    var bitrateMbps: Double = 20
    var includeAudio: Bool = true
    var audioSampleRate: Double = 48_000
    var audioChannels: Int = 2
    /// Nil exports the whole sequence.
    var range: Range<Int64>?

    /// ProRes in an .mp4 container isn't valid; fold that back to QuickTime.
    var normalized: ExportSettings {
        var copy = self
        if (codec == .proRes422 || codec == .proRes4444), container == .mp4 {
            copy.container = .quickTime
        }
        return copy
    }

    static func matching(format: VideoFormat) -> ExportSettings {
        var settings = ExportSettings()
        settings.width = format.width
        settings.height = format.height
        settings.frameRate = format.frameRate
        // A rough 0.1 bits-per-pixel-per-frame target, clamped to something sane.
        let pixels = Double(format.width * format.height) * format.frameRate.fps
        settings.bitrateMbps = min(max(pixels * 0.1 / 1_000_000, 5), 120).rounded()
        return settings
    }

    var videoOutputSettings: [String: Any] {
        var compression: [String: Any] = [
            AVVideoExpectedSourceFrameRateKey: Int(frameRate.fps.rounded()),
        ]
        if codec.usesBitrate {
            compression[AVVideoAverageBitRateKey] = Int(bitrateMbps * 1_000_000)
            compression[AVVideoMaxKeyFrameIntervalKey] = Int(frameRate.fps.rounded()) * 2
        }
        return [
            AVVideoCodecKey: codec.avCodec,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: compression,
        ]
    }

    var audioOutputSettings: [String: Any] {
        [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: audioSampleRate,
            AVNumberOfChannelsKey: audioChannels,
            AVEncoderBitRateKey: 256_000,
        ]
    }
}
