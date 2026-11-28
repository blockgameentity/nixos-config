use crate::{remote::RemoteObjects, Error, Result};
use async_trait::async_trait;
use opendal::{services::Gdrive, Operator};

/// OpenDAL provider adapter. `root` is the dedicated application namespace;
/// no listing, migration or deletion of unrelated Drive content is performed.
pub struct GoogleDriveObjects {
    operator: Operator,
}

impl GoogleDriveObjects {
    pub fn new(
        root: &str,
        client_id: &str,
        client_secret: &str,
        refresh_token: &str,
    ) -> Result<Self> {
        if root.is_empty() || !root.starts_with('/') {
            return Err(Error::Configuration(
                "a dedicated absolute Drive root is required".into(),
            ));
        }
        if [client_id, client_secret, refresh_token]
            .iter()
            .any(|v| v.is_empty())
        {
            return Err(Error::Configuration(
                "Google OAuth credentials must not be empty".into(),
            ));
        }
        let builder = Gdrive::default()
            .root(root)
            .client_id(client_id)
            .client_secret(client_secret)
            .refresh_token(refresh_token);
        let operator =
            Operator::new(builder).map_err(|error| Error::Configuration(error.to_string()))?;
        Ok(Self { operator })
    }
}

#[async_trait]
impl RemoteObjects for GoogleDriveObjects {
    async fn put(&self, object_name: &str, bytes: Vec<u8>) -> Result<()> {
        self.operator
            .write(object_name, bytes)
            .await
            .map_err(|error| Error::Unavailable(format!("Google Drive write failed: {error}")))?;
        Ok(())
    }

    async fn get(&self, object_name: &str) -> Result<Vec<u8>> {
        self.operator
            .read(object_name)
            .await
            .map(|buffer| buffer.to_vec())
            .map_err(|error| Error::Unavailable(format!("Google Drive read failed: {error}")))
    }

    async fn delete(&self, object_name: &str) -> Result<()> {
        self.operator
            .delete(object_name)
            .await
            .map_err(|error| Error::Unavailable(format!("Google Drive delete failed: {error}")))
    }
}
