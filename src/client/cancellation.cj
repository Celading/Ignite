package ignite.client

import std.sync.AtomicBool

/// A thread-safe, caller-owned signal for one or more request builders.
///
/// Cancellation is monotonic: once cancelled, the token stays cancelled.
public class ClientCancellationToken {
    let _cancelled = AtomicBool(false)

    public init() {}

    public func cancel(): Unit {
        _cancelled.store(true)
    }

    public func isCancelled(): Bool {
        _cancelled.load()
    }
}

/// Raised when a request observes its cancellation token at an Ignite-owned
/// cancellation point.
public class ClientCancellationException <: Exception {
    public let phase: String

    public init(phase: String) {
        super("client request cancelled")
        this.phase = phase
    }
}
