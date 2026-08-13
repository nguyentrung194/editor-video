import AVFoundation
import AppKit
import Foundation

/// Poster frames for the media pool and filmstrips for timeline clips.
///
/// Deliberately built on `AVAssetImageGenerator` rather than the render engine:
/// thumbnails want cheap, cancellable, off-thread stills, and they never need
/// the compositor's grade or transform applied.
@MainActor
final class ThumbnailCache: ObservableObject {
    static let shared = ThumbnailCache()

    /// Bumped whenever a thumbnail lands, so views re-read the cache.
    @Published private(set) var revision: Int = 0

    private var posters: [UUID: NSImage] = [:]
    private var inFlight: Set<UUID> = []
    private var generators: [UUID: AVAssetImageGenerator] = [:]

    private init() {}

    /// Poster frame for a media item, kicking off generation on first ask.
    func poster(for item: MediaItem, maxHeight: CGFloat = 96) -> NSImage? {
        if let cached = posters[item.id] { return cached }
        guard item.hasVideo, !inFlight.contains(item.id) else { return nil }

        inFlight.insert(item.id)
        // The Task inherits this type's main-actor isolation, so `store` needs
        // no hop back; only the nonisolated generator is awaited.
        Task { [weak self] in
            let image = await Self.generatePoster(item: item, maxHeight: maxHeight)
            self?.store(image, for: item.id)
        }
        return nil
    }

    private func store(_ image: NSImage?, for id: UUID) {
        inFlight.remove(id)
        guard let image else { return }
        posters[id] = image
        revision &+= 1
    }

    func invalidate(_ id: UUID) {
        posters.removeValue(forKey: id)
        generators.removeValue(forKey: id)
        revision &+= 1
    }

    func removeAll() {
        posters.removeAll()
        generators.removeAll()
        revision &+= 1
    }

    // MARK: - Generation

    private nonisolated static func generatePoster(item: MediaItem,
                                                   maxHeight: CGFloat) async -> NSImage? {
        let url = item.resolveURL()
        let didStart = url.startAccessingSecurityScopedResource()
        defer { if didStart { url.stopAccessingSecurityScopedResource() } }

        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        // A tolerance means we get the nearest keyframe instead of a full decode
        // run-up — far faster, and a poster frame doesn't need to be exact.
        generator.requestedTimeToleranceBefore = CMTime(seconds: 1, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 1, preferredTimescale: 600)

        let aspect = item.pixelHeight > 0
            ? CGFloat(item.pixelWidth) / CGFloat(item.pixelHeight)
            : 16.0 / 9.0
        generator.maximumSize = CGSize(width: maxHeight * aspect, height: maxHeight)

        // A tenth of the way in, so we skip fade-ups and slates.
        let seconds = max(item.durationSeconds * 0.1, 0)
        let time = CMTime(seconds: seconds, preferredTimescale: 600)

        guard let (cgImage, _) = try? await generator.image(at: time) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }

    /// Evenly spaced stills across a source range, for a timeline filmstrip.
    nonisolated static func filmstrip(item: MediaItem,
                                      sourceRange: Range<Int64>,
                                      count: Int,
                                      height: CGFloat) async -> [NSImage] {
        guard count > 0, item.hasVideo else { return [] }

        let url = item.resolveURL()
        let didStart = url.startAccessingSecurityScopedResource()
        defer { if didStart { url.stopAccessingSecurityScopedResource() } }

        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.5, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.5, preferredTimescale: 600)

        let aspect = item.pixelHeight > 0
            ? CGFloat(item.pixelWidth) / CGFloat(item.pixelHeight)
            : 16.0 / 9.0
        generator.maximumSize = CGSize(width: height * aspect, height: height)

        let span = max(sourceRange.upperBound - sourceRange.lowerBound, 1)
        let times: [CMTime] = (0 ..< count).map { index in
            let offset = Int64(Double(span) * Double(index) / Double(count))
            return item.frameRate.time(forFrame: sourceRange.lowerBound + offset)
        }

        var images: [NSImage] = []
        for await result in generator.images(for: times) {
            // The payload is (requestedTime, image, actualTime).
            guard case .success(_, let cgImage, _) = result else { continue }
            images.append(NSImage(cgImage: cgImage,
                                  size: NSSize(width: cgImage.width, height: cgImage.height)))
        }
        return images
    }
}
