//! Windows DirectComposition + 透明 WebView2 表面宿主与 VBlank 只读时钟采样。

use tauri::{window::Color, WebviewWindow};
use windows::core::Interface;
use windows::Win32::Foundation::{HWND, RECT};
use windows::Win32::Graphics::Direct3D11::{ID3D11Device, ID3D11RenderTargetView, ID3D11Texture2D};
use windows::Win32::Graphics::DirectComposition::{
    DCompositionCreateDevice, IDCompositionDevice, IDCompositionTarget, IDCompositionVisual,
};
use windows::Win32::Graphics::Dxgi::Common::{
    DXGI_ALPHA_MODE_IGNORE, DXGI_FORMAT_B8G8R8A8_UNORM, DXGI_SAMPLE_DESC,
};
use windows::Win32::Graphics::Dxgi::{
    IDXGIDevice, IDXGIFactory2, IDXGISwapChain1, DXGI_FRAME_STATISTICS, DXGI_PRESENT,
    DXGI_SCALING_STRETCH, DXGI_SWAP_CHAIN_DESC1, DXGI_SWAP_CHAIN_FLAG,
    DXGI_SWAP_EFFECT_FLIP_DISCARD, DXGI_USAGE_RENDER_TARGET_OUTPUT,
};
use windows::Win32::UI::WindowsAndMessaging::GetClientRect;

use crate::mods::native_video::types::DisplayClockSnapshot;
use crate::mods::native_video::windows::qpc_to_ms;

const SWAPCHAIN_BUFFER_COUNT: u32 = 3;

pub struct WindowsSurfaceHost {
    window: WebviewWindow,
    hwnd: HWND,
    _dcomp_device: IDCompositionDevice,
    _dcomp_target: IDCompositionTarget,
    _dcomp_visual: IDCompositionVisual,
    swapchain: IDXGISwapChain1,
    rtv: Option<ID3D11RenderTargetView>,
    width: u32,
    height: u32,
    overlay_visible: bool,
    display_clock: DisplayClockSnapshot,
    last_sync_qpc: i64,
    last_sync_count: u32,
}

impl WindowsSurfaceHost {
    pub fn new(window: &WebviewWindow, device: &ID3D11Device) -> Result<Self, String> {
        let hwnd = window
            .hwnd()
            .map_err(|e| format!("failed to query HWND: {e}"))?;
        // 将顶层 WebView2 背景置为全透明，以便透过下层 DirectComposition 视频表面。
        let _ = window.set_background_color(Some(Color(0, 0, 0, 0)));

        let (width, height) = client_rect_size(hwnd);
        unsafe {
            let dxgi_device: IDXGIDevice = device
                .cast()
                .map_err(|e| format!("IDXGIDevice cast failed: {e}"))?;
            let adapter = dxgi_device
                .GetAdapter()
                .map_err(|e| format!("IDXGIDevice::GetAdapter failed: {e}"))?;
            let factory: IDXGIFactory2 = adapter
                .GetParent()
                .map_err(|e| format!("IDXGIAdapter::GetParent(IDXGIFactory2) failed: {e}"))?;

            let desc = DXGI_SWAP_CHAIN_DESC1 {
                Width: width,
                Height: height,
                Format: DXGI_FORMAT_B8G8R8A8_UNORM,
                Stereo: false.into(),
                SampleDesc: DXGI_SAMPLE_DESC {
                    Count: 1,
                    Quality: 0,
                },
                BufferUsage: DXGI_USAGE_RENDER_TARGET_OUTPUT,
                BufferCount: SWAPCHAIN_BUFFER_COUNT,
                Scaling: DXGI_SCALING_STRETCH,
                SwapEffect: DXGI_SWAP_EFFECT_FLIP_DISCARD,
                AlphaMode: DXGI_ALPHA_MODE_IGNORE,
                Flags: 0,
            };
            let swapchain = factory
                .CreateSwapChainForComposition(device, &desc, None)
                .map_err(|e| format!("CreateSwapChainForComposition failed: {e}"))?;

            let dcomp_device: IDCompositionDevice = DCompositionCreateDevice(&dxgi_device)
                .map_err(|e| format!("DCompositionCreateDevice failed: {e}"))?;
            // `topmost = false` 确保视频位于透明 WebView2 下层。
            let dcomp_target = dcomp_device
                .CreateTargetForHwnd(hwnd, false)
                .map_err(|e| format!("CreateTargetForHwnd failed: {e}"))?;
            let dcomp_visual = dcomp_device
                .CreateVisual()
                .map_err(|e| format!("CreateVisual failed: {e}"))?;
            dcomp_visual
                .SetContent(&swapchain)
                .map_err(|e| format!("IDCompositionVisual::SetContent failed: {e}"))?;
            dcomp_target
                .SetRoot(&dcomp_visual)
                .map_err(|e| format!("IDCompositionTarget::SetRoot failed: {e}"))?;
            dcomp_device
                .Commit()
                .map_err(|e| format!("IDCompositionDevice::Commit failed: {e}"))?;

            let rtv = create_backbuffer_rtv(device, &swapchain)?;
            Ok(Self {
                window: window.clone(),
                hwnd,
                _dcomp_device: dcomp_device,
                _dcomp_target: dcomp_target,
                _dcomp_visual: dcomp_visual,
                swapchain,
                rtv: Some(rtv),
                width,
                height,
                overlay_visible: true,
                display_clock: DisplayClockSnapshot {
                    epoch: 1,
                    maximum_hz: 60,
                    ..Default::default()
                },
                last_sync_qpc: 0,
                last_sync_count: 0,
            })
        }
    }

