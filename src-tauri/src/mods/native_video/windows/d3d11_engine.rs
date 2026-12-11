//! Windows D3D11 渲染与异步截图引擎：NV12 GPU 采样适配 + 专用化 HLSL 单 Pass 画质 + Staging 截图。
//!
//! 预留 Phase 5B D3D11 ↔ D3D12 共享纹理扩展点：当前设备以 `BGRA_SUPPORT | VIDEO_SUPPORT` 与多线程保护初始化，
//! 后续可通过 `ID3D11Device5::OpenSharedResource1` + `NT Handle` 零拷贝引入 D3D12 DirectML / Motion Estimation。

use std::collections::{HashMap, VecDeque};
use std::ffi::{c_void, CString};

use windows::core::{Interface, PCSTR};
use windows::Win32::Graphics::Direct3D::Fxc::D3DCompile;
use windows::Win32::Graphics::Direct3D::{
    ID3DBlob, D3D_DRIVER_TYPE_HARDWARE, D3D_FEATURE_LEVEL_11_0, D3D_FEATURE_LEVEL_11_1,
    D3D_PRIMITIVE_TOPOLOGY_TRIANGLESTRIP, D3D_SHADER_MACRO, D3D_SRV_DIMENSION_TEXTURE2D,
};
use windows::Win32::Graphics::Direct3D11::{
    D3D11CreateDevice, ID3D11Buffer, ID3D11Device, ID3D11Device3, ID3D11DeviceContext,
    ID3D11Multithread, ID3D11PixelShader, ID3D11Query, ID3D11RenderTargetView, ID3D11SamplerState,
    ID3D11ShaderResourceView1, ID3D11Texture2D, ID3D11VertexShader, D3D11_BIND_CONSTANT_BUFFER,
    D3D11_BIND_DECODER, D3D11_BIND_RENDER_TARGET, D3D11_BIND_SHADER_RESOURCE, D3D11_BOX,
    D3D11_BUFFER_DESC, D3D11_COMPARISON_NEVER, D3D11_CPU_ACCESS_READ,
    D3D11_CREATE_DEVICE_BGRA_SUPPORT, D3D11_CREATE_DEVICE_VIDEO_SUPPORT,
    D3D11_FILTER_MIN_MAG_MIP_LINEAR, D3D11_MAPPED_SUBRESOURCE, D3D11_MAP_READ, D3D11_QUERY_DESC,
    D3D11_QUERY_EVENT, D3D11_SAMPLER_DESC, D3D11_SDK_VERSION, D3D11_SHADER_RESOURCE_VIEW_DESC1,
    D3D11_SHADER_RESOURCE_VIEW_DESC1_0, D3D11_TEX2D_SRV1, D3D11_TEXTURE2D_DESC,
    D3D11_TEXTURE_ADDRESS_CLAMP, D3D11_USAGE_DEFAULT, D3D11_USAGE_STAGING, D3D11_VIEWPORT,
};
use windows::Win32::Graphics::Dxgi::Common::{
    DXGI_FORMAT_NV12, DXGI_FORMAT_R8G8B8A8_UNORM, DXGI_FORMAT_R8G8_UNORM, DXGI_FORMAT_R8_UNORM,
    DXGI_SAMPLE_DESC,
};

use crate::mods::native_video::core::render_plan::compute_aspect_scale;
use crate::mods::native_video::types::{
    CaptureFrame, ShaderRenderParams, VideoFitMode, SHADER_FLAG_COLOR, SHADER_FLAG_DEBANDING,
    SHADER_FLAG_DITHER,
};
use crate::mods::native_video::windows::decoder_mf::DecodedD3d11Frame;

const STREAMING_HLSL: &str = include_str!("shaders/streaming.hlsl");
const MAX_CACHED_SHADERS: usize = 8;

#[repr(C)]
#[derive(Clone, Copy)]
struct ScaleCBuffer {
    scale: [f32; 2],
    _pad: [f32; 2],
}

