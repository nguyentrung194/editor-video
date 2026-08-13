import AppKit
import SwiftUI

/// Export settings and progress.
struct ExportSheet: View {
    @ObservedObject var document: ProjectDocument
    @ObservedObject var state: EditorState
    @ObservedObject var session: ExportSession

    @Environment(\.dismiss) private var dismiss
    @State private var settings: ExportSettings
    @State private var useMarkedRange: Bool

    init(document: ProjectDocument, state: EditorState, session: ExportSession) {
        self.document = document
        self.state = state
        self.session = session
        _settings = State(initialValue: .matching(format: document.sequenceFormat))
        _useMarkedRange = State(initialValue: state.markedRange != nil)
    }

    private var sequence: EditSequence? { document.activeSequence }

    private var exportRange: Range<Int64> {
        if useMarkedRange, let marked = state.markedRange { return marked }
        return 0 ..< max(sequence?.duration ?? 0, 1)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Export Movie")
                .font(.headline)
                .padding(.horizontal, 20)
                .padding(.top, 18)
                .padding(.bottom, 12)

            Form {
                Section {
                    Picker("Codec", selection: $settings.codec) {
                        ForEach(ExportSettings.Codec.allCases) { codec in
                            Text(codec.displayName).tag(codec)
                        }
                    }

                    Picker("Container", selection: $settings.container) {
                        ForEach(ExportSettings.Container.allCases) { container in
                            Text(container.displayName).tag(container)
                        }
                    }

                    if settings.codec.usesBitrate {
                        HStack {
                            Text("Bitrate")
                            Slider(value: $settings.bitrateMbps, in: 2 ... 200)
                            Text("\(Int(settings.bitrateMbps)) Mb/s")
                                .font(.system(size: 11, design: .monospaced))
                                .frame(width: 70, alignment: .trailing)
                        }
                    }
                }

                Section {
                    LabeledContent("Resolution", value: "\(settings.width)×\(settings.height)")
                    LabeledContent("Frame Rate", value: settings.frameRate.displayName)

                    Toggle("Include audio", isOn: $settings.includeAudio)

                    if state.markedRange != nil {
                        Toggle("Marked range only", isOn: $useMarkedRange)
                    }

                    LabeledContent("Range") {
                        Text("\(Timecode.string(frames: exportRange.lowerBound, rate: settings.frameRate)) – \(Timecode.string(frames: exportRange.upperBound, rate: settings.frameRate))")
                            .font(.system(size: 11, design: .monospaced))
                    }
                }

                if session.phase.isBusy || session.phase == .finished {
                    Section {
                        ProgressView(value: session.progress)
                        Text(session.detail)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }

                if case .failed(let message) = session.phase {
                    Section {
                        Label(message, systemImage: "xmark.octagon")
                            .foregroundStyle(.red)
                            .font(.system(size: 11))
                    }
                }

                if let warning = session.warning {
                    Section {
                        Label(warning, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                            .font(.system(size: 11))
                    }
                }
            }
            .formStyle(.grouped)

            Divider()

            HStack {
                if session.phase == .finished, let url = session.outputURL {
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                }

                Spacer()

                Button("Close") {
                    session.reset()
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                if session.phase.isBusy {
                    Button("Cancel Export", role: .destructive) { session.cancel() }
                } else {
                    Button("Export…") { chooseDestinationAndStart() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(sequence == nil || (sequence?.duration ?? 0) == 0)
                }
            }
            .padding(16)
        }
        .frame(width: 470)
        .onChange(of: settings.codec) { _, _ in settings = settings.normalized }
    }

    private func chooseDestinationAndStart() {
        guard let sequence else { return }
        let normalized = settings.normalized

        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(sequence.name).\(normalized.container.fileExtension)"
        panel.allowedContentTypes = [normalized.container == .quickTime ? .quickTimeMovie : .mpeg4Movie]
        panel.canCreateDirectories = true
        panel.message = "Choose where to write the exported movie."

        guard panel.runModal() == .OK, let url = panel.url else { return }

        var finalSettings = normalized
        finalSettings.range = exportRange
        session.start(sequence: sequence,
                      media: document.project.media,
                      settings: finalSettings,
                      to: url)
    }
}
