// Copyright © Anthony DePasquale

import Foundation
import HFAPIFFI

/// Plan for removing one or more cached revisions from the local Hugging
/// Face cache. Returned by ``CacheInfo/deleteRevisions(_:)-([String])``
/// (and its variadic / repo-scoped variants); apply the plan with
/// ``execute()``.
///
/// Inspect ``expectedFreedSize``, ``blobs``, ``snapshots``, ``refs``,
/// ``repos``, and ``missingRevisions`` to drive a "free 8.6 GB?"
/// confirmation UI before committing to the deletion.
public struct DeleteCacheStrategy: Sendable {
    /// Total bytes that will be freed once ``execute()`` runs successfully,
    /// not counting partial downloads in a deleted repository.
    public let expectedFreedSize: UInt64

    /// Individual blob files under `<repo>/blobs/` to remove. A blob is
    /// only listed if no surviving revision in the same repo still points
    /// to it.
    public let blobs: Set<URL>

    /// `<repo>/refs/<name>` files for revisions being deleted.
    public let refs: Set<URL>

    /// Full repo directories to remove when every revision of the repo is
    /// being deleted (cleaner than wiping blobs/refs/snapshots one by one).
    public let repos: Set<URL>

    /// `<repo>/snapshots/<commit>/` directories for individual revisions
    /// being deleted (when other revisions of the same repo survive).
    public let snapshots: Set<URL>

    /// Commit hashes the caller asked to delete that weren't found in
    /// the cache. Informational; deletion proceeds for the hashes that
    /// were found.
    public let missingRevisions: [String]

    private let plan: CacheDeletionPlanFfi

    fileprivate init(plan: CacheDeletionPlanFfi, missingRevisions: [String]) {
        let summary = plan.summary()
        self.expectedFreedSize = summary.expectedFreedSize
        self.blobs = Set(summary.blobs.map { URL(fileURLWithPath: $0) })
        self.refs = Set(summary.refs.map { URL(fileURLWithPath: $0) })
        self.repos = Set(summary.repos.map { URL(fileURLWithPath: $0) })
        self.snapshots = Set(summary.snapshots.map { URL(fileURLWithPath: $0) })
        self.missingRevisions = missingRevisions
        self.plan = plan
    }

    /// Apply the plan and return the planned paths that are not known to be
    /// gone, which is empty unless permissions prevented removing or
    /// checking them.
    ///
    /// Paths that are already gone are ignored, so executing a plan twice is
    /// safe. Any other I/O error stops the deletion and is thrown as
    /// ``HFError``.
    public func execute() throws -> [URL] {
        do {
            return try plan.execute().map { URL(fileURLWithPath: $0) }
        } catch let error as HfErrorFfi {
            throw HFError(error)
        }
    }
}

extension CacheInfo {
    /// Plan the deletion of one or more cached revisions by commit hash, in
    /// every cached repository that has them.
    ///
    /// Hashes not found in the cache are returned in
    /// ``DeleteCacheStrategy/missingRevisions`` rather than throwing —
    /// callers can surface these to the user without aborting the rest of
    /// the deletion.
    public func deleteRevisions(_ commitHashes: String...) -> DeleteCacheStrategy {
        deleteRevisions(commitHashes)
    }

    /// Array form of ``deleteRevisions(_:)-(String...)``.
    public func deleteRevisions(_ commitHashes: [String]) -> DeleteCacheStrategy {
        let cached = Set(repos.flatMap { $0.revisions.map(\.commitHash) })
        return DeleteCacheStrategy(
            plan: planCacheDeletion(cacheInfo: rawDTO, commitHashes: commitHashes),
            missingRevisions: commitHashes.filter { !cached.contains($0) }
        )
    }

    /// Plan the deletion of a cached repository's whole folder, including
    /// partial downloads.
    ///
    /// Other repositories are left alone even when they share a commit hash
    /// with this one, as a renamed or duplicated repository does. Returns
    /// `nil` if no matching repo is cached.
    public func deleteRepository(_ repoId: RepositoryID, type: RepoType) -> DeleteCacheStrategy? {
        guard let repo = cachedRepo(repoId, type: type),
            // The path exactly as scanned, since a URL can change its Unicode form.
            let repoPath = rawDTO.repos.first(where: { CachedRepoInfo($0) == repo })?.repoPath
        else { return nil }
        return DeleteCacheStrategy(
            plan: planRepositoryDeletion(cacheInfo: rawDTO, repoPath: repoPath),
            missingRevisions: []
        )
    }
}
