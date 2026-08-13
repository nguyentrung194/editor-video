import SwiftUI

/// The app's menu bar beyond what `DocumentGroup` provides for free.
struct EditorCommands: Commands {
    @FocusedValue(\.document) private var document
    @FocusedValue(\.editorState) private var state
    @FocusedValue(\.playbackEngine) private var engine
    @FocusedValue(\.showExport) private var showExport

    private var actions: EditorActions? {
        guard let document, let state, let engine else { return nil }
        return EditorActions(document: document, state: state, engine: engine)
    }

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("Import Media…") { actions?.importMedia() }
                .keyboardShortcut("i", modifiers: .command)
                .disabled(actions == nil)

            Divider()

            Button("Export Movie…") { showExport?() }
                .keyboardShortcut("e", modifiers: .command)
                .disabled(showExport == nil)
        }

        CommandGroup(after: .pasteboard) {
            Divider()

            Button("Select All Clips") { actions?.selectAll() }
                .keyboardShortcut("a", modifiers: [.command, .shift])
                .disabled(actions == nil)

            Button("Duplicate") { actions?.duplicateSelection() }
                .keyboardShortcut("d", modifiers: .command)
                .disabled(actions == nil)

            Divider()

            Button("Split at Playhead") { actions?.splitAtPlayhead() }
                .keyboardShortcut("k", modifiers: .command)
                .disabled(actions == nil)

            Button("Delete (Lift)") { actions?.deleteSelection(ripple: false) }
                .keyboardShortcut(.delete, modifiers: [])
                .disabled(actions == nil)

            Button("Ripple Delete") { actions?.deleteSelection(ripple: true) }
                .keyboardShortcut(.delete, modifiers: .shift)
                .disabled(actions == nil)
        }

        CommandMenu("Timeline") {
            Button("Add Video Track") { actions?.addTrack(kind: .video) }
                .keyboardShortcut("t", modifiers: [.command, .option])
            Button("Add Audio Track") { actions?.addTrack(kind: .audio) }
                .keyboardShortcut("t", modifiers: [.command, .option, .shift])

            Divider()

            Button("Mark In") { actions?.markIn() }
                .keyboardShortcut("i", modifiers: [])
            Button("Mark Out") { actions?.markOut() }
                .keyboardShortcut("o", modifiers: [])
            Button("Clear Marks") { actions?.clearMarks() }
                .keyboardShortcut("x", modifiers: [.command, .option])

            Divider()

            Toggle("Snapping", isOn: Binding(
                get: { state?.snappingEnabled ?? true },
                set: { state?.snappingEnabled = $0 }
            ))
            .keyboardShortcut("n", modifiers: [])

            Divider()

            Button("Zoom In") { state?.zoom(by: 1.5) }
                .keyboardShortcut("=", modifiers: .command)
            Button("Zoom Out") { state?.zoom(by: 1 / 1.5) }
                .keyboardShortcut("-", modifiers: .command)
        }

        CommandMenu("Playback") {
            Button(engine?.isPlaying == true ? "Pause" : "Play") { engine?.togglePlayPause() }
                .keyboardShortcut(.space, modifiers: [])

            Divider()

            Button("Previous Frame") { engine?.step(by: -1) }
                .keyboardShortcut(.leftArrow, modifiers: [])
            Button("Next Frame") { engine?.step(by: 1) }
                .keyboardShortcut(.rightArrow, modifiers: [])

            Button("Back 1 Second") { engine?.step(by: -Int64(engine?.frameRate.fps ?? 30)) }
                .keyboardShortcut(.leftArrow, modifiers: .shift)
            Button("Forward 1 Second") { engine?.step(by: Int64(engine?.frameRate.fps ?? 30)) }
                .keyboardShortcut(.rightArrow, modifiers: .shift)

            Divider()

            Button("Previous Edit") { engine?.stepToEdge(forward: false) }
                .keyboardShortcut(.upArrow, modifiers: [])
            Button("Next Edit") { engine?.stepToEdge(forward: true) }
                .keyboardShortcut(.downArrow, modifiers: [])

            Divider()

            Button("Go to Start") { engine?.goToStart() }
                .keyboardShortcut(.home, modifiers: [])
            Button("Go to End") { engine?.goToEnd() }
                .keyboardShortcut(.end, modifiers: [])
        }
    }
}