#[repr(C)]
#[derive(Clone, Copy)]
struct FragmentCBuffer {
    yuv_row0: [f32; 4],
    yuv_row1: [f32; 4],
    yuv_row2: [f32; 4],
    yuv_offset: [f32; 4],
    color_row0: [f32; 4],
    color_row1: [f32; 4],
    color_row2: [f32; 4],
    color_offset: [f32; 4],
    texel_size: [f32; 2],
    sharpen_strength: f32,
    _pad: f32,
}

struct Nv12SamplingTexture {
    texture: ID3D11Texture2D,
    y_srv: ID3D11ShaderResourceView1,
    uv_srv: ID3D11ShaderResourceView1,
    width: u32,
    height: u32,
}

pub struct D3d11Engine {
    pub device: ID3D11Device,
    pub device3: ID3D11Device3,
    pub context: ID3D11DeviceContext,
    vs: ID3D11VertexShader,
    sampler: ID3D11SamplerState,
    scale_cb: ID3D11Buffer,
    frag_cb: ID3D11Buffer,
    event_query: ID3D11Query,
    ps_cache: HashMap<u32, ID3D11PixelShader>,
    ps_order: VecDeque<u32>,
    nv12_copy: Option<Nv12SamplingTexture>,
}

impl D3d11Engine {
    pub fn new() -> Result<Self, String> {
        unsafe {
            let levels = [D3D_FEATURE_LEVEL_11_1, D3D_FEATURE_LEVEL_11_0];
            let mut device_opt = None;
            let mut context_opt = None;
            D3D11CreateDevice(
                None,
                D3D_DRIVER_TYPE_HARDWARE,
                Default::default(),
                D3D11_CREATE_DEVICE_BGRA_SUPPORT | D3D11_CREATE_DEVICE_VIDEO_SUPPORT,
                Some(&levels),
                D3D11_SDK_VERSION,
                Some(&mut device_opt),
                None,
                Some(&mut context_opt),
            )
            .map_err(|e| format!("D3D11CreateDevice failed: {e}"))?;
            let device = device_opt.ok_or_else(|| "D3D11 device is null".to_owned())?;
            let context = context_opt.ok_or_else(|| "D3D11 context is null".to_owned())?;

            // Media Foundation DXGI 解码器与渲染共用同一设备时必须开启多线程保护。
            if let Ok(mt) = device.cast::<ID3D11Multithread>() {
                let _ = mt.SetMultithreadProtected(true);
            }
            let device3: ID3D11Device3 = device
                .cast()
                .map_err(|e| format!("ID3D11Device3 unavailable (NV12 plane SRV required): {e}"))?;

            let vs_blob = compile_hlsl("xbx_vs", "vs_5_0", &[])?;
            let mut vs_opt = None;
            device
                .CreateVertexShader(blob_slice(&vs_blob), None, Some(&mut vs_opt))
                .map_err(|e| format!("CreateVertexShader failed: {e}"))?;
            let vs = vs_opt.ok_or_else(|| "CreateVertexShader returned null".to_owned())?;

            let sampler_desc = D3D11_SAMPLER_DESC {
                Filter: D3D11_FILTER_MIN_MAG_MIP_LINEAR,
                AddressU: D3D11_TEXTURE_ADDRESS_CLAMP,
                AddressV: D3D11_TEXTURE_ADDRESS_CLAMP,
                AddressW: D3D11_TEXTURE_ADDRESS_CLAMP,
                ComparisonFunc: D3D11_COMPARISON_NEVER,
                MinLOD: 0.0,
                MaxLOD: f32::MAX,
                ..Default::default()
            };
            let mut sampler_opt = None;
            device
                .CreateSamplerState(&sampler_desc, Some(&mut sampler_opt))
                .map_err(|e| format!("CreateSamplerState failed: {e}"))?;
            let sampler =
                sampler_opt.ok_or_else(|| "CreateSamplerState returned null".to_owned())?;

            let scale_cb = create_cbuffer(&device, std::mem::size_of::<ScaleCBuffer>() as u32)?;
            let frag_cb = create_cbuffer(&device, std::mem::size_of::<FragmentCBuffer>() as u32)?;

            let mut query_opt = None;
            device
                .CreateQuery(
                    &D3D11_QUERY_DESC {
                        Query: D3D11_QUERY_EVENT,
                        MiscFlags: 0,
                    },
                    Some(&mut query_opt),
                )
                .map_err(|e| format!("CreateQuery failed: {e}"))?;
            let event_query = query_opt.ok_or_else(|| "CreateQuery returned null".to_owned())?;

            Ok(Self {
                device,
                device3,
                context,
                vs,
                sampler,
                scale_cb,
                frag_cb,
                event_query,
                ps_cache: HashMap::with_capacity(MAX_CACHED_SHADERS),
                ps_order: VecDeque::with_capacity(MAX_CACHED_SHADERS),
                nv12_copy: None,
            })
        }
    }

