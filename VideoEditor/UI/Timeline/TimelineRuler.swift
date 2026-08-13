import SwiftUI

/// The timecode ruler above the tracks. Dragging anywhere on it scrubs.
struct TimelineRuler: View {
    let geometry: TimelineGeometry
    let duration: Int64
    let markIn: Int64?
    let markOut: Int64?
    let onScrub: (Int64) -> Void

    var body: some View {
        Canvas { context, size in
            let rate = geometry.frameRate
            let major = geometry.majorTickFrames
            let minor = geometry.minorTickFrames
            let lastFrame = geometry.frame(forX: size.width) + major

            // Marked range wash, so in/out are visible without extra chrome.
            if let markIn, let markOut, markOut > markIn {
                let rect = CGRect(x: geometry.x(for: markIn),
                                  y: 0,
                                  width: geometry.width(forFrames: markOut - markIn),
                                  height: size.height)
                context.fill(Path(rect), with: .color(.accentColor.opacity(0.22)))
            }

            var minorPath = Path()
            var frame: Int64 = 0
            while frame <= lastFrame {
                let x = geometry.x(for: frame)
                if frame % major != 0 {
                    minorPath.move(to: CGPoint(x: x, y: size.height - 5))
                    minorPath.addLine(to: CGPoint(x: x, y: size.height))
                }
                frame += minor
            }
            context.stroke(minorPath, with: .color(.secondary.opacity(0.35)), lineWidth: 1)

            var majorPath = Path()
            frame = 0
            while frame <= lastFrame {
                let x = geometry.x(for: frame)
                majorPath.move(to: CGPoint(x: x, y: size.height - 10))
                majorPath.addLine(to: CGPoint(x: x, y: size.height))

                let label = Text(Timecode.string(frames: frame, rate: rate))
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(.secondary)
                context.draw(context.resolve(label),
                             at: CGPoint(x: x + 3, y: 3),
                             anchor: .topLeading)
                frame += major
            }
            context.stroke(majorPath, with: .color(.secondary.opacity(0.6)), lineWidth: 1)

            // End-of-sequence marker.
            if duration > 0 {
                let x = geometry.x(for: duration)
                var endPath = Path()
                endPath.move(to: CGPoint(x: x, y: 0))
                endPath.addLine(to: CGPoint(x: x, y: size.height))
                context.stroke(endPath, with: .color(.orange.opacity(0.7)), lineWidth: 1)
            }
        }
        .frame(height: TimelineGeometry.rulerHeight)
        .background(Color(nsColor: .controlBackgroundColor))
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    onScrub(max(0, geometry.frame(forX: value.location.x)))
                }
        )
        .overlay(alignment: .bottom) {
            Divider()
        }
    }
}
