import AVFoundation
import Combine
import CoreVideo
import Metal
import MetalKit

/// Drives preview playback: owns the clock, feeds the decoders, composites each
/// frame, and keeps the audio graph in step.
///
/// Main-thread only. `MTKView` calls `draw(in:)` on the main thread and the
/// transport is driven from the UI, so a lock would buy nothing here — the work
/// that genuinely needs to be concurrent (decoding) lives behind `DecoderStream`.
final class PlaybackEngine: NSObject, ObservableObject {

    @Published private(set) var isPlaying = false
    /// Non-nil when the engine can't render — no Metal device, unreadable media.
    @Published private(set) var engineError: String?
    /// Frames the compositor wanted but the decoder hadn't produced yet.
    @Published private(set) var lateFrames: Int = 0

    /// The playhead lives in `EditorState` so the timeline and the transport
    /// can't disagree about where it is; the engine writes to it while playing.
    weak var editorState: EditorState?

    let context: MetalContext?
    private let compositor: MetalCompositor?
    private let sources = MediaSourcePool()
    private let audio = AudioPlaybackEngine()
    private let clock = PlaybackClock()

    private var sequence: EditSequence?
    private var media: [UUID: MediaItem] = [:]

    /// Set while stepping or scrubbing so a paused view still redraws once.
    private var needsRedraw = true

    override init() {
        context = MetalContext.shared
        compositor = context.map { MetalCompositor(context: $0) }
        super.init()
        if context == nil {
            engineError = "Metal is unavailable on this system; preview is disabled."
        }
    }

    deinit {
        audio.shutdown()
    }

    // MARK: - Content

    /// Points the engine at the current timeline. Cheap to call on every edit.
    func update(sequence: EditSequence?, media: [MediaItem]) {
        self.sequence = sequence
        self.media = Dictionary(uniqueKeysWithValues: media.map { ($0.id, $0) })

        if let sequence {
            // Drop decoders for media that has left the timeline.
            let referenced = Set(sequence.tracks.flatMap(\.clips).compactMap(\.mediaID))
            sources.retain(only: referenced)
        }
        needsRedraw = true
    }

    var format: VideoFormat { sequence?.format ?? .hd1080p30 }
    var frameRate: FrameRate { format.frameRate }
    var duration: Int64 { sequence?.duration ?? 0 }

    // MARK: - Transport

    var playhead: Int64 {
        get { editorState?.playhead ?? 0 }
        set { editorState?.playhead = max(0, newValue) }
    }

    func play() {
        guard !isPlaying, let sequence else { return }
        // Hitting play at the very end rewinds, rather than doing nothing.
        if playhead >= duration, duration > 0 { playhead = 0 }

        clock.start(atFrame: playhead, rate: 1.0)
        isPlaying = true
        lateFrames = 0

        let window = playhead ..< max(playhead + 1, duration)
        let segments = CompositionResolver.audioSegments(sequence: sequence,
                                                         range: window,
                                                         media: media)
        audio.play(segments: segments, media: media, fromFrame: playhead, frameRate: frameRate)
    }

    func pause() {
        guard isPlaying else { return }
        clock.stop(atFrame: playhead)
        isPlaying = false
        audio.stop()
        needsRedraw = true
    }

    func togglePlayPause() {
        isPlaying ? pause() : play()
    }

    /// Moves the playhead. While playing, audio is rescheduled from the new spot.
    func seek(to frame: Int64) {
        let clamped = max(0, frame)
        playhead = clamped
        needsRedraw = true

        if isPlaying {
            clock.reanchor(toFrame: clamped)
            guard let sequence else { return }
            let window = clamped ..< max(clamped + 1, duration)
            let segments = CompositionResolver.audioSegments(sequence: sequence,
                                                             range: window,
                                                             media: media)
            audio.play(segments: segments, media: media, fromFrame: clamped, frameRate: frameRate)
        } else {
            prefetch(around: clamped)
        }
    }

    func step(by frames: Int64) {
        if isPlaying { pause() }
        seek(to: max(0, playhead + frames))
    }

    func goToStart() { seek(to: 0) }

