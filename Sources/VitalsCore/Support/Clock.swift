import Foundation

/// Time source for everything that has to be replayed deterministically.
///
/// The suspicion engine reasons about sample windows, gaps, and onset
/// correlation, so its tests need exact control over time. Every component that
/// reads the clock takes one of these rather than calling `Date()`.
public protocol VitalsClock: Sendable {
    var now: Date { get }
}

/// The clock the app runs on.
public struct SystemClock: VitalsClock {
    public init() {}
    public var now: Date { Date() }
}

/// Test clock. Time only moves when a test moves it, so a "5 minute window"
/// is exactly 150 samples rather than approximately 150.
public final class SyntheticClock: VitalsClock, @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    public init(start: Date = Date(timeIntervalSince1970: 1_700_000_000)) {
        self.current = start
    }

    public var now: Date {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    public func advance(by interval: TimeInterval) {
        lock.lock()
        defer { lock.unlock() }
        current += interval
    }

    public func set(_ date: Date) {
        lock.lock()
        defer { lock.unlock() }
        current = date
    }
}
