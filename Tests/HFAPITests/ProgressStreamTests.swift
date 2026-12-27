// Copyright © Anthony DePasquale

import Foundation
import HFAPIFFI
import Testing
@testable import HFAPI

/// Each consumer starts after the operation has finished, so nothing is read
/// until every event has been sent.
@Suite("Progress streams with a late consumer")
struct ProgressStreamTests {
    @Test("An upload keeps every one-time event and merges the progress between them")
    func upload() async throws {
        let stream = makeUploadStream { _, handler in
            handler.onEvent(event: .start(totalFiles: 0, totalBytes: 0))
            handler.onEvent(event: .pullRequestOpened(prNum: 7, prUrl: "https://example.com/7"))
            for bytes in 1 ... 1_000 {
                handler.onEvent(event: progress(bytes: UInt64(bytes), files: [file("a", bytes: UInt64(bytes))]))
            }
            handler.onEvent(event: progress(bytes: 1_000, files: [file("b", bytes: 1_000, .complete)]))
            handler.onEvent(event: progress(bytes: 1_000, files: []))
            handler.onEvent(event: .filesSkipped(unchanged: 1, ignored: 2))
            handler.onEvent(event: progress(bytes: 2_000, files: []))
            handler.onEvent(event: .commitCompleted(commitIndex: 0, commitOid: "abc"))
            handler.onEvent(event: .committing)
            handler.onEvent(event: .complete)
            return CommitInfo(
                CommitInfoDto(
                    commitUrl: nil,
                    commitMessage: nil,
                    commitDescription: nil,
                    commitOid: "abc",
                    prUrl: nil,
                    prNum: 7
                )
            )
        }
        #expect(try await stream.value.prNumber == 7)
        #expect(!stream.isCancelled)

        #expect(
            try await collect(stream) == [
                .start(totalFiles: 0, totalBytes: 0),
                .pullRequestOpened(number: 7, url: "https://example.com/7"),
                UploadEvent(
                    progress(bytes: 1_000, files: [file("a", bytes: 1_000), file("b", bytes: 1_000, .complete)])
                ),
                .filesSkipped(unchanged: 1, ignored: 2),
                UploadEvent(progress(bytes: 2_000, files: [])),
                .commitCompleted(index: 0, commitOID: "abc"),
                .committing,
                .complete,
            ]
        )
    }

    @Test("A download keeps its totals and the files reported before and after the first aggregate")
    func download() async throws {
        let stream = makeOperationStream(
            handler: StreamingDownloadHandler.init,
            operation: { _, handler in
                handler.onEvent(event: .start(totalFiles: 3, totalBytes: 4_000))
                handler.onEvent(event: .progress(files: [file("cached", bytes: 1_000, .complete)]))
                handler.onEvent(event: .progress(files: [file("other", bytes: 500, .complete)]))
                for bytes in 1 ... 1_000 {
                    handler.onEvent(event: aggregate(bytes: UInt64(bytes)))
                    handler.onEvent(event: .progress(files: [file("xet", bytes: UInt64(bytes))]))
                }
                return URL(fileURLWithPath: "/")
            },
            wrap: DownloadStream.init
        )
        _ = try await stream.value
        #expect(!stream.isCancelled)

        let events = try await collect(stream)
        #expect(
            events == [
                .start(totalFiles: 3, totalBytes: 4_000),
                DownloadEvent(
                    .progress(files: [file("cached", bytes: 1_000, .complete), file("other", bytes: 500, .complete)])
                ),
                DownloadEvent(aggregate(bytes: 1_000)),
                DownloadEvent(.progress(files: [file("xet", bytes: 1_000)])),
            ]
        )
        var state = DownloadProgressState()
        for event in events { state.observe(event) }
        #expect(state.fractionCompleted == 2_500.0 / 4_000)
    }

    @Test("Cancelling the consuming task cancels the operation")
    func cancelledConsumer() async throws {
        let (started, continuation) = AsyncStream.makeStream(of: Void.self)
        let (never, neverContinuation) = AsyncStream.makeStream(of: Void.self)
        defer { neverContinuation.finish() }
        let stream = makeOperationStream(
            handler: StreamingDownloadHandler.init,
            operation: { _, handler in
                handler.onEvent(event: .start(totalFiles: 1, totalBytes: 1))
                for await _ in never {}
                return URL(fileURLWithPath: "/")
            },
            wrap: DownloadStream.init
        )
        let consumer = Task {
            for try await _ in stream { continuation.yield() }
        }
        try await withTestTimeout(seconds: 30) {
            for await _ in started { break }
            consumer.cancel()
            _ = await consumer.result
        }
        #expect(stream.isCancelled)
    }

    private func collect<S: AsyncSequence>(_ stream: S) async throws -> [S.Element] {
        var events: [S.Element] = []
        for try await event in stream { events.append(event) }
        return events
    }

    private func file(_ name: String, bytes: UInt64, _ status: FileStatusDto = .inProgress) -> FileProgressDto {
        FileProgressDto(filename: name, bytesCompleted: bytes, totalBytes: 1_000, status: status)
    }

    private func progress(bytes: UInt64, files: [FileProgressDto]) -> UploadEventDto {
        .progress(
            bytesCompleted: bytes,
            totalBytes: 2_000,
            bytesPerSec: nil,
            transferBytesCompleted: bytes,
            transferBytes: 2_000,
            transferBytesPerSec: nil,
            files: files
        )
    }

    private func aggregate(bytes: UInt64) -> DownloadEventDto {
        .aggregateProgress(
            bytesCompleted: bytes,
            totalBytes: 2_500,
            bytesPerSec: nil,
            transferBytesCompleted: bytes,
            transferBytes: 2_500,
            transferBytesPerSec: nil
        )
    }
}
