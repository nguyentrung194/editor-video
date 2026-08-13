import SwiftUI

/// The program monitor: the composited picture, plus the transport under it.
struct ProgramMonitorView: View {
    @ObservedObject var document: ProjectDocument
    @ObservedObject var state: EditorState
    @ObservedObject var engine: PlaybackEngine

    var body: some View {
        VStack(spacing: 0) {
            header

            ZStack {
                Color.black
                if let error = engine.engineError {
                    ContentUnavailableView("Preview Unavailable",
                                           systemImage: "exclamationmark.triangle",
                                           description: Text(error))
                        .foregroundStyle(.white)
                } else {
                    MetalPreviewView(engine: engine)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            TransportControls(document: document, state: state, engine: engine)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("Program")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)

            Spacer()

            Text(document.sequenceFormat.displayName)
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)

            if engine.lateFrames > 0 {
                Label("\(engine.lateFrames)", systemImage: "hare")
                    .font(.system(size: 10))
                    .foregroundStyle(.orange)
                    .help("Frames the decoder couldn't deliver in time. Lower the preview resolution or use proxies.")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.bar)
    }
}
