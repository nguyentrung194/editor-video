import CoreVideo
import Foundation

/// A bounded, distance-evicted cache of decoded frames.
///
/// Eviction drops whatever is *furthest from the playhead* rather than the
/// least recently used. During playback those coincide, but while scrubbing
/// LRU would throw away the frames either side of the cursor — exactly the ones
/// about to be asked for.
final class FrameCache {
    private var storage: [Int64: CVPixelBuffer] = [:]
    let capacity: Int

    init(capacity: Int) {
        self.capacity = max(capacity, 2)
    }

    var count: Int { storage.count }

    func value(for frame: Int64) -> CVPixelBuffer? {
        storage[frame]
    }

    func contains(_ frame: Int64) -> Bool {
        storage[frame] != nil
    }

    func insert(_ buffer: CVPixelBuffer, for frame: Int64, near anchor: Int64) {
        storage[frame] = buffer
        guard storage.count > capacity else { return }

        // Evict down to capacity, furthest-from-anchor first.
        let doomed = storage.keys
            .sorted { abs($0 - anchor) > abs($1 - anchor) }
            .prefix(storage.count - capacity)
        for key in doomed where key != frame {
            storage.removeValue(forKey: key)
        }
    }

    /// Lowest frame in `anchor ..< anchor + lookahead` that isn't cached yet.
    func firstMissing(from anchor: Int64, lookahead: Int64, limit: Int64) -> Int64? {
        let upper = min(anchor + lookahead, limit)
        var frame = anchor
        while frame < upper {
            if storage[frame] == nil { return frame }
            frame += 1
        }
        return nil
    }

    /// Nearest cached frame at or before `frame`, used to hold the last good
    /// picture on screen while a seek is still in flight.
    func nearestAtOrBefore(_ frame: Int64, within window: Int64) -> CVPixelBuffer? {
        var candidate = frame
        let floor = frame - window
        while candidate >= floor {
            if let buffer = storage[candidate] { return buffer }
            candidate -= 1
        }
        return nil
    }

    func removeAll() {
        storage.removeAll(keepingCapacity: true)
    }
}
