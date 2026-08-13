import AVFoundation
import Foundation

/// Renders the timeline's audio to PCM faster than real time.
///
/// Uses `AVAudioEngine`'s offline manual-rendering mode: the same node graph the
/// preview uses, pulled by us instead of by the audio device. That keeps one
/// mixing implementation rather than two that can disagree.
final class OfflineAudioMixer {

    private let engine = AVAudioEngine()
    private var players: [AVAudioPlayerNode] = []
    private var varispeeds: [AVAudioUnitVarispeed] = []
    private let format: AVAudioFormat
    private let chunkFrames: AVAudioFrameCount = 4096

    /// Total sample frames this mixer will produce.
    let totalFrames: AVAudioFramePosition

    private(set) var setupError: String?

    /// Builds the graph and schedules every segment. Returns nil if there is
    /// nothing audible, so the caller can skip the audio track entirely.
    init?(segments: [AudioSegment],
          media: [UUID: MediaItem],
          range: Range<Int64>,
          frameRate: FrameRate,
          sampleRate: Double,
          channels: Int) {

        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                         sampleRate: sampleRate,
                                         channels: AVAudioChannelCount(max(channels, 1)),
                                         interleaved: false) else { return nil }
        self.format = format

        let rangeStartSeconds = frameRate.seconds(forFrames: range.lowerBound)
        let rangeEndSeconds = frameRate.seconds(forFrames: range.upperBound)
        let durationSeconds = max(rangeEndSeconds - rangeStartSeconds, 0)
        totalFrames = AVAudioFramePosition((durationSeconds * sampleRate).rounded())
        guard totalFrames > 0 else { return nil }

        // Only the segments that actually overlap the export range.
        let audible = segments.filter { segment in
            let start = frameRate.seconds(forFrames: segment.timelineRange.lowerBound)
            let end = frameRate.seconds(forFrames: segment.timelineRange.upperBound)
            return end > rangeStartSeconds && start < rangeEndSeconds
                && segment.gain > 0 && segment.speed > 0
        }
        guard !audible.isEmpty else { return nil }

        // One voice per segment — offline, so there's no device-latency cost to
        // having many, and it avoids the scheduling conflicts a shared pool has.
        var scheduled = 0
        for segment in audible {
            guard let item = media[segment.mediaID] else { continue }
            guard let file = Self.openFile(item) else { continue }

            let clipStart = frameRate.seconds(forFrames: segment.timelineRange.lowerBound)
            let clipEnd = frameRate.seconds(forFrames: segment.timelineRange.upperBound)
            let enter = max(clipStart, rangeStartSeconds)
            let leave = min(clipEnd, rangeEndSeconds)
            let timelineDuration = leave - enter
            guard timelineDuration > 0.001 else { continue }

            let fileRate = file.processingFormat.sampleRate
            let intoClip = enter - clipStart
            let sourceOffset = segment.sourceStartSeconds + intoClip * segment.speed
            let sourceDuration = timelineDuration * segment.speed

            let startSample = AVAudioFramePosition((sourceOffset * fileRate).rounded())
            guard startSample >= 0, startSample < file.length else { continue }
            var sampleCount = AVAudioFrameCount((sourceDuration * fileRate).rounded())
            sampleCount = min(sampleCount, AVAudioFrameCount(file.length - startSample))
            guard sampleCount > 0 else { continue }

            let player = AVAudioPlayerNode()
            let varispeed = AVAudioUnitVarispeed()
            varispeed.rate = Float(segment.speed)

            engine.attach(player)
            engine.attach(varispeed)
            engine.connect(player, to: varispeed, format: file.processingFormat)
            engine.connect(varispeed, to: engine.mainMixerNode, format: nil)

            player.volume = Float(segment.gain)
            player.pan = Float(max(-1, min(1, segment.pan)))

            // Offset from the start of the export range, in output samples.
            let delaySamples = AVAudioFramePosition(((enter - rangeStartSeconds) * sampleRate).rounded())
            let when = AVAudioTime(sampleTime: delaySamples, atRate: sampleRate)

            player.scheduleSegment(file,
                                   startingFrame: startSample,
                                   frameCount: sampleCount,
                                   at: when,
                                   completionHandler: nil)
            players.append(player)
            varispeeds.append(varispeed)
            scheduled += 1
        }

