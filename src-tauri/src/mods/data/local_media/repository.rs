use crate::mods::data::{DataError, LibraryMedia, MediaKind};
use base64::Engine;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::path::{Path, PathBuf};
use tauri::Manager;

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LocalMedia {
    #[serde(flatten)]
    pub media: LibraryMedia,
    pub file_path: String,
}

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct Record {
    media: LibraryMedia,
    file_name: String,
}

pub struct LocalMediaRepository {
    pub directory: PathBuf,
    index: PathBuf,
}

// 每个媒体一个原子提交的元数据文件，避免并发截图覆盖整个索引。
pub struct PendingFile(pub PathBuf);
impl PendingFile {
    fn keep(mut self) {
        self.0.clear();
    }
}
impl Drop for PendingFile {
    fn drop(&mut self) {
        let _ = std::fs::remove_file(&self.0);
    }
}

impl LocalMediaRepository {
    pub async fn open(app: &tauri::AppHandle) -> Result<Self, DataError> {
        let directory = app
            .path()
            .picture_dir()
            .map_err(|_| "图片目录暂不可用")?
            .join("XBXRC");
        let index = app
            .path()
            .app_data_dir()
            .map_err(|_| "应用目录暂不可用")?
            .join("local-media");
        Self::create(directory, index).await
    }

    async fn create(directory: PathBuf, index: PathBuf) -> Result<Self, DataError> {
        tokio::fs::create_dir_all(&directory)
            .await
            .map_err(|_| "图片目录无法写入")?;
        tokio::fs::create_dir_all(&index)
            .await
            .map_err(|_| "相册索引无法写入")?;
        Ok(Self { directory, index })
    }

    pub fn download_id(account: &str, kind: MediaKind, id: &str) -> String {
        let digest = Sha256::digest(format!("{account}\0{kind:?}\0{id}"));
        format!("xbox-{digest:x}")
    }

    fn record_path(&self, id: &str) -> Result<PathBuf, DataError> {
        if id.is_empty()
            || id.len() > 80
            || !id.bytes().all(|c| c.is_ascii_alphanumeric() || c == b'-')
        {
            return Err("本地媒体标识无效".into());
        }
        Ok(self.index.join(format!("{id}.json")))
    }

    async fn read(&self, id: &str) -> Result<LocalMedia, DataError> {
        let bytes = tokio::fs::read(self.record_path(id)?)
            .await
            .map_err(|_| "本地媒体已移除，请刷新相册")?;
        let record: Record = serde_json::from_slice(&bytes).map_err(|_| "本地媒体索引无效")?;
        if record.media.id != id
            || Path::new(&record.file_name)
                .file_name()
                .and_then(|p| p.to_str())
                != Some(record.file_name.as_str())
        {
            return Err("本地媒体索引无效".into());
        }
        let path = tokio::fs::canonicalize(self.directory.join(&record.file_name))
            .await
            .map_err(|_| "本地媒体文件已移除，请刷新相册")?;
        let directory = tokio::fs::canonicalize(&self.directory)
            .await
            .map_err(|_| "图片目录暂不可用")?;
        if !path.starts_with(directory) || !path.is_file() {
            return Err("本地媒体文件无效".into());
        }
        Ok(LocalMedia {
            media: record.media,
            file_path: path.to_string_lossy().into_owned(),
        })
    }

    pub async fn get(&self, app: &tauri::AppHandle, id: &str) -> Result<LocalMedia, DataError> {
        let item = self.read(id).await?;
        Self::allow(app, &item)?;
        Ok(item)
    }

    fn allow(app: &tauri::AppHandle, item: &LocalMedia) -> Result<(), DataError> {
        app.asset_protocol_scope()
            .allow_file(&item.file_path)
            .map_err(|_| DataError::from("本地媒体读取授权失败"))
    }

    pub async fn list(&self, app: &tauri::AppHandle) -> Result<Vec<LocalMedia>, DataError> {
        let mut entries = tokio::fs::read_dir(&self.index)
            .await
            .map_err(|_| "相册读取失败")?;
        let mut items = Vec::new();
        while let Some(entry) = entries.next_entry().await.map_err(|_| "相册读取失败")? {
            let path = entry.path();
            if path.extension().and_then(|p| p.to_str()) != Some("json") {
                continue;
            }
            if let Some(id) = path.file_stem().and_then(|p| p.to_str()) {
                if let Ok(item) = self.get(app, id).await {
                    items.push(item);
                }
            }
        }
        items.sort_by(|a, b| b.media.captured_at.cmp(&a.media.captured_at));
        Ok(items)
    }

