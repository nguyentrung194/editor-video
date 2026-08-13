import AVFoundation
import CoreVideo
import Foundation
import Metal

/// Renders a sequence to a file.
///
/// Video goes through the same `MetalCompositor` the preview uses, so an
/// exported frame is the preview frame — same grade, same transforms, same
/// blend states. Audio is mixed offline by `OfflineAudioMixer`.
final class ExportSession: ObservableObject {

    enum Phase: Equatable {
        case idle
        case preparing
        case rendering
        case finishing
        case finished
        case failed(String)
        case cancelled

        var isBusy: Bool {
            switch self {
            case .preparing, .rendering, .finishing: return true
            default: return false
            }
        }
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var progress: Double = 0
    @Published private(set) var detail: String = ""
    @Published private(set) var outputURL: URL?
    /// Set when video wrote fine but audio didn't — the file is still usable.
    @Published private(set) var warning: String?

    private let queue = DispatchQueue(label: "com.trung.videoeditor.export", qos: .userInitiated)
    /// The writer pulls each input on its own queue; see the render loop.
    private let videoQueue = DispatchQueue(label: "com.trung.videoeditor.export.video",
                                           qos: .userInitiated)
    private let audioQueue = DispatchQueue(label: "com.trung.videoeditor.export.audio",
                                           qos: .userInitiated)
    private var cancelFlag = ManagedAtomicFlag()

    // MARK: - Control

    func start(sequence: EditSequence,
               media: [MediaItem],
               settings rawSettings: ExportSettings,
               to url: URL) {
        guard !phase.isBusy else { return }

        let settings = rawSettings.normalized
        let mediaIndex = Dictionary(uniqueKeysWithValues: media.map { ($0.id, $0) })
        cancelFlag.clear()

        phase = .preparing
        progress = 0
        warning = nil
        outputURL = nil
        detail = "Preparing…"

        queue.async { [weak self] in
            guard let self else { return }
            do {
                try self.run(sequence: sequence,
                             media: mediaIndex,
                             settings: settings,
                             to: url)
                DispatchQueue.main.async {
                    if self.cancelFlag.isSet {
                        self.phase = .cancelled
                        self.detail = "Cancelled"
                    } else {
                        self.phase = .finished
                        self.progress = 1
                        self.outputURL = url
                        self.detail = "Finished"
                    }
                }
            } catch {
                try? FileManager.default.removeItem(at: url)
                DispatchQueue.main.async {
                    self.phase = .failed(error.localizedDescription)
                    self.detail = error.localizedDescription
                }
            }
        }
    }

    func cancel() {
        guard phase.isBusy else { return }
        cancelFlag.set()
        detail = "Cancelling…"
    }

    func reset() {
        guard !phase.isBusy else { return }
        phase = .idle
        progress = 0
        detail = ""
        warning = nil
        outputURL = nil
    }

    // MARK: - Work

    enum ExportError: LocalizedError {
        case noMetal
        case emptyRange
        case writerSetup(String)
        case writerFailed(String)
        case noPixelBufferPool

        var errorDescription: String? {
            switch self {
            case .noMetal:            return "Metal is unavailable, so frames cannot be rendered."
            case .emptyRange:         return "The export range is empty."
            case .writerSetup(let m): return "Could not set up the export: \(m)"
            case .writerFailed(let m):return "Export failed: \(m)"
            case .noPixelBufferPool:  return "The video writer did not provide a pixel buffer pool."
            }
        }
    }

