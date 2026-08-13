import AVFoundation
import CoreGraphics
import Foundation
import UniformTypeIdentifiers

/// Probes files on disk and turns them into `MediaItem`s.
///
/// Even with a custom render engine, AVFoundation remains the right tool for
/// *inspecting* a container — it reads every format the system knows about.
enum MediaImporter {

    /// Types offered in the import panel.
    static var supportedTypes: [UTType] {
        [.movie, .video, .audio, .mpeg4Movie, .quickTimeMovie, .mp3, .wav, .aiff]
    }

    enum ImportError: LocalizedError {
        case noTracks(URL)
        case unreadable(URL, underlying: Error)

        var errorDescription: String? {
            switch self {
            case .noTracks(let url):
                return "\(url.lastPathComponent) contains no audio or video tracks."
            case .unreadable(let url, let underlying):
                return "Could not read \(url.lastPathComponent): \(underlying.localizedDescription)"
            }
        }
    }

    /// Probes one file. The caller must already hold security-scoped access
    /// (the open panel grants it; a resolved bookmark needs `startAccessing…`).
    static func probe(url: URL) async throws -> MediaItem {
        let asset = AVURLAsset(url: url, options: [
            AVURLAssetPreferPreciseDurationAndTimingKey: true
        ])

        let videoTracks: [AVAssetTrack]
        let audioTracks: [AVAssetTrack]
        let duration: CMTime
        do {
            videoTracks = try await asset.loadTracks(withMediaType: .video)
            audioTracks = try await asset.loadTracks(withMediaType: .audio)
            duration = try await asset.load(.duration)
        } catch {
            throw ImportError.unreadable(url, underlying: error)
        }

        guard !videoTracks.isEmpty || !audioTracks.isEmpty else {
            throw ImportError.noTracks(url)
        }

        var item = MediaItem(name: url.deletingPathExtension().lastPathComponent, url: url)
        item.bookmark = MediaItem.makeBookmark(for: url)
        item.hasVideo = !videoTracks.isEmpty
        item.hasAudio = !audioTracks.isEmpty
        item.fileSize = fileSize(of: url)

        if let track = videoTracks.first {
            let nominal = try? await track.load(.nominalFrameRate)
            let naturalSize = try? await track.load(.naturalSize)
            let transform = try? await track.load(.preferredTransform)
            let minFrameDuration = try? await track.load(.minFrameDuration)

            item.frameRate = frameRate(nominal: nominal,
                                       minFrameDuration: minFrameDuration)

            // Rotation metadata means the encoded size and the displayed size differ.
            if let naturalSize {
                let displayed = transform.map { naturalSize.applying($0) } ?? naturalSize
                item.pixelWidth = Int(abs(displayed.width).rounded())
                item.pixelHeight = Int(abs(displayed.height).rounded())
            }
            item.codec = await codecName(of: track)
        }

        if let track = audioTracks.first {
            let descriptions = try? await track.load(.formatDescriptions)
            if let description = descriptions?.first,
               let basic = CMAudioFormatDescriptionGetStreamBasicDescription(description) {
                item.audioChannels = Int(basic.pointee.mChannelsPerFrame)
                item.audioSampleRate = basic.pointee.mSampleRate
            }
            if !item.hasVideo {
                item.codec = await codecName(of: track)
            }
        }

        item.durationFrames = item.frameRate.frame(forTime: duration)
        return item
    }

    /// Probes several files concurrently, returning successes and failures separately
    /// so one bad file doesn't sink the whole import.
    static func probeAll(urls: [URL]) async -> (items: [MediaItem], errors: [Error]) {
        await withTaskGroup(of: Result<MediaItem, Error>.self) { group in
            for url in urls {
                group.addTask {
                    do { return .success(try await probe(url: url)) }
                    catch { return .failure(error) }
                }
            }

            var items: [MediaItem] = []
            var errors: [Error] = []
            for await result in group {
                switch result {
                case .success(let item): items.append(item)
                case .failure(let error): errors.append(error)
                }
            }
            // Task groups complete out of order; restore the user's selection order.
            let order = Dictionary(uniqueKeysWithValues: urls.enumerated().map { ($1, $0) })
            items.sort { (order[$0.url] ?? 0) < (order[$1.url] ?? 0) }
            return (items, errors)
        }
    }

    // MARK: - Helpers

    /// Prefers `minFrameDuration` — it's rational and exact, where `nominalFrameRate`
    /// is a float that reports 29.97 as 29.969999.
    private static func frameRate(nominal: Float?, minFrameDuration: CMTime?) -> FrameRate {
        if let d = minFrameDuration, d.isValid, !d.isIndefinite, d.value > 0 {
            let fps = Double(d.timescale) / Double(d.value)
            if let matched = matchPreset(fps) { return matched }
            return FrameRate(d.timescale, Int32(clamping: d.value))
        }
        if let nominal, nominal > 0 {
            if let matched = matchPreset(Double(nominal)) { return matched }
            return FrameRate(Int32((Double(nominal) * 1000).rounded()), 1000)
        }
        return .fps30
    }

    /// Snaps a measured rate onto a standard one when it's within a frame of it,
    /// so 29.969999 becomes exactly 30000/1001.
    private static func matchPreset(_ fps: Double) -> FrameRate? {
        FrameRate.presets.first { abs($0.fps - fps) < 0.01 }
    }

    private static func codecName(of track: AVAssetTrack) async -> String {
        guard let descriptions = try? await track.load(.formatDescriptions),
              let description = descriptions.first else { return "" }
        let subType = CMFormatDescriptionGetMediaSubType(description)
        return fourCCString(subType)
    }

    private static func fourCCString(_ code: FourCharCode) -> String {
        let bytes = [
            UInt8((code >> 24) & 0xFF),
            UInt8((code >> 16) & 0xFF),
            UInt8((code >> 8) & 0xFF),
            UInt8(code & 0xFF),
        ]
        let raw = String(bytes: bytes, encoding: .macOSRoman)?
            .trimmingCharacters(in: .whitespaces) ?? ""
        return prettyCodecNames[raw] ?? raw
    }

    private static let prettyCodecNames: [String: String] = [
        "avc1": "H.264",
        "hvc1": "HEVC",
        "hev1": "HEVC",
        "ap4h": "ProRes 4444",
        "apch": "ProRes 422 HQ",
        "apcn": "ProRes 422",
        "apcs": "ProRes 422 LT",
        "apco": "ProRes 422 Proxy",
        "mp4a": "AAC",
        "lpcm": "PCM",
        ".mp3": "MP3",
    ]

    private static func fileSize(of url: URL) -> Int64 {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey])
        return Int64(values?.fileSize ?? 0)
    }
}
