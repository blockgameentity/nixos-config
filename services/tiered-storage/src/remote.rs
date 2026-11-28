use crate::{crypto::BlobCipher, Error, Result};
use async_trait::async_trait;

/// Provider-neutral object operations. A put success is never sufficient for
/// eviction: callers must retrieve and authenticate the exact bytes afterward.
#[async_trait]
pub trait RemoteObjects: Send + Sync {
    async fn put(&self, object_name: &str, bytes: Vec<u8>) -> Result<()>;
    async fn get(&self, object_name: &str) -> Result<Vec<u8>>;
    async fn delete(&self, object_name: &str) -> Result<()>;
}

pub struct EncryptedRemote<R> {
    pub objects: R,
    pub cipher: BlobCipher,
}

impl<R: RemoteObjects> EncryptedRemote<R> {
    pub async fn write_verified(&self, content_hash: &[u8], plaintext: &[u8]) -> Result<String> {
        let name = self.cipher.object_name(content_hash)?;
        let encrypted = self.cipher.seal(content_hash, plaintext)?;
        self.objects.put(&name, encrypted).await?;
        let persisted = self.objects.get(&name).await?;
        let decrypted = self.cipher.open(content_hash, &persisted)?;
        if decrypted != plaintext {
            return Err(Error::Integrity(
                "verified plaintext differs from the source".into(),
            ));
        }
        Ok(name)
    }

    pub async fn read(&self, content_hash: &[u8]) -> Result<Vec<u8>> {
        let name = self.cipher.object_name(content_hash)?;
        let encrypted = self.objects.get(&name).await?;
        self.cipher.open(content_hash, &encrypted)
    }
}

#[cfg(any(test, feature = "test-support"))]
pub mod test_support {
    use super::*;
    use std::{collections::HashMap, sync::Mutex};

    #[derive(Default)]
    pub struct MemoryRemote {
        pub objects: Mutex<HashMap<String, Vec<u8>>>,
        pub fail_put: Mutex<bool>,
        pub fail_get: Mutex<bool>,
        pub corrupt_after_put: Mutex<bool>,
    }

    #[async_trait]
    impl RemoteObjects for MemoryRemote {
        async fn put(&self, name: &str, bytes: Vec<u8>) -> Result<()> {
            if *self.fail_put.lock().unwrap() {
                return Err(Error::Unavailable("injected put outage".into()));
            }
            self.objects.lock().unwrap().insert(name.to_owned(), bytes);
            if *self.corrupt_after_put.lock().unwrap() {
                self.objects.lock().unwrap().get_mut(name).unwrap()[0] ^= 1;
            }
            Ok(())
        }
        async fn get(&self, name: &str) -> Result<Vec<u8>> {
            if *self.fail_get.lock().unwrap() {
                return Err(Error::Unavailable("injected get outage".into()));
            }
            self.objects
                .lock()
                .unwrap()
                .get(name)
                .cloned()
                .ok_or_else(|| Error::Unavailable("object missing".into()))
        }
        async fn delete(&self, name: &str) -> Result<()> {
            self.objects.lock().unwrap().remove(name);
            Ok(())
        }
    }
}
