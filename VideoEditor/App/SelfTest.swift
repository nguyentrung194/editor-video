#if DEBUG
import AVFoundation
import AppKit
import CoreGraphics
import Foundation
import SwiftUI

/// Renders the editor UI to a PNG via SwiftUI's own renderer, driven by
/// `VIDEOEDITOR_RENDERUI=<name>`. Seeds a project with real media first so the
/// media pool, timeline, and inspector all have something to draw.
///
/// `ImageRenderer` runs SwiftUI's layout and drawing directly, which works
/// where an AppKit window capture doesn't. The Metal preview is an
/// `NSViewRepresentable` and stays blank here — that path is covered by the
/// export checks in `SelfTest`.
@MainActor
enum UIRender {
    static func runIfRequested() {
        guard let name = ProcessInfo.processInfo.environment["VIDEOEDITOR_RENDERUI"] else { return }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)

        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            defer { exit(0) }
            let document = SelfTest.makeSeededDocument()
            let state = EditorState()
            state.playhead = 42
            state.markIn = 20
            state.markOut = 80
            if let first = document.activeSequence?.tracks.flatMap(\.clips).first {
                state.select(first.id, additive: false)
            }
            let engine = PlaybackEngine()
            engine.editorState = state
            engine.update(sequence: document.activeSequence, media: document.project.media)

            // `WorkspaceView` itself can't be rendered here: `HSplitView` and
            // `VSplitView` are AppKit-backed and `ImageRenderer` draws them as
            // the "unsupported" placeholder. Recreating the arrangement with
            // plain stacks exercises the same panel views at the same sizes.
            let view = VStack(spacing: 0) {
                HStack(spacing: 0) {
                    MediaPoolView(document: document, state: state, engine: engine)
                        .frame(width: 260)
                    Divider()
                    ProgramMonitorView(document: document, state: state, engine: engine)
                        .frame(maxWidth: .infinity)
                    Divider()
                    InspectorView(document: document, state: state, engine: engine)
                        .frame(width: 300)
                }
                .frame(height: 500)
                Divider()
                TimelineView(document: document, state: state, engine: engine)
                    .frame(height: 400)
            }
            .frame(width: 1440, height: 900)
            .environment(\.colorScheme, .dark)

            let renderer = ImageRenderer(content: view)
            renderer.scale = 2

            guard let cgImage = renderer.cgImage else {
                print("ImageRenderer produced nothing")
                return
            }
            let rep = NSBitmapImageRep(cgImage: cgImage)
            guard let data = rep.representation(using: .png, properties: [:]) else {
                print("could not encode PNG")
                return
            }
            try? data.write(to: url)
            print("rendered \(cgImage.width)×\(cgImage.height) to \(url.path)")
            print("project: \(document.project.media.count) media, "
                  + "\(document.activeSequence?.tracks.flatMap(\.clips).count ?? 0) clips")
        }
    }
}

/// An end-to-end smoke test of the engine, run by setting `VIDEOEDITOR_SELFTEST=1`.
///
/// It generates its own media inside the app container rather than reading from
/// the user's disk, so it works under the sandbox with no file prompts. Exits
/// the process with a non-zero status if anything fails.
enum SelfTest {

    private static var failures: [String] = []
    private static var checks = 0

    static func runIfRequested() {
        guard ProcessInfo.processInfo.environment["VIDEOEDITOR_SELFTEST"] != nil else { return }

        print("── VideoEditor self-test ──")
        let workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("selftest", isDirectory: true)
        try? FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)

        testTimecode()
        testEditOperations()

        let movieURL = workDir.appendingPathComponent("source.mov")
        if generateMovie(at: movieURL, frames: 60, fps: 30, width: 640, height: 360) {
            check(true, "generated test movie")
            if let item = probe(movieURL) {
                testMediaProbe(item)
                testDecoder(item)
                testComposition(item)
                testExport(item: item, to: workDir.appendingPathComponent("out.mov"))

                let toneURL = workDir.appendingPathComponent("tone.wav")
                if generateTone(at: toneURL, seconds: 3) {
                    check(true, "generated test tone")
                    if let tone = probe(toneURL) {
                        testAudioExport(video: item,
                                        audio: tone,
                                        to: workDir.appendingPathComponent("out-av.mov"))
                    } else {
                        check(false, "tone can be probed")
                    }
                }
            }
        }

