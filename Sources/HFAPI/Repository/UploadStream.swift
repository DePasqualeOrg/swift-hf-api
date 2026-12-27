// Copyright © Anthony DePasquale

import Foundation
import HFAPIFFI

/// Async sequence of ``UploadEvent`` progress notifications for a streaming
/// upload. Await ``value`` for the resulting ``CommitInfo``.
///
/// A slow consumer misses nothing but intermediate progress: unread progress is
/// merged into one event that keeps every reported file.
///
/// Cancellation: call ``cancel()``, or cancel the task that iterates or awaits
/// ``value``. Leaving the loop early does not stop the upload while the stream
/// is still referenced.
public struct UploadStream: AsyncSequence, Sendable {
    public typealias Element = UploadEvent

    let events: AsyncThrowingStream<EventSlot<UploadEvent>, Error>
    let task: Task<CommitInfo, Error>
    private let handle: OperationHandle

    init(
        events: AsyncThrowingStream<EventSlot<UploadEvent>, Error>,
        task: Task<CommitInfo, Error>,
        handle: OperationHandle
    ) {
        self.events = events
        self.task = task
        self.handle = handle
    }

    public func makeAsyncIterator() -> ProgressEventIterator<UploadEvent> {
        ProgressEventIterator(base: events.makeAsyncIterator())
    }

    /// The ``CommitInfo`` for the resulting commit, awaited. Safe to call
    /// before, during, or after iterating events.
    ///
    /// Propagates `Task.cancel()` to the underlying Rust future: if the
    /// awaiter's task is cancelled, ``cancel()`` fires and the Rust upload
    /// drops at its next `tokio::select!` poll. Without this wrap, a
    /// consumer that awaits only ``value`` (i.e. doesn't iterate events)
    /// would see `CancellationError` while the Rust future kept running to
    /// completion – the iteration path is covered by the stream's
    /// `onTermination` hook, but the value-only path is not.
    public var value: CommitInfo {
        get async throws {
            try await cancelOnTaskCancel(handle) {
                try await task.value
            }
        }
    }

    /// Cancels the upload. Idempotent.
    public func cancel() {
        handle.cancel()
    }

    /// Whether the upload was cancelled.
    public var isCancelled: Bool {
        handle.isCancelled()
    }
}
