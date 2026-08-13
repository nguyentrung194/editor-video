import SwiftUI
import UniformTypeIdentifiers

/// The media pool: everything imported into the project.
struct MediaPoolView: View {
    @ObservedObject var document: ProjectDocument
    @ObservedObject var state: EditorState
    @ObservedObject var engine: PlaybackEngine
    @StateObject private var thumbnails = ThumbnailCache.shared

    @State private var selection: Set<UUID> = []
    @State private var searchText: String = ""

    private var actions: EditorActions {
        EditorActions(document: document, state: state, engine: engine)
    }

    private var filtered: [MediaItem] {
        guard !searchText.isEmpty else { return document.project.media }
        return document.project.media.filter {
            $0.name.localizedCaseInsensitiveContains(searchText)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header

            if document.project.media.isEmpty {
                emptyState
            } else {
                list
            }

            footer
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var header: some View {
        HStack(spacing: 6) {
            Text("Media")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            Spacer()
            Button {
                actions.importMedia()
            } label: {
                Image(systemName: "plus")
            }
            .buttonStyle(.borderless)
            .help("Import media (⌘I)")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.bar)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "film.stack")
                .font(.system(size: 28))
                .foregroundStyle(.tertiary)
            Text("No media yet")
                .font(.system(size: 12, weight: .medium))
            Text("Import video or audio to get started.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Import Media…") { actions.importMedia() }
                .controlSize(.small)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var list: some View {
        List(selection: $selection) {
            ForEach(filtered) { item in
                MediaRow(item: item, thumbnails: thumbnails)
                    .tag(item.id)
                    .contextMenu {
                        Button("Append to Timeline") { actions.append(mediaIDs: [item.id]) }
                        Button("Reveal in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([item.resolveURL()])
                        }
                        Divider()
                        Button("Remove from Project", role: .destructive) {
                            actions.removeMedia([item.id])
                        }
                    }
                    // A double-click appends, matching the habit from other NLEs.
                    .onTapGesture(count: 2) { actions.append(mediaIDs: [item.id]) }
                    .draggable(MediaDragPayload(mediaID: item.id))
            }
        }
        .listStyle(.inset)
        .searchable(text: $searchText, placement: .sidebar, prompt: "Filter media")
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Text("\(document.project.media.count) item\(document.project.media.count == 1 ? "" : "s")")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
            Spacer()
            Button("Append") { actions.append(mediaIDs: Array(selection)) }
                .controlSize(.small)
                .disabled(selection.isEmpty)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.bar)
    }
}

// MARK: - Row

private struct MediaRow: View {
    let item: MediaItem
    @ObservedObject var thumbnails: ThumbnailCache

    var body: some View {
        HStack(spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 3)
                    .fill(Color.black.opacity(0.35))
                if let poster = thumbnails.poster(for: item) {
                    Image(nsImage: poster)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 3))
                } else {
                    Image(systemName: item.hasVideo ? "film" : "waveform")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 52, height: 30)

            VStack(alignment: .leading, spacing: 1) {
                Text(item.name)
                    .font(.system(size: 12))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(item.summary)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            Text(item.durationDisplay)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Drag payload

/// What a media pool row carries when dragged onto the timeline.
struct MediaDragPayload: Codable, Transferable {
    var mediaID: UUID

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .veditMediaReference)
    }
}

extension UTType {
    static let veditMediaReference = UTType(exportedAs: "com.trung.videoeditor.media-reference")
}
