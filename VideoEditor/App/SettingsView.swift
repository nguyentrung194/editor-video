import SwiftUI

/// App preferences. Everything here is a user default rather than project data,
/// so it survives across documents.
struct SettingsView: View {
    @AppStorage("preview.quality") private var previewQuality: PreviewQuality = .full
    @AppStorage("preview.maxFPS") private var maxPreviewFPS: Int = 60
    @AppStorage("timeline.defaultTrackHeight") private var defaultTrackHeight: Double = 64
    @AppStorage("timeline.snapping") private var snappingDefault: Bool = true
    @AppStorage("export.defaultCodec") private var defaultCodec: String = ExportSettings.Codec.h264.rawValue

    var body: some View {
        TabView {
            playbackTab
                .tabItem { Label("Playback", systemImage: "play.rectangle") }
            timelineTab
                .tabItem { Label("Timeline", systemImage: "timeline.selection") }
            exportTab
                .tabItem { Label("Export", systemImage: "square.and.arrow.up") }
        }
        .frame(width: 440, height: 260)
    }

    private var playbackTab: some View {
        Form {
            Picker("Preview quality", selection: $previewQuality) {
                ForEach(PreviewQuality.allCases) { quality in
                    Text(quality.displayName).tag(quality)
                }
            }
            Text("Lower quality decodes fewer pixels per frame, which helps on 4K source material.")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)

            Picker("Maximum preview frame rate", selection: $maxPreviewFPS) {
                Text("30 fps").tag(30)
                Text("60 fps").tag(60)
                Text("120 fps").tag(120)
            }
        }
        .formStyle(.grouped)
    }

    private var timelineTab: some View {
        Form {
            Toggle("Snapping on by default", isOn: $snappingDefault)

            HStack {
                Text("Default track height")
                Slider(value: $defaultTrackHeight, in: 40 ... 140)
                Text("\(Int(defaultTrackHeight)) pt")
                    .font(.system(size: 11, design: .monospaced))
                    .frame(width: 50, alignment: .trailing)
            }
        }
        .formStyle(.grouped)
    }

    private var exportTab: some View {
        Form {
            Picker("Default codec", selection: $defaultCodec) {
                ForEach(ExportSettings.Codec.allCases) { codec in
                    Text(codec.displayName).tag(codec.rawValue)
                }
            }
            Text("Export always renders through the same compositor the preview uses, so a graded frame matches what you saw.")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
    }
}

enum PreviewQuality: String, CaseIterable, Identifiable {
    case full
    case half
    case quarter

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .full:    return "Full"
        case .half:    return "Half"
        case .quarter: return "Quarter"
        }
    }

    var scale: Double {
        switch self {
        case .full:    return 1
        case .half:    return 0.5
        case .quarter: return 0.25
        }
    }
}
