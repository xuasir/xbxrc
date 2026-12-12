use super::*;
use windows::Win32::Graphics::Direct3D11::{D3D11_BIND_DECODER, D3D11_SUBRESOURCE_DATA};
use windows::Win32::Graphics::Dxgi::Common::DXGI_FORMAT_NV12;

fn nv12_frame(
    engine: &D3d11Engine,
    width: u32,
    height: u32,
    lumas: &[u8],
    bind_flags: u32,
    subresource_index: u32,
) -> DecodedD3d11Frame {
    let pixels: Vec<Vec<u8>> = lumas
        .iter()
        .map(|luma| {
            let mut bytes = vec![*luma; (width * height) as usize];
            bytes.resize((width * height * 3 / 2) as usize, 128);
            bytes
        })
        .collect();
    let initial: Vec<D3D11_SUBRESOURCE_DATA> = pixels
        .iter()
        .map(|bytes| D3D11_SUBRESOURCE_DATA {
            pSysMem: bytes.as_ptr().cast(),
            SysMemPitch: width,
            SysMemSlicePitch: 0,
        })
        .collect();
    let desc = D3D11_TEXTURE2D_DESC {
        Width: width,
        Height: height,
        MipLevels: 1,
        ArraySize: lumas.len() as u32,
        Format: DXGI_FORMAT_NV12,
        SampleDesc: DXGI_SAMPLE_DESC {
            Count: 1,
            Quality: 0,
        },
        Usage: D3D11_USAGE_DEFAULT,
        BindFlags: bind_flags,
        ..Default::default()
    };
    let mut texture = None;
    unsafe {
        engine
            .device
            .CreateTexture2D(&desc, Some(initial.as_ptr()), Some(&mut texture))
            .expect("create real NV12 GPU fixture");
    }
    DecodedD3d11Frame {
        texture: texture.expect("fixture texture"),
        subresource_index,
        width,
        height,
        full_range: false,
        bt601: false,
    }
}

fn assert_white(capture: &CaptureFrame) {
    let offset = ((capture.height / 2 * capture.width + capture.width / 2) * 4) as usize;
    let pixel = &capture.rgba[offset..offset + 4];
    assert!(
        pixel[..3].iter().all(|value| *value >= 253),
        "wrong NV12 slice or plane sampling: {pixel:?}"
    );
    assert_eq!(pixel[3], 255);
}

#[test]
fn nv12_decoder_array_uses_selected_subresource_without_shader_binding() {
    let mut engine = D3d11Engine::new().expect("hardware D3D11 device");
    let frame = nv12_frame(&engine, 64, 32, &[16, 235], D3D11_BIND_DECODER.0 as u32, 1);
    let capture = engine
        .capture_nv12(&frame, &ShaderRenderParams::default())
        .expect("decoder array must render through shader-readable NV12 adaptation");
    assert_white(&capture);
}

#[test]
fn nv12_single_shader_resource_uses_two_dimensional_plane_views() {
    let mut engine = D3d11Engine::new().expect("hardware D3D11 device");
    let frame = nv12_frame(
        &engine,
        64,
        32,
        &[235],
        D3D11_BIND_SHADER_RESOURCE.0 as u32,
        0,
    );
    let capture = engine
        .capture_nv12(&frame, &ShaderRenderParams::default())
        .expect("single shader-readable NV12 texture must render");
    assert_white(&capture);

    // 左上白色、其他象限黑色，同时检查绕序修正后没有水平/垂直翻转。
    let mut pixels = vec![16u8; 64 * 32];
    for row in pixels[..64 * 16].chunks_exact_mut(64) {
        row[..32].fill(235);
    }
    pixels.resize(64 * 32 * 3 / 2, 128);
    unsafe {
        engine
            .context
            .UpdateSubresource(&frame.texture, 0, None, pixels.as_ptr().cast(), 64, 0);
    }
    let capture = engine
        .capture_nv12(&frame, &ShaderRenderParams::default())
        .unwrap();
    for (x, y, white) in [
        (16, 8, true),
        (48, 8, false),
        (16, 24, false),
        (48, 24, false),
    ] {
        let offset = ((y * capture.width + x) * 4) as usize;
        let pixel = &capture.rgba[offset..offset + 4];
        assert!(
            pixel[..3]
                .iter()
                .all(|value| if white { *value >= 253 } else { *value <= 2 }),
            "wrong NV12 orientation at {x},{y}: {pixel:?}"
        );
        assert_eq!(pixel[3], 255);
    }
    assert!(
        engine.nv12_copies.iter().all(Option::is_none),
        "compatible source must remain directly sampled"
    );
}