    fn nv12_plane_views(
        &mut self,
        frame: &DecodedD3d11Frame,
    ) -> Result<(ID3D11ShaderResourceView1, ID3D11ShaderResourceView1), String> {
        unsafe {
            let mut desc = D3D11_TEXTURE2D_DESC::default();
            frame.texture.GetDesc(&mut desc);
            validate_nv12_source(frame, &desc)?;

            // 解码器纹理数组不可直接创建 SRV；仅完整、可采样的单张纹理保留直采。
            let direct = desc.ArraySize == 1
                && desc.BindFlags & D3D11_BIND_SHADER_RESOURCE.0 as u32 != 0
                && desc.BindFlags & D3D11_BIND_DECODER.0 as u32 == 0
                && frame.width == desc.Width
                && frame.height == desc.Height;
            if direct {
                let y_srv = create_nv12_plane_srv(&self.device3, &frame.texture, 0)
                    .map_err(|error| format!("{error}; {}", nv12_source_summary(frame, &desc)))?;
                let uv_srv = create_nv12_plane_srv(&self.device3, &frame.texture, 1)
                    .map_err(|error| format!("{error}; {}", nv12_source_summary(frame, &desc)))?;
                return Ok((y_srv, uv_srv));
            }

            if self
                .nv12_copy
                .as_ref()
                .is_none_or(|copy| copy.width != frame.width || copy.height != frame.height)
            {
                let copy_desc = D3D11_TEXTURE2D_DESC {
                    Width: frame.width,
                    Height: frame.height,
                    MipLevels: 1,
                    ArraySize: 1,
                    Format: DXGI_FORMAT_NV12,
                    SampleDesc: DXGI_SAMPLE_DESC {
                        Count: 1,
                        Quality: 0,
                    },
                    Usage: D3D11_USAGE_DEFAULT,
                    BindFlags: D3D11_BIND_SHADER_RESOURCE.0 as u32,
                    ..Default::default()
                };
                let mut texture = None;
                self.device
                    .CreateTexture2D(&copy_desc, None, Some(&mut texture))
                    .map_err(|error| {
                        format!(
                            "NV12 sampling texture creation failed: {error}; {}",
                            nv12_source_summary(frame, &desc)
                        )
                    })?;
                let texture = texture.ok_or_else(|| "NV12 sampling texture is null".to_owned())?;
                let y_srv = create_nv12_plane_srv(&self.device3, &texture, 0)
                    .map_err(|error| format!("{error}; {}", nv12_source_summary(frame, &desc)))?;
                let uv_srv = create_nv12_plane_srv(&self.device3, &texture, 1)
                    .map_err(|error| format!("{error}; {}", nv12_source_summary(frame, &desc)))?;
                self.nv12_copy = Some(Nv12SamplingTexture {
                    texture,
                    y_srv,
                    uv_srv,
                    width: frame.width,
                    height: frame.height,
                });
            }
            let copy = self
                .nv12_copy
                .as_ref()
                .expect("NV12 sampling texture initialized");
            let visible = D3D11_BOX {
                left: 0,
                top: 0,
                front: 0,
                right: frame.width,
                bottom: frame.height,
                back: 1,
            };
            // 同一 immediate context 保证 Copy → Draw 顺序；按有效画幅裁掉 MFT 对齐 padding。
            self.context.CopySubresourceRegion(
                &copy.texture,
                0,
                0,
                0,
                0,
                &frame.texture,
                frame.subresource_index,
                Some(&visible),
            );
            Ok((copy.y_srv.clone(), copy.uv_srv.clone()))
        }
    }

