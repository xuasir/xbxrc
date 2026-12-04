use objc2::{rc::Retained, runtime::AnyObject, AnyThread, MainThreadMarker};
use objc2_app_kit::{NSSharingServicePicker, NSWindow};
use objc2_foundation::{NSArray, NSPoint, NSRect, NSRectEdge, NSSize, NSString, NSURL};
use std::{cell::RefCell, path::Path};

thread_local! {
    // 系统异步接收文件；保持 picker 存活至下一次分享，文件保留在本地相册。
    static PICKER: RefCell<Option<Retained<NSSharingServicePicker>>> = const { RefCell::new(None) };
}

pub fn show(window: &tauri::WebviewWindow, path: &Path) -> Result<(), String> {
    let _mtm = MainThreadMarker::new().ok_or("分享需要主线程")?;
    let pointer = window.ns_window().map_err(|_| "分享窗口暂不可用")?;
    // Tauri 原生窗口指针在主线程闭包执行期间保持有效。
    let native = unsafe { &*(pointer as *const NSWindow) };
    let view = native.contentView().ok_or("分享窗口暂不可用")?;
    let url = NSURL::fileURLWithPath(&NSString::from_str(&path.to_string_lossy()));
    let object: &AnyObject = &url;
    let items = NSArray::from_slice(&[object]);
    let picker =
        unsafe { NSSharingServicePicker::initWithItems(NSSharingServicePicker::alloc(), &items) };
    let bounds = view.bounds();
    let anchor = NSRect::new(
        NSPoint::new(bounds.size.width - 64.0, 48.0),
        NSSize::new(1.0, 1.0),
    );
    PICKER.with(|current| {
        if let Some(previous) = current.borrow_mut().take() {
            previous.close();
        }
        picker.showRelativeToRect_ofView_preferredEdge(anchor, &view, NSRectEdge::MinY);
        *current.borrow_mut() = Some(picker);
    });
    Ok(())
}
