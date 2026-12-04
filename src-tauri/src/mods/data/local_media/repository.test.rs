use super::*;

const PNG: &str =
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jBf8AAAAASUVORK5CYII=";

#[tokio::test]
async fn captures_keep_separate_files_and_metadata_and_reject_invalid_data() {
    let root = tempfile::tempdir().unwrap();
    let store =
        LocalMediaRepository::create(root.path().join("pictures"), root.path().join("index"))
            .await
            .unwrap();
    let (first, second) = tokio::join!(
        store.screenshot(PNG, "First".into(), Some("123".into())),
        store.screenshot(PNG, "Second".into(), None)
    );
    let (first, second) = (first.unwrap(), second.unwrap());
    assert_ne!(first.media.id, second.media.id);
    assert_eq!(
        store
            .read(&first.media.id)
            .await
            .unwrap()
            .media
            .xbox_title_id
            .as_deref(),
        Some("123")
    );
    assert_eq!(
        std::fs::read(&first.file_path).unwrap(),
        screenshot_bytes(PNG).unwrap()
    );
    assert!(store.screenshot("bad", "Bad".into(), None).await.is_err());
    assert!(store.read("../escape").await.is_err());
    assert_eq!(std::fs::read_dir(&store.directory).unwrap().count(), 2);
    assert_eq!(std::fs::read_dir(&store.index).unwrap().count(), 2);
}

#[tokio::test]
async fn failed_index_commit_cleans_file_and_temporary_outputs() {
    let root = tempfile::tempdir().unwrap();
    let store =
        LocalMediaRepository::create(root.path().join("pictures"), root.path().join("index"))
            .await
            .unwrap();
    // 用同名目录制造元数据提交失败，验证文件回滚。
    let media = LibraryMedia {
        id: "capture-test".into(),
        kind: MediaKind::Screenshot,
        title_name: "Test".into(),
        xbox_title_id: None,
        captured_at: None,
        duration_seconds: None,
        thumbnail_url: None,
        url: None,
        expires_at: None,
    };
    std::fs::create_dir(store.record_path(&media.id).unwrap()).unwrap();
    {
        let pending = store.pending();
        std::fs::write(&pending.0, screenshot_bytes(PNG).unwrap()).unwrap();
        assert!(store.commit(media, "png", &pending).await.is_err());
    }
    assert_eq!(std::fs::read_dir(&store.directory).unwrap().count(), 0);
    assert_eq!(std::fs::read_dir(&store.index).unwrap().count(), 1);
}

#[test]
fn download_identity_is_stable_and_separates_accounts_and_media_kinds() {
    let id = LocalMediaRepository::download_id("one", MediaKind::Screenshot, "same");
    assert_eq!(
        id,
        LocalMediaRepository::download_id("one", MediaKind::Screenshot, "same")
    );
    assert_ne!(
        id,
        LocalMediaRepository::download_id("two", MediaKind::Screenshot, "same")
    );
    assert_ne!(
        id,
        LocalMediaRepository::download_id("one", MediaKind::Clip, "same")
    );
}