    fn pixel_shader_for(
        &mut self,
        params: &ShaderRenderParams,
    ) -> Result<ID3D11PixelShader, String> {
        let key = (params.flags & 0x7) | ((params.sharpen_mode & 0x3) << 4);
        if let Some(existing) = self.ps_cache.get(&key) {
            return Ok(existing.clone());
        }

        let use_color = if (params.flags & SHADER_FLAG_COLOR) != 0 {
            "1"
        } else {
            "0"
        };
        let use_deband = if (params.flags & SHADER_FLAG_DEBANDING) != 0 {
            "1"
        } else {
            "0"
        };
        let use_dither = if (params.flags & SHADER_FLAG_DITHER) != 0 {
            "1"
        } else {
            "0"
        };
        let sharp = match params.sharpen_mode {
            1 => "1",
            2 => "2",
            _ => "0",
        };
        let blob = compile_hlsl(
            "xbx_ps",
            "ps_5_0",
            &[
                ("USE_COLOR", use_color),
                ("USE_DEBANDING", use_deband),
                ("USE_DITHER", use_dither),
                ("SHARPEN_MODE", sharp),
            ],
        )?;
        let ps = unsafe {
            let mut ps_opt = None;
            self.device
                .CreatePixelShader(blob_slice(&blob), None, Some(&mut ps_opt))
                .map_err(|e| format!("CreatePixelShader failed: {e}"))?;
            ps_opt.ok_or_else(|| "CreatePixelShader returned null".to_owned())?
        };

        if self.ps_cache.len() >= MAX_CACHED_SHADERS {
            if let Some(evict) = self.ps_order.pop_front() {
                self.ps_cache.remove(&evict);
            }
        }
        self.ps_cache.insert(key, ps.clone());
        self.ps_order.push_back(key);
        Ok(ps)
    }

    /// 单 Pass 从可采样 NV12 纹理直接渲染到目标 RenderTargetView。
    pub fn render_nv12_to_rtv(
        &mut self,
        frame: &DecodedD3d11Frame,
        rtv: &ID3D11RenderTargetView,
        dst_w: u32,
        dst_h: u32,
        params: &ShaderRenderParams,
    ) -> Result<(), String> {
        let ps = self.pixel_shader_for(params)?;
        let fit = match params.fit_mode {
            1 => VideoFitMode::Cover,
            2 => VideoFitMode::Stretch,
            _ => VideoFitMode::Contain,
        };
        let scale = compute_aspect_scale(frame.width, frame.height, dst_w, dst_h, fit);
        let scale_data = ScaleCBuffer {
            scale,
            _pad: [0.0; 2],
        };
        let frag_data = build_fragment_cbuffer(frame, params);

        unsafe {
            let (y_srv, uv_srv) = self.nv12_plane_views(frame)?;

            self.context.UpdateSubresource(
                &self.scale_cb,
                0,
                None,
                (&scale_data as *const ScaleCBuffer).cast::<c_void>(),
                0,
                0,
            );
            self.context.UpdateSubresource(
                &self.frag_cb,
                0,
                None,
                (&frag_data as *const FragmentCBuffer).cast::<c_void>(),
                0,
                0,
            );

            let vp = D3D11_VIEWPORT {
                TopLeftX: 0.0,
                TopLeftY: 0.0,
                Width: dst_w.max(1) as f32,
                Height: dst_h.max(1) as f32,
                MinDepth: 0.0,
                MaxDepth: 1.0,
            };
            self.context.RSSetViewports(Some(&[vp]));
            self.context
                .OMSetRenderTargets(Some(&[Some(rtv.clone())]), None);
            self.context
                .ClearRenderTargetView(rtv, &[0.0, 0.0, 0.0, 1.0]);
            self.context
                .IASetPrimitiveTopology(D3D_PRIMITIVE_TOPOLOGY_TRIANGLESTRIP);
            self.context.VSSetShader(&self.vs, None);
            self.context
                .VSSetConstantBuffers(0, Some(&[Some(self.scale_cb.clone())]));
            self.context.PSSetShader(&ps, None);
            self.context
                .PSSetConstantBuffers(0, Some(&[Some(self.frag_cb.clone())]));
            self.context
                .PSSetSamplers(0, Some(&[Some(self.sampler.clone())]));
            let srvs = [
                Some(y_srv.cast().map_err(|e| e.to_string())?),
                Some(uv_srv.cast().map_err(|e| e.to_string())?),
            ];
            self.context.PSSetShaderResources(0, Some(&srvs));
            self.context.Draw(4, 0);
            // 立即解绑 SRV，避免阻碍 Media Foundation 回收解码表面。
            self.context.PSSetShaderResources(0, Some(&[None, None]));
            self.context.End(&self.event_query);
        }
        Ok(())
    }