    func goToEnd() { seek(to: max(0, duration - 1)) }

    /// Jumps to the next/previous clip edge across all tracks.
    func stepToEdge(forward: Bool) {
        guard let sequence else { return }
        let target = forward
            ? sequence.nextEdge(after: playhead)
            : sequence.previousEdge(before: playhead)
        if let target { seek(to: target) }
    }

    // MARK: - Rendering

    /// Composites the frame at `playhead` and presents it into `view`.
    func render(in view: MTKView) {
        guard let context, let compositor else { return }

        if isPlaying {
            let clockFrame = clock.currentFrame(fps: frameRate.fps)
            if duration > 0 && clockFrame >= duration {
                playhead = duration - 1
                pause()
            } else {
                playhead = clockFrame
            }
        } else if !needsRedraw {
            // Paused and nothing changed — skip the GPU work entirely.
            return
        }
        needsRedraw = false

        let frame = playhead
        guard let sequence else {
            clearView(view, context: context)
            return
        }

        let layers = CompositionResolver.videoLayers(sequence: sequence,
                                                     frame: frame,
                                                     media: media)
        prefetch(around: frame)

        guard let commandBuffer = context.commandQueue.makeCommandBuffer() else { return }
        commandBuffer.label = "Frame \(frame)"

        var missed = false
        let program = compositor.composite(
            layers: layers,
            outputSize: format.size,
            in: commandBuffer
        ) { layer in
            guard let item = self.media[layer.mediaID],
                  let stream = self.sources.stream(for: item) else { return nil }
            stream.request(frame: layer.sourceFrame)
            if !stream.hasExactFrame(layer.sourceFrame) { missed = true }
            return stream.pixelBuffer(forFrame: layer.sourceFrame)
        }

        if missed && isPlaying { lateFrames += 1 }

        if let program,
           let descriptor = view.currentRenderPassDescriptor,
           let drawable = view.currentDrawable {
            compositor.present(program,
                               to: descriptor,
                               viewSize: view.drawableSize,
                               in: commandBuffer)
            commandBuffer.present(drawable)
        }

        commandBuffer.commit()
        context.flushTextureCache()
    }

    private func clearView(_ view: MTKView, context: MetalContext) {
        guard let descriptor = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable,
              let commandBuffer = context.commandQueue.makeCommandBuffer() else { return }
        descriptor.colorAttachments[0].loadAction = .clear
        descriptor.colorAttachments[0].clearColor = MTLClearColorMake(0.06, 0.06, 0.07, 1)
        commandBuffer.makeRenderCommandEncoder(descriptor: descriptor)?.endEncoding()
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }

    /// Warms decoders for clips the playhead is about to reach.
    private func prefetch(around frame: Int64) {
        guard let sequence else { return }
        let needed = CompositionResolver.mediaNeeded(sequence: sequence,
                                                     around: frame,
                                                     lookahead: 48)
        for mediaID in needed {
            guard let item = media[mediaID], item.hasVideo else { continue }
            guard let stream = sources.stream(for: item) else { continue }

            // Ask for the source frame this media will need when the playhead
            // reaches it, not the timeline frame.
            for track in sequence.videoTracks where track.isEnabled {
                for clip in track.clips where clip.mediaID == mediaID {
                    let probe = max(clip.start, min(frame, clip.endFrame - 1))
                    let sourceFrame = clip.sourceFrame(forTimelineFrame: probe,
                                                       sequenceRate: frameRate,
                                                       sourceRate: item.frameRate)
                    stream.request(frame: sourceFrame)
                }
            }
        }
    }

    /// Forces one redraw while paused — after an edit, a scrub, or a resize.
    func setNeedsRedraw() {
        needsRedraw = true
    }

    // MARK: - Still frames

    /// Renders a single frame for the media pool / export preview.
    /// Blocks on decode, so keep it off the main thread.
    func decoderStream(for item: MediaItem) -> DecoderStream? {
        sources.stream(for: item)
    }
}

// MARK: - MTKViewDelegate

extension PlaybackEngine: MTKViewDelegate {
    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        needsRedraw = true
    }

    func draw(in view: MTKView) {
        render(in: view)
    }
}
