import SwiftUI

/// Parameters for whatever is selected — a clip, or the sequence itself.
struct InspectorView: View {
    @ObservedObject var document: ProjectDocument
    @ObservedObject var state: EditorState
    @ObservedObject var engine: PlaybackEngine

    private var selectedClip: (clip: Clip, trackID: UUID)? {
        guard let id = state.inspectedClipID ?? state.selection.first,
              let sequence = document.activeSequence,
              let location = sequence.clip(id) else { return nil }
        return (sequence.tracks[location.trackIndex].clips[location.clipIndex],
                sequence.tracks[location.trackIndex].id)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let selection = selectedClip {
                        clipSections(clip: selection.clip)
                    } else {
                        sequenceSection
                    }
                }
                .padding(12)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var header: some View {
        HStack {
            Text(selectedClip == nil ? "Sequence" : "Clip")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            Spacer()
            if state.selection.count > 1 {
                Text("\(state.selection.count) selected")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.bar)
    }

    // MARK: - EditSequence

    @ViewBuilder
    private var sequenceSection: some View {
        if let sequence = document.activeSequence {
            InspectorGroup("Sequence") {
                LabeledContent("Name") {
                    TextField("", text: Binding(
                        get: { sequence.name },
                        set: { newValue in
                            document.mutateActiveSequence("Rename Sequence") { $0.name = newValue }
                        }
                    ))
                    .textFieldStyle(.roundedBorder)
                }

                LabeledContent("Format", value: sequence.format.displayName)
                LabeledContent("Duration",
                               value: Timecode.string(frames: sequence.duration,
                                                      rate: sequence.frameRate))
                LabeledContent("Tracks", value: "\(sequence.videoTracks.count) video, \(sequence.audioTracks.count) audio")
            }

            InspectorGroup("Resolution") {
                Picker("Preset", selection: Binding(
                    get: { presetIndex(for: sequence.format) },
                    set: { index in
                        guard index >= 0, index < VideoFormat.presets.count else { return }
                        let format = VideoFormat.presets[index].1
                        document.mutateActiveSequence("Change Format") { $0.format = format }
                        engine.setNeedsRedraw()
                    }
                )) {
                    ForEach(Array(VideoFormat.presets.enumerated()), id: \.offset) { index, preset in
                        Text(preset.0).tag(index)
                    }
                    Text("Custom").tag(-1)
                }
                .pickerStyle(.menu)
            }

            if let error = engine.engineError {
                InspectorGroup("Engine") {
                    Text(error)
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                }
            }
        }
    }

    private func presetIndex(for format: VideoFormat) -> Int {
        VideoFormat.presets.firstIndex { $0.1 == format } ?? -1
    }

    // MARK: - Clip

    @ViewBuilder
    private func clipSections(clip: Clip) -> some View {
        InspectorGroup("Clip") {
            LabeledContent("Name") {
                TextField("", text: binding(clip, \.name))
                    .textFieldStyle(.roundedBorder)
            }
            LabeledContent("Source", value: document.mediaItem(clip.mediaID)?.name ?? "—")
            LabeledContent("Start",
                           value: Timecode.string(frames: clip.start, rate: document.frameRate))
            LabeledContent("Duration",
                           value: Timecode.string(frames: clip.duration, rate: document.frameRate))

            Picker("Colour", selection: binding(clip, \.colorTag)) {
                ForEach(Array(ClipColor.palette.enumerated()), id: \.offset) { index, entry in
                    Text(entry.name).tag(index)
                }
            }
        }

        if clip.kind == .video {
            InspectorGroup("Compositing") {
                slider("Opacity", binding(clip, \.opacity), 0 ... 1, format: .percent)
                Picker("Blend", selection: binding(clip, \.blendMode)) {
                    ForEach(BlendMode.allCases, id: \.self) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                stepperFrames("Fade In", binding(clip, \.fadeInFrames), max: clip.duration)
                stepperFrames("Fade Out", binding(clip, \.fadeOutFrames), max: clip.duration)
            }

            InspectorGroup("Transform") {
                slider("Position X", binding(clip, \.transform.positionX), -1 ... 1)
                slider("Position Y", binding(clip, \.transform.positionY), -1 ... 1)
                slider("Scale X", binding(clip, \.transform.scaleX), 0.05 ... 4)
                slider("Scale Y", binding(clip, \.transform.scaleY), 0.05 ... 4)
                slider("Rotation", binding(clip, \.transform.rotation), -180 ... 180, format: .degrees)
            }

            InspectorGroup("Crop") {
                slider("Left", binding(clip, \.transform.cropLeft), 0 ... 0.9, format: .percent)
                slider("Right", binding(clip, \.transform.cropRight), 0 ... 0.9, format: .percent)
                slider("Top", binding(clip, \.transform.cropTop), 0 ... 0.9, format: .percent)
                slider("Bottom", binding(clip, \.transform.cropBottom), 0 ... 0.9, format: .percent)
            }

            InspectorGroup("Colour") {
                slider("Exposure", binding(clip, \.color.exposure), -3 ... 3, format: .stops)
                slider("Contrast", binding(clip, \.color.contrast), -1 ... 1)
                slider("Saturation", binding(clip, \.color.saturation), -1 ... 1)
                slider("Temperature", binding(clip, \.color.temperature), -1 ... 1)
                slider("Tint", binding(clip, \.color.tint), -1 ... 1)
                slider("Highlights", binding(clip, \.color.highlights), -1 ... 1)
                slider("Shadows", binding(clip, \.color.shadows), -1 ... 1)

                Button("Reset Colour") {
                    update(clip.id) { $0.color = .neutral }
                }
                .controlSize(.small)
            }
        }

        if clip.kind == .audio {
            InspectorGroup("Audio") {
                slider("Gain", binding(clip, \.audio.gainDB), -48 ... 12, format: .decibels)
                slider("Pan", binding(clip, \.audio.pan), -1 ... 1)
                Toggle("Mute", isOn: binding(clip, \.audio.isMuted))
            }
        }

        InspectorGroup("Speed") {
            slider("Rate", binding(clip, \.speed), 0.1 ... 4, format: .multiplier)
            Text("Changing speed keeps the clip's timeline length and reads through the source faster or slower.")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
        }
    }

    // MARK: - Binding helpers

    /// A binding onto one field of a clip, routed through the document so every
    /// edit is undoable and the preview refreshes.
    private func binding<Value: Equatable>(_ clip: Clip,
                                           _ keyPath: WritableKeyPath<Clip, Value>) -> Binding<Value> {
        Binding(
            get: {
                guard let sequence = document.activeSequence,
                      let location = sequence.clip(clip.id) else { return clip[keyPath: keyPath] }
                return sequence.tracks[location.trackIndex].clips[location.clipIndex][keyPath: keyPath]
            },
            set: { newValue in
                update(clip.id) { $0[keyPath: keyPath] = newValue }
            }
        )
    }

    private func update(_ clipID: UUID, _ body: @escaping (inout Clip) -> Void) {
        document.mutateActiveSequence("Adjust Clip") { sequence in
            guard let location = sequence.clip(clipID) else { return }
            body(&sequence.tracks[location.trackIndex].clips[location.clipIndex])
        }
        engine.setNeedsRedraw()
    }

    // MARK: - Controls

    private enum ValueFormat {
        case plain, percent, degrees, stops, decibels, multiplier

        func string(_ value: Double) -> String {
            switch self {
            case .plain:      return String(format: "%.2f", value)
            case .percent:    return String(format: "%.0f%%", value * 100)
            case .degrees:    return String(format: "%.1f°", value)
            case .stops:      return String(format: "%+.2f", value)
            case .decibels:   return String(format: "%+.1f dB", value)
            case .multiplier: return String(format: "%.2f×", value)
            }
        }
    }

    private func slider(_ label: String,
                        _ value: Binding<Double>,
                        _ range: ClosedRange<Double>,
                        format: ValueFormat = .plain) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack {
                Text(label).font(.system(size: 11))
                Spacer()
                Text(format.string(value.wrappedValue))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            Slider(value: value, in: range) { editing in
                // One undo entry per drag, not one per pixel.
                if editing { document.beginInteractive("Adjust Clip") } else { document.endInteractive() }
            }
            .controlSize(.small)
        }
    }

    private func stepperFrames(_ label: String,
                               _ value: Binding<Int64>,
                               max maxValue: Int64) -> some View {
        HStack {
            Text(label).font(.system(size: 11))
            Spacer()
            Stepper(value: Binding(
                get: { Int(value.wrappedValue) },
                set: { value.wrappedValue = Int64(Swift.max(0, Swift.min(Int64($0), maxValue))) }
            ), in: 0 ... Int(Swift.max(maxValue, 1))) {
                Text("\(value.wrappedValue) f")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            .controlSize(.small)
        }
    }
}

/// A titled block of inspector controls.
struct InspectorGroup<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased())
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.tertiary)
            content
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6)
            .fill(Color(nsColor: .controlBackgroundColor).opacity(0.6)))
    }
}
