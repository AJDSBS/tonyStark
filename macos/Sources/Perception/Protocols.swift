import Foundation

/// Turns a packed BGRA image into hands. MediaPipe implements it today; a face or
/// body tracker, or a test double, can sit behind the same seam.
public protocol HandTracker: AnyObject {
    func detect(bgra: UnsafePointer<UInt8>, width: Int, height: Int, stride: Int, time: Double) throws -> [TrackedHand]
}

/// Anything that produces hand frames over time: a live camera or a recording.
/// Frames are delivered on an arbitrary queue; consumers hop to their own.
public protocol HandFrameSource: AnyObject {
    var onFrame: ((HandFrame) -> Void)? { get set }
    func start()
    func stop()
}
