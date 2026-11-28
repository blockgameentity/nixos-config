use crate::{Error, Result};
use aes_gcm::aead::{Aead, KeyInit, Payload};
use aes_gcm::{Aes256Gcm, Key, Nonce};
use hmac::{Hmac, Mac};
use rand::{rngs::OsRng, RngCore};
use sha2::Sha256;
use zeroize::Zeroizing;

const FORMAT_VERSION: u8 = 1;
const NONCE_BYTES: usize = 12;
const KEY_BYTES: usize = 32;

/// Keys are separate: losing/rotating one does not silently weaken the other.
pub struct BlobCipher {
    encryption: Zeroizing<[u8; KEY_BYTES]>,
    naming: Zeroizing<[u8; KEY_BYTES]>,
}

impl BlobCipher {
    pub fn new(encryption: [u8; KEY_BYTES], naming: [u8; KEY_BYTES]) -> Result<Self> {
        if encryption == naming {
            return Err(Error::Configuration(
                "encryption and object-naming keys must differ".into(),
            ));
        }
        Ok(Self {
            encryption: Zeroizing::new(encryption),
            naming: Zeroizing::new(naming),
        })
    }

    /// Deterministic opaque name, safe to retry idempotently. HMAC prevents the
    /// provider from using the name as a dictionary of known content hashes.
    pub fn object_name(&self, content_hash: &[u8]) -> Result<String> {
        if content_hash.len() < 16 {
            return Err(Error::Configuration(
                "a full content digest is required".into(),
            ));
        }
        let mut hmac = <Hmac<Sha256> as Mac>::new_from_slice(&*self.naming)
            .map_err(|_| Error::Configuration("invalid object-naming key".into()))?;
        hmac.update(b"desu-tiered-storage/object/v1\0");
        hmac.update(content_hash);
        Ok(format!(
            "objects/{}/{}",
            hex::encode(&content_hash[..2]),
            hex::encode(hmac.finalize().into_bytes())
        ))
    }

    pub fn seal(&self, content_hash: &[u8], plaintext: &[u8]) -> Result<Vec<u8>> {
        let name = self.object_name(content_hash)?;
        let cipher = Aes256Gcm::new(Key::<Aes256Gcm>::from_slice(&*self.encryption));
        let mut nonce = [0u8; NONCE_BYTES];
        OsRng.fill_bytes(&mut nonce);
        let associated = associated_data(&name, content_hash);
        let ciphertext = cipher
            .encrypt(
                Nonce::from_slice(&nonce),
                Payload {
                    msg: plaintext,
                    aad: &associated,
                },
            )
            .map_err(|_| Error::Integrity("AES-GCM encryption failed".into()))?;
        let mut output = Vec::with_capacity(1 + NONCE_BYTES + ciphertext.len());
        output.push(FORMAT_VERSION);
        output.extend_from_slice(&nonce);
        output.extend_from_slice(&ciphertext);
        Ok(output)
    }

    pub fn open(&self, content_hash: &[u8], object: &[u8]) -> Result<Vec<u8>> {
        if object.len() < 1 + NONCE_BYTES + 16 || object[0] != FORMAT_VERSION {
            return Err(Error::Integrity(
                "unsupported or truncated encrypted object".into(),
            ));
        }
        let name = self.object_name(content_hash)?;
        let associated = associated_data(&name, content_hash);
        let cipher = Aes256Gcm::new(Key::<Aes256Gcm>::from_slice(&*self.encryption));
        cipher
            .decrypt(
                Nonce::from_slice(&object[1..13]),
                Payload {
                    msg: &object[13..],
                    aad: &associated,
                },
            )
            .map_err(|_| Error::Integrity("wrong key, object name or corrupted ciphertext".into()))
    }
}

fn associated_data(name: &str, content_hash: &[u8]) -> Vec<u8> {
    let mut associated = Vec::with_capacity(name.len() + content_hash.len() + 20);
    associated.extend_from_slice(b"desu-tiered-storage/v1\0");
    associated.extend_from_slice(name.as_bytes());
    associated.push(0);
    associated.extend_from_slice(content_hash);
    associated
}

#[cfg(test)]
mod tests {
    use super::*;

    fn cipher() -> BlobCipher {
        BlobCipher::new([7; 32], [9; 32]).unwrap()
    }

    #[test]
    fn authenticated_round_trip_and_opaque_name() {
        let hash = [3; 32];
        let cipher = cipher();
        let name = cipher.object_name(&hash).unwrap();
        assert!(!name.contains(&hex::encode(hash)));
        let encrypted = cipher.seal(&hash, b"private bytes").unwrap();
        assert!(!encrypted.windows(13).any(|w| w == b"private bytes"));
        assert_eq!(cipher.open(&hash, &encrypted).unwrap(), b"private bytes");
    }

    #[test]
    fn wrong_key_corruption_and_hash_fail_closed() {
        let hash = [3; 32];
        let cipher = cipher();
        let encrypted = cipher.seal(&hash, b"private bytes").unwrap();
        assert!(cipher.open(&[4; 32], &encrypted).is_err());
        let other = BlobCipher::new([8; 32], [9; 32]).unwrap();
        assert!(other.open(&hash, &encrypted).is_err());
        let mut corrupt = encrypted;
        corrupt[20] ^= 1;
        assert!(cipher.open(&hash, &corrupt).is_err());
    }

    #[test]
    fn duplicate_encryption_has_fresh_nonce() {
        let cipher = cipher();
        assert_ne!(
            cipher.seal(&[3; 32], b"same").unwrap(),
            cipher.seal(&[3; 32], b"same").unwrap()
        );
    }
}