#[test]
fn nv12_invalid_subresource_is_rejected_before_view_creation() {
    let mut engine = D3d11Engine::new().expect("hardware D3D11 device");
    let frame = nv12_frame(&engine, 64, 32, &[235], D3D11_BIND_DECODER.0 as u32, 1);
    let error = engine
        .capture_nv12(&frame, &ShaderRenderParams::default())
        .expect_err("invalid decoder subresource must not reach GPU copy or SRV creation");
    assert!(
        error.contains("NV12 subresource"),
        "unsafe or vague error: {error}"
    );
}

#[test]
fn nv12_copy_texture_is_reused_and_resized_without_stale_pixels() {
    let mut engine = D3d11Engine::new().expect("hardware D3D11 device");
    let white = nv12_frame(&engine, 64, 32, &[16, 235], D3D11_BIND_DECODER.0 as u32, 1);
    assert_white(
        &engine
            .capture_nv12(&white, &ShaderRenderParams::default())
            .unwrap(),
    );
    let first = engine.nv12_copies[0].as_ref().unwrap().texture.clone();
    let black = nv12_frame(&engine, 64, 32, &[235, 16], D3D11_BIND_DECODER.0 as u32, 1);
    let capture = engine
        .capture_nv12(&black, &ShaderRenderParams::default())
        .unwrap();
    assert!(capture
        .rgba
        .chunks_exact(4)
        .all(|pixel| pixel[..3].iter().all(|value| *value <= 2)));
    assert_eq!(
        first.as_raw(),
        engine.nv12_copies[0].as_ref().unwrap().texture.as_raw()
    );
    let larger = nv12_frame(&engine, 128, 64, &[16, 235], D3D11_BIND_DECODER.0 as u32, 1);
    assert_white(
        &engine
            .capture_nv12(&larger, &ShaderRenderParams::default())
            .unwrap(),
    );
    assert_ne!(
        first.as_raw(),
        engine.nv12_copies[0].as_ref().unwrap().texture.as_raw()
    );
    assert_eq!(engine.nv12_copies[0].as_ref().unwrap().width, 128);
    assert_eq!(engine.nv12_copies[0].as_ref().unwrap().height, 64);
}

#[test]
fn nv12_visible_extent_excludes_decoder_alignment_padding() {
    let mut engine = D3d11Engine::new().expect("hardware D3D11 device");
    let mut frame = nv12_frame(&engine, 64, 64, &[16], D3D11_BIND_DECODER.0 as u32, 0);
    let mut pixels = vec![16u8; 64 * 64];
    pixels[..64 * 32].fill(235);
    pixels.resize(64 * 64 * 3 / 2, 128);
    unsafe {
        engine
            .context
            .UpdateSubresource(&frame.texture, 0, None, pixels.as_ptr().cast(), 64, 0);
    }
    frame.height = 32;
    let capture = engine
        .capture_nv12(&frame, &ShaderRenderParams::default())
        .unwrap();
    assert_eq!(capture.height, 32);
    assert_white(&capture);
    assert!(capture
        .rgba
        .chunks_exact(4)
        .all(|pixel| pixel[..3].iter().all(|value| *value >= 253)));
}

#[test]
fn nv12_invalid_visible_extent_reports_safe_source_descriptor() {
    let mut engine = D3d11Engine::new().expect("hardware D3D11 device");
    let mut frame = nv12_frame(&engine, 64, 32, &[235], D3D11_BIND_DECODER.0 as u32, 0);
    frame.width = 66;
    let error = engine
        .capture_nv12(&frame, &ShaderRenderParams::default())
        .unwrap_err();
    assert!(error.contains("NV12 visible extent is invalid"));
    assert!(error.contains("size=64x32") && error.contains("visible=66x32"));
    assert!(error.contains("bind=0x200") && error.contains("subresource=0"));
}

#[test]
fn nv12_two_dimensional_sampling_preserves_all_shader_variants() {
    let mut engine = D3d11Engine::new().expect("hardware D3D11 device");
    let frame = nv12_frame(
        &engine,
        64,
        32,
        &[235],
        D3D11_BIND_SHADER_RESOURCE.0 as u32,
        0,
    );
    for flags in 0..8 {
        for sharpen_mode in 0..3 {
            let params = ShaderRenderParams {
                flags,
                sharpen_mode,
                sharpen_strength: 0.5,
                ..Default::default()
            };
            assert_white(&engine.capture_nv12(&frame, &params).unwrap());
        }
    }
    assert!(
        engine.nv12_copies.iter().all(Option::is_none),
        "shader-readable single textures must remain zero-copy"
    );
}

#[test]
fn frame_generation_shaders_compile_with_two_dimensional_nv12_planes() {
    let mut engine = D3d11Engine::new().expect("hardware D3D11 device");
    engine
        .ensure_fg_shaders()
        .expect("all frame-generation compute shaders must compile with 2D NV12 plane views");
}
