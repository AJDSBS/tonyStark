#if os(macOS)
import CoreGraphics

/// The active displays as Quartz reports them: bounds in global points, top-left origin, and the physical size from
/// `CGDisplayScreenSize` (EDID), which `PhysicalSize.resolve` then checks for plausibility.
public struct QuartzDisplaySizes: DisplaySizeProviding {
    public init() {}

    public var displayIDs: [UInt32] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return [] }
        return Array(ids.prefix(Int(count)))
    }

    public func bounds(of id: UInt32) -> DesktopRect? {
        let b = CGDisplayBounds(id)
        guard b.width > 0, b.height > 0 else { return nil }
        return DesktopRect(x: Double(b.minX), y: Double(b.minY), width: Double(b.width), height: Double(b.height))
    }

    public func reportedSizeMM(of id: UInt32) -> (width: Double, height: Double)? {
        let size = CGDisplayScreenSize(id)
        guard size.width > 0, size.height > 0 else { return nil }
        return (Double(size.width), Double(size.height))
    }
}
#endif
