//! Experimental storage-tiering primitives. This is NOT yet an OxiCloud backend.
//! No local object is evicted until remote verification and a durable journal
//! transition both succeed. The production adapter must share OxiCloud's
//! transaction/reference-count boundary before this module can be enabled.
pub mod crypto;
#[cfg(feature = "gdrive")]
pub mod gdrive;
pub mod journal;
pub mod remote;
pub mod tier;

use std::path::PathBuf;
use thiserror::Error;

#[derive(Debug, Error)]
pub enum Error {
    #[error("storage object unavailable: {0}")]
    Unavailable(String),
    #[error("storage integrity failure: {0}")]
    Integrity(String),
    #[error("storage state conflict: {0}")]
    Conflict(String),
    #[error("storage configuration failure: {0}")]
    Configuration(String),
    #[error("storage I/O failure: {0}")]
    Io(#[from] std::io::Error),
    #[error("storage serialization failure: {0}")]
    Serialization(#[from] serde_json::Error),
    #[error("storage database failure: {0}")]
    Database(#[from] sqlx::Error),
}

pub type Result<T> = std::result::Result<T, Error>;

/// Opaque, integrity-protected location metadata. The plaintext content hash
/// remains in OxiCloud's private database and is never sent to the provider.
#[derive(Debug, Clone, serde::Serialize, serde::Deserialize, PartialEq, Eq)]
pub struct BlobLocation {
    pub blob_id: String,
    pub logical_bytes: u64,
    pub local_path: Option<PathBuf>,
    pub remote_id: Option<String>,
    pub pinned: bool,
    pub last_access_unix: i64,
}

impl BlobLocation {
    pub fn local_only(blob_id: String, path: PathBuf, logical_bytes: u64) -> Self {
        Self {
            blob_id,
            logical_bytes,
            local_path: Some(path),
            remote_id: None,
            pinned: false,
            last_access_unix: 0,
        }
    }
}
