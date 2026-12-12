use super::DataService;
use crate::mods::data::{
    local_media::{share_file, LocalMedia, LocalMediaRepository},
    DataError, DataMediaSaveResult, DataProvider, MediaKind,
};
use std::path::PathBuf;
use tauri_plugin_opener::OpenerExt;

impl DataService {
    pub(super) async fn local_media_list(&self) -> Result<Vec<LocalMedia>, DataError> {
        LocalMediaRepository::open(&self.app_handle)
            .await?
            .list(&self.app_handle)
            .await
    }

    /// 进程内零 Base64 PNG 截图直写入库，供原生视频异步截图调用。
    pub async fn save_local_screenshot_bytes(
        &self,
        png_bytes: &[u8],
        title: String,
        title_id: Option<String>,
    ) -> Result<LocalMedia, DataError> {
        let store = LocalMediaRepository::open(&self.app_handle).await?;
        let item = store.save_png_bytes(png_bytes, title, title_id).await?;
        store.get(&self.app_handle, &item.media.id).await
    }

    pub(super) async fn local_screenshot(
        &self,
        png: String,
        title: String,
        title_id: Option<String>,
    ) -> Result<LocalMedia, DataError> {
        let store = LocalMediaRepository::open(&self.app_handle).await?;
        let item = store.screenshot(&png, title, title_id).await?;
        store.get(&self.app_handle, &item.media.id).await
    }

    pub(super) async fn local_download(
        &self,
        kind: MediaKind,
        id: String,
        continuation: Option<String>,
    ) -> Result<LocalMedia, DataError> {
        // 下载入库串行化，重复操作共用已保存文件。
        let _guard = self.local_media_mutation.lock().await;
        let resolved = self.resolve_media(kind, id.clone(), continuation).await?;
        let local_id = LocalMediaRepository::download_id(&resolved.account_id, kind, &id);
        let store = LocalMediaRepository::open(&self.app_handle).await?;
        if let Ok(item) = store.get(&self.app_handle, &local_id).await {
            return Ok(item);
        }
        let mut media = resolved.data;
        media.id = local_id;
        let pending = store.pending();
        let extension =
            crate::mods::data::services::media_save::download_to(&media, &pending.0).await?;
        let item = store.commit(media, extension, &pending).await?;
        store.get(&self.app_handle, &item.media.id).await
    }

    pub(super) async fn local_export(&self, id: String) -> Result<DataMediaSaveResult, DataError> {
        let store = LocalMediaRepository::open(&self.app_handle).await?;
        let item = store.get(&self.app_handle, &id).await?;
        let source = PathBuf::from(item.file_path);
        let suggested = source
            .file_name()
            .ok_or("媒体文件名无效")?
            .to_string_lossy()
            .into_owned();
        let destination = rfd::AsyncFileDialog::new()
            .set_file_name(&suggested)
            .save_file()
            .await;
        let Some(destination) = destination else {
            return Ok(DataMediaSaveResult {
                saved: false,
                canceled: true,
            });
        };
        let destination = destination.path();
        if tokio::fs::canonicalize(destination).await.ok()
            == tokio::fs::canonicalize(&source).await.ok()
        {
            return Ok(DataMediaSaveResult {
                saved: true,
                canceled: false,
            });
        }
        let temporary = crate::mods::data::local_media::PendingFile(
            destination.with_file_name(format!(".{}.pending", uuid::Uuid::new_v4())),
        );
        tokio::fs::copy(&source, &temporary.0)
            .await
            .map_err(|_| "媒体导出失败，请检查保存目录")?;
        tokio::fs::rename(&temporary.0, destination)
            .await
            .map_err(|_| "媒体导出失败，请检查保存目录")?;
        Ok(DataMediaSaveResult {
            saved: true,
            canceled: false,
        })
    }

    pub(super) async fn local_share(
        &self,
        kind: MediaKind,
        id: String,
        local: bool,
        continuation: Option<String>,
    ) -> Result<(), DataError> {
        let item = if local {
            LocalMediaRepository::open(&self.app_handle)
                .await?
                .get(&self.app_handle, &id)
                .await?
        } else {
            self.local_download(kind, id, continuation).await?
        };
        share_file(&self.app_handle, PathBuf::from(item.file_path)).await
    }

    pub(super) async fn local_open_directory(&self) -> Result<(), DataError> {
        let store = LocalMediaRepository::open(&self.app_handle).await?;
        self.app_handle
            .opener()
            .open_path(store.directory.to_string_lossy(), None::<&str>)
            .map_err(|_| DataError::from("相册目录打开失败"))
    }
}
