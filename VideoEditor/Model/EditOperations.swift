import Foundation

/// Editing primitives, written as pure mutations on `EditSequence`.
///
/// Keeping them free of UI and document concerns means they are testable in
/// isolation and reusable from menu commands, drag gestures, and scripting alike.
extension EditSequence {

    // MARK: - Placement

    /// Drops a clip onto a track, cutting away anything it lands on.
    /// This is the "overwrite" edit — later clips keep their positions.
    mutating func overwrite(_ clip: Clip, onTrack trackID: UUID) {
        guard let t = trackIndex(trackID) else { return }
        removeRange(clip.range, onTrack: trackID, ripple: false)
        tracks[t].clips.append(clip)
        tracks[t].sortClips()
    }

    /// Drops a clip in and pushes everything at or after it later by its duration.
    /// Ripples every track when `allTracks` is set, which is what keeps sync.
    mutating func insert(_ clip: Clip, onTrack trackID: UUID, rippleAllTracks: Bool = true) {
        let shift = clip.duration
        let at = clip.start

        for t in tracks.indices {
            let isTarget = tracks[t].id == trackID
            guard isTarget || rippleAllTracks else { continue }
            guard !tracks[t].isLocked else { continue }

            // A clip straddling the insert point is split, then the tail moves.
            splitClips(inTrack: t, at: at)
            for c in tracks[t].clips.indices where tracks[t].clips[c].start >= at {
                tracks[t].clips[c].start += shift
            }
        }

        guard let t = trackIndex(trackID) else { return }
        tracks[t].clips.append(clip)
        tracks[t].sortClips()
    }

    // MARK: - Removal

    /// Clears `range` on one track. With `ripple`, later clips close the gap.
    mutating func removeRange(_ range: Range<Int64>, onTrack trackID: UUID, ripple: Bool) {
        guard let t = trackIndex(trackID), !tracks[t].isLocked else { return }
        removeRange(range, inTrack: t, ripple: ripple)
    }

    /// Clears `range` across every unlocked track, keeping tracks in sync.
    mutating func removeRangeAllTracks(_ range: Range<Int64>, ripple: Bool) {
        for t in tracks.indices where !tracks[t].isLocked {
            removeRange(range, inTrack: t, ripple: ripple)
        }
    }

    private mutating func removeRange(_ range: Range<Int64>, inTrack t: Int, ripple: Bool) {
        guard range.upperBound > range.lowerBound else { return }
        var result: [Clip] = []

        for clip in tracks[t].clips {
            // No overlap — keep as-is.
            guard clip.start < range.upperBound, clip.endFrame > range.lowerBound else {
                result.append(clip)
                continue
            }

            // Head survives.
            if clip.start < range.lowerBound {
                var head = clip
                head.duration = range.lowerBound - clip.start
                result.append(head)
            }
            // Tail survives — it becomes a new clip reading further into the source.
            if clip.endFrame > range.upperBound {
                var tail = clip
                tail.id = UUID()
                let trimmed = range.upperBound - clip.start
                tail.start = range.upperBound
                tail.duration = clip.endFrame - range.upperBound
                tail.sourceStart = clip.sourceStart + Int64(Double(trimmed) * clip.speed)
                tail.fadeInFrames = 0
                result.append(tail)
            }
        }

        if ripple {
            let shift = range.upperBound - range.lowerBound
            for i in result.indices where result[i].start >= range.upperBound {
                result[i].start -= shift
            }
        }

        tracks[t].clips = result
        tracks[t].sortClips()
    }

    /// Removes clips by id, leaving gaps behind (a "lift").
    mutating func liftClips(_ ids: Set<UUID>) {
        for t in tracks.indices where !tracks[t].isLocked {
            tracks[t].clips.removeAll { ids.contains($0.id) }
        }
    }

