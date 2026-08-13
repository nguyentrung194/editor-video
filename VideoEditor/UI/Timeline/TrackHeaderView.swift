import SwiftUI

/// The per-track control strip down the left edge of the timeline.
struct TrackHeaderView: View {
    let track: Track
    let isTargeted: Bool
    let onToggleEnabled: () -> Void
    let onToggleLock: () -> Void
    let onToggleMute: () -> Void
    let onToggleSolo: () -> Void
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            VStack(alignment: .leading, spacing: 2) {
                Text(track.name)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(track.isEnabled ? .primary : .tertiary)
                Text("\(track.clips.count) clip\(track.clips.count == 1 ? "" : "s")")
                    .font(.system(size: 9))
                    .foregroundStyle(.tertiary)
            }

            Spacer(minLength: 0)

            VStack(spacing: 2) {
                HStack(spacing: 2) {
                    toggle(symbol: track.isEnabled ? "eye" : "eye.slash",
                           isOn: track.isEnabled,
                           help: track.isEnabled ? "Hide track" : "Show track",
                           action: onToggleEnabled)

                    toggle(symbol: track.isLocked ? "lock.fill" : "lock.open",
                           isOn: track.isLocked,
                           tint: .orange,
                           help: track.isLocked ? "Unlock track" : "Lock track",
                           action: onToggleLock)
                }

                if track.kind == .audio {
                    HStack(spacing: 2) {
                        toggle(symbol: "speaker.slash.fill",
                               isOn: track.isMuted,
                               tint: .red,
                               help: track.isMuted ? "Unmute" : "Mute",
                               action: onToggleMute)

                        toggle(symbol: "headphones",
                               isOn: track.isSoloed,
                               tint: .yellow,
                               help: track.isSoloed ? "Unsolo" : "Solo",
                               action: onToggleSolo)
                    }
                }
            }
        }
        .padding(.horizontal, 8)
        .frame(width: TimelineGeometry.headerWidth, height: track.height)
        .background(
            Rectangle()
                .fill(isTargeted ? Color.accentColor.opacity(0.18)
                                 : Color(nsColor: .controlBackgroundColor))
        )
        .overlay(alignment: .bottom) { Divider() }
        .overlay(alignment: .trailing) { Divider() }
        .contextMenu {
            Button("Remove Track", role: .destructive, action: onRemove)
        }
    }

    private func toggle(symbol: String,
                        isOn: Bool,
                        tint: Color = .accentColor,
                        help: String,
                        action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 9))
                .frame(width: 18, height: 15)
                .foregroundStyle(isOn ? tint : Color.secondary)
        }
        .buttonStyle(.borderless)
        .help(help)
    }
}