    private func run(sequence: EditSequence,
                     media: [UUID: MediaItem],
                     settings: ExportSettings,
                     to url: URL) throws {

        guard let context = MetalContext.shared else { throw ExportError.noMetal }
        let compositor = MetalCompositor(context: context)
        // A private decoder pool: export shouldn't evict the preview's cache.
        let sources = MediaSourcePool()
        defer { sources.removeAll() }

        let range = settings.range ?? (0 ..< sequence.duration)
        guard range.upperBound > range.lowerBound else { throw ExportError.emptyRange }
        let totalFrames = range.upperBound - range.lowerBound

        try? FileManager.default.removeItem(at: url)

        let writer: AVAssetWriter
        do {
            writer = try AVAssetWriter(outputURL: url, fileType: settings.container.fileType)
        } catch {
            throw ExportError.writerSetup(error.localizedDescription)
        }

        // Video input
        let videoInput = AVAssetWriterInput(mediaType: .video,
                                            outputSettings: settings.videoOutputSettings)
        videoInput.expectsMediaDataInRealTime = false
        let adaptorAttributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: settings.width,
            kCVPixelBufferHeightKey as String: settings.height,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as CFDictionary,
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoInput,
            sourcePixelBufferAttributes: adaptorAttributes
        )
        guard writer.canAdd(videoInput) else {
            throw ExportError.writerSetup("The chosen codec is not supported for this container.")
        }
        writer.add(videoInput)

        // Audio input — only if there is anything to mix.
        var audioInput: AVAssetWriterInput?
        var mixer: OfflineAudioMixer?
        if settings.includeAudio {
            let segments = CompositionResolver.audioSegments(sequence: sequence,
                                                             range: range,
                                                             media: media)
            mixer = OfflineAudioMixer(segments: segments,
                                      media: media,
                                      range: range,
                                      frameRate: sequence.frameRate,
                                      sampleRate: settings.audioSampleRate,
                                      channels: settings.audioChannels)
            if mixer != nil {
                let input = AVAssetWriterInput(mediaType: .audio,
                                               outputSettings: settings.audioOutputSettings)
                input.expectsMediaDataInRealTime = false
                if writer.canAdd(input) {
                    writer.add(input)
                    audioInput = input
                } else {
                    mixer = nil
                    reportWarning("Audio could not be added to this container; exported video only.")
                }
            }
        }

        guard writer.startWriting() else {
            throw ExportError.writerFailed(writer.error?.localizedDescription ?? "unknown error")
        }
        writer.startSession(atSourceTime: .zero)

        updateMain { self.phase = .rendering }

        guard let pool = adaptor.pixelBufferPool else {
            writer.cancelWriting()
            throw ExportError.noPixelBufferPool
        }

        let outputSize = CGSize(width: settings.width, height: settings.height)

        // Both inputs are driven by `requestMediaDataWhenReady`, each on its own
        // queue, so the writer pulls video and audio as it wants them.
        //
        // Draining one input to completion before starting the other deadlocks:
        // the writer stops reporting `isReadyForMoreMediaData` on the input that
        // has run ahead until the other catches up, and nothing ever does.
        let group = DispatchGroup()
        let failure = FailureBox()

        // MARK: Video
        var nextFrame = range.lowerBound
        var videoDone = false
        group.enter()
        videoInput.requestMediaDataWhenReady(on: videoQueue) {
            while videoInput.isReadyForMoreMediaData {
                guard !videoDone else { return }

                if self.cancelFlag.isSet || nextFrame >= range.upperBound {
                    videoDone = true
                    videoInput.markAsFinished()
                    group.leave()
                    return
                }

                var pixelBuffer: CVPixelBuffer?
                guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pixelBuffer) == kCVReturnSuccess,
                      let pixelBuffer,
                      let (cvTexture, destination) = context.makeTexture(from: pixelBuffer),
                      let commandBuffer = context.commandQueue.makeCommandBuffer() else {
                    failure.set("could not allocate a frame buffer")
                    videoDone = true
                    videoInput.markAsFinished()
                    group.leave()
                    return
                }

                let layers = CompositionResolver.videoLayers(sequence: sequence,
                                                             frame: nextFrame,
                                                             media: media)
                let program = compositor.composite(layers: layers,
                                                   outputSize: outputSize,
                                                   in: commandBuffer) { layer in
                    guard let item = media[layer.mediaID],
                          let stream = sources.stream(for: item) else { return nil }
                    // Export can afford to wait; a dropped frame in a file is a
                    // bug, where a dropped frame in preview is just a stutter.
                    return stream.pixelBufferBlocking(forFrame: layer.sourceFrame)
                }
                if let program {
                    compositor.blit(program, into: destination, in: commandBuffer)
                }
                commandBuffer.commit()
                commandBuffer.waitUntilCompleted()
                _ = cvTexture  // hold the wrapper across the GPU work

                let presentationTime = settings.frameRate.time(forFrame: nextFrame - range.lowerBound)
                guard adaptor.append(pixelBuffer, withPresentationTime: presentationTime) else {
                    failure.set(writer.error?.localizedDescription ?? "the writer rejected a video frame")
                    videoDone = true
                    videoInput.markAsFinished()
                    group.leave()
                    return
                }

                nextFrame += 1
                let done = nextFrame - range.lowerBound
                self.updateMain {
                    // Video is ~90% of the work when there's audio alongside it.
                    let fraction = Double(done) / Double(totalFrames)
                    self.progress = mixer == nil ? fraction : fraction * 0.9
                    self.detail = "Frame \(done) of \(totalFrames)"
                }
            }
        }

