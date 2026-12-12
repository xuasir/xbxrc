#pragma once
#include <stddef.h>
#include <stdint.h>

typedef struct {
    uint32_t rtp, ssrc, width, height, decoded_count, replaced_count, submit_count;
    int32_t status;
    double ingress, decode_start, decoded, submitted, gpu_completed, presented, target;
    uint32_t format_epoch, effect_epoch, display_clock_epoch, sr_active;
    uint64_t allocated_texture_bytes;
    uint32_t frame_kind;
    uint32_t fg_work_height;
    float fg_gpu_ms;
    uint32_t fg_scene_cut;
} XbxPresent;

typedef struct {
    uint32_t fit_mode;
    uint32_t sharpen_mode;
    uint32_t flags;
    uint32_t effect_epoch;
    float sharpen_strength;
    uint32_t sr_mode;
    uint32_t sr_output_width;
    uint32_t sr_output_height;
    uint64_t sr_budget_bytes;
    float color_row0[4];
    float color_row1[4];
    float color_row2[4];
    float color_offset[4];
    uint32_t fg_enabled;
    uint32_t fg_hold_slots;
    uint32_t fg_work_height;
    uint32_t fg_degrade_level;
} XbxRenderParams;

_Static_assert(sizeof(XbxPresent) == 128, "XbxPresent layout must match Rust PresentReceipt");
_Static_assert(sizeof(XbxRenderParams) == 120, "XbxRenderParams layout must match Rust ShaderRenderParams");
typedef struct {
    uint32_t epoch;
    uint32_t sample_count;
    uint32_t maximum_hz;
    double sampled_at_ms;
    double next_display_at_ms;
    double interval_ms;
} XbxDisplayClock;

typedef struct {
    uint32_t width;
    uint32_t height;
    uint8_t *rgba;
    size_t rgba_len;
} XbxCaptureOutput;

typedef void (*XbxReceipt)(const void *context, const XbxPresent *event);
typedef void (*XbxRelease)(const void *context);

double xbx_mac_clock(void);
void *xbx_mac_open(
    void *webview,
    const char *shader_source,
    size_t shader_len,
    const void *context,
    XbxReceipt receipt,
    XbxRelease release
);
int32_t xbx_mac_frame(
    void *session,
    const uint8_t *data,
    size_t size,
    const XbxPresent *info,
    uint32_t key
);
int32_t xbx_mac_update_config(void *session, const XbxRenderParams *params);
int32_t xbx_mac_set_overlay_visible(void *session, uint32_t visible);
int32_t xbx_mac_capture(void *session, XbxCaptureOutput *out);
void xbx_mac_capture_free(uint8_t *rgba);
void xbx_mac_display_clock(void *session, XbxDisplayClock *out);
void xbx_mac_close(void *session);
