use crate::{BlobLocation, Error, Result};
use sqlx::{PgPool, Row};
use time::OffsetDateTime;
use uuid::Uuid;

#[derive(Debug, Clone, Copy, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum State {
    Local,
    Uploading,
    RemoteVerified,
    Evicted,
    DeletePending,
}

impl State {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Local => "local",
            Self::Uploading => "uploading",
            Self::RemoteVerified => "remote_verified",
            Self::Evicted => "evicted",
            Self::DeletePending => "delete_pending",
        }
    }
    fn parse(value: &str) -> Result<Self> {
        match value {
            "local" => Ok(Self::Local),
            "uploading" => Ok(Self::Uploading),
            "remote_verified" => Ok(Self::RemoteVerified),
            "evicted" => Ok(Self::Evicted),
            "delete_pending" => Ok(Self::DeletePending),
            other => Err(Error::Integrity(format!("unknown journal state {other}"))),
        }
    }
}

#[derive(Debug, Clone)]
pub struct Job {
    pub id: Uuid,
    pub blob_id: String,
    pub state: State,
    pub content_hash: Vec<u8>,
    pub remote_id: Option<String>,
    pub attempts: u32,
    pub lease_owner: Option<String>,
    pub lease_until: Option<OffsetDateTime>,
}

/// PostgreSQL is the authoritative state machine. Transitions and reference
/// checks share a transaction; no filesystem timestamp acts as proof of upload.
#[derive(Clone)]
pub struct Journal {
    pool: PgPool,
}

impl Journal {
    pub fn new(pool: PgPool) -> Self {
        Self { pool }
    }

