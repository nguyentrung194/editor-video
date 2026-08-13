import CoreGraphics
import Foundation

/// Turns "sequence, at frame N" into a flat list of things to draw and play.
///
/// This is the only place that knows how tracks stack, how fades fold into
/// opacity, and how timeline frames map onto source frames. The compositor and
/// the audio engine consume its output and nothing else.
enum CompositionResolver {

    /// Layers to draw for `frame`, ordered bottom-first.
    ///
    /// Video tracks are stored top-first (V2 above V1, as an NLE displays them),
    /// so the draw order is the reverse of the stored order.
    static func videoLayers(sequence: EditSequence,
                            frame: Int64,
                            media: [UUID: MediaItem]) -> [RenderLayer] {
        var layers: [RenderLayer] = []
        let sequenceRate = sequence.frameRate

        for track in sequence.videoTracks.reversed() {
            guard track.isEnabled else { continue }
            guard let clip = track.clip(at: frame) else { continue }
            guard let mediaID = clip.mediaID, let item = media[mediaID], item.hasVideo else { continue }

            let opacity = clip.opacity * clip.fadeMultiplier(atTimelineFrame: frame)
            guard opacity > 0.001 else { continue }

            let sourceFrame = clip.sourceFrame(forTimelineFrame: frame,
                                               sequenceRate: sequenceRate,
                                               sourceRate: item.frameRate)

            layers.append(RenderLayer(
                clipID: clip.id,
                mediaID: mediaID,
                sourceFrame: max(0, min(sourceFrame, max(item.durationFrames - 1, 0))),
                sourceRate: item.frameRate,
                sourceSize: item.naturalSize,
                opacity: opacity,
                blendMode: clip.blendMode,
                transform: clip.transform,
                color: clip.color
            ))
        }
        return layers
    }

    /// Audio clips overlapping `range`, with track gain and solo already folded in.
    static func audioSegments(sequence: EditSequence,
                              range: Range<Int64>,
                              media: [UUID: MediaItem]) -> [AudioSegment] {
        let sequenceRate = sequence.frameRate
        let audioTracks = sequence.audioTracks
        let hasSolo = audioTracks.contains { $0.isSoloed }

        var segments: [AudioSegment] = []
        for track in audioTracks {
            guard track.isEnabled, !track.isMuted else { continue }
            if hasSolo && !track.isSoloed { continue }

            for clip in track.clips(overlapping: range) {
                guard let mediaID = clip.mediaID, let item = media[mediaID], item.hasAudio else { continue }
                guard !clip.audio.isMuted else { continue }

                // sourceStart is in the media's frames; audio scheduling wants seconds.
                let sourceStartSeconds = item.frameRate.seconds(forFrames: clip.sourceStart)

                segments.append(AudioSegment(
                    clipID: clip.id,
                    mediaID: mediaID,
                    timelineRange: clip.start ..< clip.endFrame,
                    sourceStartSeconds: sourceStartSeconds,
                    speed: clip.speed,
                    gain: clip.audio.linearGain,
                    pan: clip.audio.pan
                ))
            }
            _ = sequenceRate
        }
        return segments
    }

    /// Media the engine should keep decoders warm for around `frame`.
    /// Used to spin up streams before the playhead reaches them.
    static func mediaNeeded(sequence: EditSequence,
                            around frame: Int64,
                            lookahead: Int64) -> Set<UUID> {
        let window = max(0, frame - 12) ..< (frame + lookahead)
        var needed: Set<UUID> = []
        for track in sequence.tracks where track.isEnabled {
            for clip in track.clips(overlapping: window) {
                if let mediaID = clip.mediaID { needed.insert(mediaID) }
            }
        }
        return needed
    }
}