    /// 离屏渲染最新解码帧至 RGBA8 纹理并经 Staging Texture 回读，按 1:1 原画比例导出截图。
    pub fn capture_nv12(
        &mut self,
        frame: &DecodedD3d11Frame,
        params: &ShaderRenderParams,
    ) -> Result<CaptureFrame, String> {
        let mut cap_params = *params;
        cap_params.fit_mode = VideoFitMode::Stretch.as_u32();
        let width = frame.width.max(1);
        let height = frame.height.max(1);

        unsafe {
            let rt_desc = D3D11_TEXTURE2D_DESC {
                Width: width,
                Height: height,
                MipLevels: 1,
                ArraySize: 1,
                Format: DXGI_FORMAT_R8G8B8A8_UNORM,
                SampleDesc: DXGI_SAMPLE_DESC {
                    Count: 1,
                    Quality: 0,
                },
                Usage: D3D11_USAGE_DEFAULT,
                BindFlags: (D3D11_BIND_RENDER_TARGET.0 | D3D11_BIND_SHADER_RESOURCE.0) as u32,
                CPUAccessFlags: 0,
                MiscFlags: 0,
            };
            let mut rt_tex_opt = None;
            self.device
                .CreateTexture2D(&rt_desc, None, Some(&mut rt_tex_opt))
                .map_err(|e| format!("capture RT CreateTexture2D failed: {e}"))?;
            let rt_tex = rt_tex_opt.ok_or_else(|| "capture RT texture is null".to_owned())?;

            let mut rtv_opt = None;
            self.device
                .CreateRenderTargetView(&rt_tex, None, Some(&mut rtv_opt))
                .map_err(|e| format!("capture CreateRenderTargetView failed: {e}"))?;
            let rtv = rtv_opt.ok_or_else(|| "capture RTV is null".to_owned())?;

            self.render_nv12_to_rtv(frame, &rtv, width, height, &cap_params)?;

            let staging_desc = D3D11_TEXTURE2D_DESC {
                Usage: D3D11_USAGE_STAGING,
                BindFlags: 0,
                CPUAccessFlags: D3D11_CPU_ACCESS_READ.0 as u32,
                ..rt_desc
            };
            let mut staging_opt = None;
            self.device
                .CreateTexture2D(&staging_desc, None, Some(&mut staging_opt))
                .map_err(|e| format!("capture staging CreateTexture2D failed: {e}"))?;
            let staging = staging_opt.ok_or_else(|| "capture staging is null".to_owned())?;

            self.context.CopyResource(&staging, &rt_tex);
            let mut mapped = D3D11_MAPPED_SUBRESOURCE::default();
            self.context
                .Map(&staging, 0, D3D11_MAP_READ, 0, Some(&mut mapped))
                .map_err(|e| format!("capture Map failed: {e}"))?;

            let row_bytes = (width as usize) * 4;
            let mut rgba = vec![0u8; row_bytes * (height as usize)];
            let src_base = mapped.pData.cast::<u8>();
            let pitch = mapped.RowPitch as usize;
            for y in 0..(height as usize) {
                let src = std::slice::from_raw_parts(src_base.add(y * pitch), row_bytes);
                rgba[y * row_bytes..(y + 1) * row_bytes].copy_from_slice(src);
            }
            self.context.Unmap(&staging, 0);

            Ok(CaptureFrame {
                width,
                height,
                rgba,
            })
        }
    }
}

