import CoreVideo
import Foundation

/// Owns one `DecoderStream` per media item, and the security-scoped access that
/// keeps its file readable.
///
/// Sandbox access has to stay open for as long as the reader is alive, so the
/// scope is opened when a stream is created and closed when it's discarded —
/// not bracketed around individual reads.
final class MediaSourcePool {
    private var streams: [UUID: DecoderStream] = [:]
    private var scopedURLs: [UUID: URL] = [:]
    private let lock = NSLock()

    /// Returns the stream for `item`, creating it on first use.
    func stream(for item: MediaItem) -> DecoderStream? {
        guard item.hasVideo else { return nil }

        lock.lock()
        if let existing = streams[item.id] {
            lock.unlock()
            return existing
        }
        lock.unlock()

        let url = item.resolveURL()
        let didStart = url.startAccessingSecurityScopedResource()
        let stream = DecoderStream(mediaID: item.id,
                                   url: url,
                                   frameRate: item.frameRate,
                                   durationFrames: item.durationFrames)

        lock.lock()
        // Another thread may have won the race; keep whichever landed first.
        if let existing = streams[item.id] {
            lock.unlock()
            if didStart { url.stopAccessingSecurityScopedResource() }
            return existing
        }
        streams[item.id] = stream
        if didStart { scopedURLs[item.id] = url }
        lock.unlock()

        return stream
    }

    func existingStream(for mediaID: UUID) -> DecoderStream? {
        lock.lock(); defer { lock.unlock() }
        return streams[mediaID]
    }

    /// Tears down streams for media no longer referenced by the timeline.
    func retain(only keep: Set<UUID>) {
        lock.lock()
        let doomed = streams.keys.filter { !keep.contains($0) }
        var releasing: [URL] = []
        for id in doomed {
            streams[id]?.flush()
            streams.removeValue(forKey: id)
            if let url = scopedURLs.removeValue(forKey: id) { releasing.append(url) }
        }
        lock.unlock()

        for url in releasing { url.stopAccessingSecurityScopedResource() }
    }

    func remove(_ mediaID: UUID) {
        retain(only: allIDs.subtracting([mediaID]))
    }

    func removeAll() {
        retain(only: [])
    }

    private var allIDs: Set<UUID> {
        lock.lock(); defer { lock.unlock() }
        return Set(streams.keys)
    }

    deinit {
        for url in scopedURLs.values { url.stopAccessingSecurityScopedResource() }
    }
}
