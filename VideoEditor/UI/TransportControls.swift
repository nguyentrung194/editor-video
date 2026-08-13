import SwiftUI

/// Playback transport and the editable timecode field.
struct TransportControls: View {
    @ObservedObject var document: ProjectDocument
    @ObservedObject var state: EditorState
    @ObservedObject var engine: PlaybackEngine

    @State private var timecodeDraft: String = ""
    @State private var isEditingTimecode = false

    private var rate: FrameRate { document.frameRate }
    private var duration: Int64 { document.activeSequence?.duration ?? 0 }

    var body: some View {
        HStack(spacing: 14) {
            timecodeField

            Spacer(minLength: 0)

            HStack(spacing: 4) {
                transportButton("backward.end.fill", "Go to Start") { engine.goToStart() }
                transportButton("backward.frame.fill", "Previous Edit") { engine.stepToEdge(forward: false) }
                transportButton("chevron.left", "Previous Frame") { engine.step(by: -1) }

                Button {
                    engine.togglePlayPause()
                } label: {
                    Image(systemName: engine.isPlaying ? "pause.fill" : "play.fill")
                        .frame(width: 30, height: 22)
                }
                .buttonStyle(.borderedProminent)
                .help(engine.isPlaying ? "Pause (Space)" : "Play (Space)")

                transportButton("chevron.right", "Next Frame") { engine.step(by: 1) }
                transportButton("forward.frame.fill", "Next Edit") { engine.stepToEdge(forward: true) }
                transportButton("forward.end.fill", "Go to End") { engine.goToEnd() }
            }

            Spacer(minLength: 0)

            Text(Timecode.string(frames: duration, rate: rate))
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(.secondary)
                .help("Sequence duration")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private func transportButton(_ symbol: String,
                                 _ help: String,
                                 action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).frame(width: 24, height: 22)
        }
        .buttonStyle(.bordered)
        .help(help)
    }

    /// Shows the playhead as timecode, and accepts one typed back.
    private var timecodeField: some View {
        TextField("", text: Binding(
            get: {
                isEditingTimecode
                    ? timecodeDraft
                    : Timecode.string(frames: state.playhead, rate: rate)
            },
            set: { timecodeDraft = $0 }
        ))
        .textFieldStyle(.plain)
        .font(.system(size: 15, weight: .medium, design: .monospaced))
        .frame(width: 108)
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(RoundedRectangle(cornerRadius: 4).fill(Color.black.opacity(0.25)))
        .onSubmit(commitTimecode)
        .onTapGesture {
            timecodeDraft = Timecode.string(frames: state.playhead, rate: rate)
            isEditingTimecode = true
        }
        .help("Playhead timecode — type a new one to jump there")
    }

    private func commitTimecode() {
        defer { isEditingTimecode = false }
        guard let frame = Timecode.parse(timecodeDraft, rate: rate) else {
            state.post("“\(timecodeDraft)” isn’t a timecode. Try 00:00:05:12.")
            return
        }
        engine.seek(to: max(0, frame))
    }
}
