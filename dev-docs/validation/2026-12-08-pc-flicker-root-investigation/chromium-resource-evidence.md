# Chromium WebGL / OffscreenCanvas / Windows D3D 资源选择证据

固定提交：`255110285a105ec6d1bef5def3b08fe15a53be89`（2026-12-08）。完整文件SHA256见[清单](chromium-source-manifest.json)。
公开上游源码用于证明实现机制；用户部署的WebView2具体版本及本次坏帧因果由Windows实机验证。

## offscreen_canvas.cc

[源码 663–675](https://github.com/chromium/chromium/blob/255110285a105ec6d1bef5def3b08fe15a53be89/third_party/blink/renderer/core/offscreencanvas/offscreen_canvas.cc#L663-L675)

```cpp
  CanvasContextCreationAttributesCore recomputed_attributes = attributes;
  if (!allow_high_performance_power_preference_) {
    recomputed_attributes.power_preference =
        CanvasContextCreationAttributesCore::PowerPreference::kLowPower;
  }

  // Do not assign `context_` directly: `factory->Create()` can synchronously
  // dispatch events (such as "webglcontextcreationerror"), allowing an event
  // listener to reentrantly call `getContext()` or transfer (neuter) this
  // OffscreenCanvas while `Create()` is still on the stack.
  CanvasRenderingContext* context =
      factory->Create(execution_context, this, recomputed_attributes);
  if (!context) {
```

## canvas_rendering_context.cc

[源码 134–141](https://github.com/chromium/chromium/blob/255110285a105ec6d1bef5def3b08fe15a53be89/third_party/blink/renderer/core/html/canvas/canvas_rendering_context.cc#L134-L141)

```cpp
CanvasRenderingContext::CanvasRenderingContext(
    CanvasRenderingContextHost* host,
    const CanvasContextCreationAttributesCore& attrs,
    CanvasRenderingAPI canvas_rendering_API)
    : ActiveScriptWrappable<CanvasRenderingContext>({}),
      host_(host),
      creation_attributes_(attrs),
      canvas_rendering_type_(canvas_rendering_API) {
```

## webgl_context_factory.cc

[源码 47–65](https://github.com/chromium/chromium/blob/255110285a105ec6d1bef5def3b08fe15a53be89/third_party/blink/renderer/modules/webgl/webgl_context_factory.cc#L47-L65)

```cpp
CanvasRenderingContext* WebGLContextFactory::CreateInternal(
    ExecutionContext* execution_context,
    CanvasRenderingContextHost* host,
    const CanvasContextCreationAttributesCore& attrs) {
  // Create a copy of attrs so flags can be modified if needed before passing
  // into the WebGLRenderingContext constructor.
  CanvasContextCreationAttributesCore attribs = attrs;

  // The xr_compatible attribute needs to be handled before creating the context
  // because the GPU process may potentially be restarted in order to be XR
  // compatible. This scenario occurs if the GPU process is not using the GPU
  // that the VR headset is plugged into. If the GPU process is restarted, the
  // WebGraphicsContext3DProvider must be created using the new one.
  if (attribs.xr_compatible &&
      !WebGLRenderingContextBase::MakeXrCompatibleSync(host)) {
    // If xr compatibility is requested and we can't be xr compatible, return a
    // context with the flag set to false.
    attribs.xr_compatible = false;
  }
```

[源码 110–128](https://github.com/chromium/chromium/blob/255110285a105ec6d1bef5def3b08fe15a53be89/third_party/blink/renderer/modules/webgl/webgl_context_factory.cc#L110-L128)

```cpp
  if (attribs.desynchronized) {
    UseCounter::Count(execution_context,
                      WebFeature::kHTMLCanvasElementLowLatency_WebGL);
    UseCounter::CountWebDXFeature(
        execution_context, is_webgl2_ ? WebDXFeature::kWebgl2Desynchronized
                                      : WebDXFeature::kWebglDesynchronized);
    UseCounter::Count(
        execution_context,
        attribs.preserve_drawing_buffer
            ? WebFeature::kHTMLCanvasElementLowLatency_WebGL_Preserve
            : WebFeature::kHTMLCanvasElementLowLatency_WebGL_Discard);
  }

  if (is_webgl2_) {
    return Initialize(MakeGarbageCollected<WebGL2RenderingContext>(
        host, std::move(context_provider), context_info, attribs));
  } else {
    return Initialize(MakeGarbageCollected<WebGLRenderingContext>(
        host, std::move(context_provider), context_info, attribs));
```

## webgl_rendering_context_base.cc

[源码 1530–1552](https://github.com/chromium/chromium/blob/255110285a105ec6d1bef5def3b08fe15a53be89/third_party/blink/renderer/modules/webgl/webgl_rendering_context_base.cc#L1530-L1552)

```cpp
    std::unique_ptr<WebGraphicsContext3DProvider> context_provider,
    const Platform::WebGLContextInfo& context_info) {
  const CanvasContextCreationAttributesCore& attrs = CreationAttributes();
  bool premultiplied_alpha = attrs.premultiplied_alpha;
  bool want_alpha_channel = attrs.alpha;
  bool want_depth_buffer = attrs.depth;
  bool want_stencil_buffer = attrs.stencil;
  bool want_antialiasing = attrs.antialias;
  bool desynchronized = attrs.desynchronized;
  DrawingBuffer::PreserveDrawingBuffer preserve = attrs.preserve_drawing_buffer
                                                      ? DrawingBuffer::kPreserve
                                                      : DrawingBuffer::kDiscard;

  gl::GpuPreference gpu_preference =
      PowerPreferenceToGpuPreference(attrs.power_preference);

  ScopedPixelLocalStorageInterrupt scoped_pls_interrupt(this);
  return DrawingBuffer::Create(
      std::move(context_provider), context_info, this, ClampedCanvasSize(),
      premultiplied_alpha, want_alpha_channel, want_depth_buffer,
      want_stencil_buffer, want_antialiasing, desynchronized, preserve,
      context_type_, drawing_buffer_color_space_,
      drawing_buffer_tone_mapping_hdr_metadata_, gpu_preference);
```

[源码 1810–1855](https://github.com/chromium/chromium/blob/255110285a105ec6d1bef5def3b08fe15a53be89/third_party/blink/renderer/modules/webgl/webgl_rendering_context_base.cc#L1810-L1855)

```cpp

scoped_refptr<ExportedCanvasResource>
WebGLRenderingContextBase::GetResourceForPushFrame(
    bool& should_call_push_frame) {
  should_call_push_frame = false;
  TRACE_EVENT0("blink", "WebGLRenderingContextBase::GetResourceForPushFrame");
  DCHECK(Host());
  DCHECK(Host()->IsOffscreenCanvas());
  if (isContextLost() || !GetDrawingBuffer()) {
    return nullptr;
  }

  ClearIfComposited(kClearCallerOther);

  if (base::FeatureList::IsEnabled(kWebGLDirectCompositorResourceExport)) {
    // OffscreenCanvas::PushFrameIfNeeded() has already decided that a frame
    // must be pushed (via `needs_push_frame_`), so force export even if
    // `DrawingBuffer::contents_changed_` was cleared in the interim (e.g., by
    // `transferToImageBitmap()` after `Reshape()` or a draw). Previously,
    // `ExportCanvasResource()` returned nullptr in that case and fell through
    // to `CopyRenderingResultsFromDrawingBufferToResource()`, which exported
    // the current back buffer unconditionally.
    auto canvas_resource =
        GetDrawingBuffer()->ExportCanvasResource(/*force_export=*/true);
    if (canvas_resource) {
      should_call_push_frame = true;
    }
    MarkLayerComposited();
    return canvas_resource;
  }

  if (GetDrawingBuffer()->IsUsingGpuCompositing()) {
    // Export the DrawingBuffer's SI directly if possible.
    if (auto canvas_resource = GetDrawingBuffer()->ExportCanvasResource()) {
      should_call_push_frame = true;
      MarkLayerComposited();
      return canvas_resource;
    }
  }

  // The above call to ExportCanvasResource() might have resulted in the context
  // getting destroyed, so we need to recheck.
  if (isContextLost() || !GetDrawingBuffer()) {
    return nullptr;
  }

```

[源码 3958–3976](https://github.com/chromium/chromium/blob/255110285a105ec6d1bef5def3b08fe15a53be89/third_party/blink/renderer/modules/webgl/webgl_rendering_context_base.cc#L3958-L3976)

```cpp
WebGLContextAttributes* WebGLRenderingContextBase::getContextAttributes()
    const {
  if (isContextLost())
    return nullptr;

  WebGLContextAttributes* result =
      ToWebGLContextAttributes(CreationAttributes());

  // Some requested attributes may not be honored, so we need to query the
  // underlying context/drawing buffer and adjust accordingly.
  if (CreationAttributes().depth && !GetDrawingBuffer()->HasDepthBuffer())
    result->setDepth(false);
  if (CreationAttributes().stencil && !GetDrawingBuffer()->HasStencilBuffer())
    result->setStencil(false);
  result->setAntialias(GetDrawingBuffer()->Multisample());
  result->setXrCompatible(xr_compatible_);
  result->setDesynchronized(Host()->LowLatencyEnabled());
  return result;
}
```

## canvas_rendering_context_host.h

[源码 119–120](https://github.com/chromium/chromium/blob/255110285a105ec6d1bef5def3b08fe15a53be89/third_party/blink/renderer/core/html/canvas/canvas_rendering_context_host.h#L119-L120)

```cpp
  virtual bool LowLatencyEnabled() const { return false; }
  virtual bool IsPrinting() const { return false; }
```

## canvas_utils.cc

[源码 193–215](https://github.com/chromium/chromium/blob/255110285a105ec6d1bef5def3b08fe15a53be89/third_party/blink/renderer/platform/graphics/gpu/canvas_utils.cc#L193-L215)

```cpp
bool LowLatencyUsageSupportedForWebGL(gpu::SharedImageInterface* sii) {
  if (g_low_latency_usage_supported_for_webgl_for_testing) {
    return g_low_latency_usage_supported_for_webgl_for_testing.value();
  }

#if BUILDFLAG(IS_ANDROID)
  return LowLatencyUsageSupportedForCanvas();
#elif BUILDFLAG(IS_CHROMEOS)
  // Whether WebGL canvases should be given low-latency usage is specified on a
  // per-board basis by passing (or not) the relevant command-line flag.
  static const bool enabled = base::CommandLine::ForCurrentProcess()->HasSwitch(
      blink::switches::kEnableOverlaysAndLowLatencyUsageForWebGL);
  return enabled;
#elif BUILDFLAG(IS_WIN)
  return sii && sii->GetCapabilities().shared_image_swap_chain;
#else
  // NOTE: crbug.com/41435781 would need to be resolved in order to support
  // low-latency usage on Mac (currently setting the desynchronized attribute
  // on a canvas is a no-op on Mac). If/once that bug is resolved, determine
  // whether this method can then return true on Apple if
  // IsDelegatedCompositingEnabled() holds.
  return false;
#endif
```

## drawing_buffer.cc

[源码 284–289](https://github.com/chromium/chromium/blob/255110285a105ec6d1bef5def3b08fe15a53be89/third_party/blink/renderer/platform/graphics/gpu/drawing_buffer.cc#L284-L289)

```cpp
      requested_format_(want_alpha_channel ? GL_RGBA8 : GL_RGB8),
      context_info_(context_info),
      can_use_low_latency_(desynchronized &&
                           LowLatencyUsageSupportedForWebGL(
                               ContextProvider()->SharedImageInterface())),
      want_depth_(want_depth),
```

[源码 575–585](https://github.com/chromium/chromium/blob/255110285a105ec6d1bef5def3b08fe15a53be89/third_party/blink/renderer/platform/graphics/gpu/drawing_buffer.cc#L575-L585)

```cpp
  // Specify the buffer that we will put in the mailbox.
  scoped_refptr<ColorBuffer> color_buffer_for_mailbox;
  if (preserve_drawing_buffer_ == kDiscard) {
    // Send the old backbuffer directly into the mailbox, and allocate
    // (or recycle) a new backbuffer.
    color_buffer_for_mailbox = back_color_buffer_;
    back_color_buffer_ = CreateOrRecycleColorBuffer();
    if (!back_color_buffer_) {
      // Context is likely lost.
      return nullptr;
    }
```

[源码 866–889](https://github.com/chromium/chromium/blob/255110285a105ec6d1bef5def3b08fe15a53be89/third_party/blink/renderer/platform/graphics/gpu/drawing_buffer.cc#L866-L889)

```cpp
scoped_refptr<ExportedCanvasResource>
DrawingBuffer::ExportLowLatencyCanvasResource() {
  if (destruction_in_progress_ || context_loss_pending_) {
    return nullptr;
  }
  gpu::SyncToken sync_token;
  if (contents_changed_) {
    ScopedStateRestorer scoped_state_restorer(this);
    ResolveIfNeeded(kDiscardAllowed);

    // Restart SharedImage access on the back buffer to ensure a write fence is
    // generated on it to guarantee display reads this frame completely.
    // Display may still read parts of subsequent frames, which is okay.
    sync_token = back_color_buffer_->EndAccess();
    back_color_buffer_->BeginAccess(gpu::SyncToken(), /*readonly=*/false);
  }

  return base::MakeRefCounted<ExportedCanvasResource>(
      back_color_buffer_->shared_image, sync_token,
      viz::TransferableResource::ResourceSource::kDrawingBuffer, hdr_metadata_,
      context_provider_->GetWeakPtr(), /*accelerated_raster=*/true,
      /*wait_sync_token=*/base::NullCallback(), viz::ReleaseCallback(),
      /*use_legacy_external_canvas_resource_bitmap_path=*/true);
}
```

[源码 2224–2230](https://github.com/chromium/chromium/blob/255110285a105ec6d1bef5def3b08fe15a53be89/third_party/blink/renderer/platform/graphics/gpu/drawing_buffer.cc#L2224-L2230)

```cpp
      if (IsScanoutSupportedForCanvasWithFormat(color_buffer_format_, caps)) {
#endif
        usage = usage | gpu::SHARED_IMAGE_USAGE_SCANOUT;
        if (can_use_low_latency_) {
          usage = usage | gpu::SHARED_IMAGE_USAGE_CONCURRENT_READ_WRITE;
        }
#if !BUILDFLAG(IS_WIN)
```

## d3d_image_backing_factory.cc

[源码 667–690](https://github.com/chromium/chromium/blob/255110285a105ec6d1bef5def3b08fe15a53be89/gpu/command_buffer/service/shared_image/d3d_image_backing_factory.cc#L667-L690)

```cpp
    SurfaceHandle surface_handle,
    bool is_thread_safe) {
  const auto format = si_info.format;
  const auto size = si_info.size;
  const auto usage = si_info.usage;
  if (usage.Has(SHARED_IMAGE_USAGE_CONCURRENT_READ_WRITE)) {
    Microsoft::WRL::ComPtr<IDXGISwapChain3> swap_chain;
    Microsoft::WRL::ComPtr<ID3D11Texture2D> back_buffer_texture;
    Microsoft::WRL::ComPtr<ID3D11Texture2D> front_buffer_texture;
    if (!CreateSwapChainInternal(swap_chain, back_buffer_texture,
                                 front_buffer_texture, format, size)) {
      return nullptr;
    }

    auto backing = D3DImageBacking::CreateFromSwapChainBuffers(
        mailbox, format, size, si_info.color_space, si_info.surface_origin,
        si_info.alpha_type, usage, std::move(back_buffer_texture),
        std::move(front_buffer_texture), swap_chain, gl_format_caps_);
    if (!backing) {
      return nullptr;
    }
    backing->SetCleared();

    return std::move(backing);
```

## d3d_image_backing.cc

[源码 2205–2222](https://github.com/chromium/chromium/blob/255110285a105ec6d1bef5def3b08fe15a53be89/gpu/command_buffer/service/shared_image/d3d_image_backing.cc#L2205-L2222)

```cpp
bool D3DImageBacking::ValidateBeginAccess(bool write_access) const {
  if (usage().Has(SHARED_IMAGE_USAGE_CONCURRENT_READ_WRITE)) {
    // If this backing is being used for concurrent read/write, the only
    // access pattern that's not allowed is concurrent writes.
    if (in_write_access_ && write_access) {
      LOG(ERROR) << "Already being accessed for write";
      return false;
    }
    return true;
  }

  if (in_write_access_) {
    LOG(ERROR) << "Already being accessed for write";
    return false;
  }
  if (write_access && num_readers_ > 0) {
    LOG(ERROR) << "Already being accessed for read";
    return false;
```

[源码 2259–2272](https://github.com/chromium/chromium/blob/255110285a105ec6d1bef5def3b08fe15a53be89/gpu/command_buffer/service/shared_image/d3d_image_backing.cc#L2259-L2272)

```cpp
    // If this backing is holding both buffers of a swapchain (i.e., being used
    // for concurrent read/write), ensure that the contents of the write are
    // presented as soon as possible by calling Present() on the swapchain. Note
    // that it is necessary to do this here rather than in EndAccessD3D() to
    // ensure that this executes if Graphite is being used.
    if (swap_chain_front_buffer_texture_) {
      PresentSwapChain();

      // Copy from front buffer to back buffer to ensure that contents are
      // preserved for subsequent reads from the back buffer.
      Microsoft::WRL::ComPtr<ID3D11DeviceContext> device_context;
      texture_d3d11_device_->GetImmediateContext(&device_context);
      device_context->CopyResource(d3d11_texture_.Get(),
                                   swap_chain_front_buffer_texture_.Get());
```

[源码 2289–2307](https://github.com/chromium/chromium/blob/255110285a105ec6d1bef5def3b08fe15a53be89/gpu/command_buffer/service/shared_image/d3d_image_backing.cc#L2289-L2307)

```cpp
bool D3DImageBacking::PresentSwapChain() {
  AutoLock auto_lock(this);
  if (!swap_chain_) {
    LOG(ERROR) << "Backing is not holding swap chain";
    return false;
  }

  // Flush any deferred Graphite submits before presentation.
  FlushGraphiteCommandsIfNeeded();

  TRACE_EVENT1("gpu", "D3DImageBacking::PresentSwapChain", "has_alpha",
               !SkAlphaTypeIsOpaque(alpha_type()));
  constexpr UINT kFlags = DXGI_PRESENT_ALLOW_TEARING;
  constexpr DXGI_PRESENT_PARAMETERS kParams = {};
  HRESULT hr = swap_chain_->Present1(/*interval=*/0, kFlags, &kParams);
  if (FAILED(hr)) {
    LOG(ERROR) << "Present1 failed with error " << std::hex << hr;
    return false;
  }
```

## VideoFrame 导入和 OffscreenCanvas 输出

- `TexImageHelperVideoFrame` 先克隆浏览器内部帧句柄，再进入媒体帧上传。GPU 上传入口受纹理类型、格式、色彩空间、源范围和设备能力约束。[WebGL VideoFrame 导入](https://github.com/chromium/chromium/blob/255110285a105ec6d1bef5def3b08fe15a53be89/third_party/blink/renderer/modules/webgl/webgl_rendering_context_base.cc#L6675-L6757)
- SharedImage 的 GL 直拷 API 有纹理拷贝和 Skia 两条实现。两条都以源同步令牌开始只读访问，并返回结束访问的同步回调。媒体读取同步更新解码帧 release token，开启 read-lock fence 时持有该帧至 GPU 完成。因此 JS 调用返回或应用关闭 `VideoFrame` 的时刻只描述应用侧生命周期。设备实际采用的 backing 和读取分支仍待验证。[GL SharedImage 拷贝](https://github.com/chromium/chromium/blob/255110285a105ec6d1bef5def3b08fe15a53be89/gpu/command_buffer/client/gles2_implementation.cc#L464-L561) · [媒体帧读取同步](https://github.com/chromium/chromium/blob/255110285a105ec6d1bef5def3b08fe15a53be89/media/gfx/paint_canvas_video_renderer.cc#L1360-L1385)
- OffscreenCanvas 的 `GetResourceForPushFrame` 将 DrawingBuffer 资源交给合成器。DOM Canvas 在应用侧的显示顺序、WebGL 提交成功、GPU fence 完成和屏幕扫描输出各自发生在不同阶段。原包确认前两段执行域与提交状态，缺少 Windows 实际显示路径的逐帧证据。[OffscreenCanvas 资源导出](https://github.com/chromium/chromium/blob/255110285a105ec6d1bef5def3b08fe15a53be89/third_party/blink/renderer/modules/webgl/webgl_rendering_context_base.cc#L1810-L1855)

## Windows 解码纹理与合成的独立同步点

这些实现均固定在上面的 Chromium 提交。WebView2 的部署版本与设备实际选择的分支需要现场运行时证据。

- **解码表面。** `TextureSelector` 根据驱动规避规则和输出格式选择绑定原表面或复制到独立纹理。切到复制分支时仍可保留 NV12，复制结果使用单独的 D3D11 输出纹理。媒体日志写出 `D3DVideoDecoder is binding textures` 或 `D3DVideoDecoder is copying textures`，可在支持媒体日志的宿主核对实际选择。[NV12 格式选择](https://github.com/chromium/chromium/blob/255110285a105ec6d1bef5def3b08fe15a53be89/media/gpu/windows/d3d11_texture_selector.cc#L106-L122) · [绑定与复制分支](https://github.com/chromium/chromium/blob/255110285a105ec6d1bef5def3b08fe15a53be89/media/gpu/windows/d3d11_texture_selector.cc#L191-L216) · [复制输出纹理](https://github.com/chromium/chromium/blob/255110285a105ec6d1bef5def3b08fe15a53be89/media/gpu/windows/d3d11_texture_selector.cc#L246-L282)
- **WebGL 导入。** 直接 SharedImage 拷贝接收源帧的 acquire sync token，并交由 `SynchronizeVideoFrameRead` 更新 release token。源帧无法直拷时可先走单平面 RGB SharedImage，再用该中间图像的 sync token 拷入 GL。两类导入均位于绘制到默认 framebuffer 之前，JS 的完整上传计数对实际分支缺证。[直接及中间路径选择](https://github.com/chromium/chromium/blob/255110285a105ec6d1bef5def3b08fe15a53be89/third_party/blink/renderer/modules/webgl/webgl_rendering_context_base.cc#L6838-L6876) · [中间图像读写同步](https://github.com/chromium/chromium/blob/255110285a105ec6d1bef5def3b08fe15a53be89/third_party/blink/renderer/modules/webgl/webgl_rendering_context_base.cc#L308-L363)
- **D3D backing 访问。** Chromium 按设备与资源选择同步。跨设备 fence 路径在读前承接前次写入，写前还等未完成的读取。D3D11 共享句柄路径包含 `AcquireKeyedMutex`，在 backing 使用 keyed mutex 时结束访问会释放它。带 DComp texture 的写入还要承接其可用栅栏。WebGL 侧同步令牌与这些 Windows 资源访问规则都需要满足。[等待栅栏](https://github.com/chromium/chromium/blob/255110285a105ec6d1bef5def3b08fe15a53be89/gpu/command_buffer/service/shared_image/d3d_image_backing.cc#L1321-L1395) · [D3D 访问入口](https://github.com/chromium/chromium/blob/255110285a105ec6d1bef5def3b08fe15a53be89/gpu/command_buffer/service/shared_image/d3d_image_backing.cc#L1840-L1874) · [结束访问](https://github.com/chromium/chromium/blob/255110285a105ec6d1bef5def3b08fe15a53be89/gpu/command_buffer/service/shared_image/d3d_image_backing.cc#L1916-L1955)
- **Canvas → Viz。** `OffscreenCanvas::PushFrame` 把同一导出资源分别交给占位 Canvas 和 compositor dispatcher。后者为资源生成 ID，在 SharedImage 接口可用时验证 sync token，并在归还时调用 `EndDisplayCompositorAccess`。待提交帧过多、错过 BeginFrame 截止时间或被节流时，dispatcher 会报告 `DidNotProduceFrame`。这些分支解释整帧保持的可能路径，混入旧像素需要像素证据。[两条输出交付](https://github.com/chromium/chromium/blob/255110285a105ec6d1bef5def3b08fe15a53be89/third_party/blink/renderer/core/offscreencanvas/offscreen_canvas.cc#L810-L846) · [资源提交](https://github.com/chromium/chromium/blob/255110285a105ec6d1bef5def3b08fe15a53be89/third_party/blink/renderer/platform/graphics/canvas_resource_dispatcher.cc#L140-L181) · [BeginFrame](https://github.com/chromium/chromium/blob/255110285a105ec6d1bef5def3b08fe15a53be89/third_party/blink/renderer/platform/graphics/canvas_resource_dispatcher.cc#L243-L285) · [资源归还](https://github.com/chromium/chromium/blob/255110285a105ec6d1bef5def3b08fe15a53be89/third_party/blink/renderer/platform/graphics/canvas_resource_dispatcher.cc#L313-L326)
- **Windows 选层与呈现。** 专用 overlay 处理器以 video quad 或低延迟 Canvas 作为候选，Windows 还另有 delegated compositing 分支。因此常规 Canvas 仍可能经 DirectComposition 送显。固定版本在 DComp 层树提交成功后返回 `SWAP_ACK`，呈现回调按 VSync 发出，GPU 完成资格仍有源码 TODO。二者提供时序证据，屏幕上的像素需单独观测。[overlay 资格](https://github.com/chromium/chromium/blob/255110285a105ec6d1bef5def3b08fe15a53be89/components/viz/service/display/dc_layer_overlay.cc#L447-L481) · [委托合成与普通回退](https://github.com/chromium/chromium/blob/255110285a105ec6d1bef5def3b08fe15a53be89/components/viz/service/display/overlay_processor_win.cc#L168-L205) · [DComp 提交](https://github.com/chromium/chromium/blob/255110285a105ec6d1bef5def3b08fe15a53be89/ui/gl/dcomp_presenter.cc#L203-L248) · [VSync 回调](https://github.com/chromium/chromium/blob/255110285a105ec6d1bef5def3b08fe15a53be89/ui/gl/dcomp_presenter.cc#L319-L334)
- **AMD 历史规避项。** 规则 219 对 Windows AMD 驱动低于 `23.20.826.5120` 关闭 DXGI 视频零拷贝。规则 277 与 278 对指定驱动 `8.17.10.1129` 或设备 `0x6900` 关闭 DirectComposition 视频 overlay。Chromium 对这两段分别维护设备条件。现有 APU 家族信息来自用户反馈，实际驱动与匹配情况另需取证。[零拷贝规则](https://github.com/chromium/chromium/blob/255110285a105ec6d1bef5def3b08fe15a53be89/gpu/config/gpu_driver_bug_list.json#L574-L588) · [overlay 规则](https://github.com/chromium/chromium/blob/255110285a105ec6d1bef5def3b08fe15a53be89/gpu/config/gpu_driver_bug_list.json#L867-L895)

## D3D 解码表面归还与复用

- D3D 解码带客户端占用计数。发布帧时，`OutputResult` 增加占用，把处理后的 SharedImage 包成 VideoFrame，并绑定归还回调。双重检查客户端占用和解码图片占用之后，`GetPicture` 才能复用该表面。[可复用条件](https://github.com/chromium/chromium/blob/255110285a105ec6d1bef5def3b08fe15a53be89/media/gpu/windows/d3d_video_decoder.cc#L840-L848) · [VideoFrame 发布](https://github.com/chromium/chromium/blob/255110285a105ec6d1bef5def3b08fe15a53be89/media/gpu/windows/d3d_video_decoder.cc#L860-L906)
- 归还链上的 `D3DVideoFrameMailboxReleaseHelper` 先等待 `GetSyncTokensForVideoFrame` 返回的同步令牌，再运行归还回调。解码器收到回调后才解除客户端占用。JS 的 close 调用和 Worker ACK 分别描述句柄释放及应用处理进度，解码池的安全复用由上述原生生命周期决定。[等待释放同步令牌](https://github.com/chromium/chromium/blob/255110285a105ec6d1bef5def3b08fe15a53be89/media/gpu/windows/d3d_video_frame_mailbox_release_helper.cc#L53-L70) · [取消占用](https://github.com/chromium/chromium/blob/255110285a105ec6d1bef5def3b08fe15a53be89/media/gpu/windows/d3d_video_decoder.cc#L437-L448)
- 绑定路径以 scoped write access 发布纹理，若有解码 fence 则在结束写访问前交给 SharedImage。复制路径在必要时先等解码 fence，再对独立输出纹理执行 `VideoProcessorBlt` 后结束写访问。NV12 和 P010 还能声明 scanout 用途，原生 video 与 WebGL 因而可以从同一类解码表面走各自的后续呈现路径。[共享写访问](https://github.com/chromium/chromium/blob/255110285a105ec6d1bef5def3b08fe15a53be89/media/gpu/windows/d3d_texture_wrapper.cc#L54-L84) · [复制及等待](https://github.com/chromium/chromium/blob/255110285a105ec6d1bef5def3b08fe15a53be89/media/gpu/windows/d3d11_copying_texture_wrapper.cc#L78-L135) · [共享用途](https://github.com/chromium/chromium/blob/255110285a105ec6d1bef5def3b08fe15a53be89/media/gpu/windows/d3d_texture_wrapper.cc#L165-L182)

