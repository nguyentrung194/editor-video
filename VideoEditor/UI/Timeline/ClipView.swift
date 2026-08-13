import AppKit
import SwiftUI

/// One clip on a track lane.
///
/// Owns its own drag gesture and resolves it into a move or a trim depending on
/// where the drag started, which keeps the parent lane free of hit-testing.
struct ClipView: View {
    let clip: Clip
    let track: Track
    let geometry: TimelineGeometry
    let isSelected: Bool
    let mediaName: String?

    let onSelect: (Bool) -> Void
    let onDragBegan: (DragPreview.Mode) -> Void
    let onDragChanged: (DragPreview.Mode, CGSize) -> Void
    let onDragEnded: () -> Void
    let onBlade: (Int64) -> Void

    /// Blade tool turns the whole clip into a cut target.
    let tool: EditTool

    @State private var activeMode: DragPreview.Mode?

    private var width: Double { max(geometry.width(forFrames: clip.duration), 2) }

    private var fill: Color {
        let (r, g, b) = ClipColor.rgb(clip.colorTag)
        return Color(red: r, green: g, blue: b)
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 4)
                .fill(fill.opacity(track.isEnabled ? 0.75 : 0.35))

            if clip.kind == .audio {
                waveformPlaceholder
            }

            fadeOverlays

            RoundedRectangle(cornerRadius: 4)
                .strokeBorder(isSelected ? Color.white : Color.black.opacity(0.35),
                              lineWidth: isSelected ? 2 : 1)

            VStack(alignment: .leading, spacing: 1) {
                Text(clip.name)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                if width > 90, let mediaName, mediaName != clip.name {
                    Text(mediaName)
                        .font(.system(size: 9))
                        .foregroundStyle(.white.opacity(0.7))
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 5)
            .padding(.top, 3)

            if clip.speed != 1.0, width > 60 {
                Text(String(format: "%.2f×", clip.speed))
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(.black.opacity(0.35)))
                    .padding(4)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            }

            trimHandles
        }
        .frame(width: width)
        .contentShape(Rectangle())
        .opacity(activeMode == nil ? 1 : 0.55)
        .gesture(dragGesture)
        .onTapGesture {
            // SwiftUI's tap gesture doesn't report modifiers on macOS, so read
            // them from the event that's still current when the handler runs.
            let flags = NSEvent.modifierFlags
            handleTap(additive: flags.contains(.shift) || flags.contains(.command))
        }
        .help("\(clip.name) — \(Timecode.string(frames: clip.duration, rate: geometry.frameRate))")
    }

    // MARK: - Decoration

    private var waveformPlaceholder: some View {
        // A real waveform needs a sample-peak cache; until then, a centre line
        // reads as "this is audio" without pretending to show actual levels.
        Rectangle()
            .fill(.white.opacity(0.35))
            .frame(height: 1)
            .frame(maxHeight: .infinity, alignment: .center)
            .padding(.horizontal, 4)
    }

    @ViewBuilder
    private var fadeOverlays: some View {
        HStack(spacing: 0) {
            if clip.fadeInFrames > 0 {
                Path { path in
                    let w = geometry.width(forFrames: clip.fadeInFrames)
                    path.move(to: CGPoint(x: 0, y: 0))
                    path.addLine(to: CGPoint(x: w, y: 0))
                    path.addLine(to: CGPoint(x: 0, y: 200))
                    path.closeSubpath()
                }
                .fill(.black.opacity(0.35))
                .frame(width: geometry.width(forFrames: clip.fadeInFrames))
            }
            Spacer(minLength: 0)
        }
        .allowsHitTesting(false)
    }

    /// Invisible grab strips at each edge.
    private var trimHandles: some View {
        HStack(spacing: 0) {
            Rectangle().fill(.clear)
                .frame(width: TimelineGeometry.trimHandleWidth)
                .contentShape(Rectangle())
                .onHover { inside in
                    if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
                }
            Spacer(minLength: 0)
            Rectangle().fill(.clear)
                .frame(width: TimelineGeometry.trimHandleWidth)
                .contentShape(Rectangle())
                .onHover { inside in
                    if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
                }
        }
        .allowsHitTesting(false)
    }

    // MARK: - Gestures

    private func handleTap(additive: Bool) {
        if tool == .blade { return }
        onSelect(additive)
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .local)
            .onChanged { value in
                if activeMode == nil {
                    // Blade cuts on press rather than dragging anything.
                    if tool == .blade {
                        let offset = geometry.frame(forX: value.startLocation.x)
                        onBlade(clip.start + offset)
                        return
                    }
                    let mode = resolveMode(startX: value.startLocation.x)
                    activeMode = mode
                    onSelect(false)
                    onDragBegan(mode)
                }
                guard let activeMode else { return }
                onDragChanged(activeMode, value.translation)
            }
            .onEnded { _ in
                guard activeMode != nil else { return }
                activeMode = nil
                onDragEnded()
            }
    }

    /// Near an edge means trim; anywhere else means move.
    private func resolveMode(startX: Double) -> DragPreview.Mode {
        let handle = min(TimelineGeometry.trimHandleWidth, width / 3)
        if startX <= handle { return .trimStart }
        if startX >= width - handle { return .trimEnd }
        return .move
    }
}
