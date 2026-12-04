import Foundation

/// A one-way stop request shared by the turn owner and the runner.
public final class TurnCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var hook: (@Sendable () -> Void)?

    public init() {}

    public var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    /// Runs once on cancellation, or immediately if installed after cancellation.
    public var onCancel: (@Sendable () -> Void)? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return hook
        }
        set {
            lock.lock()
            if cancelled {
                lock.unlock()
                newValue?()
            } else {
                hook = newValue
                lock.unlock()
            }
        }
    }

    public func cancel() {
        lock.lock()
        cancelled = true
        let callback = hook
        hook = nil
        lock.unlock()
        callback?()
    }
}

/// Tracks one active turn per key until its owner ends it.
public final class TurnCancellationRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: [String: TurnCancellation] = [:]

    public init() {}

    /// Returns the active token, creating it if needed.
    public func begin(_ key: String) -> TurnCancellation {
        lock.lock()
        defer { lock.unlock() }
        if let token = tokens[key] { return token }
        let token = TurnCancellation()
        tokens[key] = token
        return token
    }

    public func cancel(_ key: String) {
        lock.lock()
        let token = tokens[key]
        lock.unlock()
        token?.cancel()
    }

    public func cancelAll() {
        lock.lock()
        let active = Array(tokens.values)
        lock.unlock()
        for token in active { token.cancel() }
    }

    public func end(_ key: String) {
        lock.lock()
        tokens.removeValue(forKey: key)
        lock.unlock()
    }

    public var activeKeys: Set<String> {
        lock.lock()
        defer { lock.unlock() }
        return Set(tokens.keys)
    }
}
