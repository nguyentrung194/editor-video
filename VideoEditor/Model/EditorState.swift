import Combine
import SwiftUI

/// Per-window UI state: where the playhead is, what's selected, how far the
/// timeline is zoomed. None of this belongs in the document — it isn't saved
/// and two windows on the same project would each want their own.
final class EditorState: ObservableObject {
    @Published var playhead: Int64 = 0
    @Published var selection: Set<UUID> = []
    @Published var selectedTrackID: UUID?

    /// Horizontal timeline zoom, in points per frame.
    @Published var pixelsPerFrame: Double = 6.0

    @Published var snappingEnabled: Bool = true
    @Published var tool: EditTool = .select

    /// Mark in/out on the timeline, used by export range and ripple operations.
    @Published var markIn: Int64?
    @Published var markOut: Int64?

    /// Clip whose parameters the inspector is showing.
    @Published var inspectedClipID: UUID?

    /// Set while a drag is in flight, so the timeline can draw a preview
    /// without committing the move on every mouse-moved event.
    @Published var dragPreview: DragPreview?

    @Published var statusMessage: String = ""

    static let minPixelsPerFrame: Double = 0.05
    static let maxPixelsPerFrame: Double = 60.0

    func zoom(by factor: Double) {
        pixelsPerFrame = min(max(pixelsPerFrame * factor,
                                 EditorState.minPixelsPerFrame),
                             EditorState.maxPixelsPerFrame)
    }

    /// Fits `duration` frames into `width` points, leaving a little headroom.
    func zoomToFit(duration: Int64, width: Double) {
        guard duration > 0, width > 0 else { return }
        pixelsPerFrame = min(max(width / Double(duration) * 0.95,
                                 EditorState.minPixelsPerFrame),
                             EditorState.maxPixelsPerFrame)
    }

    func select(_ id: UUID, additive: Bool) {
        if additive {
            if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
        } else {
            selection = [id]
        }
        inspectedClipID = selection.count == 1 ? selection.first : nil
    }

    func clearSelection() {
        selection.removeAll()
        inspectedClipID = nil
    }

    /// The range export and ripple-delete operate on, or nil if no marks are set.
    var markedRange: Range<Int64>? {
        guard let markIn, let markOut, markOut > markIn else { return nil }
        return markIn ..< markOut
    }

    func post(_ message: String) {
        statusMessage = message
    }
}

enum EditTool: String, CaseIterable, Identifiable {
    case select
    case blade
    case slip
    case hand

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .select: return "Select"
        case .blade:  return "Blade"
        case .slip:   return "Slip"
        case .hand:   return "Hand"
        }
    }

    var symbolName: String {
        switch self {
        case .select: return "cursorarrow"
        case .blade:  return "scissors"
        case .slip:   return "arrow.left.and.right.square"
        case .hand:   return "hand.raised"
        }
    }

    var shortcut: KeyEquivalent {
        switch self {
        case .select: return "a"
        case .blade:  return "b"
        case .slip:   return "y"
        case .hand:   return "h"
        }
    }
}

/// A move or trim in progress, rendered as a ghost until the mouse comes up.
struct DragPreview: Equatable {
    enum Mode: Equatable {
        case move
        case trimStart
        case trimEnd
    }

    var clipID: UUID
    var mode: Mode
    var proposedStart: Int64
    var proposedDuration: Int64
    var proposedTrackID: UUID
    var isValid: Bool
}