    /// Removes clips by id and closes each gap on that clip's own track.
    mutating func rippleDeleteClips(_ ids: Set<UUID>) {
        for t in tracks.indices where !tracks[t].isLocked {
            let doomed = tracks[t].clips.filter { ids.contains($0.id) }
            guard !doomed.isEmpty else { continue }
            // Later-first, so earlier removals don't invalidate the offsets.
            for clip in doomed.sorted(by: { $0.start > $1.start }) {
                tracks[t].clips.removeAll { $0.id == clip.id }
                for i in tracks[t].clips.indices where tracks[t].clips[i].start >= clip.endFrame {
                    tracks[t].clips[i].start -= clip.duration
                }
            }
            tracks[t].sortClips()
        }
    }

    /// Closes the gap that contains `frame` on a track, if there is one.
    mutating func closeGap(at frame: Int64, onTrack trackID: UUID) {
        guard let t = trackIndex(trackID), !tracks[t].isLocked else { return }
        let clips = tracks[t].clips
        guard clips.first(where: { $0.contains(frame) }) == nil else { return }

        let gapStart = clips.filter { $0.endFrame <= frame }.map(\.endFrame).max() ?? 0
        guard let next = clips.filter({ $0.start > frame }).min(by: { $0.start < $1.start })
        else { return }

        let shift = next.start - gapStart
        guard shift > 0 else { return }
        for i in tracks[t].clips.indices where tracks[t].clips[i].start >= next.start {
            tracks[t].clips[i].start -= shift
        }
    }

    // MARK: - Splitting

    /// Blades every unlocked track at `frame`. Returns the ids of new tail clips.
    @discardableResult
    mutating func splitAllTracks(at frame: Int64) -> [UUID] {
        var created: [UUID] = []
        for t in tracks.indices where !tracks[t].isLocked {
            created.append(contentsOf: splitClips(inTrack: t, at: frame))
        }
        return created
    }

    /// Blades only the given clips at `frame`.
    @discardableResult
    mutating func split(clipIDs: Set<UUID>, at frame: Int64) -> [UUID] {
        var created: [UUID] = []
        for t in tracks.indices where !tracks[t].isLocked {
            created.append(contentsOf: splitClips(inTrack: t, at: frame, limitedTo: clipIDs))
        }
        return created
    }

    @discardableResult
    private mutating func splitClips(inTrack t: Int,
                                     at frame: Int64,
                                     limitedTo ids: Set<UUID>? = nil) -> [UUID] {
        var created: [UUID] = []
        var result: [Clip] = []

        for clip in tracks[t].clips {
            let eligible = ids.map { $0.contains(clip.id) } ?? true
            // A cut exactly on an edge is a no-op, not a zero-length clip.
            guard eligible, clip.start < frame, clip.endFrame > frame else {
                result.append(clip)
                continue
            }

            var head = clip
            head.duration = frame - clip.start
            head.fadeOutFrames = 0

            var tail = clip
            tail.id = UUID()
            tail.start = frame
            tail.duration = clip.endFrame - frame
            tail.sourceStart = clip.sourceStart + Int64(Double(head.duration) * clip.speed)
            tail.fadeInFrames = 0

            result.append(head)
            result.append(tail)
            created.append(tail.id)
        }

        tracks[t].clips = result
        tracks[t].sortClips()
        return created
    }

    // MARK: - Trim & move

    /// Moves a clip's in-point without moving its out-point.
    /// Positive `delta` shortens from the head.
    mutating func trimStart(clipID: UUID, to newStart: Int64) {
        guard let (t, c) = clip(clipID), !tracks[t].isLocked else { return }
        let clip = tracks[t].clips[c]
        let clamped = min(newStart, clip.endFrame - 1)
        let delta = clamped - clip.start
        // Can't pull the head back past the start of the source.
        let sourceDelta = Int64(Double(delta) * clip.speed)
        guard clip.sourceStart + sourceDelta >= 0 else { return }

        tracks[t].clips[c].start = clamped
        tracks[t].clips[c].duration = clip.endFrame - clamped
        tracks[t].clips[c].sourceStart = clip.sourceStart + sourceDelta
        tracks[t].sortClips()
    }

