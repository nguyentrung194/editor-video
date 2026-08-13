import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    /// Declared in Config/Info.plist under UTExportedTypeDeclarations.
    static let veditProject = UTType(exportedAs: "com.trung.videoeditor.project")
}

/// The document. Owns the `Project` value and is the only place it is mutated.
///
/// Every edit goes through `mutate(_:_:)`, which registers the inverse with the
/// window's `UndoManager`. That keeps undo correct by construction — there is no
/// second code path that can change the project without recording an undo step.
final class ProjectDocument: ReferenceFileDocument {
    typealias Snapshot = Project

    @Published private(set) var project: Project

    /// Bumped on every mutation so views can cheaply observe "something changed"
    /// without diffing the whole project tree.
    @Published private(set) var revision: Int = 0

    /// Supplied by the window's environment once the UI is on screen.
    weak var undoManager: UndoManager?

    static var readableContentTypes: [UTType] { [.veditProject] }
    static var writableContentTypes: [UTType] { [.veditProject] }

    init() {
        project = .starter()
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        project = try ProjectDocument.decoder.decode(Project.self, from: data)

        guard project.formatVersion <= Project.currentFormatVersion else {
            throw CocoaError(.fileReadUnknown)
        }
        if project.sequences.isEmpty {
            let sequence = EditSequence(name: "Sequence 1", format: .hd1080p30)
            project.sequences = [sequence]
            project.activeSequenceID = sequence.id
        }
    }

    func snapshot(contentType: UTType) throws -> Project { project }

    func fileWrapper(snapshot: Project, configuration: WriteConfiguration) throws -> FileWrapper {
        let data = try ProjectDocument.encoder.encode(snapshot)
        return FileWrapper(regularFileWithContents: data)
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    // MARK: - Mutation

    /// Applies `body` to the project and registers the inverse as an undo step.
    ///
    /// Coalescing is deliberately not attempted here; continuous gestures (clip
    /// drags, slider scrubs) should call `beginInteractive`/`endInteractive` so
    /// the whole gesture lands as a single undo entry.
    func mutate(_ actionName: String, _ body: (inout Project) -> Void) {
        let before = project
        var draft = project
        body(&draft)
        guard draft != project else { return }

        project = draft
        revision &+= 1

        guard !isInteractive else { return }
        registerUndo(to: before, actionName: actionName)
    }

    private func registerUndo(to state: Project, actionName: String) {
        undoManager?.registerUndo(withTarget: self) { document in
            let redoTarget = document.project
            document.project = state
            document.revision &+= 1
            document.registerUndo(to: redoTarget, actionName: actionName)
        }
        undoManager?.setActionName(actionName)
    }

    // MARK: - Interactive gestures

    private var isInteractive = false
    private var interactiveBaseline: Project?
    private var interactiveName: String = ""

    /// Starts a gesture. Intermediate `mutate` calls update the project without
    /// polluting the undo stack; `endInteractive()` records one step for the whole thing.
    func beginInteractive(_ actionName: String) {
        guard !isInteractive else { return }
        isInteractive = true
        interactiveBaseline = project
        interactiveName = actionName
    }

    func endInteractive() {
        guard isInteractive, let baseline = interactiveBaseline else { return }
        isInteractive = false
        interactiveBaseline = nil
        guard baseline != project else { return }
        registerUndo(to: baseline, actionName: interactiveName)
    }

    /// Abandons a gesture, restoring the state captured at `beginInteractive`.
    func cancelInteractive() {
        guard isInteractive, let baseline = interactiveBaseline else { return }
        isInteractive = false
        interactiveBaseline = nil
        project = baseline
        revision &+= 1
    }

    // MARK: - Convenience accessors

    var activeSequence: EditSequence? { project.activeSequence }

    var sequenceFormat: VideoFormat { project.activeSequence?.format ?? .hd1080p30 }

    var frameRate: FrameRate { sequenceFormat.frameRate }

    /// Applies `body` to the active sequence, if there is one.
    func mutateActiveSequence(_ actionName: String, _ body: (inout EditSequence) -> Void) {
        mutate(actionName) { project in
            guard let index = project.activeSequenceIndex else { return }
            body(&project.sequences[index])
        }
    }

    func mediaItem(_ id: UUID?) -> MediaItem? { project.mediaItem(id) }
}
