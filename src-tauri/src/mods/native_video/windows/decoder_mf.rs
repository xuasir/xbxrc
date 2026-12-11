//! Windows 零 FFmpeg 系统硬解：Media Foundation H.264 MFT + IMFDXGIDeviceManager + AVLowLatencyMode。
//!
//! 接收 4 字节大端长度前缀 H.264 访问单元，转 Annex-B 送入 MFT，零拷贝输出 NV12 `ID3D11Texture2D` 与数组切片索引。

use std::ffi::c_void;
use std::sync::OnceLock;
use windows::core::Interface;
use windows::Win32::Graphics::Direct3D11::{ID3D11Device, ID3D11Texture2D};
use windows::Win32::Media::MediaFoundation::{
    CLSID_MSH264DecoderMFT, CODECAPI_AVLowLatencyMode, IMFDXGIBuffer, IMFDXGIDeviceManager,
    IMFTransform, MFCreateDXGIDeviceManager, MFCreateMediaType, MFCreateMemoryBuffer,
    MFCreateSample, MFMediaType_Video, MFStartup, MFVideoFormat_H264, MFVideoFormat_NV12,
    MFSTARTUP_NOSOCKET, MFT_MESSAGE_COMMAND_FLUSH, MFT_MESSAGE_NOTIFY_BEGIN_STREAMING,
    MFT_MESSAGE_NOTIFY_START_OF_STREAM, MFT_MESSAGE_SET_D3D_MANAGER, MFT_OUTPUT_DATA_BUFFER,
    MF_E_TRANSFORM_NEED_MORE_INPUT, MF_E_TRANSFORM_STREAM_CHANGE, MF_MT_FRAME_SIZE,
    MF_MT_MAJOR_TYPE, MF_MT_SUBTYPE, MF_MT_VIDEO_NOMINAL_RANGE, MF_MT_YUV_MATRIX, MF_VERSION,
};
use windows::Win32::System::Com::{
    CoCreateInstance, CoInitializeEx, CLSCTX_INPROC_SERVER, COINIT_MULTITHREADED,
};

static MF_INIT: OnceLock<Result<(), String>> = OnceLock::new();

fn ensure_mf_started() -> Result<(), String> {
    MF_INIT
        .get_or_init(|| unsafe {
            let _ = CoInitializeEx(None, COINIT_MULTITHREADED);
            MFStartup(MF_VERSION, MFSTARTUP_NOSOCKET).map_err(|e| format!("MFStartup failed: {e}"))
        })
        .clone()
}

/// 解码后零拷贝 NV12 GPU 纹理及其色彩空间元数据。
#[derive(Clone)]
pub struct DecodedD3d11Frame {
    pub texture: ID3D11Texture2D,
    pub subresource_index: u32,
    pub width: u32,
    pub height: u32,
    pub full_range: bool,
    pub bt601: bool,
}

pub struct MfH264Decoder {
    mft: IMFTransform,
    _dxgi_manager: IMFDXGIDeviceManager,
    width: u32,
    height: u32,
    full_range: bool,
    bt601: bool,
    streaming_started: bool,
}