unsafe fn create_cbuffer(device: &ID3D11Device, byte_width: u32) -> Result<ID3D11Buffer, String> {
    let aligned = (byte_width + 15) & !15;
    let desc = D3D11_BUFFER_DESC {
        ByteWidth: aligned,
        Usage: D3D11_USAGE_DEFAULT,
        BindFlags: D3D11_BIND_CONSTANT_BUFFER.0 as u32,
        CPUAccessFlags: 0,
        MiscFlags: 0,
        StructureByteStride: 0,
    };
    let mut out = None;
    device
        .CreateBuffer(&desc, None, Some(&mut out))
        .map_err(|e| format!("CreateBuffer failed: {e}"))?;
    out.ok_or_else(|| "CreateBuffer returned null".to_owned())
}

fn nv12_source_summary(frame: &DecodedD3d11Frame, desc: &D3D11_TEXTURE2D_DESC) -> String {
    format!(
        "NV12 source format={} size={}x{} visible={}x{} mips={} array={} bind=0x{:x} sample={}/{} subresource={}",
        desc.Format.0, desc.Width, desc.Height, frame.width, frame.height,
        desc.MipLevels, desc.ArraySize, desc.BindFlags,
        desc.SampleDesc.Count, desc.SampleDesc.Quality, frame.subresource_index,
    )
}

fn validate_nv12_source(
    frame: &DecodedD3d11Frame,
    desc: &D3D11_TEXTURE2D_DESC,
) -> Result<(), String> {
    let invalid = if desc.Format != DXGI_FORMAT_NV12
        || desc.MipLevels != 1
        || desc.SampleDesc.Count != 1
        || desc.SampleDesc.Quality != 0
    {
        Some("unsupported NV12 texture layout")
    } else if frame.subresource_index >= desc.ArraySize {
        Some("NV12 subresource is out of range")
    } else if frame.width == 0
        || frame.height == 0
        || frame.width % 2 != 0
        || frame.height % 2 != 0
        || frame.width > desc.Width
        || frame.height > desc.Height
    {
        Some("NV12 visible extent is invalid")
    } else {
        None
    };
    match invalid {
        Some(reason) => Err(format!("{reason}; {}", nv12_source_summary(frame, desc))),
        None => Ok(()),
    }
}

unsafe fn create_nv12_plane_srv(
    device3: &ID3D11Device3,
    texture: &ID3D11Texture2D,
    plane_slice: u32,
) -> Result<ID3D11ShaderResourceView1, String> {
    let desc = D3D11_SHADER_RESOURCE_VIEW_DESC1 {
        Format: if plane_slice == 0 {
            DXGI_FORMAT_R8_UNORM
        } else {
            DXGI_FORMAT_R8G8_UNORM
        },
        ViewDimension: D3D_SRV_DIMENSION_TEXTURE2D,
        Anonymous: D3D11_SHADER_RESOURCE_VIEW_DESC1_0 {
            Texture2D: D3D11_TEX2D_SRV1 {
                MostDetailedMip: 0,
                MipLevels: 1,
                PlaneSlice: plane_slice,
            },
        },
    };
    let mut srv_opt = None;
    device3
        .CreateShaderResourceView1(texture, Some(&desc), Some(&mut srv_opt))
        .map_err(|e| format!("CreateShaderResourceView1(plane={plane_slice}) failed: {e}"))?;
    srv_opt.ok_or_else(|| "CreateShaderResourceView1 returned null".to_owned())
}

