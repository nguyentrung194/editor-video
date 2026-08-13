import CoreGraphics
import Foundation

// MARK: - Project

struct Project: Codable, Identifiable, Hashable {
    /// Bumped whenever the on-disk shape changes incompatibly.
    static let currentFormatVersion = 1

    var id: UUID = UUID()
    var formatVersion: Int = Project.currentFormatVersion
    var name: String = "Untitled"
    var media: [MediaItem] = []
    var sequences: [EditSequence] = []
    var activeSequenceID: UUID?

    var activeSequence: EditSequence? {
        guard let id = activeSequenceID else { return sequences.first }
        return sequences.first { $0.id == id } ?? sequences.first
    }

    /// Index of the active sequence, for in-place mutation.
    var activeSequenceIndex: Int? {
        guard let target = activeSequence?.id else { return nil }
        return sequences.firstIndex { $0.id == target }
    }

    func mediaItem(_ id: UUID?) -> MediaItem? {
        guard let id else { return nil }
        return media.first { $0.id == id }
    }

    /// A new project with one empty 1080p29.97 sequence.
    static func starter() -> Project {
        var project = Project()
        let sequence = EditSequence(name: "Sequence 1", format: .hd1080p30)
        project.sequences = [sequence]
        project.activeSequenceID = sequence.id
        return project
    }
}

// MARK: - EditSequence

struct VideoFormat: Codable, Hashable {
    var width: Int
    var height: Int
    var frameRate: FrameRate

    var size: CGSize { CGSize(width: width, height: height) }
    var aspectRatio: Double { Double(width) / Double(max(height, 1)) }

    var displayName: String { "\(width)×\(height) @ \(frameRate.displayName)" }

    static let hd1080p30 = VideoFormat(width: 1920, height: 1080, frameRate: .fps29_97)
    static let hd1080p24 = VideoFormat(width: 1920, height: 1080, frameRate: .fps23_976)
    static let hd720p30  = VideoFormat(width: 1280, height: 720,  frameRate: .fps29_97)
    static let uhd4k30   = VideoFormat(width: 3840, height: 2160, frameRate: .fps29_97)
    static let uhd4k60   = VideoFormat(width: 3840, height: 2160, frameRate: .fps59_94)
    static let vertical  = VideoFormat(width: 1080, height: 1920, frameRate: .fps30)

    static let presets: [(String, VideoFormat)] = [
        ("HD 1080p 23.976", .hd1080p24),
        ("HD 1080p 29.97", .hd1080p30),
        ("HD 720p 29.97", .hd720p30),
        ("UHD 4K 29.97", .uhd4k30),
        ("UHD 4K 59.94", .uhd4k60),
        ("Vertical 1080×1920 30", .vertical),
    ]
}

struct EditSequence: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var name: String
    var format: VideoFormat
    var tracks: [Track]

    init(id: UUID = UUID(), name: String, format: VideoFormat, tracks: [Track]? = nil) {
        self.id = id
        self.name = name
        self.format = format
        // A default two-video / two-audio layout, ordered bottom-up for video
        // (V1 composites first) and top-down for audio.
        self.tracks = tracks ?? [
            Track(name: "V2", kind: .video),
            Track(name: "V1", kind: .video),
            Track(name: "A1", kind: .audio),
            Track(name: "A2", kind: .audio),
        ]
    }

    var frameRate: FrameRate { format.frameRate }

    /// One past the last frame occupied by any clip.
    var duration: Int64 {
        tracks.flatMap(\.clips).map(\.endFrame).max() ?? 0
    }

    var videoTracks: [Track] { tracks.filter { $0.kind == .video } }
    var audioTracks: [Track] { tracks.filter { $0.kind == .audio } }

    func trackIndex(_ id: UUID) -> Int? { tracks.firstIndex { $0.id == id } }

    func clip(_ id: UUID) -> (trackIndex: Int, clipIndex: Int)? {
        for (t, track) in tracks.enumerated() {
            if let c = track.clips.firstIndex(where: { $0.id == id }) {
                return (t, c)
            }
        }
        return nil
    }
}

// MARK: - Track

enum TrackKind: String, Codable, Hashable {
    case video
    case audio
}

struct Track: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var name: String
    var kind: TrackKind
    var isEnabled: Bool = true
    var isLocked: Bool = false
    var isMuted: Bool = false
    var isSoloed: Bool = false
    /// Row height in points, persisted so the layout survives reopen.
    var height: Double = 64

    var clips: [Clip] = []

    /// Clips in start order — the invariant every edit operation restores.
    mutating func sortClips() {
        clips.sort { $0.start < $1.start }
    }

    func clip(at frame: Int64) -> Clip? {
        clips.first { $0.contains(frame) }
    }

    func clips(overlapping range: Range<Int64>) -> [Clip] {
        clips.filter { $0.start < range.upperBound && $0.endFrame > range.lowerBound }
    }

    /// The gap available around `frame`, ignoring `excluding`. Used by snapping
    /// and by insert operations to find room.
    func isRangeFree(_ range: Range<Int64>, excluding: UUID? = nil) -> Bool {
        !clips.contains { clip in
            clip.id != excluding
                && clip.start < range.upperBound
                && clip.endFrame > range.lowerBound
        }
    }
}

// MARK: - Clip

enum ClipKind: String, Codable, Hashable {
    case video
    case audio
    case title
    case solid
}

