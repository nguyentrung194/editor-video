import AVFoundation
import CoreVideo
import Foundation

/// Decodes one media file into a cache of `CVPixelBuffer`s, keyed by frame index.
///
/// The render loop must never block, so the read path (`pixelBuffer(forFrame:)`)
/// only ever consults the cache. Filling it happens on a private serial queue,
/// steered by `request(frame:)`. When the requested frame isn't ready yet the
/// caller gets the nearest earlier frame, which is what keeps a scrub feeling
/// responsive instead of stuttering to black.
final class DecoderStream {

    /// Frames kept either side of the playhead.
    private static let cacheCapacity = 48
    /// How far ahead the decoder tries to stay.
    private static let lookahead: Int64 = 24
    /// Beyond this many frames, seeking beats decoding forward.
    private static let forwardSkipThreshold: Int64 = 48
    /// How far back to look for a stand-in frame during a seek.
    private static let staleWindow: Int64 = 90

    let mediaID: UUID
    let frameRate: FrameRate
    let durationFrames: Int64

    private let url: URL
    private let asset: AVURLAsset
    private let queue: DispatchQueue
    private let lock = NSLock()

    // MARK: State guarded by `lock`
    private let cache = FrameCache(capacity: DecoderStream.cacheCapacity)
    private var desiredFrame: Int64 = 0
    private var workScheduled = false
    private var videoTrack: AVAssetTrack?
    private var isReady = false
    private var failureMessage: String?

    // MARK: State owned by `queue`
    private var reader: AVAssetReader?
    private var output: AVAssetReaderTrackOutput?
    /// Next frame index the current reader is expected to emit.
    private var readerNextFrame: Int64 = 0
    private var readerExhausted = false

    init(mediaID: UUID, url: URL, frameRate: FrameRate, durationFrames: Int64) {
        self.mediaID = mediaID
        self.url = url
        self.frameRate = frameRate
        self.durationFrames = max(durationFrames, 1)
        self.asset = AVURLAsset(url: url, options: [
            AVURLAssetPreferPreciseDurationAndTimingKey: true
        ])
        self.queue = DispatchQueue(label: "com.trung.videoeditor.decode.\(mediaID.uuidString)",
                                   qos: .userInitiated)

        Task { [weak self] in await self?.loadTrack() }
    }

    deinit {
        reader?.cancelReading()
    }

    private func loadTrack() async {
        do {
            let tracks = try await asset.loadTracks(withMediaType: .video)
            let target = adoptTrack(tracks.first)
            request(frame: target)
        } catch {
            adoptTrack(nil, failure: error.localizedDescription)
        }
    }