impl MfH264Decoder {
    pub fn new(device: &ID3D11Device) -> Result<Self, String> {
        ensure_mf_started()?;
        unsafe {
            let mut reset_token = 0u32;
            let mut manager_opt = None;
            MFCreateDXGIDeviceManager(&mut reset_token, &mut manager_opt)
                .map_err(|e| format!("MFCreateDXGIDeviceManager failed: {e}"))?;
            let dxgi_manager =
                manager_opt.ok_or_else(|| "MFCreateDXGIDeviceManager returned null".to_owned())?;
            dxgi_manager
                .ResetDevice(device, reset_token)
                .map_err(|e| format!("IMFDXGIDeviceManager::ResetDevice failed: {e}"))?;

            let mft: IMFTransform =
                CoCreateInstance(&CLSID_MSH264DecoderMFT, None, CLSCTX_INPROC_SERVER)
                    .map_err(|e| format!("CoCreateInstance(MSH264DecoderMFT) failed: {e}"))?;

            // 开启低延迟吐帧模式：无 B 帧串流要求 1 帧进、1 帧出。
            if let Ok(attrs) = mft.GetAttributes() {
                let _ = attrs.SetUINT32(&CODECAPI_AVLowLatencyMode, 1);
            }

            let manager_unknown: windows::core::IUnknown = dxgi_manager
                .cast()
                .map_err(|e| format!("dxgi manager cast IUnknown failed: {e}"))?;
            mft.ProcessMessage(
                MFT_MESSAGE_SET_D3D_MANAGER,
                manager_unknown.as_raw() as usize,
            )
            .map_err(|e| format!("MFT_MESSAGE_SET_D3D_MANAGER failed: {e}"))?;

            let input_type = MFCreateMediaType().map_err(|e| e.to_string())?;
            input_type
                .SetGUID(&MF_MT_MAJOR_TYPE, &MFMediaType_Video)
                .map_err(|e| e.to_string())?;
            input_type
                .SetGUID(&MF_MT_SUBTYPE, &MFVideoFormat_H264)
                .map_err(|e| e.to_string())?;
            mft.SetInputType(0, &input_type, 0)
                .map_err(|e| format!("MFT SetInputType(H264) failed: {e}"))?;

            let mut decoder = Self {
                mft,
                _dxgi_manager: dxgi_manager,
                width: 0,
                height: 0,
                full_range: false,
                bt601: false,
                streaming_started: false,
            };
            decoder.select_nv12_output_type()?;
            Ok(decoder)
        }
    }

    /// 将 4 字节大端长度前缀 NAL（AVCC）转为 Media Foundation 期望的 Annex-B 起始码流。
    fn avcc_to_annexb(avcc: &[u8]) -> Result<Vec<u8>, String> {
        let mut out = Vec::with_capacity(avcc.len() + 16);
        let mut offset = 0usize;
        while offset < avcc.len() {
            if avcc.len() - offset < 5 {
                return Err("truncated H.264 NAL unit".to_owned());
            }
            let len = u32::from_be_bytes(avcc[offset..offset + 4].try_into().unwrap()) as usize;
            offset += 4;
            if len == 0 || len > avcc.len() - offset {
                return Err("invalid H.264 NAL length".to_owned());
            }
            out.extend_from_slice(&[0, 0, 0, 1]);
            out.extend_from_slice(&avcc[offset..offset + len]);
            offset += len;
        }
        Ok(out)
    }

    unsafe fn select_nv12_output_type(&mut self) -> Result<(), String> {
        let mut idx = 0u32;
        loop {
            let media_type = self
                .mft
                .GetOutputAvailableType(0, idx)
                .map_err(|e| format!("MFT GetOutputAvailableType({idx}) failed: {e}"))?;
            let subtype = media_type.GetGUID(&MF_MT_SUBTYPE).ok();
            if subtype == Some(MFVideoFormat_NV12) {
                if let Ok(packed) = media_type.GetUINT64(&MF_MT_FRAME_SIZE) {
                    self.width = (packed >> 32) as u32;
                    self.height = (packed & 0xFFFF_FFFF) as u32;
                }
                // MFVideoTransferMatrix_BT601 == 2; MFNominalRange_0_255 == 1
                self.bt601 = media_type.GetUINT32(&MF_MT_YUV_MATRIX).ok() == Some(2);
                self.full_range = media_type.GetUINT32(&MF_MT_VIDEO_NOMINAL_RANGE).ok() == Some(1);
                self.mft
                    .SetOutputType(0, &media_type, 0)
                    .map_err(|e| format!("MFT SetOutputType(NV12) failed: {e}"))?;
                return Ok(());
            }
            idx += 1;
        }
    }

    pub fn flush(&mut self) {
        unsafe {
            let _ = self.mft.ProcessMessage(MFT_MESSAGE_COMMAND_FLUSH, 0);
        }
    }

