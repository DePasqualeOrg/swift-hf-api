// Copyright © Anthony DePasquale

import Foundation
import HFAPIFFI

/// Lifecycle events emitted by an upload operation. See `hf_hub::UploadEvent`
/// for the `start → progress → committing → complete` ordering and the
/// silent-gap caveats around inline-fast-path files.
///
/// The two byte-count dimensions on `progress` reflect xet content-defined
/// deduplication: `bytesCompleted`/`totalBytes` track logical content
/// bytes (good for a "% processed" bar), while `transferBytesCompleted`/
/// `transferBytes` track post-dedup network bytes actually sent (good for
/// a "network activity" bar). For deduplicated data,
/// `transferBytes` ≪ `totalBytes`.
public enum UploadEvent: Sendable, Hashable {
    /// Upload has begun. Totals are known, except for a folder upload, which
    /// discovers its files as it goes: both are 0 here and `progress` carries a
    /// growing `totalBytes`.
    case start(totalFiles: UInt64, totalBytes: UInt64)
    /// Byte-level progress during the active upload phase, emitted at
    /// ~10Hz by the xet upload poll loop. The byte counts cover the whole
    /// upload, but `files` can leave out files that an earlier event reported,
    /// so accumulate them by `filename`.
    case progress(
        bytesCompleted: UInt64,
        totalBytes: UInt64,
        bytesPerSec: Double?,
        transferBytesCompleted: UInt64,
        transferBytes: UInt64,
        transferBytesPerSec: Double?,
        files: [FileProgress]
    )
    /// Fires once, before the final commit API call or, for a folder upload
    /// whose end was not yet known, after the last `commitCompleted`. All
    /// byte transfer is done.
    case committing
    /// A folder upload with `createPR` opened its pull request. If the upload
    /// fails later, the pull request stays open with the commits that landed;
    /// resume by uploading again to the revision `refs/pr/<number>` without
    /// `createPR`.
    case pullRequestOpened(number: UInt64, url: String)
    /// One of a folder upload's commits landed. `index` is 0-based.
    case commitCompleted(index: UInt64, commitOID: String?)
    /// A folder upload left files out: `unchanged` files already match the
    /// remote content, and the repository's `.gitignore` excludes `ignored`
    /// files. Counts are per event; sum them for the upload's totals.
    case filesSkipped(unchanged: UInt64, ignored: UInt64)
    /// Terminal event on success. Not emitted on failure.
    case complete

    init(_ dto: UploadEventDto) {
        self =
            switch dto {
            case .start(let totalFiles, let totalBytes):
                .start(totalFiles: totalFiles, totalBytes: totalBytes)
            case .progress(
                let bytesCompleted,
                let totalBytes,
                let bytesPerSec,
                let transferBytesCompleted,
                let transferBytes,
                let transferBytesPerSec,
                let files
            ):
                .progress(
                    bytesCompleted: bytesCompleted,
                    totalBytes: totalBytes,
                    bytesPerSec: bytesPerSec,
                    transferBytesCompleted: transferBytesCompleted,
                    transferBytes: transferBytes,
                    transferBytesPerSec: transferBytesPerSec,
                    files: files.map(FileProgress.init)
                )
            case .committing:
                .committing
            case .pullRequestOpened(let prNum, let prUrl):
                .pullRequestOpened(number: prNum, url: prUrl)
            case .commitCompleted(let commitIndex, let commitOid):
                .commitCompleted(index: commitIndex, commitOID: commitOid)
            case .filesSkipped(let unchanged, let ignored):
                .filesSkipped(unchanged: unchanged, ignored: ignored)
            case .complete:
                .complete
            }
    }
}
