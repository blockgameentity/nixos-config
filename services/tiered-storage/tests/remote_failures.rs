use desu_tiered_storage::crypto::BlobCipher;
use desu_tiered_storage::remote::{test_support::MemoryRemote, EncryptedRemote};

fn remote() -> EncryptedRemote<MemoryRemote> {
    EncryptedRemote {
        objects: MemoryRemote::default(),
        cipher: BlobCipher::new([11; 32], [17; 32]).unwrap(),
    }
}

#[tokio::test]
async fn uploaded_bytes_are_authenticated_before_success() {
    let remote = remote();
    let hash = [4; 32];
    let name = remote.write_verified(&hash, b"private blob").await.unwrap();
    assert_eq!(remote.read(&hash).await.unwrap(), b"private blob");
    assert!(!name.contains("private"));
    let bytes = remote
        .objects
        .objects
        .lock()
        .unwrap()
        .get(&name)
        .unwrap()
        .clone();
    assert_ne!(bytes, b"private blob");
}

#[tokio::test]
async fn corrupted_remote_never_reports_success() {
    let remote = remote();
    let hash = [4; 32];
    let name = remote.cipher.object_name(&hash).unwrap();
    remote
        .objects
        .objects
        .lock()
        .unwrap()
        .insert(name, vec![0; 64]);
    *remote.objects.corrupt_after_put.lock().unwrap() = true;
    assert!(remote.write_verified(&hash, b"private blob").await.is_err());
}

#[tokio::test]
async fn interrupted_upload_and_read_are_retryable_failures() {
    let remote = remote();
    let hash = [4; 32];
    *remote.objects.fail_put.lock().unwrap() = true;
    assert!(remote.write_verified(&hash, b"private blob").await.is_err());
    *remote.objects.fail_put.lock().unwrap() = false;
    remote.write_verified(&hash, b"private blob").await.unwrap();
    *remote.objects.fail_get.lock().unwrap() = true;
    assert!(remote.read(&hash).await.is_err());
    *remote.objects.fail_get.lock().unwrap() = false;
    assert_eq!(remote.read(&hash).await.unwrap(), b"private blob");
}

#[tokio::test]
async fn missing_remote_is_not_empty_or_deleted_file() {
    let remote = remote();
    assert!(remote.read(&[8; 32]).await.is_err());
}