    /// Moves a clip's out-point without moving its in-point.
    mutating func trimEnd(clipID: UUID, to newEnd: Int64) {
        guard let (t, c) = clip(clipID), !tracks[t].isLocked else { return }
        let clip = tracks[t].clips[c]
        let clamped = max(newEnd, clip.start + 1)
        tracks[t].clips[c].duration = clamped - clip.start
    }

    /// Moves a clip in time and, optionally, to another track of the same kind.
    mutating func moveClip(_ clipID: UUID, toStart start: Int64, toTrack targetTrackID: UUID?) {
        guard let (t, c) = clip(clipID), !tracks[t].isLocked else { return }
        var moved = tracks[t].clips[c]
        moved.start = max(0, start)

        let destinationID = targetTrackID ?? tracks[t].id
        guard let d = trackIndex(destinationID), !tracks[d].isLocked,
              tracks[d].kind == tracks[t].kind else {
            // Same-kind constraint failed; keep it on its own track.
            tracks[t].clips[c].start = moved.start
            tracks[t].sortClips()
            return
        }

        tracks[t].clips.remove(at: c)
        removeRange(moved.range, inTrack: d, ripple: false)
        tracks[d].clips.append(moved)
        tracks[d].sortClips()
    }

    /// Slips a clip's source window without moving it on the timeline.
    mutating func slip(clipID: UUID, byFrames delta: Int64, sourceDuration: Int64?) {
        guard let (t, c) = clip(clipID), !tracks[t].isLocked else { return }
        let clip = tracks[t].clips[c]
        var newSourceStart = clip.sourceStart + delta
        newSourceStart = max(0, newSourceStart)
        if let sourceDuration {
            let consumed = Int64(Double(clip.duration) * clip.speed)
            newSourceStart = min(newSourceStart, max(0, sourceDuration - consumed))
        }
        tracks[t].clips[c].sourceStart = newSourceStart
    }

    // MARK: - Snapping

    /// Frames worth snapping to: clip edges on every track, plus the playhead.
    func snapCandidates(excluding excludedClipID: UUID?) -> [Int64] {
        var frames: [Int64] = [0]
        for track in tracks {
            for clip in track.clips where clip.id != excludedClipID {
                frames.append(clip.start)
                frames.append(clip.endFrame)
            }
        }
        return frames
    }

    /// Snaps `frame` to the nearest candidate within `threshold`, else returns it unchanged.
    func snap(_ frame: Int64, excluding excludedClipID: UUID?, threshold: Int64) -> Int64 {
        guard threshold > 0 else { return frame }
        var best = frame
        var bestDistance = threshold + 1
        for candidate in snapCandidates(excluding: excludedClipID) {
            let distance = abs(candidate - frame)
            if distance < bestDistance {
                bestDistance = distance
                best = candidate
            }
        }
        return bestDistance <= threshold ? best : frame
    }

    // MARK: - Navigation

    /// Next clip edge strictly after `frame`, across all tracks.
    func nextEdge(after frame: Int64) -> Int64? {
        snapCandidates(excluding: nil).filter { $0 > frame }.min()
    }

    /// Previous clip edge strictly before `frame`, across all tracks.
    func previousEdge(before frame: Int64) -> Int64? {
        snapCandidates(excluding: nil).filter { $0 < frame }.max()
    }

    /// First free frame on a track at or after `frame` that fits `duration`.
    func firstFreeStart(onTrack trackID: UUID, from frame: Int64, duration: Int64) -> Int64 {
        guard let t = trackIndex(trackID) else { return frame }
        var candidate = frame
        let sorted = tracks[t].clips.sorted { $0.start < $1.start }
        for clip in sorted {
            if candidate + duration <= clip.start { break }
            if clip.endFrame > candidate { candidate = clip.endFrame }
        }
        return candidate
    }

    /// Frame just past the last clip on a track — where an append lands.
    func appendPoint(onTrack trackID: UUID) -> Int64 {
        guard let t = trackIndex(trackID) else { return 0 }
        return tracks[t].clips.map(\.endFrame).max() ?? 0
    }
}
