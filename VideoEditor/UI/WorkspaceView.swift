import SwiftUI

/// The editor window: media pool, program monitor, inspector, and the timeline.
struct WorkspaceView: View {
    @ObservedObject var document: ProjectDocument
    @StateObject private var state = EditorState()
    @StateObject private var engine = PlaybackEngine()
    @StateObject private var exportSession = ExportSession()

    @Environment(\.undoManager) private var undoManager
    @State private var isShowingExport = false

    var body: some View {
        VSplitView {
            HSplitView {
                MediaPoolView(document: document, state: state, engine: engine)
                    .frame(minWidth: 200, idealWidth: 260, maxWidth: 420)

                ProgramMonitorView(document: document, state: state, engine: engine)
                    .frame(minWidth: 380)

                InspectorView(document: document, state: state, engine: engine)
                    .frame(minWidth: 240, idealWidth: 300, maxWidth: 420)
            }
            .frame(minHeight: 260, idealHeight: 420)

            TimelineView(document: document, state: state, engine: engine)
                .frame(minHeight: 180, idealHeight: 300)
        }
        .frame(minWidth: 1080, minHeight: 680)
        .navigationTitle(document.project.name)
        .toolbar { toolbarContent }
        .sheet(isPresented: $isShowingExport) {
            ExportSheet(document: document, state: state, session: exportSession)
        }
        // Publish this window's objects so the menu bar can act on them.
        .focusedSceneValue(\.document, document)
        .focusedSceneValue(\.editorState, state)
        .focusedSceneValue(\.playbackEngine, engine)
        .focusedSceneValue(\.showExport, { isShowingExport = true })
        .onAppear {
            engine.editorState = state
            document.undoManager = undoManager
            pushTimelineToEngine()
        }
        .onChange(of: undoManager) { _, new in
            document.undoManager = new
        }
        // One hook for every edit: the document bumps `revision` on any mutation.
        .onChange(of: document.revision) { _, _ in
            pushTimelineToEngine()
        }
        .onChange(of: state.playhead) { _, _ in
            engine.setNeedsRedraw()
        }
    }

    /// Hands the engine a fresh snapshot of what to render.
    private func pushTimelineToEngine() {
        engine.update(sequence: document.activeSequence, media: document.project.media)
        engine.setNeedsRedraw()
    }

    private var actions: EditorActions {
        EditorActions(document: document, state: state, engine: engine)
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button {
                actions.importMedia()
            } label: {
                Label("Import", systemImage: "square.and.arrow.down")
            }
            .help("Import media (⌘I)")
        }

        ToolbarItemGroup {
            Button {
                actions.splitAtPlayhead()
            } label: {
                Label("Split", systemImage: "scissors")
            }
            .help("Split at playhead (⌘K)")

            Button {
                isShowingExport = true
            } label: {
                Label("Export", systemImage: "square.and.arrow.up")
            }
            .help("Export movie (⌘E)")
        }
    }
}
