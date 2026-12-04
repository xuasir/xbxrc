use std::{cell::RefCell, path::PathBuf};
use windows::{
    core::{factory, AgileReference, Error, Interface, HRESULT, HSTRING},
    ApplicationModel::DataTransfer::{DataRequestedEventArgs, DataTransferManager},
    Foundation::TypedEventHandler,
    Storage::{IStorageItem, StorageFile},
    Win32::{
        Foundation::HWND,
        System::WinRT::{RoInitialize, RoUninitialize, RO_INIT_MULTITHREADED},
        UI::Shell::IDataTransferManagerInterop,
    },
};
use windows_collections::IIterable;

thread_local! {
    static REQUEST: RefCell<Option<(DataTransferManager, i64)>> = const { RefCell::new(None) };
}

// 文件解析在后台线程完成，主窗口只负责显示系统分享 UI。
pub async fn prepare(path: PathBuf) -> Result<AgileReference<StorageFile>, String> {
    tokio::task::spawn_blocking(move || {
        unsafe { RoInitialize(RO_INIT_MULTITHREADED) }.map_err(|_| "分享初始化失败")?;
        let result =
            StorageFile::GetFileFromPathAsync(&HSTRING::from(path.to_string_lossy().as_ref()))
                .and_then(|operation| operation.get())
                .and_then(|file| AgileReference::new(&file))
                .map_err(|_| "分享文件读取失败".to_string());
        unsafe { RoUninitialize() };
        result
    })
    .await
    .map_err(|_| "分享文件读取已中断".to_string())?
}

pub fn show(
    window: &tauri::WebviewWindow,
    file: &AgileReference<StorageFile>,
) -> Result<(), String> {
    let hwnd = HWND(window.hwnd().map_err(|_| "分享窗口暂不可用")?.0 as _);
    let interop: IDataTransferManagerInterop =
        factory::<DataTransferManager, IDataTransferManagerInterop>()
            .map_err(|_| "系统分享暂不可用")?;
    let manager: DataTransferManager =
        unsafe { interop.GetForWindow(hwnd) }.map_err(|_| "分享窗口暂不可用")?;
    let title = file
        .resolve()
        .map_err(|_| "分享文件暂不可用")?
        .Name()
        .unwrap_or_else(|_| HSTRING::from("Xbox"));
    let shared_file = file.clone();
    let handler =
        TypedEventHandler::<DataTransferManager, DataRequestedEventArgs>::new(move |_, args| {
            let args = args
                .as_ref()
                .ok_or_else(|| Error::from_hresult(HRESULT(0x80004003_u32 as i32)))?;
            let data = args.Request()?.Data()?;
            data.Properties()?.SetTitle(&title)?;
            // 回调在其所属 COM 线程解析代理，保持系统文件对象的线程合同。
            let item: IStorageItem = shared_file.resolve()?.cast()?;
            let items: IIterable<IStorageItem> = vec![Some(item)].into();
            data.SetStorageItemsReadOnly(&items)
        });
    REQUEST.with(|current| {
        if let Some((previous, token)) = current.borrow_mut().take() {
            let _ = previous.RemoveDataRequested(token);
        }
    });
    let token = manager
        .DataRequested(&handler)
        .map_err(|_| "分享文件准备失败")?;
    if unsafe { interop.ShowShareUIForWindow(hwnd) }.is_err() {
        let _ = manager.RemoveDataRequested(token);
        return Err("分享面板启动失败".into());
    }
    REQUEST.with(|current| *current.borrow_mut() = Some((manager, token)));
    Ok(())
}