    /// Publishes the loaded track and returns the frame to start filling from.
    ///
    /// Split out of `loadTrack` because taking an `NSLock` inside an `async`
    /// function is an error under strict concurrency — the lock must be held
    /// entirely within a synchronous scope.
    @discardableResult
    private func adoptTrack(_ track: AVAssetTrack?, failure: String? = nil) -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        videoTrack = track
        isReady = true
        failureMessage = failure ?? (track == nil ? "No video track" : nil)
        return desiredFrame
    }

    var errorDescription: String? {
        lock.lock(); defer { lock.unlock() }
        return failureMessage
    }

    // MARK: - Read path (render thread, never blocks)

    /// The exact frame if it's decoded, otherwise the nearest earlier one.
    /// Returns nil only when nothing usable has been decoded yet.
    func pixelBuffer(forFrame frame: Int64) -> CVPixelBuffer? {
        lock.lock()
        let exact = cache.value(for: frame)
        let fallback = exact == nil
            ? cache.nearestAtOrBefore(frame, within: DecoderStream.staleWindow)
            : nil
        lock.unlock()
        return exact ?? fallback
    }

    func hasExactFrame(_ frame: Int64) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return cache.contains(frame)
    }

    // MARK: - Fill path

    /// Tells the decoder where the playhead is. Cheap enough to call every frame.
    func request(frame: Int64) {
        let clamped = max(0, min(frame, durationFrames - 1))

        lock.lock()
        desiredFrame = clamped
        let ready = isReady && videoTrack != nil
        let needsWork = ready && cache.firstMissing(from: clamped,
                                                    lookahead: DecoderStream.lookahead,
                                                    limit: durationFrames) != nil
        let shouldSchedule = needsWork && !workScheduled
        if shouldSchedule { workScheduled = true }
        lock.unlock()

        guard shouldSchedule else { return }
        queue.async { [weak self] in self?.drainWork() }
    }

    /// Decodes in small batches, re-reading the target between them so a fresh
    /// seek preempts work already in flight instead of queueing behind it.
    private func drainWork() {
        let batchSize = 8
        var produced = 0
        var madeProgress = true

        while produced < batchSize && madeProgress {
            lock.lock()
            let target = desiredFrame
            let missing = cache.firstMissing(from: target,
                                             lookahead: DecoderStream.lookahead,
                                             limit: durationFrames)
            lock.unlock()

            guard let needed = missing else { break }
            madeProgress = decodeOne(needed: needed, anchor: target)
            produced += 1
        }

        lock.lock()
        let target = desiredFrame
        let stillMissing = cache.firstMissing(from: target,
                                              lookahead: DecoderStream.lookahead,
                                              limit: durationFrames) != nil
        // Stop rescheduling if the last pass couldn't produce anything — that
        // means end of file or a broken reader, not a slow one.
        workScheduled = stillMissing && madeProgress
        let shouldContinue = workScheduled
        lock.unlock()

        if shouldContinue {
            queue.async { [weak self] in self?.drainWork() }
        }
    }

    /// Decodes forward one frame toward `needed`. Returns false if it can't.
    private func decodeOne(needed: Int64, anchor: Int64) -> Bool {
        let mustSeek = reader == nil
            || readerExhausted
            || readerNextFrame > needed
            || needed - readerNextFrame > DecoderStream.forwardSkipThreshold

        if mustSeek {
            guard startReader(at: needed) else { return false }
        }

        guard let output else { return false }
        guard let sample = output.copyNextSampleBuffer() else {
            readerExhausted = true
            return false
        }
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sample) else {
            // Not an image sample; skip it and keep going.
            return true
        }

        let pts = CMSampleBufferGetPresentationTimeStamp(sample)
        let index = frameRate.frame(forTime: pts)
        readerNextFrame = index + 1

        lock.lock()
        cache.insert(pixelBuffer, for: index, near: anchor)
        lock.unlock()

        return true
    }

    /// Rebuilds the reader positioned at `frame`.
    ///
    /// `AVAssetReader.timeRange` starts decoding from the sync sample at or
    /// before the requested time and discards the run-up, so this lands on the
    /// exact frame rather than the nearest keyframe.
    private func startReader(at frame: Int64) -> Bool {
        reader?.cancelReading()
        reader = nil
        output = nil
        readerExhausted = false

        lock.lock()
        let track = videoTrack
        lock.unlock()
        guard let track else { return false }

        guard let newReader = try? AVAssetReader(asset: asset) else {
            recordFailure("Could not open \(url.lastPathComponent) for reading.")
            return false
        }

        let settings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as CFDictionary,
        ]
        let newOutput = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        newOutput.alwaysCopiesSampleData = false

        guard newReader.canAdd(newOutput) else {
            recordFailure("Unsupported video format in \(url.lastPathComponent).")
            return false
        }
        newReader.add(newOutput)

        let start = frameRate.time(forFrame: max(0, frame))
        newReader.timeRange = CMTimeRange(start: start, duration: .positiveInfinity)

        guard newReader.startReading() else {
            recordFailure(newReader.error?.localizedDescription ?? "Reader failed to start.")
            return false
        }

        reader = newReader
        output = newOutput
        readerNextFrame = frame
        return true
    }

    private func recordFailure(_ message: String) {
        lock.lock()
        failureMessage = message
        lock.unlock()
    }

    // MARK: - Blocking read (export only)

    /// Decodes until `frame` is available. Only safe off the main thread — the
    /// exporter calls it from its own worker.
    func pixelBufferBlocking(forFrame frame: Int64, timeout: TimeInterval = 10) -> CVPixelBuffer? {
        let clamped = max(0, min(frame, durationFrames - 1))

        // Wait for the async track load to land.
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            lock.lock()
            let ready = isReady
            lock.unlock()
            if ready { break }
            Thread.sleep(forTimeInterval: 0.01)
        }

        return queue.sync {
            lock.lock()
            if let hit = cache.value(for: clamped) { lock.unlock(); return hit }
            lock.unlock()

            var guardCount = 0
            // Generous bound: a long GOP plus the forward-skip threshold.
            let maxSteps = 600
            while guardCount < maxSteps {
                guard decodeOne(needed: clamped, anchor: clamped) else { break }
                guardCount += 1
                lock.lock()
                let hit = cache.value(for: clamped)
                lock.unlock()
                if let hit { return hit }
            }

            lock.lock()
            let fallback = cache.nearestAtOrBefore(clamped, within: DecoderStream.staleWindow)
            lock.unlock()
            return fallback
        }
    }

    /// Drops cached frames — used when a media item is removed or reloaded.
    func flush() {
        lock.lock()
        cache.removeAll()
        lock.unlock()
        queue.async { [weak self] in
            self?.reader?.cancelReading()
            self?.reader = nil
            self?.output = nil
            self?.readerExhausted = false
        }
    }
}