struct Clip: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var name: String
    var kind: ClipKind
    /// Nil for generated clips (titles, solids).
    var mediaID: UUID?

    /// Position on the timeline, in sequence frames.
    var start: Int64
    /// Length on the timeline, in sequence frames. Always >= 1.
    var duration: Int64

    /// First source frame shown, expressed in the *source's* own frame rate.
    var sourceStart: Int64 = 0

    /// Playback rate multiplier. 1.0 is normal; 2.0 plays the source twice as fast.
    var speed: Double = 1.0

    var transform: Transform2D = .identity
    var color: ColorGrade = .neutral
    var audio: AudioParams = .default
    var opacity: Double = 1.0
    var blendMode: BlendMode = .normal

    /// Frames of fade at each edge, applied to opacity (video) or gain (audio).
    var fadeInFrames: Int64 = 0
    var fadeOutFrames: Int64 = 0

    /// Swatch shown in the timeline, as an index into `ClipColor.palette`.
    var colorTag: Int = 0

    var endFrame: Int64 { start + duration }
    var range: Range<Int64> { start ..< endFrame }

    func contains(_ frame: Int64) -> Bool {
        frame >= start && frame < endFrame
    }

    /// Maps a timeline frame to a frame index in the source media, honouring
    /// `speed` and any difference between the source and sequence rates.
    func sourceFrame(forTimelineFrame frame: Int64,
                     sequenceRate: FrameRate,
                     sourceRate: FrameRate) -> Int64 {
        let offset = frame - start
        let scaled = Double(offset) * speed
        let inSourceRate = scaled * (sourceRate.fps / sequenceRate.fps)
        return sourceStart + Int64(inSourceRate.rounded(.down))
    }

    /// Opacity multiplier from the clip's own fade handles at `frame`.
    func fadeMultiplier(atTimelineFrame frame: Int64) -> Double {
        var value = 1.0
        let offset = frame - start
        if fadeInFrames > 0, offset < fadeInFrames {
            value *= Double(max(offset, 0)) / Double(fadeInFrames)
        }
        let fromEnd = duration - 1 - offset
        if fadeOutFrames > 0, fromEnd < fadeOutFrames {
            value *= Double(max(fromEnd, 0)) / Double(fadeOutFrames)
        }
        return min(max(value, 0), 1)
    }
}

// MARK: - Clip parameters

enum BlendMode: String, Codable, Hashable, CaseIterable {
    case normal, add, multiply, screen

    var displayName: String {
        switch self {
        case .normal:   return "Normal"
        case .add:      return "Add"
        case .multiply: return "Multiply"
        case .screen:   return "Screen"
        }
    }

    /// Matches `VEBlendMode` in ShaderTypes.h.
    var shaderValue: Int32 {
        switch self {
        case .normal:   return 0
        case .add:      return 1
        case .multiply: return 2
        case .screen:   return 3
        }
    }
}

struct Transform2D: Codable, Hashable {
    /// Translation in normalized sequence units, where 1.0 is the full frame width/height.
    var positionX: Double = 0
    var positionY: Double = 0
    var scaleX: Double = 1
    var scaleY: Double = 1
    /// Degrees, clockwise.
    var rotation: Double = 0
    /// Anchor point in normalized clip units, (0,0) at centre.
    var anchorX: Double = 0
    var anchorY: Double = 0
    /// Crop insets as a fraction of the source, per edge.
    var cropLeft: Double = 0
    var cropRight: Double = 0
    var cropTop: Double = 0
    var cropBottom: Double = 0

    static let identity = Transform2D()

    var isIdentity: Bool { self == .identity }
}

struct ColorGrade: Codable, Hashable {
    var exposure: Double = 0      // stops
    var contrast: Double = 0      // -1 ... 1
    var saturation: Double = 0    // -1 ... 1
    var temperature: Double = 0   // -1 ... 1
    var tint: Double = 0          // -1 ... 1
    var highlights: Double = 0    // -1 ... 1
    var shadows: Double = 0       // -1 ... 1

    var liftR: Double = 0,  liftG: Double = 0,  liftB: Double = 0
    var gammaR: Double = 1, gammaG: Double = 1, gammaB: Double = 1
    var gainR: Double = 1,  gainG: Double = 1,  gainB: Double = 1

    static let neutral = ColorGrade()

    var isNeutral: Bool { self == .neutral }
}

struct AudioParams: Codable, Hashable {
    /// Gain in decibels; -.infinity is silence but we clamp to -96 for storage.
    var gainDB: Double = 0
    /// -1 (hard left) ... 1 (hard right).
    var pan: Double = 0
    var isMuted: Bool = false

    static let `default` = AudioParams()

    var linearGain: Double {
        isMuted ? 0 : pow(10, max(gainDB, -96) / 20)
    }
}

enum ClipColor {
    /// Timeline swatches, indexed by `Clip.colorTag`.
    static let palette: [(name: String, rgb: (Double, Double, Double))] = [
        ("Blue",   (0.24, 0.54, 0.95)),
        ("Teal",   (0.16, 0.66, 0.64)),
        ("Green",  (0.30, 0.68, 0.35)),
        ("Yellow", (0.86, 0.68, 0.20)),
        ("Orange", (0.90, 0.53, 0.22)),
        ("Red",    (0.85, 0.33, 0.33)),
        ("Purple", (0.58, 0.42, 0.88)),
        ("Gray",   (0.45, 0.47, 0.52)),
    ]

    static func rgb(_ index: Int) -> (Double, Double, Double) {
        palette[((index % palette.count) + palette.count) % palette.count].rgb
    }
}