        // MARK: Audio
        if let audioInput, let mixer {
            var audioDone = false
            group.enter()
            audioInput.requestMediaDataWhenReady(on: audioQueue) {
                while audioInput.isReadyForMoreMediaData {
                    guard !audioDone else { return }

                    if self.cancelFlag.isSet {
                        audioDone = true
                        audioInput.markAsFinished()
                        group.leave()
                        return
                    }

                    let chunk: (buffer: AVAudioPCMBuffer, position: AVAudioFramePosition)?
                    do {
                        chunk = try mixer.nextChunk()
                    } catch {
                        // A bad audio pass shouldn't throw away a good render.
                        self.reportWarning("Audio stopped early (\(error.localizedDescription)). The video track is intact.")
                        chunk = nil
                    }

                    guard let chunk else {
                        audioDone = true
                        audioInput.markAsFinished()
                        group.leave()
                        return
                    }

                    let time = CMTime(value: chunk.position,
                                      timescale: CMTimeScale(settings.audioSampleRate))
                    guard let sampleBuffer = chunk.buffer.makeSampleBuffer(presentationTime: time),
                          audioInput.append(sampleBuffer) else {
                        self.reportWarning("Audio was not written in full. The video track is intact.")
                        audioDone = true
                        audioInput.markAsFinished()
                        group.leave()
                        return
                    }
                }
            }
        } else if let audioInput {
            audioInput.markAsFinished()
        }

        group.wait()

        if let message = failure.message {
            writer.cancelWriting()
            throw ExportError.writerFailed(message)
        }

        // MARK: Finish
        updateMain { self.phase = .finishing; self.detail = "Writing file…" }

        if cancelFlag.isSet {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: url)
            return
        }

        let semaphore = DispatchSemaphore(value: 0)
        writer.finishWriting { semaphore.signal() }
        semaphore.wait()

        if writer.status == .failed {
            throw ExportError.writerFailed(writer.error?.localizedDescription ?? "unknown error")
        }
    }

    // MARK: - Helpers

    private func updateMain(_ body: @escaping () -> Void) {
        DispatchQueue.main.async(execute: body)
    }

    private func reportWarning(_ message: String) {
        updateMain { self.warning = message }
    }
}

/// Carries the first hard failure out of the writer callbacks.
private final class FailureBox {
    private var storage: String?
    private let lock = NSLock()

    var message: String? {
        lock.lock(); defer { lock.unlock() }
        return storage
    }

    /// First writer wins — later failures are usually knock-on effects.
    func set(_ message: String) {
        lock.lock()
        if storage == nil { storage = message }
        lock.unlock()
    }
}

/// A minimal thread-safe flag — the export loop only needs set/clear/test.
private final class ManagedAtomicFlag {
    private var value = false
    private let lock = NSLock()

    var isSet: Bool {
        lock.lock(); defer { lock.unlock() }
        return value
    }

    func set() {
        lock.lock(); value = true; lock.unlock()
    }

    func clear() {
        lock.lock(); value = false; lock.unlock()
    }
}
