import Foundation
import QuartzCore

/// The transport's master time reference.
///
/// Frame position is derived from a monotonic host clock rather than counted up
/// once per rendered frame. A dropped or late render then shows as a skipped
/// frame instead of playback drifting slower than real time — which is the
/// behaviour you want when the picture has to stay locked to audio.
final class PlaybackClock {
    private var anchorHostTime: Double = 0
    private var anchorFrame: Int64 = 0
    private(set) var rate: Double = 0

    var isRunning: Bool { rate != 0 }

    /// Starts running from `frame` at `rate`× real time (negative plays backward).
    func start(atFrame frame: Int64, rate: Double) {
        anchorFrame = frame
        anchorHostTime = CACurrentMediaTime()
        self.rate = rate
    }

    /// Stops, holding at `frame`.
    func stop(atFrame frame: Int64) {
        anchorFrame = frame
        anchorHostTime = CACurrentMediaTime()
        rate = 0
    }

    /// Re-anchors without changing the rate — used when the user scrubs mid-play.
    func reanchor(toFrame frame: Int64) {
        anchorFrame = frame
        anchorHostTime = CACurrentMediaTime()
    }

    /// Frame position now.
    func currentFrame(fps: Double) -> Int64 {
        guard rate != 0 else { return anchorFrame }
        let elapsed = CACurrentMediaTime() - anchorHostTime
        return anchorFrame + Int64((elapsed * fps * rate).rounded(.down))
    }

    /// Seconds since the clock was anchored, for audio scheduling.
    var elapsedSeconds: Double {
        guard rate != 0 else { return 0 }
        return CACurrentMediaTime() - anchorHostTime
    }
}
