import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The verbs of the editor, in one place.
///
/// Menus, keyboard shortcuts, and buttons all route through here, so a command
/// behaves identically however it was triggered — and there's a single place to
/// look when one of them misbehaves.
struct EditorActions {
    let document: ProjectDocument
    let state: EditorState
    let engine: PlaybackEngine

    // MARK: - Media

    /// Runs the open panel and probes whatever comes back.
    func importMedia() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = MediaImporter.supportedTypes
        panel.message = "Choose video or audio files to add to the media pool."
        panel.prompt = "Import"

        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        let urls = panel.urls

        Task { @MainActor in
            state.post("Importing \(urls.count) file\(urls.count == 1 ? "" : "s")…")
            let (items, errors) = await MediaImporter.probeAll(urls: urls)

            if !items.isEmpty {
                document.mutate("Import Media") { project in
                    // Re-importing the same path updates in place rather than
                    // stacking duplicates in the pool.
                    for item in items {
                        if let index = project.media.firstIndex(where: { $0.url == item.url }) {
                            var replacement = item
                            replacement.id = project.media[index].id
                            project.media[index] = replacement
                        } else {
                            project.media.append(item)
                        }
                    }
                }
            }

            if let first = errors.first {
                state.post(errors.count == 1
                           ? first.localizedDescription
                           : "\(errors.count) files could not be imported. \(first.localizedDescription)")
            } else {
                state.post("Imported \(items.count) file\(items.count == 1 ? "" : "s").")
            }
        }
    }

    func removeMedia(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        document.mutate("Remove Media") { project in
            project.media.removeAll { ids.contains($0.id) }
            // Clips referencing removed media would render nothing; drop them too.
            for s in project.sequences.indices {
                for t in project.sequences[s].tracks.indices {
                    project.sequences[s].tracks[t].clips.removeAll {
                        guard let mediaID = $0.mediaID else { return false }
                        return ids.contains(mediaID)
                    }
                }
            }
        }
    }

    // MARK: - Assembling

    /// Appends media to the end of the first compatible track.
    func append(mediaIDs: [UUID]) {
        guard let sequence = document.activeSequence, !mediaIDs.isEmpty else { return }
        let rate = sequence.frameRate

        document.mutateActiveSequence("Append to Timeline") { sequence in
            for mediaID in mediaIDs {
                guard let item = document.mediaItem(mediaID) else { continue }
                let kind: TrackKind = item.hasVideo ? .video : .audio
                guard let track = sequence.tracks.first(where: { $0.kind == kind && !$0.isLocked })
                else { continue }

                let duration = max(rate.converting(item.durationFrames, from: item.frameRate), 1)
                let start = sequence.appendPoint(onTrack: track.id)
                let clip = makeClip(from: item, start: start, duration: duration, kind: kind)
                sequence.overwrite(clip, onTrack: track.id)

                // Video with sound lays down a matching audio clip underneath.
                if item.hasVideo, item.hasAudio,
                   let audioTrack = sequence.tracks.first(where: { $0.kind == .audio && !$0.isLocked }) {
                    var linked = makeClip(from: item, start: start, duration: duration, kind: .audio)
                    linked.name = "\(item.name) (A)"
                    sequence.overwrite(linked, onTrack: audioTrack.id)
                }
            }
        }
        _ = rate
    }

    /// Drops media at the playhead on the given track, overwriting what's there.
    func overwrite(mediaID: UUID, onTrack trackID: UUID, at frame: Int64) {
        guard let item = document.mediaItem(mediaID),
              let sequence = document.activeSequence,
              let track = sequence.tracks.first(where: { $0.id == trackID }) else { return }
        guard !track.isLocked else {
            state.post("\(track.name) is locked.")
            return
        }

        let rate = sequence.frameRate
        let duration = max(rate.converting(item.durationFrames, from: item.frameRate), 1)
        let clip = makeClip(from: item, start: max(0, frame), duration: duration, kind: track.kind)

        document.mutateActiveSequence("Overwrite Clip") { sequence in
            sequence.overwrite(clip, onTrack: trackID)
        }
        state.select(clip.id, additive: false)
    }

    private func makeClip(from item: MediaItem,
                          start: Int64,
                          duration: Int64,
                          kind: TrackKind) -> Clip {
        Clip(name: item.name,
             kind: kind == .video ? .video : .audio,
             mediaID: item.id,
             start: start,
             duration: duration,
             colorTag: kind == .video ? 0 : 2)
    }

    // MARK: - Timeline edits

    func splitAtPlayhead() {
        let frame = state.playhead
        guard let sequence = document.activeSequence else { return }

        let willCut = sequence.tracks.contains { track in
            !track.isLocked && track.clips.contains { $0.start < frame && $0.endFrame > frame }
        }
        guard willCut else {
            state.post("Nothing to split at the playhead.")
            return
        }

        document.mutateActiveSequence("Split") { sequence in
            if state.selection.isEmpty {
                sequence.splitAllTracks(at: frame)
            } else {
                sequence.split(clipIDs: state.selection, at: frame)
            }
        }
        engine.setNeedsRedraw()
    }

    func deleteSelection(ripple: Bool) {
        guard !state.selection.isEmpty else {
            // With no selection, fall back to the marked range.
            if let range = state.markedRange {
                document.mutateActiveSequence(ripple ? "Ripple Delete" : "Delete") { sequence in
                    sequence.removeRangeAllTracks(range, ripple: ripple)
                }
                engine.setNeedsRedraw()
            }
            return
        }

        let ids = state.selection
        document.mutateActiveSequence(ripple ? "Ripple Delete" : "Delete") { sequence in
            if ripple { sequence.rippleDeleteClips(ids) } else { sequence.liftClips(ids) }
        }
        state.clearSelection()
        engine.setNeedsRedraw()
    }

    func duplicateSelection() {
        guard !state.selection.isEmpty, let sequence = document.activeSequence else { return }
        var newIDs: Set<UUID> = []

        document.mutateActiveSequence("Duplicate") { sequence in
            for t in sequence.tracks.indices where !sequence.tracks[t].isLocked {
                let originals = sequence.tracks[t].clips.filter { state.selection.contains($0.id) }
                for original in originals {
                    var copy = original
                    copy.id = UUID()
                    copy.start = original.endFrame
                    sequence.overwrite(copy, onTrack: sequence.tracks[t].id)
                    newIDs.insert(copy.id)
                }
            }
        }
        state.selection = newIDs
        state.inspectedClipID = newIDs.count == 1 ? newIDs.first : nil
        _ = sequence
    }

    func selectAll() {
        guard let sequence = document.activeSequence else { return }
        state.selection = Set(sequence.tracks.flatMap(\.clips).map(\.id))
        state.inspectedClipID = state.selection.count == 1 ? state.selection.first : nil
    }

    /// Moves the selection by whole frames — arrow-key nudging.
    func nudgeSelection(byFrames delta: Int64) {
        guard !state.selection.isEmpty else { return }
        document.mutateActiveSequence("Nudge") { sequence in
            for t in sequence.tracks.indices where !sequence.tracks[t].isLocked {
                for c in sequence.tracks[t].clips.indices
                where state.selection.contains(sequence.tracks[t].clips[c].id) {
                    let clip = sequence.tracks[t].clips[c]
                    sequence.tracks[t].clips[c].start = max(0, clip.start + delta)
                }
                sequence.tracks[t].sortClips()
            }
        }
        engine.setNeedsRedraw()
    }

    // MARK: - Tracks

    func addTrack(kind: TrackKind) {
        document.mutateActiveSequence("Add Track") { sequence in
            let existing = sequence.tracks.filter { $0.kind == kind }.count
            let prefix = kind == .video ? "V" : "A"
            let track = Track(name: "\(prefix)\(existing + 1)", kind: kind)

            if kind == .video {
                // Video tracks stack upward, so a new one goes on top.
                sequence.tracks.insert(track, at: 0)
            } else {
                sequence.tracks.append(track)
            }
        }
    }

    func removeTrack(_ trackID: UUID) {
        guard let sequence = document.activeSequence else { return }
        let kind = sequence.tracks.first { $0.id == trackID }?.kind
        let remaining = sequence.tracks.filter { $0.kind == kind }.count
        guard remaining > 1 else {
            state.post("A sequence needs at least one \(kind == .video ? "video" : "audio") track.")
            return
        }
        document.mutateActiveSequence("Remove Track") { sequence in
            sequence.tracks.removeAll { $0.id == trackID }
        }
    }

    // MARK: - Marks and navigation

    func markIn() {
        state.markIn = state.playhead
        if let out = state.markOut, out <= state.playhead { state.markOut = nil }
    }

    func markOut() {
        state.markOut = state.playhead + 1
        if let markIn = state.markIn, markIn >= state.playhead + 1 { state.markIn = nil }
    }

    func clearMarks() {
        state.markIn = nil
        state.markOut = nil
    }

    func zoomToFit(width: Double) {
        guard let sequence = document.activeSequence else { return }
        state.zoomToFit(duration: max(sequence.duration, 1), width: width)
    }
}