fn compile_hlsl(entry: &str, target: &str, defines: &[(&str, &str)]) -> Result<ID3DBlob, String> {
    let c_entry = CString::new(entry).unwrap();
    let c_target = CString::new(target).unwrap();
    let c_name = CString::new("streaming.hlsl").unwrap();
    let owned: Vec<(CString, CString)> = defines
        .iter()
        .map(|(k, v)| (CString::new(*k).unwrap(), CString::new(*v).unwrap()))
        .collect();
    let mut macros: Vec<D3D_SHADER_MACRO> = owned
        .iter()
        .map(|(k, v)| D3D_SHADER_MACRO {
            Name: PCSTR(k.as_ptr().cast()),
            Definition: PCSTR(v.as_ptr().cast()),
        })
        .collect();
    macros.push(D3D_SHADER_MACRO {
        Name: PCSTR::null(),
        Definition: PCSTR::null(),
    });

    unsafe {
        let mut code = None;
        let mut errs = None;
        let res = D3DCompile(
            STREAMING_HLSL.as_ptr().cast(),
            STREAMING_HLSL.len(),
            PCSTR(c_name.as_ptr().cast()),
            Some(macros.as_ptr()),
            None,
            PCSTR(c_entry.as_ptr().cast()),
            PCSTR(c_target.as_ptr().cast()),
            0,
            0,
            &mut code,
            Some(&mut errs),
        );
        if let Err(err) = res {
            let msg = errs
                .as_ref()
                .map(|b| String::from_utf8_lossy(blob_slice(b)).to_string())
                .unwrap_or_default();
            return Err(format!("D3DCompile({entry}) failed: {err} {msg}"));
        }
        code.ok_or_else(|| format!("D3DCompile({entry}) returned null blob"))
    }
}

unsafe fn blob_slice(blob: &ID3DBlob) -> &[u8] {
    std::slice::from_raw_parts(blob.GetBufferPointer().cast::<u8>(), blob.GetBufferSize())
}

fn build_fragment_cbuffer(
    frame: &DecodedD3d11Frame,
    params: &ShaderRenderParams,
) -> FragmentCBuffer {
    let y_off = if frame.full_range { 0.0 } else { 16.0 / 255.0 };
    let uv_off = 128.0 / 255.0;
    let (r0, r1, r2) = match (frame.bt601, frame.full_range) {
        (true, true) => (
            [1.0, 0.0, 1.402, 0.0],
            [1.0, -0.3441363, -0.7141363, 0.0],
            [1.0, 1.772, 0.0, 0.0],
        ),
        (true, false) => (
            [1.1643836, 0.0, 1.5960268, 0.0],
            [1.1643836, -0.3917623, -0.8129676, 0.0],
            [1.1643836, 2.0172321, 0.0, 0.0],
        ),
        (false, true) => (
            [1.0, 0.0, 1.5748, 0.0],
            [1.0, -0.1873243, -0.4681243, 0.0],
            [1.0, 1.8556, 0.0, 0.0],
        ),
        (false, false) => (
            [1.1643836, 0.0, 1.7927411, 0.0],
            [1.1643836, -0.2132486, -0.5329093, 0.0],
            [1.1643836, 2.1124018, 0.0, 0.0],
        ),
    };
    FragmentCBuffer {
        yuv_row0: r0,
        yuv_row1: r1,
        yuv_row2: r2,
        yuv_offset: [y_off, uv_off, uv_off, 0.0],
        color_row0: params.color_row0,
        color_row1: params.color_row1,
        color_row2: params.color_row2,
        color_offset: params.color_offset,
        texel_size: [
            1.0 / (frame.width.max(1) as f32),
            1.0 / (frame.height.max(1) as f32),
        ],
        sharpen_strength: params.sharpen_strength,
        _pad: 0.0,
    }
}

#[cfg(test)]
#[path = "d3d11_engine.test.rs"]
mod tests;
