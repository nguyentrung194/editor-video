import CoreGraphics
import Foundation

/// Frame ↔ point conversions and ruler tick spacing.
///
/// Kept as a value type so every timeline subview computes positions the same
/// way from the same zoom, rather than each doing its own arithmetic.
struct TimelineGeometry {
    var pixelsPerFrame: Double
    var frameRate: FrameRate

    /// Width of the track header column.
    static let headerWidth: Double = 148
    /// Height of the ruler strip.
    static let rulerHeight: Double = 26
    /// Grab area at each end of a clip for trimming, in points.
    static let trimHandleWidth: Double = 8
    /// Blank space kept after the last clip so there's room to drag into.
    static let trailingPadFrames: Int64 = 120

    func x(for frame: Int64) -> Double {
        Double(frame) * pixelsPerFrame
    }

    func frame(forX x: Double) -> Int64 {
        Int64((x / pixelsPerFrame).rounded(.down))
    }

    func width(forFrames frames: Int64) -> Double {
        Double(frames) * pixelsPerFrame
    }

    /// Snap tolerance in frames, derived from a fixed point distance so the
    /// magnet feels the same at every zoom level.
    var snapThresholdFrames: Int64 {
        max(Int64((8.0 / pixelsPerFrame).rounded()), 1)
    }

    func contentWidth(duration: Int64) -> Double {
        width(forFrames: max(duration, 1) + TimelineGeometry.trailingPadFrames)
    }

    /// Ruler tick interval in frames, chosen so labels stay ~90pt apart.
    var majorTickFrames: Int64 {
        let fps = max(frameRate.fps, 1)
        // Candidate intervals in seconds, coarsening as we zoom out.
        let secondsCandidates: [Double] = [1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 1800, 3600]
        let targetPoints: Double = 90

        // Below a second, step in frames instead.
        let framesPerTarget = targetPoints / pixelsPerFrame
        if framesPerTarget < fps {
            for step in [1, 2, 5, 10, 15, 30] where Double(step) >= framesPerTarget {
                return Int64(step)
            }
        }
        for seconds in secondsCandidates where seconds * fps >= framesPerTarget {
            return Int64(seconds * fps)
        }
        return Int64(3600 * fps)
    }

    var minorTickFrames: Int64 {
        max(majorTickFrames / 5, 1)
    }
}