        guard scheduled > 0 else { return nil }

        do {
            try engine.enableManualRenderingMode(.offline,
                                                 format: format,
                                                 maximumFrameCount: chunkFrames)
            try engine.start()
        } catch {
            setupError = error.localizedDescription
            return nil
        }
        for player in players { player.play() }
    }

    deinit {
        engine.stop()
        engine.disableManualRenderingMode()
    }

    private var rendered: AVAudioFramePosition = 0

    /// Renders the next chunk, or nil at the end of the mix.
    ///
    /// Pull-based rather than push-based so the exporter can drive it from
    /// `requestMediaDataWhenReady` — the writer decides when it wants audio,
    /// and interleaving it with video is what keeps the writer from stalling.
    func nextChunk() throws -> (buffer: AVAudioPCMBuffer, position: AVAudioFramePosition)? {
        guard rendered < totalFrames else { return nil }

        let remaining = AVAudioFrameCount(min(AVAudioFramePosition(chunkFrames),
                                              totalFrames - rendered))
        // A fresh buffer per chunk: the sample buffer we hand the writer
        // references this memory rather than copying it.
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format,
                                            frameCapacity: remaining) else { return nil }

        let status = try engine.renderOffline(remaining, to: buffer)
        switch status {
        case .success:
            guard buffer.frameLength > 0 else { return nil }
            let position = rendered
            rendered += AVAudioFramePosition(buffer.frameLength)
            return (buffer, position)
        case .insufficientDataFromInputNode:
            // No live input in this graph; treat as end of material.
            return nil
        case .cannotDoInCurrentContext, .error:
            return nil
        @unknown default:
            return nil
        }
    }

    /// Fraction of the mix rendered so far, for progress reporting.
    var renderProgress: Double {
        totalFrames > 0 ? Double(rendered) / Double(totalFrames) : 1
    }

    var outputFormat: AVAudioFormat { format }

    private static func openFile(_ item: MediaItem) -> AVAudioFile? {
        let url = item.resolveURL()
        let didStart = url.startAccessingSecurityScopedResource()
        defer { if didStart { url.stopAccessingSecurityScopedResource() } }
        return try? AVAudioFile(forReading: url)
    }
}

// MARK: - PCM -> CMSampleBuffer

extension AVAudioPCMBuffer {
    /// Wraps this buffer as a `CMSampleBuffer` the asset writer can consume.
    ///
    /// The sample buffer references this buffer's memory, so the caller must
    /// keep it alive until the append returns.
    func makeSampleBuffer(presentationTime: CMTime) -> CMSampleBuffer? {
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: CMTimeScale(format.sampleRate)),
            presentationTimeStamp: presentationTime,
            decodeTimeStamp: .invalid
        )

        var sampleBuffer: CMSampleBuffer?
        let createStatus = CMSampleBufferCreate(
            allocator: kCFAllocatorDefault,
            dataBuffer: nil,
            dataReady: false,
            makeDataReadyCallback: nil,
            refcon: nil,
            formatDescription: format.formatDescription,
            sampleCount: CMItemCount(frameLength),
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 0,
            sampleSizeArray: nil,
            sampleBufferOut: &sampleBuffer
        )
        guard createStatus == noErr, let sampleBuffer else { return nil }

        let attachStatus = CMSampleBufferSetDataBufferFromAudioBufferList(
            sampleBuffer,
            blockBufferAllocator: kCFAllocatorDefault,
            blockBufferMemoryAllocator: kCFAllocatorDefault,
            flags: 0,
            bufferList: audioBufferList
        )
        guard attachStatus == noErr else { return nil }
        return sampleBuffer
    }
}
