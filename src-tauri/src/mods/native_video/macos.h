#include <stdint.h>
#include <stddef.h>

// 所有时间使用 CACurrentMediaTime 的单调毫秒。
typedef struct {
    uint32_t rtp, ssrc, width, height, decoded_count, replaced_count, submit_count;
    int32_t status;
    double ingress, decode_start, decoded, submitted, presented, target;
} XbxPresent;
typedef void (*XbxReceipt)(const void *, const XbxPresent *);
typedef void (*XbxRelease)(const void *);
double xbx_mac_clock(void);
void *xbx_mac_open(void *webview, const void *context, XbxReceipt receipt, XbxRelease release);
int32_t xbx_mac_frame(void *session, const uint8_t *data, size_t size, const XbxPresent *frame, uint32_t key);
void xbx_mac_close(void *session);
