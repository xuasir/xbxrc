//! macOS 原画实验。一个窗口只有一位消费者，Rust 持有解码会话和二进制入口。
use parking_lot::Mutex;
use serde::Serialize;
use std::ffi::c_void;
use std::sync::Arc;
use tauri::{
    ipc::{Channel, InvokeBody, Request},
    Manager, State, WebviewWindow,
};

#[repr(C)]
#[derive(Clone, Copy, Default, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Present {
    rtp: u32,
    ssrc: u32,
    width: u32,
    height: u32,
    decoded_count: u32,
    replaced_count: u32,
    submit_count: u32,
    status: i32,
    ingress: f64,
    decode_start: f64,
    decoded: f64,
    submitted: f64,
    presented: f64,
    target: f64,
}

extern "C" {
    fn xbx_mac_clock() -> f64;
    fn xbx_mac_open(
        webview: *mut c_void,
        context: *const c_void,
        receipt: extern "C" fn(*const c_void, &Present),
        release: extern "C" fn(*const c_void),
    ) -> *mut c_void;
    fn xbx_mac_frame(
        session: *mut c_void,
        data: *const u8,
        size: usize,
        frame: &Present,
        key: u32,
    ) -> i32;
    fn xbx_mac_close(session: *mut c_void);
}

extern "C" fn receipt(context: *const c_void, event: &Present) {
    // 原生对象保留 context 至最后一个 Metal 回调完成。
    let channel = unsafe { &*context.cast::<Channel<Present>>() };
    let _ = channel.send(*event);
}
extern "C" fn release(context: *const c_void) {
    drop(unsafe { Box::from_raw(context.cast_mut().cast::<Channel<Present>>()) });
}

struct Session(*mut c_void);
// SAFETY: SessionHandle 内部锁串行化 VT 输入与关闭，Metal 和 AppKit 各自使用指定队列。
unsafe impl Send for Session {}
impl Drop for Session {
    fn drop(&mut self) {
        unsafe { xbx_mac_close(self.0) };
    }
}

/// 将全局会话表锁与 VideoToolbox 阻塞解码锁分离，避免阻塞 Tokio worker 与 AppKit 主线程。
struct SessionHandle {
    session: Mutex<Option<Session>>,
}

impl SessionHandle {
    fn new(session: Session) -> Arc<Self> {
        Arc::new(Self {
            session: Mutex::new(Some(session)),
        })
    }

    fn decode(&self, data: &[u8], frame: &Present, key: u32) -> Result<(), String> {
        let guard = self.session.lock();
        let Some(session) = guard.as_ref() else {
            return Err("hybrid session closed".into());
        };
        let status = unsafe { xbx_mac_frame(session.0, data.as_ptr(), data.len(), frame, key) };
        if status == 0 {
            Ok(())
        } else {
            Err(format!("VideoToolbox status {status}"))
        }
    }

    fn close(&self) {
        self.session.lock().take();
    }
}

#[derive(Default)]
pub struct Sessions(Mutex<Option<(u32, Option<Arc<SessionHandle>>)>>);
impl Sessions {
    pub fn reset(&self) {
        let previous = self.0.lock().take();
        if let Some((_, Some(handle))) = previous {
            handle.close();
        }
    }
}

fn require_main(window: &WebviewWindow) -> Result<(), String> {
    if window.label() == "main" {
        Ok(())
    } else {
        Err("hybrid video requires main webview".into())
    }
}

#[tauri::command]
pub fn mac_hybrid_clock(window: WebviewWindow) -> Result<f64, String> {
    require_main(&window)?;
    Ok(unsafe { xbx_mac_clock() })
}

#[tauri::command]
pub async fn mac_hybrid_open(
    window: WebviewWindow,
    epoch: u32,
    events: Channel<Present>,
) -> Result<(), String> {
    require_main(&window)?;
    let app = window.app_handle().clone();
    let previous = app.state::<Sessions>().0.lock().replace((epoch, None));
    if let Some((_, Some(handle))) = previous {
        let _ = tokio::task::spawn_blocking(move || handle.close()).await;
    }
    let (tx, rx) = tokio::sync::oneshot::channel();
    window
        .with_webview(move |web| {
            let state = app.state::<Sessions>();
            let mut active = state.0.lock();
            let result = match active.as_mut() {
                Some((current, slot)) if *current == epoch => {
                    let context = Box::into_raw(Box::new(events)).cast();
                    let pointer = unsafe { xbx_mac_open(web.inner(), context, receipt, release) };
                    if pointer.is_null() {
                        release(context);
                        Err("macOS Metal surface unavailable".to_owned())
                    } else {
                        *slot = Some(SessionHandle::new(Session(pointer)));
                        Ok(())
                    }
                }
                _ => Err("expired hybrid session".to_owned()),
            };
            let _ = tx.send(result);
        })
        .map_err(|e| e.to_string())?;
    rx.await.map_err(|e| e.to_string())?
}

// Worker 先限流，前端按序等待每次调用。32 字节小端头后跟四字节大端长度的 H.264 NAL。
#[tauri::command]
pub async fn mac_hybrid_frame(
    window: WebviewWindow,
    state: State<'_, Sessions>,
    request: Request<'_>,
) -> Result<(), String> {
    require_main(&window)?;
    let InvokeBody::Raw(bytes) = request.body() else {
        return Err("expected binary access unit".into());
    };
    if !(37..=8_388_608).contains(&bytes.len()) {
        return Err("invalid access unit size".into());
    }
    let word = |i: usize| u32::from_le_bytes(bytes[i..i + 4].try_into().unwrap());
    let time = |i: usize| f64::from_le_bytes(bytes[i..i + 8].try_into().unwrap());
    let key = word(12);
    let frame = Present {
        rtp: word(4),
        ssrc: word(8),
        ingress: time(16),
        target: time(24),
        ..Default::default()
    };
    if !frame.ingress.is_finite() || !frame.target.is_finite() || key > 1 {
        return Err("invalid access unit header".into());
    }
    let handle = {
        let active = state.0.lock();
        let Some((epoch, Some(handle))) = active.as_ref() else {
            return Err("hybrid session closed".into());
        };
        if *epoch != word(0) {
            return Err("expired access unit".into());
        }
        Arc::clone(handle)
    };
    let data = bytes[32..].to_vec();
    tokio::task::spawn_blocking(move || handle.decode(&data, &frame, key))
        .await
        .map_err(|e| format!("decode task failed: {e}"))?
}

#[tauri::command]
pub async fn mac_hybrid_close(
    window: WebviewWindow,
    state: State<'_, Sessions>,
    epoch: u32,
) -> Result<(), String> {
    require_main(&window)?;
    let removed = {
        let mut active = state.0.lock();
        if active
            .as_ref()
            .is_some_and(|(current, _)| *current == epoch)
        {
            active.take()
        } else {
            None
        }
    };
    if let Some((_, Some(handle))) = removed {
        let _ = tokio::task::spawn_blocking(move || handle.close()).await;
    }
    Ok(())
}