        print("──")
        if failures.isEmpty {
            print("PASS — \(checks) checks")
            exit(0)
        } else {
            print("FAIL — \(failures.count) of \(checks) checks failed:")
            for failure in failures { print("  ✗ \(failure)") }
            exit(1)
        }
    }

    // MARK: - Checks

    private static func check(_ condition: Bool, _ label: String) {
        checks += 1
        if condition {
            print("  ✓ \(label)")
        } else {
            failures.append(label)
            print("  ✗ \(label)")
        }
    }

    // MARK: - Time

    private static func testTimecode() {
        print("timecode")
        let ntsc = FrameRate.fps29_97
        check(ntsc.usesDropFrame, "29.97 is drop-frame")
        check(ntsc.timecodeBase == 30, "29.97 counts in a base of 30")
        check(Timecode.string(frames: 0, rate: ntsc) == "00:00:00;00", "zero formats")

        // No labels are dropped inside the first minute, so real frame 1799 is
        // the last of it, and 1800 skips ;00 and ;01 to land on ;02.
        check(Timecode.string(frames: 1799, rate: ntsc) == "00:00:59;29",
              "last frame of the first minute")
        check(Timecode.string(frames: 1800, rate: ntsc) == "00:01:00;02",
              "drop-frame skips two labels at the minute")
        // The tenth minute is the exception that drops nothing.
        check(Timecode.string(frames: 17982, rate: ntsc) == "00:10:00;00",
              "the tenth minute drops no labels")

        // Round-trip every rate at a few positions.
        for rate in FrameRate.presets {
            for frame: Int64 in [0, 1, 37, 1798, 108_000] {
                let text = Timecode.string(frames: frame, rate: rate)
                let parsed = Timecode.parse(text, rate: rate)
                if parsed != frame {
                    check(false, "round-trip \(rate.displayName) @ \(frame) -> \(text) -> \(parsed as Any)")
                    return
                }
            }
        }
        check(true, "timecode round-trips at every preset rate")

        let nonDrop = FrameRate.fps25
        check(Timecode.string(frames: 25, rate: nonDrop) == "00:00:01:00", "25p formats a whole second")
        check(Timecode.parse("garbage", rate: nonDrop) == nil, "invalid timecode is rejected")
    }

    // MARK: - Editing

    private static func testEditOperations() {
        print("edit operations")
        var sequence = EditSequence(name: "T", format: .hd1080p30)
        let v1 = sequence.tracks.first { $0.kind == .video && $0.name == "V1" }!.id

        let clip = Clip(name: "A", kind: .video, mediaID: UUID(), start: 0, duration: 100)
        sequence.overwrite(clip, onTrack: v1)
        check(sequence.duration == 100, "overwrite places a clip")

        // Split at 40 -> two clips, second reading 40 frames into the source.
        sequence.splitAllTracks(at: 40)
        let afterSplit = sequence.tracks.first { $0.id == v1 }!.clips
        check(afterSplit.count == 2, "split produces two clips")
        check(afterSplit[0].duration == 40 && afterSplit[1].duration == 60,
              "split divides the duration")
        check(afterSplit[1].sourceStart == 40, "the tail reads further into the source")

        // A cut on an existing edge must not create a zero-length clip.
        sequence.splitAllTracks(at: 40)
        check(sequence.tracks.first { $0.id == v1 }!.clips.count == 2,
              "splitting on an edge is a no-op")

        // Ripple delete closes the gap.
        let headID = afterSplit[0].id
        sequence.rippleDeleteClips([headID])
        let afterRipple = sequence.tracks.first { $0.id == v1 }!.clips
        check(afterRipple.count == 1 && afterRipple[0].start == 0,
              "ripple delete closes the gap")

        // Lift leaves one.
        var lifted = sequence
        let onlyID = afterRipple[0].id
        lifted.overwrite(Clip(name: "B", kind: .video, mediaID: UUID(), start: 100, duration: 50),
                         onTrack: v1)
        lifted.liftClips([onlyID])
        let afterLift = lifted.tracks.first { $0.id == v1 }!.clips
        check(afterLift.count == 1 && afterLift[0].start == 100, "lift leaves a gap")

        // Trimming the head must not read before the start of the source.
        var trimTest = EditSequence(name: "T2", format: .hd1080p30)
        let t1 = trimTest.tracks.first { $0.kind == .video }!.id
        let c = Clip(name: "C", kind: .video, mediaID: UUID(), start: 50, duration: 50, sourceStart: 0)
        trimTest.overwrite(c, onTrack: t1)
        trimTest.trimStart(clipID: c.id, to: 40)
        let trimmed = trimTest.tracks.first { $0.id == t1 }!.clips[0]
        check(trimmed.start == 50 && trimmed.duration == 50,
              "trim is refused when it would read before the source start")

        trimTest.trimStart(clipID: c.id, to: 60)
        let trimmed2 = trimTest.tracks.first { $0.id == t1 }!.clips[0]
        check(trimmed2.start == 60 && trimmed2.duration == 40 && trimmed2.sourceStart == 10,
              "trimming in advances the source start")

        // Snapping.
        check(trimTest.snap(62, excluding: nil, threshold: 5) == 60, "snaps to a nearby edge")
        check(trimTest.snap(80, excluding: nil, threshold: 5) == 80, "leaves distant frames alone")

        // Overwrite carves a hole out of an existing clip.
        var overlap = EditSequence(name: "T3", format: .hd1080p30)
        let o1 = overlap.tracks.first { $0.kind == .video }!.id
        overlap.overwrite(Clip(name: "long", kind: .video, mediaID: UUID(), start: 0, duration: 100),
                          onTrack: o1)
        overlap.overwrite(Clip(name: "mid", kind: .video, mediaID: UUID(), start: 40, duration: 20),
                          onTrack: o1)
        let pieces = overlap.tracks.first { $0.id == o1 }!.clips
        check(pieces.count == 3, "overwrite splits the clip it lands on")
        check(pieces.map(\.start) == [0, 40, 60], "the pieces sit where expected")

        // Fades.
        var faded = Clip(name: "F", kind: .video, mediaID: UUID(), start: 0, duration: 100)
        faded.fadeInFrames = 10
        check(faded.fadeMultiplier(atTimelineFrame: 0) == 0, "fade in starts at zero")
        check(faded.fadeMultiplier(atTimelineFrame: 10) == 1, "fade in completes")
        check(faded.fadeMultiplier(atTimelineFrame: 50) == 1, "no fade in the middle")
    }

    // MARK: - Media

    private static func testMediaProbe(_ item: MediaItem) {
        print("media probe")
        check(item.hasVideo, "video track detected")
        check(item.pixelWidth == 640 && item.pixelHeight == 360,
              "dimensions read back as 640×360 (got \(item.pixelWidth)×\(item.pixelHeight))")
        check(abs(item.frameRate.fps - 30) < 0.01,
              "frame rate reads as 30 (got \(item.frameRate.fps))")
        check(item.durationFrames == 60,
              "duration reads as 60 frames (got \(item.durationFrames))")
        check(item.codec == "H.264", "codec reads as H.264 (got \(item.codec))")
    }

    private static func testDecoder(_ item: MediaItem) {
        print("decoder")
        let pool = MediaSourcePool()
        defer { pool.removeAll() }
        guard let stream = pool.stream(for: item) else {
            check(false, "decoder stream created")
            return
        }

        stream.request(frame: 15)
        let gotMiddle = waitUntil(timeout: 10) { stream.hasExactFrame(15) }
        check(gotMiddle, "decoded frame 15 within 10s")

        if let buffer = stream.pixelBuffer(forFrame: 15) {
            check(CVPixelBufferGetWidth(buffer) == 640, "decoded buffer is 640 wide")
            check(CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
                  "decoded buffer is BGRA")
        } else {
            check(false, "frame 15 pixel buffer available")
        }

        // A backward seek has to rebuild the reader; make sure it still lands.
        stream.request(frame: 3)
        check(waitUntil(timeout: 10) { stream.hasExactFrame(3) }, "seeking backward to frame 3")

        // Blocking read is what export relies on.
        check(stream.pixelBufferBlocking(forFrame: 55) != nil, "blocking read near the end")
    }

    // MARK: - Composition

    private static func testComposition(_ item: MediaItem) {
        print("composition")
        var sequence = EditSequence(name: "C", format: .hd1080p30)
        let videoTracks = sequence.tracks.filter { $0.kind == .video }
        let v1 = videoTracks.last!.id   // bottom
        let v2 = videoTracks.first!.id  // top

        sequence.overwrite(Clip(name: "base", kind: .video, mediaID: item.id, start: 0, duration: 60),
                           onTrack: v1)
        var top = Clip(name: "over", kind: .video, mediaID: item.id, start: 20, duration: 20)
        top.opacity = 0.5
        sequence.overwrite(top, onTrack: v2)

        let media = [item.id: item]
        let atTen = CompositionResolver.videoLayers(sequence: sequence, frame: 10, media: media)
        check(atTen.count == 1, "one layer where only V1 has a clip")

        let atThirty = CompositionResolver.videoLayers(sequence: sequence, frame: 30, media: media)
        check(atThirty.count == 2, "two layers where the tracks overlap")
        check(atThirty[0].clipID != atThirty[1].clipID, "layers are distinct clips")
        check(atThirty.last?.opacity == 0.5, "the upper layer keeps its opacity")

        // A hidden track contributes nothing.
        var hidden = sequence
        if let index = hidden.trackIndex(v2) { hidden.tracks[index].isEnabled = false }
        check(CompositionResolver.videoLayers(sequence: hidden, frame: 30, media: media).count == 1,
              "a disabled track drops out of the composite")

        // Source mapping: timeline frame 30 on a clip starting at 20 reads source 10.
        let overClip = sequence.tracks.first { $0.id == v2 }!.clips[0]
        let sourceFrame = overClip.sourceFrame(forTimelineFrame: 30,
                                               sequenceRate: sequence.frameRate,
                                               sourceRate: item.frameRate)
        check(sourceFrame == 10, "timeline frame maps to source frame (got \(sourceFrame))")

        check(MetalContext.shared != nil, "Metal context available")
    }

    // MARK: - Export

    private static func testExport(item: MediaItem, to url: URL) {
        print("export")
        var sequence = EditSequence(name: "E", format: VideoFormat(width: 640, height: 360,
                                                                   frameRate: .fps30))
        let v1 = sequence.tracks.filter { $0.kind == .video }.last!.id
        sequence.overwrite(Clip(name: "clip", kind: .video, mediaID: item.id, start: 0, duration: 40),
                           onTrack: v1)

        var settings = ExportSettings.matching(format: sequence.format)
        settings.codec = .h264
        settings.container = .quickTime
        settings.includeAudio = false
        settings.range = 0 ..< 40

        let session = ExportSession()
        session.start(sequence: sequence, media: [item], settings: settings, to: url)

        let finished = waitUntil(timeout: 90) {
            session.phase == .finished || session.phase == .cancelled
                || { if case .failed = session.phase { return true } else { return false } }()
        }
        check(finished, "export completed within 90s")

        if case .failed(let message) = session.phase {
            check(false, "export failed: \(message)")
            return
        }
        check(session.phase == .finished, "export reports finished")
        check(FileManager.default.fileExists(atPath: url.path), "output file exists")

        // The proof it worked: read it back and confirm the frame count.
        if let written = probe(url) {
            check(written.durationFrames == 40,
                  "exported movie is 40 frames (got \(written.durationFrames))")
            check(written.pixelWidth == 640 && written.pixelHeight == 360,
                  "exported movie is 640×360 (got \(written.pixelWidth)×\(written.pixelHeight))")
        } else {
            check(false, "exported movie can be probed")
        }
    }

    /// Video plus audio in one file — the path that deadlocks if the writer's
    /// two inputs aren't fed concurrently.
    private static func testAudioExport(video: MediaItem, audio: MediaItem, to url: URL) {
        print("audio export")
        check(audio.hasAudio, "tone probed as audio")
        check(!audio.hasVideo, "tone has no video track")

        var sequence = EditSequence(name: "AV", format: VideoFormat(width: 640, height: 360,
                                                                    frameRate: .fps30))
        let videoTrack = sequence.tracks.filter { $0.kind == .video }.last!.id
        let audioTrack = sequence.tracks.filter { $0.kind == .audio }.first!.id

        sequence.overwrite(Clip(name: "pic", kind: .video, mediaID: video.id,
                                start: 0, duration: 60), onTrack: videoTrack)
        sequence.overwrite(Clip(name: "snd", kind: .audio, mediaID: audio.id,
                                start: 0, duration: 60), onTrack: audioTrack)

        let segments = CompositionResolver.audioSegments(sequence: sequence,
                                                          range: 0 ..< 60,
                                                          media: [video.id: video, audio.id: audio])
        check(segments.count == 1, "one audio segment resolved (got \(segments.count))")

        var settings = ExportSettings.matching(format: sequence.format)
        settings.codec = .h264
        settings.container = .quickTime
        settings.includeAudio = true
        settings.range = 0 ..< 60

        let session = ExportSession()
        session.start(sequence: sequence,
                      media: [video, audio],
                      settings: settings,
                      to: url)

        let finished = waitUntil(timeout: 120) {
            if case .failed = session.phase { return true }
            return session.phase == .finished || session.phase == .cancelled
        }
        check(finished, "audio+video export completed within 120s")

        if case .failed(let message) = session.phase {
            check(false, "audio+video export failed: \(message)")
            return
        }
        if let warning = session.warning {
            check(false, "export warned: \(warning)")
        }

        if let written = probe(url) {
            check(written.hasVideo && written.hasAudio,
                  "output has both a video and an audio track")
            check(written.durationFrames == 60,
                  "output is 60 frames (got \(written.durationFrames))")
            check(written.audioChannels == 2,
                  "output audio is stereo (got \(written.audioChannels) ch)")
        } else {
            check(false, "audio+video output can be probed")
        }
    }

    // MARK: - Fixtures

    /// A document with real media and a few clips laid out, for UI rendering.
    static func makeSeededDocument() -> ProjectDocument {
        let document = ProjectDocument()
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("uifixture", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let movieURL = dir.appendingPathComponent("shot.mov")
        let toneURL = dir.appendingPathComponent("music.wav")
        _ = generateMovie(at: movieURL, frames: 90, fps: 30, width: 640, height: 360)
        _ = generateTone(at: toneURL, seconds: 4)

        guard var video = probe(movieURL) else { return document }
        video.name = "Opening Shot"
        let audio = probe(toneURL).map { item -> MediaItem in
            var copy = item
            copy.name = "Music Bed"
            return copy
        }

        document.mutate("Seed") { project in
            project.name = "Demo Project"
            project.media = [video] + (audio.map { [$0] } ?? [])

            guard let index = project.activeSequenceIndex else { return }
            var sequence = project.sequences[index]
            let videoTracks = sequence.tracks.filter { $0.kind == .video }
            let v1 = videoTracks.last!.id
            let v2 = videoTracks.first!.id
            let a1 = sequence.tracks.first { $0.kind == .audio }!.id

            sequence.overwrite(Clip(name: "Opening Shot", kind: .video, mediaID: video.id,
                                    start: 0, duration: 60), onTrack: v1)
            sequence.overwrite(Clip(name: "Cutaway", kind: .video, mediaID: video.id,
                                    start: 60, duration: 45, sourceStart: 30,
                                    colorTag: 4), onTrack: v1)

            var overlay = Clip(name: "Title Card", kind: .video, mediaID: video.id,
                               start: 25, duration: 40, colorTag: 6)
            overlay.opacity = 0.6
            overlay.fadeInFrames = 12
            overlay.transform.scaleX = 0.5
            overlay.transform.scaleY = 0.5
            sequence.overwrite(overlay, onTrack: v2)

            if let audio {
                sequence.overwrite(Clip(name: "Music Bed", kind: .audio, mediaID: audio.id,
                                        start: 0, duration: 105, colorTag: 2), onTrack: a1)
            }
            project.sequences[index] = sequence
        }
        return document
    }

    // MARK: - Helpers

    /// Spins the run loop so main-queue work (progress updates, task completions)
    /// still runs while the test waits.
    private static func waitUntil(timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
        }
        return condition()
    }

    private static func probe(_ url: URL) -> MediaItem? {
        var result: MediaItem?
        var done = false
        Task {
            result = try? await MediaImporter.probe(url: url)
            done = true
        }
        _ = waitUntil(timeout: 20) { done }
        return result
    }

    /// Writes a short stereo WAV so the audio path has something to mix.
    private static func generateTone(at url: URL, seconds: Double) -> Bool {
        try? FileManager.default.removeItem(at: url)
        let sampleRate = 48_000.0
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                         sampleRate: sampleRate,
                                         channels: 2,
                                         interleaved: false),
              let file = try? AVAudioFile(forWriting: url, settings: format.settings) else {
            return false
        }

        let chunk = 4_800
        let total = Int(seconds * sampleRate)
        var written = 0
        var phase = 0.0

        while written < total {
            let count = min(chunk, total - written)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format,
                                                frameCapacity: AVAudioFrameCount(count)) else {
                return false
            }
            buffer.frameLength = AVAudioFrameCount(count)
            var advanced = phase
            for channel in 0 ..< 2 {
                guard let data = buffer.floatChannelData?[channel] else { return false }
                var p = phase
                for i in 0 ..< count {
                    data[i] = Float(sin(p) * 0.25)
                    p += 2 * Double.pi * 440 / sampleRate
                }
                advanced = p
            }
            phase = advanced
            guard (try? file.write(from: buffer)) != nil else { return false }
            written += count
        }
        return true
    }

    /// Writes a short H.264 movie with a moving bar.
    private static func generateMovie(at url: URL,
                                      frames: Int,
                                      fps: Int,
                                      width: Int,
                                      height: Int) -> Bool {
        try? FileManager.default.removeItem(at: url)
        guard let writer = try? AVAssetWriter(outputURL: url, fileType: .mov) else { return false }

        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
            ])
        writer.add(input)
        guard writer.startWriting() else { return false }
        writer.startSession(atSourceTime: .zero)

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let queue = DispatchQueue(label: "selftest.gen")
        let done = DispatchSemaphore(value: 0)
        var frame = 0

        input.requestMediaDataWhenReady(on: queue) {
            while input.isReadyForMoreMediaData {
                guard frame < frames else {
                    input.markAsFinished()
                    done.signal()
                    return
                }
                guard let pool = adaptor.pixelBufferPool else { return }
                var pb: CVPixelBuffer?
                CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb)
                guard let pixelBuffer = pb else { return }

                CVPixelBufferLockBaseAddress(pixelBuffer, [])
                if let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pixelBuffer),
                                       width: width, height: height,
                                       bitsPerComponent: 8,
                                       bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
                                       space: colorSpace,
                                       bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue
                                           | CGBitmapInfo.byteOrder32Little.rawValue) {
                    let t = Double(frame) / Double(max(frames - 1, 1))
                    ctx.setFillColor(CGColor(red: 0.1, green: t, blue: 1 - t, alpha: 1))
                    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
                    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
                    ctx.fill(CGRect(x: t * Double(width - 60), y: 0, width: 60, height: Double(height)))
                }
                CVPixelBufferUnlockBaseAddress(pixelBuffer, [])

                adaptor.append(pixelBuffer,
                               withPresentationTime: CMTime(value: CMTimeValue(frame),
                                                            timescale: CMTimeScale(fps)))
                frame += 1
            }
        }

        guard done.wait(timeout: .now() + 60) == .success else { return false }
        let finished = DispatchSemaphore(value: 0)
        writer.finishWriting { finished.signal() }
        _ = finished.wait(timeout: .now() + 30)
        return writer.status == .completed
    }
}
#endif
