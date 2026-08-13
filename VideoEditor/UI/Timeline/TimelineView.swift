import AppKit
import SwiftUI

/// The timeline: track headers, ruler, lanes, and the playhead.
struct TimelineView: View {
    @ObservedObject var document: ProjectDocument
    @ObservedObject var state: EditorState
    @ObservedObject var engine: PlaybackEngine

    /// Clip state captured when a drag begins, so every mouse-moved event is
    /// applied to the original rather than compounding on the previous one.
    @State private var dragOriginClip: Clip?
    @State private var dragOriginTrackID: UUID?
    @State private var availableWidth: Double = 800

    private var actions: EditorActions {
        EditorActions(document: document, state: state, engine: engine)
    }

    private var sequence: EditSequence? { document.activeSequence }

    private var geometry: TimelineGeometry {
        TimelineGeometry(pixelsPerFrame: state.pixelsPerFrame,
                         frameRate: document.frameRate)
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            if let sequence {
                content(sequence: sequence)
            } else {
                ContentUnavailableView("No Sequence", systemImage: "film")
            }
        }
        .background(Color(nsColor: .underPageBackgroundColor))
    }

    // MARK: - Toolbar

    private var toolbar: some View {
        HStack(spacing: 10) {
            Picker("", selection: $state.tool) {
                ForEach(EditTool.allCases) { tool in
                    Image(systemName: tool.symbolName)
                        .help(tool.displayName)
                        .tag(tool)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 130)

            Toggle(isOn: $state.snappingEnabled) {
                Image(systemName: "magnet")
            }
            .toggleStyle(.button)
            .help("Snapping (N)")

            Divider().frame(height: 16)

            Button { actions.splitAtPlayhead() } label: {
                Image(systemName: "scissors")
            }
            .help("Split at playhead (⌘K)")

            Button { actions.deleteSelection(ripple: false) } label: {
                Image(systemName: "delete.left")
            }
            .help("Delete, leaving a gap")
            .disabled(state.selection.isEmpty)

            Button { actions.deleteSelection(ripple: true) } label: {
                Image(systemName: "arrow.left.to.line.compact")
            }
            .help("Ripple delete (⇧⌫)")
            .disabled(state.selection.isEmpty)

            Divider().frame(height: 16)

            Menu {
                Button("Add Video Track") { actions.addTrack(kind: .video) }
                Button("Add Audio Track") { actions.addTrack(kind: .audio) }
            } label: {
                Image(systemName: "plus.rectangle.on.rectangle")
            }
            .menuStyle(.borderlessButton)
            .frame(width: 36)
            .help("Add a track")

            Spacer()

            if !state.statusMessage.isEmpty {
                Text(state.statusMessage)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 320, alignment: .trailing)
            }

            Image(systemName: "minus.magnifyingglass")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
            Slider(value: zoomBinding, in: 0 ... 1)
                .frame(width: 110)
                .controlSize(.mini)
            Image(systemName: "plus.magnifyingglass")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)

            Button("Fit") { actions.zoomToFit(width: availableWidth) }
                .controlSize(.small)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(.bar)
    }

    /// Maps the zoom slider onto pixels-per-frame logarithmically, so the low
    /// end stays usable instead of collapsing into the first few percent.
    private var zoomBinding: Binding<Double> {
        Binding(
            get: {
                let lo = log(EditorState.minPixelsPerFrame)
                let hi = log(EditorState.maxPixelsPerFrame)
                return (log(state.pixelsPerFrame) - lo) / (hi - lo)
            },
            set: { fraction in
                let lo = log(EditorState.minPixelsPerFrame)
                let hi = log(EditorState.maxPixelsPerFrame)
                state.pixelsPerFrame = exp(lo + fraction * (hi - lo))
            }
        )
    }

    // MARK: - Content

    private func content(sequence: EditSequence) -> some View {
        GeometryReader { proxy in
            ScrollView(.vertical) {
                HStack(alignment: .top, spacing: 0) {
                    headersColumn(sequence: sequence)
                    lanesArea(sequence: sequence)
                }
            }
            .onAppear { availableWidth = proxy.size.width - TimelineGeometry.headerWidth }
            .onChange(of: proxy.size.width) { _, new in
                availableWidth = new - TimelineGeometry.headerWidth
            }
        }
    }

    private func headersColumn(sequence: EditSequence) -> some View {
        VStack(spacing: 0) {
            // Gutter that lines the headers up with the ruler.
            Color(nsColor: .controlBackgroundColor)
                .frame(width: TimelineGeometry.headerWidth,
                       height: TimelineGeometry.rulerHeight)
                .overlay(alignment: .bottom) { Divider() }
                .overlay(alignment: .trailing) { Divider() }

            ForEach(sequence.tracks) { track in
                TrackHeaderView(
                    track: track,
                    isTargeted: state.selectedTrackID == track.id,
                    onToggleEnabled: { toggleTrack(track.id) { $0.isEnabled.toggle() } },
                    onToggleLock: { toggleTrack(track.id) { $0.isLocked.toggle() } },
                    onToggleMute: { toggleTrack(track.id) { $0.isMuted.toggle() } },
                    onToggleSolo: { toggleTrack(track.id) { $0.isSoloed.toggle() } },
                    onRemove: { actions.removeTrack(track.id) }
                )
                .onTapGesture { state.selectedTrackID = track.id }
            }
        }
    }

    private func lanesArea(sequence: EditSequence) -> some View {
        ScrollView(.horizontal) {
            VStack(alignment: .leading, spacing: 0) {
                TimelineRuler(geometry: geometry,
                              duration: sequence.duration,
                              markIn: state.markIn,
                              markOut: state.markOut) { frame in
                    engine.seek(to: frame)
                }
                .frame(width: contentWidth(sequence: sequence))

                ForEach(sequence.tracks) { track in
                    lane(track: track, sequence: sequence)
                }
            }
            .frame(width: contentWidth(sequence: sequence), alignment: .topLeading)
            .overlay(alignment: .topLeading) { playhead(sequence: sequence) }
        }
    }

    private func contentWidth(sequence: EditSequence) -> Double {
        max(geometry.contentWidth(duration: sequence.duration), availableWidth)
    }

    private func lane(track: Track, sequence: EditSequence) -> some View {
        ZStack(alignment: .topLeading) {
            laneBackground(track: track)

            ForEach(track.clips) { clip in
                ClipView(
                    clip: clip,
                    track: track,
                    geometry: geometry,
                    isSelected: state.selection.contains(clip.id),
                    mediaName: document.mediaItem(clip.mediaID)?.name,
                    onSelect: { additive in state.select(clip.id, additive: additive) },
                    onDragBegan: { mode in beginDrag(clip: clip, track: track, mode: mode) },
                    onDragChanged: { mode, translation in
                        updateDrag(mode: mode, translation: translation, sequence: sequence)
                    },
                    onDragEnded: { endDrag() },
                    onBlade: { frame in blade(at: frame) },
                    tool: state.tool
                )
                .frame(height: track.height - 4)
                .offset(x: geometry.x(for: clip.start), y: 2)
            }
        }
        .frame(width: contentWidth(sequence: sequence), height: track.height, alignment: .topLeading)
        .overlay(alignment: .bottom) { Divider() }
        .dropDestination(for: MediaDragPayload.self) { payloads, location in
            guard let payload = payloads.first else { return false }
            let frame = max(0, geometry.frame(forX: location.x))
            actions.overwrite(mediaID: payload.mediaID, onTrack: track.id, at: frame)
            return true
        }
    }

    private func laneBackground(track: Track) -> some View {
        Rectangle()
            .fill(track.kind == .video
                  ? Color(nsColor: .underPageBackgroundColor)
                  : Color(nsColor: .underPageBackgroundColor).opacity(0.7))
            .overlay {
                if track.isLocked {
                    // A hatch reads as "locked" at any zoom, where a badge wouldn't.
                    Rectangle()
                        .fill(.gray.opacity(0.12))
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { location in
                state.clearSelection()
                state.selectedTrackID = track.id
                engine.seek(to: max(0, geometry.frame(forX: location.x)))
            }
    }

    private func playhead(sequence: EditSequence) -> some View {
        let x = geometry.x(for: state.playhead)
        let height = TimelineGeometry.rulerHeight
            + sequence.tracks.reduce(0) { $0 + $1.height }

        return ZStack(alignment: .top) {
            Rectangle()
                .fill(Color.red)
                .frame(width: 1, height: height)
            Path { path in
                path.move(to: CGPoint(x: -5, y: 0))
                path.addLine(to: CGPoint(x: 5, y: 0))
                path.addLine(to: CGPoint(x: 0, y: 8))
                path.closeSubpath()
            }
            .fill(Color.red)
            .frame(width: 10, height: 8)
        }
        .frame(width: 10, height: height, alignment: .top)
        .offset(x: x - 5)
        .allowsHitTesting(false)
    }

    // MARK: - Track toggles

    private func toggleTrack(_ trackID: UUID, _ body: @escaping (inout Track) -> Void) {
        document.mutateActiveSequence("Track Settings") { sequence in
            guard let index = sequence.trackIndex(trackID) else { return }
            body(&sequence.tracks[index])
        }
        engine.setNeedsRedraw()
    }

    // MARK: - Dragging

    private func beginDrag(clip: Clip, track: Track, mode: DragPreview.Mode) {
        guard !track.isLocked else {
            state.post("\(track.name) is locked.")
            return
        }
        dragOriginClip = clip
        dragOriginTrackID = track.id

        let name: String
        switch mode {
        case .move:      name = "Move Clip"
        case .trimStart: name = "Trim In"
        case .trimEnd:   name = "Trim Out"
        }
        document.beginInteractive(name)
    }

    private func updateDrag(mode: DragPreview.Mode, translation: CGSize, sequence: EditSequence) {
        guard let origin = dragOriginClip, let originTrackID = dragOriginTrackID else { return }

        let deltaFrames = Int64((translation.width / state.pixelsPerFrame).rounded())
        let threshold = state.snappingEnabled ? geometry.snapThresholdFrames : 0

        switch mode {
        case .move:
            var newStart = max(0, origin.start + deltaFrames)
            if threshold > 0 {
                // Snap whichever edge lands closer to a candidate.
                let snappedStart = sequence.snap(newStart, excluding: origin.id, threshold: threshold)
                let snappedEnd = sequence.snap(newStart + origin.duration,
                                               excluding: origin.id,
                                               threshold: threshold) - origin.duration
                let startDelta = abs(snappedStart - newStart)
                let endDelta = abs(snappedEnd - newStart)
                newStart = max(0, startDelta <= endDelta ? snappedStart : snappedEnd)
            }

            let targetTrackID = trackID(from: originTrackID,
                                        verticalOffset: translation.height,
                                        sequence: sequence) ?? originTrackID

            document.mutateActiveSequence("Move Clip") { sequence in
                sequence.moveClip(origin.id, toStart: newStart, toTrack: targetTrackID)
            }

        case .trimStart:
            var newStart = origin.start + deltaFrames
            if threshold > 0 {
                newStart = sequence.snap(newStart, excluding: origin.id, threshold: threshold)
            }
            document.mutateActiveSequence("Trim In") { sequence in
                sequence.trimStart(clipID: origin.id, to: max(0, newStart))
            }

        case .trimEnd:
            var newEnd = origin.endFrame + deltaFrames
            if threshold > 0 {
                newEnd = sequence.snap(newEnd, excluding: origin.id, threshold: threshold)
            }
            document.mutateActiveSequence("Trim Out") { sequence in
                sequence.trimEnd(clipID: origin.id, to: newEnd)
            }
        }

        engine.setNeedsRedraw()
    }

    private func endDrag() {
        dragOriginClip = nil
        dragOriginTrackID = nil
        document.endInteractive()
        engine.setNeedsRedraw()
    }

    /// Walks the track list by the drag's vertical distance to find the row
    /// under the cursor. Track heights vary, so this can't be a simple divide.
    private func trackID(from originID: UUID,
                         verticalOffset: Double,
                         sequence: EditSequence) -> UUID? {
        guard let originIndex = sequence.trackIndex(originID) else { return nil }
        guard abs(verticalOffset) > 4 else { return originID }

        var remaining = abs(verticalOffset)
        var index = originIndex
        let step = verticalOffset > 0 ? 1 : -1

        while remaining > 0 {
            let next = index + step
            guard sequence.tracks.indices.contains(next) else { break }
            let boundary = sequence.tracks[index].height / 2 + sequence.tracks[next].height / 2
            guard remaining >= boundary else { break }
            remaining -= boundary
            index = next
        }
        return sequence.tracks[index].id
    }

    private func blade(at frame: Int64) {
        document.mutateActiveSequence("Split") { sequence in
            sequence.splitAllTracks(at: frame)
        }
        engine.setNeedsRedraw()
    }
}
