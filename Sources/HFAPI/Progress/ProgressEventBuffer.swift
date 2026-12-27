// Copyright © Anthony DePasquale

import Foundation
import HFAPIFFI

/// Iterates the events of a ``DownloadStream`` or an ``UploadStream``.
public struct ProgressEventIterator<Event: Sendable>: AsyncIteratorProtocol {
    var base: AsyncThrowingStream<EventSlot<Event>, Error>.AsyncIterator

    public mutating func next() async throws -> Event? {
        try await base.next()?.take()
    }
}

/// An event waiting for the consumer, which newer events can update until then.
///
/// Streams of slots buffer without a limit, so events are never dropped. Handlers
/// keep the number of slots small by merging progress into the last unread one.
final class EventSlot<Event: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var event: Event
    private var isTaken = false

    init(_ event: Event) {
        self.event = event
    }

    func take() -> Event {
        lock.withLock {
            isTaken = true
            return event
        }
    }

    /// Returns `false`, without calling `transform`, if the event was already read.
    func update(_ transform: (Event) -> Event) -> Bool {
        lock.withLock {
            guard !isTaken else { return false }
            event = transform(event)
            return true
        }
    }
}

/// Streams download events, merging unread progress.
final class StreamingDownloadHandler: FfiDownloadProgressHandler, @unchecked Sendable {
    typealias Slot = EventSlot<DownloadEvent>

    private let continuation: AsyncThrowingStream<Slot, Error>.Continuation
    private let lock = NSLock()
    private var filesSlot: Slot?
    private var aggregateSlot: Slot?

    init(continuation: AsyncThrowingStream<Slot, Error>.Continuation) {
        self.continuation = continuation
    }

    func onEvent(event: DownloadEventDto) {
        let event = DownloadEvent(event)
        lock.withLock {
            switch event {
            case .progress(let files):
                let isMerged = filesSlot?.update { unread in
                    guard case .progress(let unreadFiles) = unread else { return event }
                    return .progress(files: unreadFiles.merging(files))
                }
                if isMerged != true { filesSlot = append(event) }
            case .aggregateProgress:
                if aggregateSlot?.update({ _ in event }) != true {
                    aggregateSlot = append(event)
                    // ``DownloadProgressState`` counts files reported before the
                    // first aggregate separately, so later ones stay behind it.
                    filesSlot = nil
                }
            case .start, .complete:
                filesSlot = nil
                aggregateSlot = nil
                _ = append(event)
            }
        }
    }

    private func append(_ event: DownloadEvent) -> Slot {
        let slot = Slot(event)
        continuation.yield(slot)
        return slot
    }
}

/// Streams upload events, merging unread progress.
final class StreamingUploadHandler: FfiUploadProgressHandler, @unchecked Sendable {
    typealias Slot = EventSlot<UploadEvent>

    private let continuation: AsyncThrowingStream<Slot, Error>.Continuation
    private let lock = NSLock()
    private var progressSlot: Slot?

    init(continuation: AsyncThrowingStream<Slot, Error>.Continuation) {
        self.continuation = continuation
    }

    func onEvent(event: UploadEventDto) {
        let event = UploadEvent(event)
        lock.withLock {
            var isProgress = false
            if case .progress = event { isProgress = true }
            if isProgress, progressSlot?.update({ $0.mergingProgress(event) }) == true { return }
            let slot = Slot(event)
            progressSlot = isProgress ? slot : nil
            continuation.yield(slot)
        }
    }
}

extension UploadEvent {
    /// The newer totals with both events' files, since one event can leave out
    /// files that another reported.
    fileprivate func mergingProgress(_ newer: UploadEvent) -> UploadEvent {
        guard case .progress(_, _, _, _, _, _, let files) = self,
            case .progress(
                let bytesCompleted,
                let totalBytes,
                let bytesPerSec,
                let transferBytesCompleted,
                let transferBytes,
                let transferBytesPerSec,
                let newerFiles
            ) = newer
        else { return newer }
        return .progress(
            bytesCompleted: bytesCompleted,
            totalBytes: totalBytes,
            bytesPerSec: bytesPerSec,
            transferBytesCompleted: transferBytesCompleted,
            transferBytes: transferBytes,
            transferBytesPerSec: transferBytesPerSec,
            files: files.merging(newerFiles)
        )
    }
}

extension [FileProgress] {
    fileprivate func merging(_ newer: [FileProgress]) -> [FileProgress] {
        var merged = self
        var indices = Dictionary(zip(map(\.filename), indices), uniquingKeysWith: { $1 })
        for file in newer {
            if let index = indices[file.filename] {
                merged[index] = file
            } else {
                indices[file.filename] = merged.count
                merged.append(file)
            }
        }
        return merged
    }
}