    pub fn ensure_size_and_rtv(
        &mut self,
        device: &ID3D11Device,
    ) -> Result<(ID3D11RenderTargetView, u32, u32), String> {
        let (w, h) = client_rect_size(self.hwnd);
        if w != self.width || h != self.height || self.rtv.is_none() {
            self.rtv = None;
            unsafe {
                self.swapchain
                    .ResizeBuffers(
                        SWAPCHAIN_BUFFER_COUNT,
                        w,
                        h,
                        DXGI_FORMAT_B8G8R8A8_UNORM,
                        DXGI_SWAP_CHAIN_FLAG(0),
                    )
                    .map_err(|e| format!("DXGI ResizeBuffers({w}x{h}) failed: {e}"))?;
                self.rtv = Some(create_backbuffer_rtv(device, &self.swapchain)?);
            }
            self.width = w;
            self.height = h;
            self.display_clock.epoch = self.display_clock.epoch.wrapping_add(1).max(1);
        }
        Ok((self.rtv.clone().unwrap(), self.width, self.height))
    }

    pub fn present_immediate(&mut self) -> Result<f64, String> {
        unsafe {
            let hr = self.swapchain.Present(1, DXGI_PRESENT(0));
            if hr.is_err() {
                return Err(format!("DXGI Present failed: {hr:?}"));
            }
            self.poll_frame_statistics();
            Ok(self.display_clock.sampled_at_ms)
        }
    }

    /// 通过 `GetFrameStatistics` 更新只读 VBlank 刷新时钟快照（零阻塞）。
    unsafe fn poll_frame_statistics(&mut self) {
        let mut stats = DXGI_FRAME_STATISTICS::default();
        if self.swapchain.GetFrameStatistics(&mut stats).is_ok() && stats.SyncQPCTime > 0 {
            let sync_ms = qpc_to_ms(stats.SyncQPCTime);
            if self.last_sync_qpc > 0 && stats.SyncRefreshCount > self.last_sync_count {
                let d_refreshes = (stats.SyncRefreshCount - self.last_sync_count) as f64;
                let d_ms = sync_ms - qpc_to_ms(self.last_sync_qpc);
                let interval = d_ms / d_refreshes;
                if (3.0..=50.0).contains(&interval) {
                    self.display_clock.interval_ms = interval;
                    self.display_clock.sample_count = (self.display_clock.sample_count + 1).min(8);
                    self.display_clock.maximum_hz =
                        (1000.0 / interval).round().clamp(30.0, 480.0) as u32;
                }
            }
            self.last_sync_qpc = stats.SyncQPCTime;
            self.last_sync_count = stats.SyncRefreshCount;
            self.display_clock.sampled_at_ms = sync_ms;
            if self.display_clock.interval_ms > 0.0 {
                self.display_clock.next_display_at_ms = sync_ms + self.display_clock.interval_ms;
            }
        }
    }

    pub fn set_overlay_visible(&mut self, visible: bool) -> Result<bool, String> {
        if self.overlay_visible == visible {
            return Ok(false);
        }
        self.overlay_visible = visible;
        self.display_clock.epoch = self.display_clock.epoch.wrapping_add(1).max(1);
        let _ = self.window.with_webview(move |webview| unsafe {
            let _ = webview.controller().SetIsVisible(visible);
        });
        Ok(true)
    }

    pub fn display_clock_snapshot(&self) -> DisplayClockSnapshot {
        self.display_clock
    }

    pub fn restore_webview(&mut self) {
        self.rtv = None;
        let _ = self.window.set_background_color(None);
        let _ = self.window.with_webview(|webview| unsafe {
            let _ = webview.controller().SetIsVisible(true);
        });
    }
}

fn client_rect_size(hwnd: HWND) -> (u32, u32) {
    let mut rect = RECT::default();
    let ok = unsafe { GetClientRect(hwnd, &mut rect) }.is_ok();
    if !ok {
        return (1280, 720);
    }
    let w = (rect.right - rect.left).max(1) as u32;
    let h = (rect.bottom - rect.top).max(1) as u32;
    (w, h)
}

unsafe fn create_backbuffer_rtv(
    device: &ID3D11Device,
    swapchain: &IDXGISwapChain1,
) -> Result<ID3D11RenderTargetView, String> {
    let backbuffer: ID3D11Texture2D = swapchain
        .GetBuffer(0)
        .map_err(|e| format!("IDXGISwapChain::GetBuffer(0) failed: {e}"))?;
    let mut rtv_opt = None;
    device
        .CreateRenderTargetView(&backbuffer, None, Some(&mut rtv_opt))
        .map_err(|e| format!("CreateRenderTargetView(backbuffer) failed: {e}"))?;
    rtv_opt.ok_or_else(|| "backbuffer RTV is null".to_owned())
}
