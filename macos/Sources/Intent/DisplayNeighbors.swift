import Foundation

/// Which side of a display a neighbour is on.
public enum DisplaySide: Equatable, Sendable { case left, right }

extension DisplayLayout {
    /// The display a point is on, or nil in a gap between displays.
    public func display(containing point: CGPoint) -> DisplayID? {
        ids.first { bounds(of: $0)?.contains(point) == true }
    }

    /// The display next to `id` on that side: wholly beyond its edge, overlapping it vertically by at least a fifth of the
    /// shorter of the two, and nearest. Nil when nothing is there, so a flick toward the edge of the desktop is no flick.
    public func neighbor(of id: DisplayID, toward side: DisplaySide) -> DisplayID? {
        guard let from = bounds(of: id) else { return nil }
        let slop = 4.0
        var best: (id: DisplayID, gap: Double, overlap: Double)?
        for other in ids where other != id {
            guard let frame = bounds(of: other) else { continue }
            let gap = Double(side == .right ? frame.minX - from.maxX : from.minX - frame.maxX)
            guard gap >= -slop else { continue }
            let overlap = Double(min(from.maxY, frame.maxY) - max(from.minY, frame.minY))
            guard overlap >= 0.2 * Double(min(from.height, frame.height)) else { continue }
            if let best, best.gap < gap || (best.gap == gap && best.overlap >= overlap) { continue }
            best = (other, gap, overlap)
        }
        return best?.id
    }
}
