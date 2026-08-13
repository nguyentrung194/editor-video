import AVFoundation
import Foundation

/// Plays the timeline's audio tracks during preview.
///
/// Uses a fixed pool of voices — `player -> varispeed -> mixer` — so starting
/// playback schedules into already-attached nodes instead of rewiring the graph,
/// which would glitch on every transport hit. Voices are claimed per clip at
/// play time and released on stop.
final class AudioPlaybackEngine {

    /// Simultaneous audio clips. Beyond this, the quietest are dropped.
    private static let voiceCount = 8
    /// How far ahead of the playhead clips get scheduled.
    private static let scheduleWindowSeconds: Double = 30

    private struct Voice {
        let player: AVAudioPlayerNode
        let varispeed: AVAudioUnitVarispeed
    }

    private let engine = AVAudioEngine()
    private var voices: [Voice] = []
    private var files: [UUID: AVAudioFile] = [:]
    private var isConfigured = false

    private(set) var lastError: String?

    // MARK: - Lifecycle

    private func configureIfNeeded() {
        guard !isConfigured else { return }

        let format = engine.outputNode.outputFormat(forBus: 0)
        // A zero sample rate means no usable output device yet; try again later.
        guard format.sampleRate > 0 else { return }

        for _ in 0 ..< AudioPlaybackEngine.voiceCount {
            let player = AVAudioPlayerNode()
            let varispeed = AVAudioUnitVarispeed()
            engine.attach(player)
            engine.attach(varispeed)
            engine.connect(player, to: varispeed, format: nil)
            engine.connect(varispeed, to: engine.mainMixerNode, format: nil)
            voices.append(Voice(player: player, varispeed: varispeed))
        }
        isConfigured = true
    }

    private func startEngineIfNeeded() -> Bool {
        configureIfNeeded()
        guard isConfigured else { return false }
        guard !engine.isRunning else { return true }
        do {
            try engine.start()
            lastError = nil
            return true
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    // MARK: - Transport

    /// Schedules every segment that sounds at or after `frame` and starts them
    /// against a single common start time, so tracks stay in sync with each other.
    func play(segments: [AudioSegment],
              media: [UUID: MediaItem],
              fromFrame frame: Int64,
              frameRate: FrameRate) {
        stop()
        guard startEngineIfNeeded() else { return }

        let outputRate = engine.outputNode.outputFormat(forBus: 0).sampleRate
        guard outputRate > 0, let renderTime = engine.outputNode.lastRenderTime,
              renderTime.isSampleTimeValid else { return }

        // A small lead-in so the first schedule isn't already in the past.
        let leadInSeconds = 0.1
        let baseSampleTime = renderTime.sampleTime + AVAudioFramePosition(leadInSeconds * outputRate)
        let playheadSeconds = frameRate.seconds(forFrames: frame)
        let windowEnd = playheadSeconds + AudioPlaybackEngine.scheduleWindowSeconds

        var voiceIndex = 0
        for segment in segments {
            guard voiceIndex < voices.count else { break }
            guard segment.gain > 0, segment.speed > 0 else { continue }
            guard let item = media[segment.mediaID] else { continue }
            guard let file = audioFile(for: item) else { continue }

            let clipStartSeconds = frameRate.seconds(forFrames: segment.timelineRange.lowerBound)
            let clipEndSeconds = frameRate.seconds(forFrames: segment.timelineRange.upperBound)
            guard clipEndSeconds > playheadSeconds, clipStartSeconds < windowEnd else { continue }

            // Where in this clip the playhead currently sits.
            let enterSeconds = max(clipStartSeconds, playheadSeconds)
            let delaySeconds = enterSeconds - playheadSeconds
            let intoClip = enterSeconds - clipStartSeconds
            let timelineDuration = min(clipEndSeconds, windowEnd) - enterSeconds
            guard timelineDuration > 0.001 else { continue }

            // Timeline seconds -> source seconds, then -> source sample frames.
            let fileRate = file.processingFormat.sampleRate
            let sourceOffset = segment.sourceStartSeconds + intoClip * segment.speed
            let sourceDuration = timelineDuration * segment.speed

            let startSample = AVAudioFramePosition((sourceOffset * fileRate).rounded())
            var sampleCount = AVAudioFrameCount((sourceDuration * fileRate).rounded())
            let available = file.length - startSample
            guard available > 0 else { continue }
            sampleCount = min(sampleCount, AVAudioFrameCount(available))
            guard sampleCount > 0 else { continue }

            let voice = voices[voiceIndex]
            voiceIndex += 1

            voice.varispeed.rate = Float(segment.speed)
            voice.player.volume = Float(segment.gain)
            voice.player.pan = Float(max(-1, min(1, segment.pan)))

            let when = AVAudioTime(
                sampleTime: baseSampleTime + AVAudioFramePosition(delaySeconds * outputRate),
                atRate: outputRate
            )
            voice.player.scheduleSegment(file,
                                         startingFrame: startSample,
                                         frameCount: sampleCount,
                                         at: when,
                                         completionHandler: nil)
            voice.player.play()
        }
    }

    func stop() {
        for voice in voices {
            voice.player.stop()
            voice.player.reset()
        }
    }

    /// Releases the audio device. Called when the last editor window closes.
    func shutdown() {
        stop()
        if engine.isRunning { engine.stop() }
        files.removeAll()
    }

    // MARK: - Files

    private func audioFile(for item: MediaItem) -> AVAudioFile? {
        if let cached = files[item.id] { return cached }
        let url = item.resolveURL()
        let didStart = url.startAccessingSecurityScopedResource()
        defer { if didStart { url.stopAccessingSecurityScopedResource() } }

        guard let file = try? AVAudioFile(forReading: url) else {
            // Compressed formats AVAudioFile can't open (many .mov variants)
            // simply stay silent in preview; export still handles them.
            return nil
        }
        files[item.id] = file
        return file
    }

    func flush(mediaID: UUID) {
        files.removeValue(forKey: mediaID)
    }
}