    pub fn pending(&self) -> PendingFile {
        PendingFile(
            self.directory
                .join(format!(".{}.pending", uuid::Uuid::new_v4())),
        )
    }

    pub async fn commit(
        &self,
        mut media: LibraryMedia,
        extension: &str,
        pending: &PendingFile,
    ) -> Result<LocalMedia, DataError> {
        let record_path = self.record_path(&media.id)?;
        if !["png", "jpg", "gif", "webp", "avif", "heic", "mp4"].contains(&extension) {
            return Err("媒体格式暂不可用".into());
        }
        let file_name = format!("{}.{}", media.id, extension);
        let destination = self.directory.join(&file_name);
        media.url = None;
        media.thumbnail_url = None;
        media.expires_at = None;
        let record = Record { media, file_name };
        let temporary = PendingFile(
            self.index
                .join(format!(".{}.pending", uuid::Uuid::new_v4())),
        );
        let bytes = serde_json::to_vec(&record).map_err(|_| "相册索引写入失败")?;
        tokio::fs::write(&temporary.0, bytes)
            .await
            .map_err(|_| "相册索引写入失败")?;
        tokio::fs::rename(&pending.0, &destination)
            .await
            .map_err(|_| "媒体文件保存失败")?;
        let committed_file = PendingFile(destination.clone());
        if tokio::fs::rename(&temporary.0, record_path).await.is_err() {
            let _ = tokio::fs::remove_file(&destination).await;
            return Err("相册索引写入失败".into());
        }
        committed_file.keep();
        self.read(&record.media.id).await
    }

    /// 进程内零 Base64 直写 PNG 截图，供原生渲染管线异步 Staging Readback 直接入库。
    pub async fn save_png_bytes(
        &self,
        bytes: &[u8],
        title: String,
        xbox_title_id: Option<String>,
    ) -> Result<LocalMedia, DataError> {
        validate_png_bytes(bytes)?;
        let pending = self.pending();
        tokio::fs::write(&pending.0, bytes)
            .await
            .map_err(|_| "截图写入失败")?;
        let media = LibraryMedia {
            id: format!("capture-{}", uuid::Uuid::new_v4()),
            kind: MediaKind::Screenshot,
            title_name: title.chars().take(256).collect(),
            xbox_title_id,
            captured_at: Some(chrono::Utc::now().to_rfc3339()),
            duration_seconds: None,
            thumbnail_url: None,
            url: None,
            expires_at: None,
        };
        self.commit(media, "png", &pending).await
    }

    pub async fn screenshot(
        &self,
        png_base64: &str,
        title: String,
        xbox_title_id: Option<String>,
    ) -> Result<LocalMedia, DataError> {
        let bytes = screenshot_bytes(png_base64)?;
        self.save_png_bytes(&bytes, title, xbox_title_id).await
    }
}

fn validate_png_bytes(bytes: &[u8]) -> Result<(), DataError> {
    if bytes.len() > 64 * 1024 * 1024
        || !bytes.starts_with(b"\x89PNG\r\n\x1a\n")
        || bytes.get(12..16) != Some(b"IHDR")
        || bytes.len() < 33
    {
        return Err("截图格式无效".into());
    }
    let width = u32::from_be_bytes(bytes[16..20].try_into().unwrap());
    let height = u32::from_be_bytes(bytes[20..24].try_into().unwrap());
    if width == 0 || height == 0 || width > 16384 || height > 16384 {
        return Err("截图尺寸无效".into());
    }
    Ok(())
}

fn screenshot_bytes(encoded: &str) -> Result<Vec<u8>, DataError> {
    if encoded.len() > 90 * 1024 * 1024 {
        return Err("截图超过保存上限".into());
    }
    let bytes = base64::engine::general_purpose::STANDARD
        .decode(encoded)
        .map_err(|_| "截图数据无效")?;
    validate_png_bytes(&bytes)?;
    Ok(bytes)
}

#[cfg(test)]
#[path = "repository.test.rs"]
mod tests;
