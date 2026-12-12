#ifndef XBX_RTC_BRIDGE_H_
#define XBX_RTC_BRIDGE_H_

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct XbxRtcSession XbxRtcSession;

typedef struct XbxIceServer {
  const char* const* urls;
  size_t url_count;
  const char* username;
  const char* credential;
} XbxIceServer;

typedef struct XbxRtcSessionConfig {
  const char* field_trials;
  // 0 = LightweightPlaceholder, 1 = DirectSuccess
  int32_t decoder_ack_mode;
  uint64_t decoder_error_pli_cooldown_ms;
  // 0 = SystemGuarded, 1 = Dummy
  int32_t audio_device_mode;
  bool microphone_enabled;
  bool disable_audio_processing;
  // < 0 表示保持 libwebrtc 默认自适应抖动缓冲
  double video_jitter_min_delay_ms;
  double audio_jitter_min_delay_ms;
  // 仅用于真实双端回环测试：挂载合成 H.264 发送编码器
  bool enable_loopback_h264_sender;
  const XbxIceServer* ice_servers;
  size_t ice_server_count;
} XbxRtcSessionConfig;

typedef struct XbxEncodedVideoFrame {
  const uint8_t* data;
  size_t len;
  uint32_t rtp_timestamp;
  uint32_t width;
  uint32_t height;
  bool is_keyframe;
  uint32_t ssrc;
  int32_t qp;
  int64_t capture_time_ms;
  int64_t receive_time_us;
  int64_t first_packet_time_us;
  int64_t last_packet_time_us;
  uint32_t packet_count;
} XbxEncodedVideoFrame;

typedef struct XbxAudioGuardState {
  bool microphone_enabled;
  bool recording_initialized;
  bool recording_active;
  bool playout_initialized;
  bool playout_active;
  bool local_audio_track_bound;
  uint64_t blocked_recording_calls;
} XbxAudioGuardState;

typedef struct XbxRtcStatsSnapshot {
  uint64_t video_frames_received;
  uint64_t video_frames_decoded;
  uint64_t video_frames_dropped;
  uint64_t video_key_frames_decoded;
  uint64_t video_packets_received;
  int64_t video_packets_lost;
  uint64_t video_nack_count;
  uint64_t video_pli_count;
  uint64_t video_fir_count;
  uint64_t video_bytes_received;
  double video_fps;
  double video_jitter_ms;
  double video_jitter_buffer_delay_ms;
  double video_jitter_buffer_target_delay_ms;
  double video_jitter_buffer_min_delay_ms;
  uint64_t video_freeze_count;
  double video_total_freezes_duration_ms;
  uint64_t audio_packets_received;
  int64_t audio_packets_lost;
  double audio_jitter_ms;
  double audio_jitter_buffer_delay_ms;
  double current_rtt_ms;
  double available_incoming_bitrate_bps;
  bool has_selected_candidate_pair;
} XbxRtcStatsSnapshot;

typedef struct XbxRtcCallbacks {
  void* user_data;
  void (*on_connection_state)(void* user_data, int32_t state);
  void (*on_ice_connection_state)(void* user_data, int32_t state);
  void (*on_ice_gathering_state)(void* user_data, int32_t state);
  void (*on_ice_candidate)(void* user_data,
                           const char* candidate,
                           const char* sdp_mid,
                           int32_t sdp_mline_index);
  void (*on_video_frame)(void* user_data, const XbxEncodedVideoFrame* frame);
  void (*on_data_channel_state)(void* user_data,
                                const char* label,
                                int32_t state);
  void (*on_data_channel_message)(void* user_data,
                                  const char* label,
                                  const uint8_t* data,
                                  size_t len,
                                  bool is_binary);
  void (*on_log)(void* user_data, int32_t level, const char* message);
} XbxRtcCallbacks;

XbxRtcSession* xbx_rtc_session_create(const XbxRtcSessionConfig* cfg,
                                      const XbxRtcCallbacks* callbacks,
                                      char* err_buf,
                                      size_t err_cap);

void xbx_rtc_session_destroy(XbxRtcSession* session);

int32_t xbx_rtc_session_add_recv_transceivers(XbxRtcSession* session,
                                              bool video_recvonly,
                                              bool audio_sendrecv,
                                              char* err_buf,
                                              size_t err_cap);

int32_t xbx_rtc_session_create_data_channel(XbxRtcSession* session,
                                            const char* label,
                                            const char* protocol,
                                            bool ordered,
                                            int32_t max_retransmits,
                                            char* err_buf,
                                            size_t err_cap);

int32_t xbx_rtc_session_create_offer(XbxRtcSession* session,
                                     bool ice_restart,
                                     char** out_sdp,
                                     char* err_buf,
                                     size_t err_cap);

int32_t xbx_rtc_session_create_answer(XbxRtcSession* session,
                                      char** out_sdp,
                                      char* err_buf,
                                      size_t err_cap);

int32_t xbx_rtc_session_set_local_description(XbxRtcSession* session,
                                              const char* sdp_type,
                                              const char* sdp,
                                              char* err_buf,
                                              size_t err_cap);

int32_t xbx_rtc_session_set_remote_description(XbxRtcSession* session,
                                               const char* sdp_type,
                                               const char* sdp,
                                               char* err_buf,
                                               size_t err_cap);

int32_t xbx_rtc_session_add_ice_candidate(XbxRtcSession* session,
                                          const char* candidate,
                                          const char* sdp_mid,
                                          int32_t sdp_mline_index,
                                          char* err_buf,
                                          size_t err_cap);

int32_t xbx_rtc_session_send_data(XbxRtcSession* session,
                                  const char* label,
                                  const uint8_t* data,
                                  size_t len,
                                  bool is_binary,
                                  char* err_buf,
                                  size_t err_cap);

uint64_t xbx_rtc_session_data_channel_buffered_amount(XbxRtcSession* session,
                                                      const char* label);

int32_t xbx_rtc_session_set_video_jitter_min_delay_ms(XbxRtcSession* session,
                                                      double delay_ms);

int32_t xbx_rtc_session_set_audio_jitter_min_delay_ms(XbxRtcSession* session,
                                                      double delay_ms);

int32_t xbx_rtc_session_request_keyframe(XbxRtcSession* session);

int32_t xbx_rtc_session_set_microphone_enabled(XbxRtcSession* session,
                                               bool enabled);

int32_t xbx_rtc_session_set_audio_output(XbxRtcSession* session,
                                         bool muted,
                                         double volume);

int32_t xbx_rtc_session_get_audio_guard_state(XbxRtcSession* session,
                                              XbxAudioGuardState* out_state);

int32_t xbx_rtc_session_get_stats(XbxRtcSession* session,
                                  XbxRtcStatsSnapshot* out_stats,
                                  char* err_buf,
                                  size_t err_cap);

int32_t xbx_rtc_session_push_loopback_h264_frame(XbxRtcSession* session,
                                                 const uint8_t* annexb_data,
                                                 size_t len,
                                                 uint32_t width,
                                                 uint32_t height,
                                                 bool is_keyframe,
                                                 uint32_t rtp_timestamp,
                                                 char* err_buf,
                                                 size_t err_cap);

void xbx_rtc_free_string(char* ptr);

#ifdef __cplusplus
}
#endif

#endif  // XBX_RTC_BRIDGE_H_
