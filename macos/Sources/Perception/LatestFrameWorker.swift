import Foundation

public struct FrameCounts: Equatable {
    /// Values the handler has finished.
    public var processed: Int
    /// Values replaced by a newer one before the handler took them.
    public var dropped: Int
}

/// Runs a handler on a queue for the newest value only. Submitting never blocks, and a value that is
/// still waiting when a newer one arrives is dropped, so a slow handler can never build up a backlog:
/// at most one value is in flight and one is waiting.
public final class LatestFrameWorker<Value>: @unchecked Sendable {
    private let queue: DispatchQueue
    private let handler: (Value) -> Void
    private let lock = NSLock()
    private var pending: Value?
    private var running = false
    private var handled = 0
    private var skipped = 0

    public init(queue: DispatchQueue, handler: @escaping (Value) -> Void) {
        self.queue = queue; self.handler = handler
    }

    public var counts: FrameCounts {
        lock.lock(); defer { lock.unlock() }
        return FrameCounts(processed: handled, dropped: skipped)
    }

    /// Whether a value is waiting behind the one being handled.
    public var hasPending: Bool {
        lock.lock(); defer { lock.unlock() }
        return pending != nil
    }

    public func submit(_ value: Value) {
        lock.lock()
        if pending != nil { skipped += 1 }
        pending = value
        let start = !running
        running = true
        lock.unlock()
        if start { queue.async { [self] in drain() } }
    }

    /// Forgets the value that is waiting, if any. A value already being handled finishes.
    public func discardPending() {
        lock.lock(); defer { lock.unlock() }
        if pending != nil { skipped += 1 }
        pending = nil
    }

    private func drain() {
        while true {
            lock.lock()
            guard let value = pending else { running = false; lock.unlock(); return }
            pending = nil
            lock.unlock()
            handler(value)
            lock.lock(); handled += 1; lock.unlock()
        }
    }
}
