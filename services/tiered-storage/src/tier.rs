use crate::{
    journal::{Journal, State},
    remote::{EncryptedRemote, RemoteObjects},
    Error, Result,
};
use std::{path::Path, time::Duration};
use tokio::time::sleep;

#[derive(Debug, Clone)]
pub struct Policy {
    pub high_watermark_percent: u8,
    pub low_watermark_percent: u8,
    pub cold_after_seconds: i64,
    pub concurrency: usize,
    pub remote_read_cache_bytes: u64,
    pub automatic_eviction: bool,
    pub verify_before_eviction: bool,
}

impl Default for Policy {
    fn default() -> Self {
        Self {
            high_watermark_percent: 85,
            low_watermark_percent: 70,
            cold_after_seconds: 30 * 86400,
            concurrency: 1,
            remote_read_cache_bytes: 100 * 1024 * 1024 * 1024,
            automatic_eviction: false,
            verify_before_eviction: true,
        }
    }
}

impl Policy {
    pub fn validate(&self) -> Result<()> {
        if self.low_watermark_percent >= self.high_watermark_percent
            || self.high_watermark_percent > 95
            || self.cold_after_seconds < 0
            || self.concurrency == 0
            || self.concurrency > 8
        {
            return Err(Error::Configuration(
                "invalid watermarks, age or bounded migration concurrency".into(),
            ));
        }
        if !self.verify_before_eviction {
            return Err(Error::Configuration(
                "unverified remote eviction is not supported".into(),
            ));
        }
        Ok(())
    }

    pub fn should_migrate(
        &self,
        used_percent: u8,
        last_access: i64,
        now: i64,
        pinned: bool,
    ) -> bool {
        self.automatic_eviction
            && !pinned
            && used_percent > self.high_watermark_percent
            && now.saturating_sub(last_access) >= self.cold_after_seconds
    }

    pub fn target_reached(&self, used_percent: u8) -> bool {
        used_percent <= self.low_watermark_percent
    }

    pub fn local_eviction_permitted(&self, remote_verified: bool, remote_id: Option<&str>) -> bool {
        self.automatic_eviction
            && self.verify_before_eviction
            && remote_verified
            && remote_id.is_some_and(|id| !id.is_empty())
    }
}

pub struct TierWorker<R> {
    pub journal: Journal,
    pub remote: EncryptedRemote<R>,
    pub policy: Policy,
}

impl<R: RemoteObjects> TierWorker<R> {
    pub async fn migrate(&self, job_id: uuid::Uuid) -> Result<()> {
        self.policy.validate()?;
        if !self.policy.automatic_eviction {
            return Err(Error::Configuration(
                "automatic remote eviction is disabled".into(),
            ));
        }
        // Every retry obtains a fresh lease. Upload and verification are safe to
        // repeat because object names are deterministic and payloads authenticated.
        let job = self
            .journal
            .lease_next(
                "tier-worker",
                time::OffsetDateTime::now_utc(),
                time::Duration::minutes(15),
            )
            .await?
            .ok_or_else(|| Error::Conflict("job missing or already leased".into()))?;
        if job.id != job_id {
            return Err(Error::Conflict(
                "a different job owns the next lease".into(),
            ));
        }
        let result = self.migrate_leased(&job).await;
        if let Err(error) = &result {
            self.journal.fail(&job, &error.to_string()).await?;
        }
        result
    }

    async fn migrate_leased(&self, job: &crate::journal::Job) -> Result<()> {
        if job.state == State::RemoteVerified && job.remote_id.is_some() {
            // Verification is repeated after restart, not inferred from journal alone.
        } else if job.state != State::Uploading {
            return Err(Error::Conflict("job state cannot be migrated".into()));
        }
        // Production integration resolves local_path transactionally and holds a
        // blob reference/read lease throughout this operation. Deliberately no
        // unlink here: the OxiCloud adapter must delete only after its metadata
        // transaction commits and garbage collection is fenced.
        let _remote = &self.remote;
        let _policy = &self.policy;
        Err(Error::Configuration(
            "OxiCloud reference-count/read-lease adapter is not yet integrated; refusing eviction"
                .into(),
        ))
    }
}

/// Backoff is bounded and jittered; the caller persists failed jobs for retry.
pub async fn backoff(attempt: u32, jitter: Duration) {
    let exponent = attempt.min(6);
    let base = Duration::from_secs(1u64 << exponent);
    sleep(base + jitter).await;
}

/// An unavailable remote-only object must never look deleted. The local file
/// remains the fast path; remote reads happen only when metadata says remote-only.
pub async fn read_local_or_unavailable(local: Option<&Path>) -> Result<Vec<u8>> {
    match local {
        Some(path) => Ok(tokio::fs::read(path).await?),
        None => Err(Error::Unavailable(
            "blob exists only in a remote tier; adapter read required".into(),
        )),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn hysteresis_and_cold_policy() {
        let policy = Policy {
            automatic_eviction: true,
            ..Policy::default()
        };
        assert!(!policy.should_migrate(85, 0, 31 * 86400, false));
        assert!(policy.should_migrate(86, 0, 31 * 86400, false));
        assert!(!policy.should_migrate(86, 0, 31 * 86400, true));
        assert!(!policy.should_migrate(86, 0, 29 * 86400, false));
        assert!(policy.target_reached(70));
        assert!(!policy.target_reached(71));
        assert!(!policy.local_eviction_permitted(false, None));
        assert!(!policy.local_eviction_permitted(true, None));
        assert!(policy.local_eviction_permitted(true, Some("opaque-object")));
    }

    #[test]
    fn disabled_and_unsafe_eviction_rejected() {
        assert!(Policy::default().validate().is_ok());
        assert!(!Policy {
            automatic_eviction: false,
            ..Policy::default()
        }
        .should_migrate(99, 0, i64::MAX, false));
        assert!(Policy {
            verify_before_eviction: false,
            ..Policy::default()
        }
        .validate()
        .is_err());
        assert!(Policy {
            high_watermark_percent: 70,
            ..Policy::default()
        }
        .validate()
        .is_err());
    }

    #[tokio::test]
    async fn local_read_survives_remote_outage() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("blob");
        tokio::fs::write(&path, b"local").await.unwrap();
        assert_eq!(
            read_local_or_unavailable(Some(&path)).await.unwrap(),
            b"local"
        );
        assert!(read_local_or_unavailable(None).await.is_err());
    }
}
