import Foundation

/// How a camera frame is lit, measured on a sparse grid so it costs microseconds, not a pass over every pixel.
/// All values are 0...1 luma unless noted.
public struct LightStats: Equatable {
    /// Mean luma of the whole frame.
    public var meanLuma: Double
    /// Mean luma where the hand is, when the tracker has found one.
    public var handLuma: Double?
    /// Share of sampled pixels at or near white and at or near black.
    public var clipped: Double
    public var crushed: Double
    /// Strength of horizontal banding from mains flicker on a rolling shutter: the spread of row means over their mean.
    public var banding: Double

    public init(meanLuma: Double, handLuma: Double? = nil, clipped: Double = 0, crushed: Double = 0, banding: Double = 0) {
        self.meanLuma = meanLuma; self.handLuma = handLuma; self.clipped = clipped; self.crushed = crushed; self.banding = banding
    }
}

public enum LumaAnalyzer {
    /// `luma(x, y)` returns 0...1 for a pixel; the analyzer calls it on a grid about `samples` points wide.
    /// `roi` is the hand's bounding box in the same 0...1 image coordinates the tracker reports.
    public static func analyze(width: Int, height: Int, roi: (x0: Double, y0: Double, x1: Double, y1: Double)? = nil,
                               samples: Int = 64, luma: (Int, Int) -> Double) -> LightStats? {
        guard width >= samples, height >= samples else { return nil }
        let stepX = max(1, width / samples), stepY = max(1, height / samples)
        var total = 0.0, count = 0, clipped = 0, crushed = 0
        var handTotal = 0.0, handCount = 0
        var rowMeans: [Double] = []
        var y = stepY / 2
        while y < height {
            var rowTotal = 0.0, rowCount = 0
            var x = stepX / 2
            while x < width {
                let v = min(1, max(0, luma(x, y)))
                total += v; count += 1; rowTotal += v; rowCount += 1
                if v >= 0.96 { clipped += 1 } else if v <= 0.05 { crushed += 1 }
                if let roi, Double(x) / Double(width) >= roi.x0, Double(x) / Double(width) <= roi.x1,
                   Double(y) / Double(height) >= roi.y0, Double(y) / Double(height) <= roi.y1 {
                    handTotal += v; handCount += 1
                }
                x += stepX
            }
            rowMeans.append(rowTotal / Double(max(1, rowCount)))
            y += stepY
        }
        guard count > 0 else { return nil }
        let mean = total / Double(count)
        // Remove the scene's own top-to-bottom gradient before measuring stripes.
        let n = Double(rowMeans.count)
        let center: Double = (n - 1) / 2
        var covariance: Double = 0
        var variance: Double = 0
        for (index, value) in rowMeans.enumerated() {
            let offset: Double = Double(index) - center
            covariance += offset * value
            variance += offset * offset
        }
        let slope: Double = covariance / max(1e-9, variance)
        var residual: [Double] = []
        residual.reserveCapacity(rowMeans.count)
        for (index, value) in rowMeans.enumerated() {
            let offset: Double = Double(index) - center
            residual.append(value - mean - slope * offset)
        }
        var squares: Double = 0
        for r in residual { squares += r * r }
        let banding: Double = sqrt(squares / n) / max(0.02, mean)
        return LightStats(meanLuma: mean, handLuma: handCount >= 8 ? handTotal / Double(handCount) : nil,
                          clipped: Double(clipped) / Double(count), crushed: Double(crushed) / Double(count), banding: banding)
    }
}
