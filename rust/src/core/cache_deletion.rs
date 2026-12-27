// Copyright © Anthony DePasquale

//! Cache deletion surface for the Swift `DeleteCacheStrategy` wrapper.
//!
//! `hf_hub::cache::DeleteCacheStrategy` can only be created by `hf-hub`, so
//! Swift holds it as an opaque handle: `plan_cache_deletion` and
//! `plan_repository_deletion` create the plan from an `HFCacheInfoDTO`, Swift
//! reads its paths through `summary`, and `execute` applies it.

use std::collections::BTreeSet;
use std::io::ErrorKind;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::{SystemTime, UNIX_EPOCH};

use hf_hub::cache::{
    CachedFileInfo, CachedRepoInfo, CachedRevisionInfo, DeleteCacheStrategy, HFCacheInfo,
};

use crate::core::dto::HFCacheInfoDTO;
use crate::core::error::{FFIResult, HFErrorFFI};

/// The paths and size of a planned deletion. Paths are absolute.
#[derive(Debug, Clone, uniffi::Record)]
pub struct CacheDeletionSummaryDTO {
    pub expected_freed_size: u64,
    pub blobs: Vec<String>,
    pub refs: Vec<String>,
    pub repos: Vec<String>,
    pub snapshots: Vec<String>,
}

/// A planned deletion. Nothing is removed until `execute` is called.
#[derive(Debug, uniffi::Object)]
pub struct CacheDeletionPlanFFI {
    strategy: DeleteCacheStrategy,
}

/// Plan the deletion of revisions from a scanned cache.
#[uniffi::export]
pub fn plan_cache_deletion(
    cache_info: HFCacheInfoDTO,
    commit_hashes: Vec<String>,
) -> Arc<CacheDeletionPlanFFI> {
    let cache_info: HFCacheInfo = (&cache_info).into();
    Arc::new(CacheDeletionPlanFFI {
        strategy: cache_info.delete_revisions(commit_hashes),
    })
}

/// Plan the deletion of the repository folder at `repo_path`, and of no other
/// repository that shares a commit hash with it.
#[uniffi::export]
pub fn plan_repository_deletion(
    cache_info: HFCacheInfoDTO,
    repo_path: String,
) -> Arc<CacheDeletionPlanFFI> {
    let mut cache_info: HFCacheInfo = (&cache_info).into();
    cache_info
        .repos
        .retain(|repo| repo.repo_path == Path::new(&repo_path));
    let commit_hashes: Vec<String> = cache_info
        .repos
        .iter()
        .flat_map(|repo| &repo.revisions)
        .map(|revision| revision.commit_hash.clone())
        .collect();
    let mut strategy = cache_info.delete_revisions(commit_hashes);
    // An interrupted first download leaves a folder without revisions, which
    // `delete_revisions` can't select.
    strategy
        .repos
        .extend(cache_info.repos.into_iter().map(|repo| repo.repo_path));
    Arc::new(CacheDeletionPlanFFI { strategy })
}

#[uniffi::export]
impl CacheDeletionPlanFFI {
    pub fn summary(&self) -> CacheDeletionSummaryDTO {
        CacheDeletionSummaryDTO {
            expected_freed_size: self.strategy.expected_freed_size,
            blobs: paths_to_strings(&self.strategy.blobs),
            refs: paths_to_strings(&self.strategy.refs),
            repos: paths_to_strings(&self.strategy.repos),
            snapshots: paths_to_strings(&self.strategy.snapshots),
        }
    }

    /// Paths that are already gone or can't be removed for lack of permission
    /// are skipped; any other I/O error stops the deletion and is returned.
    /// Returns the planned paths that are not known to be gone.
    pub fn execute(&self) -> FFIResult<Vec<String>> {
        let strategy = &self.strategy;
        strategy.execute().map_err(HFErrorFFI::from)?;
        Ok([
            &strategy.repos,
            &strategy.snapshots,
            &strategy.refs,
            &strategy.blobs,
        ]
        .into_iter()
        .flatten()
        .filter(|path| {
            !matches!(path.symlink_metadata(), Err(error) if error.kind() == ErrorKind::NotFound)
        })
        .map(|path| path.to_string_lossy().into_owned())
        .collect())
    }
}

fn paths_to_strings(paths: &BTreeSet<PathBuf>) -> Vec<String> {
    paths
        .iter()
        .map(|p| p.to_string_lossy().into_owned())
        .collect()
}

// `HFCacheInfoDTO` → `HFCacheInfo` reconstruction. Planning reads the cache
// directory, repositories, revisions, and files, but not `incomplete_files`
// or `warnings`, which are left empty.
impl From<&HFCacheInfoDTO> for HFCacheInfo {
    fn from(dto: &HFCacheInfoDTO) -> Self {
        HFCacheInfo {
            cache_dir: PathBuf::from(&dto.cache_dir),
            repos: dto
                .repos
                .iter()
                .map(|r| CachedRepoInfo {
                    repo_id: r.repo_id.clone(),
                    repo_type: repo_type_to_static(&r.repo_type),
                    repo_path: PathBuf::from(&r.repo_path),
                    revisions: r
                        .revisions
                        .iter()
                        .map(|rev| CachedRevisionInfo {
                            commit_hash: rev.commit_hash.clone(),
                            snapshot_path: PathBuf::from(&rev.snapshot_path),
                            files: rev
                                .files
                                .iter()
                                .map(|f| CachedFileInfo {
                                    file_name: f.file_name.clone(),
                                    file_path: PathBuf::from(&f.file_path),
                                    blob_path: PathBuf::from(&f.blob_path),
                                    size_on_disk: f.size_on_disk,
                                    blob_last_accessed: unix_seconds_to_system_time(
                                        f.blob_last_accessed_secs,
                                    ),
                                    blob_last_modified: unix_seconds_to_system_time(
                                        f.blob_last_modified_secs,
                                    ),
                                })
                                .collect(),
                            size_on_disk: rev.size_on_disk,
                            refs: rev.refs.clone(),
                            last_modified: unix_seconds_to_system_time(rev.last_modified_secs),
                        })
                        .collect(),
                    nb_files: r.nb_files as usize,
                    size_on_disk: r.size_on_disk,
                    last_accessed: unix_seconds_to_system_time(r.last_accessed_secs),
                    last_modified: unix_seconds_to_system_time(r.last_modified_secs),
                })
                .collect(),
            size_on_disk: dto.size_on_disk,
            incomplete_files: Vec::new(),
            warnings: Vec::new(),
        }
    }
}

fn unix_seconds_to_system_time(secs: u64) -> SystemTime {
    UNIX_EPOCH + std::time::Duration::from_secs(secs)
}

/// Map the FFI `repo_type` string to one of the `&'static str` values the
/// Rust crate uses for the `CachedRepoInfo::repo_type` field. The algorithm
/// does not read this field, but it's part of the struct, so something has
/// to fill it.
fn repo_type_to_static(repo_type: &str) -> &'static str {
    match repo_type {
        "model" => "model",
        "dataset" => "dataset",
        "space" => "space",
        "kernel" => "kernel",
        // Unknown / forward-compat values flow through as `"unknown"`. The
        // deletion algorithm doesn't inspect this field, so the loss is
        // harmless.
        _ => "unknown",
    }
}
