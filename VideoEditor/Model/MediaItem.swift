import CoreGraphics
import Foundation

/// A file in the media pool.
///
/// The project stores a security-scoped bookmark alongside the URL so a saved
/// project can reopen its media after a relaunch without re-prompting. The URL
/// is the fallback when the bookmark is stale or the app is unsandboxed.
struct MediaItem: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var name: String
    var url: URL
    var bookmark: Data?

    var hasVideo: Bool = false
    var hasAudio: Bool = false

    /// Native rate of the video track; audio-only media reports the sequence-neutral 30.
    var frameRate: FrameRate = .fps30
    /// Total length in the media's own frames.
    var durationFrames: Int64 = 0
    /// Encoded dimensions with the track's preferred transform applied.
    var pixelWidth: Int = 0
    var pixelHeight: Int = 0

    var codec: String = ""
    var audioChannels: Int = 0
    var audioSampleRate: Double = 0
    var fileSize: Int64 = 0
    var importedAt: Date = Date()

    var naturalSize: CGSize { CGSize(width: pixelWidth, height: pixelHeight) }

    var durationSeconds: Double { frameRate.seconds(forFrames: durationFrames) }

    var kind: ClipKind { hasVideo ? .video : .audio }

    /// `1920×1080 · 29.97 · H.264` — the media pool's secondary line.
    var summary: String {
        var parts: [String] = []
        if hasVideo {
            parts.append("\(pixelWidth)×\(pixelHeight)")
            parts.append(frameRate.displayName)
        }
        if !codec.isEmpty { parts.append(codec) }
        if hasAudio {
            parts.append(audioChannels == 1 ? "Mono" : audioChannels == 2 ? "Stereo" : "\(audioChannels) ch")
        }
        return parts.joined(separator: " · ")
    }

    var durationDisplay: String {
        Timecode.string(frames: durationFrames, rate: frameRate)
    }

    /// Resolves the bookmark, refreshing it if the file moved.
    ///
    /// Callers are responsible for balancing `startAccessingSecurityScopedResource`
    /// with a matching stop — see `withSecurityScopedAccess`.
    func resolveURL() -> URL {
        guard let bookmark else { return url }
        var isStale = false
        guard let resolved = try? URL(resolvingBookmarkData: bookmark,
                                      options: [.withSecurityScope],
                                      relativeTo: nil,
                                      bookmarkDataIsStale: &isStale) else {
            return url
        }
        return resolved
    }

    /// Runs `body` with the media's security scope held open.
    @discardableResult
    func withSecurityScopedAccess<T>(_ body: (URL) throws -> T) rethrows -> T {
        let resolved = resolveURL()
        let didStart = resolved.startAccessingSecurityScopedResource()
        defer { if didStart { resolved.stopAccessingSecurityScopedResource() } }
        return try body(resolved)
    }

    static func makeBookmark(for url: URL) -> Data? {
        let didStart = url.startAccessingSecurityScopedResource()
        defer { if didStart { url.stopAccessingSecurityScopedResource() } }
        return try? url.bookmarkData(options: [.withSecurityScope],
                                     includingResourceValuesForKeys: nil,
                                     relativeTo: nil)
    }
}