    /// 送入一帧 H.264 访问单元并尝试取回最新硬解 NV12 纹理（零拷贝）。
    pub fn decode_access_unit(&mut self, avcc: &[u8]) -> Result<Option<DecodedD3d11Frame>, String> {
        let annexb = Self::avcc_to_annexb(avcc)?;
        unsafe {
            if !self.streaming_started {
                let _ = self
                    .mft
                    .ProcessMessage(MFT_MESSAGE_NOTIFY_BEGIN_STREAMING, 0);
                let _ = self
                    .mft
                    .ProcessMessage(MFT_MESSAGE_NOTIFY_START_OF_STREAM, 0);
                self.streaming_started = true;
            }

            let buffer = MFCreateMemoryBuffer(annexb.len() as u32)
                .map_err(|e| format!("MFCreateMemoryBuffer failed: {e}"))?;
            let mut dst_ptr = std::ptr::null_mut();
            buffer
                .Lock(&mut dst_ptr, None, None)
                .map_err(|e| format!("IMFMediaBuffer::Lock failed: {e}"))?;
            std::ptr::copy_nonoverlapping(annexb.as_ptr(), dst_ptr, annexb.len());
            buffer
                .Unlock()
                .map_err(|e| format!("IMFMediaBuffer::Unlock failed: {e}"))?;
            buffer
                .SetCurrentLength(annexb.len() as u32)
                .map_err(|e| format!("SetCurrentLength failed: {e}"))?;

            let sample = MFCreateSample().map_err(|e| format!("MFCreateSample failed: {e}"))?;
            sample
                .AddBuffer(&buffer)
                .map_err(|e| format!("IMFSample::AddBuffer failed: {e}"))?;

            self.mft
                .ProcessInput(0, &sample, 0)
                .map_err(|e| format!("MFT ProcessInput failed: {e}"))?;

            self.drain_output()
        }
    }

    unsafe fn drain_output(&mut self) -> Result<Option<DecodedD3d11Frame>, String> {
        let mut latest = None;
        for _ in 0..4 {
            let mut out_buf = MFT_OUTPUT_DATA_BUFFER {
                dwStreamID: 0,
                pSample: std::mem::ManuallyDrop::new(None),
                dwStatus: 0,
                pEvents: std::mem::ManuallyDrop::new(None),
            };
            let mut status = 0u32;
            let hr = self
                .mft
                .ProcessOutput(0, std::slice::from_mut(&mut out_buf), &mut status);
            let sample = std::mem::ManuallyDrop::into_inner(out_buf.pSample);
            let _events = std::mem::ManuallyDrop::into_inner(out_buf.pEvents);

            match hr {
                Ok(()) => {
                    if let Some(sample) = sample {
                        let media_buf = sample
                            .GetBufferByIndex(0)
                            .map_err(|e| format!("GetBufferByIndex failed: {e}"))?;
                        let dxgi_buf: IMFDXGIBuffer = media_buf
                            .cast()
                            .map_err(|e| format!("MF output is not DXGI GPU texture: {e}"))?;
                        let mut raw_tex: *mut c_void = std::ptr::null_mut();
                        dxgi_buf
                            .GetResource(&ID3D11Texture2D::IID, &mut raw_tex)
                            .map_err(|e| format!("IMFDXGIBuffer::GetResource failed: {e}"))?;
                        let texture = ID3D11Texture2D::from_raw(raw_tex);
                        let subresource_index = dxgi_buf.GetSubresourceIndex().unwrap_or(0);
                        let mut desc = Default::default();
                        texture.GetDesc(&mut desc);
                        let width = if self.width > 0 {
                            self.width
                        } else {
                            desc.Width
                        };
                        let height = if self.height > 0 {
                            self.height
                        } else {
                            desc.Height
                        };
                        latest = Some(DecodedD3d11Frame {
                            texture,
                            subresource_index,
                            width,
                            height,
                            full_range: self.full_range,
                            bt601: self.bt601,
                        });
                    }
                }
                Err(err) if err.code() == MF_E_TRANSFORM_STREAM_CHANGE => {
                    // 动态分辨率（例如 1440p ↔ 720p）自动重协商 NV12 输出类型。
                    self.select_nv12_output_type()?;
                }
                Err(err) if err.code() == MF_E_TRANSFORM_NEED_MORE_INPUT => {
                    break;
                }
                Err(err) => {
                    return Err(format!("MFT ProcessOutput failed: {err}"));
                }
            }
        }
        Ok(latest)
    }
}