    pub async fn migrate(&self) -> Result<()> {
        sqlx::query(r#"
            CREATE TABLE IF NOT EXISTS tiered_blob_jobs (
                id UUID PRIMARY KEY,
                blob_id TEXT NOT NULL,
                state TEXT NOT NULL CHECK (state IN ('local','uploading','remote_verified','evicted','delete_pending')),
                content_hash BYTEA NOT NULL,
                logical_bytes BIGINT NOT NULL CHECK (logical_bytes >= 0),
                local_path TEXT,
                remote_id TEXT,
                attempts INTEGER NOT NULL DEFAULT 0 CHECK (attempts >= 0),
                lease_owner TEXT,
                lease_until TIMESTAMPTZ,
                last_error TEXT,
                created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
                updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
            )
        "#).execute(&self.pool).await?;
        sqlx::query("CREATE UNIQUE INDEX IF NOT EXISTS one_live_tier_job ON tiered_blob_jobs (blob_id) WHERE state <> 'evicted'")
            .execute(&self.pool).await?;
        Ok(())
    }

    /// The reference-count callback belongs to OxiCloud's integration. A job
    /// cannot be created for an unreferenced blob, and deletion can mark the
    /// same row `delete_pending` transactionally instead of racing eviction.
    pub async fn enqueue(&self, location: &BlobLocation, hash: &[u8]) -> Result<Uuid> {
        if hash.len() != 32 || location.logical_bytes > i64::MAX as u64 {
            return Err(Error::Configuration("invalid blob identity or size".into()));
        }
        let path = location
            .local_path
            .as_ref()
            .ok_or_else(|| Error::Conflict("cannot migrate remote-only blob".into()))?;
        let id = Uuid::new_v4();
        sqlx::query(
            r#"
            INSERT INTO tiered_blob_jobs
                (id, blob_id, state, content_hash, logical_bytes, local_path, remote_id)
            VALUES ($1, $2, 'uploading', $3, $4, $5, NULL)
        "#,
        )
        .bind(id)
        .bind(&location.blob_id)
        .bind(hash)
        .bind(location.logical_bytes as i64)
        .bind(path.to_string_lossy().as_ref())
        .execute(&self.pool)
        .await?;
        Ok(id)
    }

    pub async fn lease_next(
        &self,
        worker: &str,
        now: OffsetDateTime,
        lease: time::Duration,
    ) -> Result<Option<Job>> {
        let mut tx = self.pool.begin().await?;
        let row = sqlx::query(
            r#"
            SELECT id FROM tiered_blob_jobs
            WHERE state IN ('uploading','remote_verified')
              AND (lease_until IS NULL OR lease_until < $1)
            ORDER BY created_at
            FOR UPDATE SKIP LOCKED LIMIT 1
        "#,
        )
        .bind(now)
        .fetch_optional(&mut *tx)
        .await?;
        let Some(row) = row else {
            return Ok(None);
        };
        let id: Uuid = row.try_get("id")?;
        let until = now + lease;
        let row = sqlx::query(r#"
            UPDATE tiered_blob_jobs
            SET lease_owner = $2, lease_until = $3, attempts = attempts + 1,
                updated_at = now(), last_error = NULL
            WHERE id = $1
            RETURNING id, blob_id, state, content_hash, remote_id, attempts, lease_owner, lease_until
        "#).bind(id).bind(worker).bind(until).fetch_one(&mut *tx).await?;
        tx.commit().await?;
        Ok(Some(job(row)?))
    }

    pub async fn mark_remote_verified(&self, job: &Job, remote_id: &str) -> Result<()> {
        let changed = sqlx::query(
            r#"
            UPDATE tiered_blob_jobs SET state = 'remote_verified', remote_id = $2,
                updated_at = now()
            WHERE id = $1 AND state = 'uploading' AND lease_owner = $3
        "#,
        )
        .bind(job.id)
        .bind(remote_id)
        .bind(&job.lease_owner)
        .execute(&self.pool)
        .await?;
        if changed.rows_affected() != 1 {
            return Err(Error::Conflict("lost migration lease".into()));
        }
        Ok(())
    }

    pub async fn mark_evicted(&self, job: &Job) -> Result<()> {
        if job.state != State::RemoteVerified || job.remote_id.is_none() {
            return Err(Error::Conflict(
                "refusing local eviction without a durable verified remote ID".into(),
            ));
        }
        let changed = sqlx::query(
            r#"
            UPDATE tiered_blob_jobs SET state = 'evicted', local_path = NULL,
                lease_owner = NULL, lease_until = NULL, updated_at = now()
            WHERE id = $1 AND state = 'remote_verified' AND remote_id = $2 AND lease_owner = $3
        "#,
        )
        .bind(job.id)
        .bind(&job.remote_id)
        .bind(&job.lease_owner)
        .execute(&self.pool)
        .await?;
        if changed.rows_affected() != 1 {
            return Err(Error::Conflict(
                "local eviction was cancelled or lease expired".into(),
            ));
        }
        Ok(())
    }

    pub async fn fail(&self, job: &Job, error: &str) -> Result<()> {
        sqlx::query(
            r#"
            UPDATE tiered_blob_jobs SET lease_owner = NULL, lease_until = NULL,
                last_error = $2, updated_at = now() WHERE id = $1
        "#,
        )
        .bind(job.id)
        .bind(error)
        .execute(&self.pool)
        .await?;
        Ok(())
    }

    pub async fn get(&self, id: Uuid) -> Result<Job> {
        let row = sqlx::query(r#"SELECT id, blob_id, state, content_hash, remote_id, attempts, lease_owner, lease_until FROM tiered_blob_jobs WHERE id = $1"#)
            .bind(id).fetch_one(&self.pool).await?;
        job(row)
    }
}

fn job(row: sqlx::postgres::PgRow) -> Result<Job> {
    Ok(Job {
        id: row.try_get("id")?,
        blob_id: row.try_get("blob_id")?,
        state: State::parse(row.try_get("state")?)?,
        content_hash: row.try_get("content_hash")?,
        remote_id: row.try_get("remote_id")?,
        attempts: row.try_get::<i32, _>("attempts")? as u32,
        lease_owner: row.try_get("lease_owner")?,
        lease_until: row.try_get("lease_until")?,
    })
}
