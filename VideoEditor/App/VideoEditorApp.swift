import SwiftUI

@main
struct VideoEditorApp: App {
    init() {
        #if DEBUG
        // Both run and exit only when their env var is set; no-ops otherwise.
        SelfTest.runIfRequested()
        UIRender.runIfRequested()
        #endif
    }

    var body: some Scene {
        DocumentGroup(newDocument: { ProjectDocument() }) { file in
            WorkspaceView(document: file.document)
        }
        .commands {
            EditorCommands()
        }

        Settings {
            SettingsView()
        }
    }
}

// MARK: - Focused values
//
// Menu commands live outside the document's view hierarchy, so the focused
// window publishes what the menus need to act on.

struct FocusedDocumentKey: FocusedValueKey {
    typealias Value = ProjectDocument
}

struct FocusedEditorStateKey: FocusedValueKey {
    typealias Value = EditorState
}

struct FocusedEngineKey: FocusedValueKey {
    typealias Value = PlaybackEngine
}

struct FocusedExportRequestKey: FocusedValueKey {
    /// Set by the workspace so ⌘E can raise its export sheet.
    typealias Value = () -> Void
}

extension FocusedValues {
    var document: ProjectDocument? {
        get { self[FocusedDocumentKey.self] }
        set { self[FocusedDocumentKey.self] = newValue }
    }

    var editorState: EditorState? {
        get { self[FocusedEditorStateKey.self] }
        set { self[FocusedEditorStateKey.self] = newValue }
    }

    var playbackEngine: PlaybackEngine? {
        get { self[FocusedEngineKey.self] }
        set { self[FocusedEngineKey.self] = newValue }
    }

    var showExport: (() -> Void)? {
        get { self[FocusedExportRequestKey.self] }
        set { self[FocusedExportRequestKey.self] = newValue }
    }
}
