#include "xbx_rtc_bridge.h"

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstring>
#include <deque>
#include <future>
#include <limits>
#include <memory>
#include <mutex>
#include <optional>
#include <string>
#include <unordered_map>
#include <utility>
#include <vector>

#include "api/audio/audio_device.h"
#include "api/audio/audio_processing.h"
#include "api/audio/builtin_audio_processing_builder.h"
#include "api/audio/create_audio_device_module.h"
#include "api/audio_codecs/builtin_audio_decoder_factory.h"
#include "api/audio_codecs/builtin_audio_encoder_factory.h"
#include "api/create_peerconnection_factory.h"
#include "api/data_channel_interface.h"
#include "api/environment/environment_factory.h"
#include "api/field_trials.h"
#include "api/jsep.h"
#include "api/make_ref_counted.h"
#include "api/media_stream_interface.h"
#include "api/media_types.h"
#include "api/peer_connection_interface.h"
#include "api/rtp_packet_info.h"
#include "api/rtp_receiver_interface.h"
#include "api/rtp_transceiver_direction.h"
#include "api/rtp_transceiver_interface.h"
#include "api/scoped_refptr.h"
#include "api/stats/rtc_stats_collector_callback.h"
#include "api/stats/rtc_stats_report.h"
#include "api/stats/rtcstats_objects.h"
#include "api/video/encoded_image.h"
#include "api/video/i420_buffer.h"
#include "api/video/video_codec_type.h"
#include "api/video/video_frame.h"
#include "api/video/video_frame_type.h"
#include "api/video_codecs/sdp_video_format.h"
#include "api/video_codecs/video_decoder.h"
#include "api/video_codecs/video_decoder_factory.h"
#include "api/video_codecs/video_encoder.h"
#include "api/video_codecs/video_encoder_factory.h"
#include "media/base/adapted_video_track_source.h"
#include "modules/video_coding/include/video_codec_interface.h"
#include "modules/video_coding/include/video_error_codes.h"
#include "rtc_base/copy_on_write_buffer.h"
#include "rtc_base/logging.h"
#include "rtc_base/ssl_adapter.h"
#include "rtc_base/thread.h"
#if defined(WEBRTC_WIN)
#include "rtc_base/win32_socket_init.h"
#endif

namespace {

using webrtc::AudioDeviceModule;
using webrtc::AudioDeviceObserver;
using webrtc::AudioTransport;
using webrtc::CodecSpecificInfo;
using webrtc::CreateSessionDescriptionObserver;
using webrtc::DataBuffer;
using webrtc::DataChannelInterface;
using webrtc::DataChannelObserver;
using webrtc::DecodedImageCallback;
using webrtc::EncodedImage;
using webrtc::EncodedImageBuffer;
using webrtc::EncodedImageCallback;
using webrtc::Environment;
using webrtc::FieldTrials;
using webrtc::FieldTrialsView;
using webrtc::H264PacketizationMode;
using webrtc::I420Buffer;
using webrtc::IceCandidate;
using webrtc::MediaType;
using webrtc::PeerConnectionDependencies;
using webrtc::PeerConnectionFactoryInterface;
using webrtc::PeerConnectionInterface;
using webrtc::PeerConnectionObserver;
using webrtc::RTCError;
using webrtc::RTCIceCandidatePairStats;
using webrtc::RTCInboundRtpStreamStats;
using webrtc::RTCStatsCollectorCallback;
using webrtc::RTCStatsReport;
using webrtc::RtpReceiverInterface;
using webrtc::RtpTransceiverDirection;
using webrtc::RtpTransceiverInit;
using webrtc::RtpTransceiverInterface;
using webrtc::SdpParseError;
using webrtc::SdpType;
using webrtc::SdpVideoFormat;
using webrtc::SessionDescriptionInterface;
using webrtc::SetLocalDescriptionObserverInterface;
using webrtc::SetRemoteDescriptionObserverInterface;
using webrtc::VideoCodec;
using webrtc::VideoDecoder;
using webrtc::VideoDecoderFactory;
using webrtc::VideoEncoder;
using webrtc::VideoEncoderFactory;
using webrtc::VideoFrame;
using webrtc::VideoFrameType;
using webrtc::scoped_refptr;

constexpr auto kAsyncOpTimeout = std::chrono::seconds(10);

int EnsureRtcInitialized() {
#if defined(WEBRTC_WIN)
  // 独立原生宿主必须自行初始化 Winsock，不能依赖其他模块先使用网络。
  static webrtc::WinsockInitializer winsock;
  if (winsock.error() != 0) {
    return winsock.error();
  }
#endif
  static std::once_flag once;
  std::call_once(once, []() {
    webrtc::InitializeSSL();
    if (const char* lvl = std::getenv("XBX_RTC_LOG_LEVEL")) {
      std::string s(lvl);
      if (s == "verbose") {
        webrtc::LogMessage::LogToDebug(webrtc::LS_VERBOSE);
      } else if (s == "info") {
        webrtc::LogMessage::LogToDebug(webrtc::LS_INFO);
      } else if (s == "warning") {
        webrtc::LogMessage::LogToDebug(webrtc::LS_WARNING);
      } else if (s == "error") {
        webrtc::LogMessage::LogToDebug(webrtc::LS_ERROR);
      }
    }
  });
  return 0;
}

void WriteError(char* err_buf, size_t err_cap, const std::string& msg) {
  if (!err_buf || err_cap == 0) {
    return;
  }
  const size_t n = std::min(msg.size(), err_cap - 1);
  if (n > 0) {
    std::memcpy(err_buf, msg.data(), n);
  }
  err_buf[n] = '\0';
}

char* AllocCString(const std::string& s) {
  char* out = static_cast<char*>(std::malloc(s.size() + 1));
  if (!out) {
    return nullptr;
  }
  std::memcpy(out, s.data(), s.size());
  out[s.size()] = '\0';
  return out;
}

int64_t NowSteadyUs() {
  return std::chrono::duration_cast<std::chrono::microseconds>(
             std::chrono::steady_clock::now().time_since_epoch())
      .count();
}

int64_t NowSteadyMs() { return NowSteadyUs() / 1000; }

std::vector<SdpVideoFormat> SupportedH264Formats() {
  std::vector<SdpVideoFormat> formats;
  const char* profiles[] = {"4d0032", "42e01f", "640032"};
  for (const char* profile : profiles) {
    SdpVideoFormat::Parameters params;
    params["level-asymmetry-allowed"] = "1";
    params["packetization-mode"] = "1";
    params["profile-level-id"] = profile;
    formats.emplace_back("H264", std::move(params));
  }
  return formats;
}

int32_t MapPeerConnectionState(PeerConnectionInterface::PeerConnectionState s) {
  using S = PeerConnectionInterface::PeerConnectionState;
  switch (s) {
    case S::kNew:
      return 0;
    case S::kConnecting:
      return 1;
    case S::kConnected:
      return 2;
    case S::kDisconnected:
      return 3;
    case S::kFailed:
      return 4;
    case S::kClosed:
      return 5;
  }
  return 0;
}

int32_t MapIceConnectionState(PeerConnectionInterface::IceConnectionState s) {
  using S = PeerConnectionInterface::IceConnectionState;
  switch (s) {
    case S::kIceConnectionNew:
      return 0;
    case S::kIceConnectionChecking:
      return 1;
    case S::kIceConnectionConnected:
      return 2;
    case S::kIceConnectionCompleted:
      return 3;
    case S::kIceConnectionFailed:
      return 4;
    case S::kIceConnectionDisconnected:
      return 5;
    case S::kIceConnectionClosed:
      return 6;
    default:
      return 0;
  }
}

int32_t MapIceGatheringState(PeerConnectionInterface::IceGatheringState s) {
  using S = PeerConnectionInterface::IceGatheringState;
  switch (s) {
    case S::kIceGatheringNew:
      return 0;
    case S::kIceGatheringGathering:
      return 1;
    case S::kIceGatheringComplete:
      return 2;
  }
  return 0;
}

int32_t MapDataChannelState(DataChannelInterface::DataState s) {
  using S = DataChannelInterface::DataState;
  switch (s) {
    case S::kConnecting:
      return 0;
    case S::kOpen:
      return 1;
    case S::kClosing:
      return 2;
    case S::kClosed:
      return 3;
  }
  return 3;
}

std::optional<SdpType> ParseSdpType(const char* sdp_type) {
  if (!sdp_type) {
    return std::nullopt;
  }
  if (std::strcmp(sdp_type, "offer") == 0) {
    return SdpType::kOffer;
  }
  if (std::strcmp(sdp_type, "answer") == 0) {
    return SdpType::kAnswer;
  }
  if (std::strcmp(sdp_type, "pranswer") == 0) {
    return SdpType::kPrAnswer;
  }
  if (std::strcmp(sdp_type, "rollback") == 0) {
    return SdpType::kRollback;
  }
  return std::nullopt;
}

// ============================================================================
// 切入点 #5：GuardedAudioDeviceModule
// 默认闭麦时绝不初始化底层物理录音设备，避免蓝牙耳机触发 HFP 降质。
// ============================================================================

class GuardedAudioDeviceModule : public AudioDeviceModule {
 public:
  GuardedAudioDeviceModule(scoped_refptr<AudioDeviceModule> inner,
                           bool microphone_enabled)
      : inner_(std::move(inner)), microphone_enabled_(microphone_enabled) {}

  void SetMicrophoneEnabled(bool enabled) {
    const bool prev = microphone_enabled_.exchange(enabled, std::memory_order_acq_rel);
    if (prev && !enabled && inner_) {
      if (inner_->Recording()) {
        inner_->StopRecording();
      }
    }
  }

  XbxAudioGuardState SnapshotState() const {
    XbxAudioGuardState state{};
    state.microphone_enabled = microphone_enabled_.load(std::memory_order_acquire);
    state.blocked_recording_calls =
        blocked_recording_calls_.load(std::memory_order_relaxed);
    if (inner_) {
      state.recording_initialized =
          state.microphone_enabled ? inner_->RecordingIsInitialized() : false;
      state.recording_active =
          state.microphone_enabled ? inner_->Recording() : false;
      state.playout_initialized = inner_->PlayoutIsInitialized();
      state.playout_active = inner_->Playing();
    }
    return state;
  }

  int32_t ActiveAudioLayer(AudioLayer* audioLayer) const override {
    return inner_->ActiveAudioLayer(audioLayer);
  }
  int32_t RegisterAudioCallback(AudioTransport* audioCallback) override {
    return inner_->RegisterAudioCallback(audioCallback);
  }
  int32_t Init() override { return inner_->Init(); }
  int32_t Terminate() override { return inner_->Terminate(); }
  bool Initialized() const override { return inner_->Initialized(); }

  int16_t PlayoutDevices() override { return inner_->PlayoutDevices(); }
  int16_t RecordingDevices() override {
    if (!microphone_enabled_.load(std::memory_order_acquire)) {
      blocked_recording_calls_.fetch_add(1, std::memory_order_relaxed);
      return 0;
    }
    return inner_->RecordingDevices();
  }
  int32_t PlayoutDeviceName(uint16_t index,
                            char name[webrtc::kAdmMaxDeviceNameSize],
                            char guid[webrtc::kAdmMaxGuidSize]) override {
    return inner_->PlayoutDeviceName(index, name, guid);
  }
  int32_t RecordingDeviceName(uint16_t index,
                              char name[webrtc::kAdmMaxDeviceNameSize],
                              char guid[webrtc::kAdmMaxGuidSize]) override {
    if (!microphone_enabled_.load(std::memory_order_acquire)) {
      blocked_recording_calls_.fetch_add(1, std::memory_order_relaxed);
      return -1;
    }
    return inner_->RecordingDeviceName(index, name, guid);
  }

  int32_t SetPlayoutDevice(uint16_t index) override {
    return inner_->SetPlayoutDevice(index);
  }
  int32_t SetPlayoutDevice(WindowsDeviceType device) override {
    return inner_->SetPlayoutDevice(device);
  }
  int32_t SetRecordingDevice(uint16_t index) override {
    if (!microphone_enabled_.load(std::memory_order_acquire)) {
      blocked_recording_calls_.fetch_add(1, std::memory_order_relaxed);
      return 0;
    }
    return inner_->SetRecordingDevice(index);
  }
  int32_t SetRecordingDevice(WindowsDeviceType device) override {
    if (!microphone_enabled_.load(std::memory_order_acquire)) {
      blocked_recording_calls_.fetch_add(1, std::memory_order_relaxed);
      return 0;
    }
    return inner_->SetRecordingDevice(device);
  }

  int32_t PlayoutIsAvailable(bool* available) override {
    return inner_->PlayoutIsAvailable(available);
  }
  int32_t InitPlayout() override { return inner_->InitPlayout(); }
  bool PlayoutIsInitialized() const override {
    return inner_->PlayoutIsInitialized();
  }

  int32_t RecordingIsAvailable(bool* available) override {
    if (!microphone_enabled_.load(std::memory_order_acquire)) {
      blocked_recording_calls_.fetch_add(1, std::memory_order_relaxed);
      if (available) {
        *available = false;
      }
      return 0;
    }
    return inner_->RecordingIsAvailable(available);
  }
  int32_t InitRecording() override {
    if (!microphone_enabled_.load(std::memory_order_acquire)) {
      blocked_recording_calls_.fetch_add(1, std::memory_order_relaxed);
      return 0;
    }
    return inner_->InitRecording();
  }
  bool RecordingIsInitialized() const override {
    if (!microphone_enabled_.load(std::memory_order_acquire)) {
      return false;
    }
    return inner_->RecordingIsInitialized();
  }

  int32_t StartPlayout() override { return inner_->StartPlayout(); }
  int32_t StopPlayout() override { return inner_->StopPlayout(); }
  bool Playing() const override { return inner_->Playing(); }

  int32_t StartRecording() override {
    if (!microphone_enabled_.load(std::memory_order_acquire)) {
      blocked_recording_calls_.fetch_add(1, std::memory_order_relaxed);
      return 0;
    }
    return inner_->StartRecording();
  }
  int32_t StopRecording() override {
    if (!microphone_enabled_.load(std::memory_order_acquire)) {
      return 0;
    }
    return inner_->StopRecording();
  }
  bool Recording() const override {
    if (!microphone_enabled_.load(std::memory_order_acquire)) {
      return false;
    }
    return inner_->Recording();
  }

  int32_t InitSpeaker() override { return inner_->InitSpeaker(); }
  bool SpeakerIsInitialized() const override {
    return inner_->SpeakerIsInitialized();
  }
  int32_t InitMicrophone() override {
    if (!microphone_enabled_.load(std::memory_order_acquire)) {
      blocked_recording_calls_.fetch_add(1, std::memory_order_relaxed);
      return 0;
    }
    return inner_->InitMicrophone();
  }
  bool MicrophoneIsInitialized() const override {
    if (!microphone_enabled_.load(std::memory_order_acquire)) {
      return false;
    }
    return inner_->MicrophoneIsInitialized();
  }

  int32_t SpeakerVolumeIsAvailable(bool* available) override {
    return inner_->SpeakerVolumeIsAvailable(available);
  }
  int32_t SetSpeakerVolume(uint32_t volume) override {
    return inner_->SetSpeakerVolume(volume);
  }
  int32_t SpeakerVolume(uint32_t* volume) const override {
    return inner_->SpeakerVolume(volume);
  }
  int32_t MaxSpeakerVolume(uint32_t* maxVolume) const override {
    return inner_->MaxSpeakerVolume(maxVolume);
  }
  int32_t MinSpeakerVolume(uint32_t* minVolume) const override {
    return inner_->MinSpeakerVolume(minVolume);
  }

  int32_t MicrophoneVolumeIsAvailable(bool* available) override {
    if (!microphone_enabled_.load(std::memory_order_acquire)) {
      if (available) *available = false;
      return 0;
    }
    return inner_->MicrophoneVolumeIsAvailable(available);
  }
  int32_t SetMicrophoneVolume(uint32_t volume) override {
    if (!microphone_enabled_.load(std::memory_order_acquire)) return 0;
    return inner_->SetMicrophoneVolume(volume);
  }
  int32_t MicrophoneVolume(uint32_t* volume) const override {
    if (!microphone_enabled_.load(std::memory_order_acquire)) {
      if (volume) *volume = 0;
      return 0;
    }
    return inner_->MicrophoneVolume(volume);
  }
  int32_t MaxMicrophoneVolume(uint32_t* maxVolume) const override {
    if (!microphone_enabled_.load(std::memory_order_acquire)) {
      if (maxVolume) *maxVolume = 0;
      return 0;
    }
    return inner_->MaxMicrophoneVolume(maxVolume);
  }
  int32_t MinMicrophoneVolume(uint32_t* minVolume) const override {
    if (!microphone_enabled_.load(std::memory_order_acquire)) {
      if (minVolume) *minVolume = 0;
      return 0;
    }
    return inner_->MinMicrophoneVolume(minVolume);
  }

  int32_t SpeakerMuteIsAvailable(bool* available) override {
    return inner_->SpeakerMuteIsAvailable(available);
  }
  int32_t SetSpeakerMute(bool enable) override {
    return inner_->SetSpeakerMute(enable);
  }
  int32_t SpeakerMute(bool* enabled) const override {
    return inner_->SpeakerMute(enabled);
  }

  int32_t MicrophoneMuteIsAvailable(bool* available) override {
    if (!microphone_enabled_.load(std::memory_order_acquire)) {
      if (available) *available = false;
      return 0;
    }
    return inner_->MicrophoneMuteIsAvailable(available);
  }
  int32_t SetMicrophoneMute(bool enable) override {
    if (!microphone_enabled_.load(std::memory_order_acquire)) return 0;
    return inner_->SetMicrophoneMute(enable);
  }
  int32_t MicrophoneMute(bool* enabled) const override {
    if (!microphone_enabled_.load(std::memory_order_acquire)) {
      if (enabled) *enabled = true;
      return 0;
    }
    return inner_->MicrophoneMute(enabled);
  }

  int32_t StereoPlayoutIsAvailable(bool* available) const override {
    return inner_->StereoPlayoutIsAvailable(available);
  }
  int32_t SetStereoPlayout(bool enable) override {
    return inner_->SetStereoPlayout(enable);
  }
  int32_t StereoPlayout(bool* enabled) const override {
    return inner_->StereoPlayout(enabled);
  }
  int32_t StereoRecordingIsAvailable(bool* available) const override {
    if (!microphone_enabled_.load(std::memory_order_acquire)) {
      if (available) *available = false;
      return 0;
    }
    return inner_->StereoRecordingIsAvailable(available);
  }
  int32_t SetStereoRecording(bool enable) override {
    if (!microphone_enabled_.load(std::memory_order_acquire)) return 0;
    return inner_->SetStereoRecording(enable);
  }
  int32_t StereoRecording(bool* enabled) const override {
    if (!microphone_enabled_.load(std::memory_order_acquire)) {
      if (enabled) *enabled = false;
      return 0;
    }
    return inner_->StereoRecording(enabled);
  }

  int32_t PlayoutDelay(uint16_t* delayMS) const override {
    return inner_->PlayoutDelay(delayMS);
  }

  bool BuiltInAECIsAvailable() const override {
    return inner_->BuiltInAECIsAvailable();
  }
  bool BuiltInAGCIsAvailable() const override {
    return inner_->BuiltInAGCIsAvailable();
  }
  bool BuiltInNSIsAvailable() const override {
    return inner_->BuiltInNSIsAvailable();
  }
  int32_t EnableBuiltInAEC(bool enable) override {
    return inner_->EnableBuiltInAEC(enable);
  }
  int32_t EnableBuiltInAGC(bool enable) override {
    return inner_->EnableBuiltInAGC(enable);
  }
  int32_t EnableBuiltInNS(bool enable) override {
    return inner_->EnableBuiltInNS(enable);
  }

  std::optional<Stats> GetStats() const override { return inner_->GetStats(); }
  int32_t SetObserver(AudioDeviceObserver* observer) override {
    return inner_->SetObserver(observer);
  }
  int32_t GetPlayoutDevice() const override { return inner_->GetPlayoutDevice(); }
  int32_t GetRecordingDevice() const override {
    if (!microphone_enabled_.load(std::memory_order_acquire)) return -1;
    return inner_->GetRecordingDevice();
  }

 private:
  scoped_refptr<AudioDeviceModule> inner_;
  std::atomic<bool> microphone_enabled_{false};
  mutable std::atomic<uint64_t> blocked_recording_calls_{0};
};

// ============================================================================
// 切入点 #1：EncodedBridgeVideoDecoder（透传 H.264 + PacketInfos）
// ============================================================================

struct BridgeSharedState {
  std::atomic<bool> alive{true};
  XbxRtcCallbacks callbacks{};
  std::atomic<int32_t> decoder_ack_mode{0};
  std::atomic<uint64_t> pli_cooldown_ms{500};
  std::atomic<bool> keyframe_requested{false};
  std::atomic<int64_t> last_error_pli_ms{0};
};

class EncodedBridgeVideoDecoder final : public VideoDecoder {
 public:
  explicit EncodedBridgeVideoDecoder(std::shared_ptr<BridgeSharedState> shared)
      : shared_(std::move(shared)) {
    placeholder_buffer_ = I420Buffer::Create(2, 2);
    placeholder_buffer_->InitializeData();
  }

  bool Configure(const Settings& /*settings*/) override { return true; }

  int32_t RegisterDecodeCompleteCallback(
      DecodedImageCallback* callback) override {
    callback_ = callback;
    return WEBRTC_VIDEO_CODEC_OK;
  }

  int32_t Decode(const EncodedImage& input_image,
                 int64_t /*render_time_ms*/) override {
    if (!shared_->alive.load(std::memory_order_acquire)) {
      return WEBRTC_VIDEO_CODEC_OK;
    }

    const bool is_keyframe =
        input_image.frame_type() == VideoFrameType::kVideoFrameKey;

    if (is_keyframe) {
      shared_->keyframe_requested.store(false, std::memory_order_release);
    } else if (shared_->keyframe_requested.load(std::memory_order_acquire)) {
      const int64_t now_ms = NowSteadyMs();
      const int64_t last_ms =
          shared_->last_error_pli_ms.load(std::memory_order_acquire);
      const int64_t cooldown =
          static_cast<int64_t>(shared_->pli_cooldown_ms.load(std::memory_order_relaxed));
      if (now_ms - last_ms >= cooldown) {
        shared_->last_error_pli_ms.store(now_ms, std::memory_order_release);
        shared_->keyframe_requested.store(false, std::memory_order_release);
        // 返回解码错误以让 libwebrtc 通过标准 RTCP PLI 通道请求关键帧
        return WEBRTC_VIDEO_CODEC_ERROR;
      }
    }

    if (input_image.size() > 0 && shared_->callbacks.on_video_frame) {
      int64_t first_us = std::numeric_limits<int64_t>::max();
      int64_t last_us = 0;
      uint32_t pkt_count = 0;
      uint32_t ssrc = 0;

      for (const auto& info : input_image.PacketInfos()) {
        ++pkt_count;
        if (ssrc == 0) {
          ssrc = info.ssrc();
        }
        const auto rt = info.receive_time();
        if (!rt.IsInfinite()) {
          const int64_t us = rt.us();
          if (us < first_us) first_us = us;
          if (us > last_us) last_us = us;
        }
      }
      if (first_us == std::numeric_limits<int64_t>::max()) {
        first_us = 0;
      }

      XbxEncodedVideoFrame frame{};
      frame.data = input_image.data();
      frame.len = input_image.size();
      frame.rtp_timestamp = input_image.RtpTimestamp();
      frame.width = input_image._encodedWidth;
      frame.height = input_image._encodedHeight;
      frame.is_keyframe = is_keyframe;
      frame.ssrc = ssrc;
      frame.qp = input_image.qp_;
      frame.capture_time_ms = input_image.capture_time_ms_;
      frame.receive_time_us = NowSteadyUs();
      frame.first_packet_time_us = first_us;
      frame.last_packet_time_us = last_us;
      frame.packet_count = pkt_count;

      shared_->callbacks.on_video_frame(shared_->callbacks.user_data, &frame);
    }

    // 保守默认：回调极轻占位帧以保持 libwebrtc 内部 frames_decoded 与时序统计健康
    if (shared_->decoder_ack_mode.load(std::memory_order_relaxed) == 0 &&
        callback_ != nullptr) {
      VideoFrame placeholder =
          VideoFrame::Builder()
              .set_video_frame_buffer(placeholder_buffer_)
              .set_rtp_timestamp(input_image.RtpTimestamp())
              .set_timestamp_us(NowSteadyUs())
              .set_packet_infos(input_image.PacketInfos())
              .build();
      callback_->Decoded(placeholder, 0, std::nullopt);
    }

    return WEBRTC_VIDEO_CODEC_OK;
  }

  int32_t Release() override {
    callback_ = nullptr;
    return WEBRTC_VIDEO_CODEC_OK;
  }

  DecoderInfo GetDecoderInfo() const override {
    DecoderInfo info;
    info.implementation_name = "XbxEncodedBridgeDecoder";
    info.is_hardware_accelerated = true;
    return info;
  }

 private:
  std::shared_ptr<BridgeSharedState> shared_;
  DecodedImageCallback* callback_ = nullptr;
  scoped_refptr<I420Buffer> placeholder_buffer_;
};

class EncodedBridgeVideoDecoderFactory final : public VideoDecoderFactory {
 public:
  explicit EncodedBridgeVideoDecoderFactory(
      std::shared_ptr<BridgeSharedState> shared)
      : shared_(std::move(shared)) {}

  std::vector<SdpVideoFormat> GetSupportedFormats() const override {
    return SupportedH264Formats();
  }

  std::unique_ptr<VideoDecoder> Create(
      const Environment& /*env*/,
      const SdpVideoFormat& /*format*/) override {
    return std::make_unique<EncodedBridgeVideoDecoder>(shared_);
  }

 private:
  std::shared_ptr<BridgeSharedState> shared_;
};

// ============================================================================
// 回环测试专用：合成 H.264 发送器（走完整 libwebrtc RTP + SRTP + ICE 链路）
// ============================================================================

struct LoopbackQueuedFrame {
  std::vector<uint8_t> annexb;
  uint32_t width = 0;
  uint32_t height = 0;
  bool is_keyframe = false;
  uint32_t rtp_timestamp = 0;
};

struct LoopbackSenderQueue {
  std::mutex mu;
  std::deque<LoopbackQueuedFrame> frames;
};

class LoopbackVideoTrackSource : public webrtc::AdaptedVideoTrackSource {
 public:
  LoopbackVideoTrackSource() : webrtc::AdaptedVideoTrackSource(1) {}

  bool is_screencast() const override { return false; }
  std::optional<bool> needs_denoising() const override { return false; }
  SourceState state() const override { return kLive; }
  bool remote() const override { return false; }

  void PushTriggerFrame(uint32_t width, uint32_t height) {
    const int w = std::max<int>(16, static_cast<int>(width));
    const int h = std::max<int>(16, static_cast<int>(height));
    auto buf = I420Buffer::Create(w, h);
    buf->InitializeData();
    int64_t ts = NowSteadyUs();
    if (ts <= last_ts_us_) {
      ts = last_ts_us_ + 16667;
    }
    last_ts_us_ = ts;
    VideoFrame frame = VideoFrame::Builder()
                           .set_video_frame_buffer(buf)
                           .set_timestamp_us(ts)
                           .build();
    OnFrame(frame);
  }

 private:
  int64_t last_ts_us_ = 0;
};

class LoopbackH264VideoEncoder final : public VideoEncoder {
 public:
  explicit LoopbackH264VideoEncoder(std::shared_ptr<LoopbackSenderQueue> queue)
      : queue_(std::move(queue)) {}

  int InitEncode(const VideoCodec* /*codec_settings*/,
                 const Settings& /*settings*/) override {
    return WEBRTC_VIDEO_CODEC_OK;
  }

  int32_t RegisterEncodeCompleteCallback(
      EncodedImageCallback* callback) override {
    callback_ = callback;
    return WEBRTC_VIDEO_CODEC_OK;
  }

  int32_t Release() override {
    callback_ = nullptr;
    return WEBRTC_VIDEO_CODEC_OK;
  }

  int32_t Encode(const VideoFrame& frame,
                 const std::vector<VideoFrameType>* /*frame_types*/) override {
    if (!callback_) {
      return WEBRTC_VIDEO_CODEC_OK;
    }

    LoopbackQueuedFrame item;
    {
      std::lock_guard<std::mutex> lock(queue_->mu);
      if (queue_->frames.empty()) {
        return WEBRTC_VIDEO_CODEC_OK;
      }
      item = std::move(queue_->frames.front());
      queue_->frames.pop_front();
    }

    auto buffer =
        EncodedImageBuffer::Create(item.annexb.data(), item.annexb.size());
    EncodedImage encoded;
    encoded.SetEncodedData(buffer);
    // 必须保留输入 VideoFrame 的 rtp_timestamp，否则 VideoStreamEncoder 的 FrameEncodeMetadataWriter 无法匹配元数据
    encoded.SetRtpTimestamp(frame.rtp_timestamp());
    encoded._encodedWidth = item.width;
    encoded._encodedHeight = item.height;
    encoded.capture_time_ms_ = frame.render_time_ms();
    encoded.SetFrameType(item.is_keyframe ? VideoFrameType::kVideoFrameKey
                                          : VideoFrameType::kVideoFrameDelta);

    CodecSpecificInfo info;
    info.codecType = webrtc::kVideoCodecH264;
    info.codecSpecific.H264.packetization_mode =
        H264PacketizationMode::NonInterleaved;
    info.codecSpecific.H264.temporal_idx = webrtc::kNoTemporalIdx;
    info.codecSpecific.H264.base_layer_sync = false;
    info.codecSpecific.H264.idr_frame = item.is_keyframe;

    callback_->OnEncodedImage(encoded, &info);
    return WEBRTC_VIDEO_CODEC_OK;
  }

  void SetRates(const RateControlParameters& /*parameters*/) override {}

  EncoderInfo GetEncoderInfo() const override {
    EncoderInfo info;
    info.implementation_name = "XbxLoopbackH264Encoder";
    info.supports_native_handle = false;
    info.scaling_settings = VideoEncoder::ScalingSettings::kOff;
    return info;
  }

 private:
  std::shared_ptr<LoopbackSenderQueue> queue_;
  EncodedImageCallback* callback_ = nullptr;
};

class LoopbackH264VideoEncoderFactory final : public VideoEncoderFactory {
 public:
  explicit LoopbackH264VideoEncoderFactory(
      std::shared_ptr<LoopbackSenderQueue> queue)
      : queue_(std::move(queue)) {}

  std::vector<SdpVideoFormat> GetSupportedFormats() const override {
    return SupportedH264Formats();
  }

  std::unique_ptr<VideoEncoder> Create(
      const Environment& /*env*/,
      const SdpVideoFormat& /*format*/) override {
    return std::make_unique<LoopbackH264VideoEncoder>(queue_);
  }
 private:
  std::shared_ptr<LoopbackSenderQueue> queue_;
};

class NullVideoEncoderFactory final : public VideoEncoderFactory {
 public:
  std::vector<SdpVideoFormat> GetSupportedFormats() const override {
    return SupportedH264Formats();
  }
  std::unique_ptr<VideoEncoder> Create(
      const Environment& /*env*/,
      const SdpVideoFormat& /*format*/) override {
    return nullptr;
  }
};

// ============================================================================
// 同步 Promise Observer 辅助类
// ============================================================================

class SyncCreateSdpObserver : public CreateSessionDescriptionObserver {
 public:
  struct Result {
    bool ok = false;
    std::string sdp;
    std::string error;
  };

  std::future<Result> Future() { return promise_.get_future(); }

  void OnSuccess(SessionDescriptionInterface* desc) override {
    Result r;
    if (desc && desc->ToString(&r.sdp)) {
      r.ok = true;
    } else {
      r.ok = false;
      r.error = "序列化 SDP 失败";
    }
    delete desc;
    promise_.set_value(std::move(r));
  }

  void OnFailure(RTCError error) override {
    Result r;
    r.ok = false;
    r.error = error.message();
    promise_.set_value(std::move(r));
  }

 private:
  std::promise<Result> promise_;
};

class SyncSetLocalObserver : public SetLocalDescriptionObserverInterface {
 public:
  std::future<RTCError> Future() { return promise_.get_future(); }
  void OnSetLocalDescriptionComplete(RTCError error) override {
    promise_.set_value(std::move(error));
  }

 private:
  std::promise<RTCError> promise_;
};

class SyncSetRemoteObserver
    : public SetRemoteDescriptionObserverInterface {
 public:
  std::future<RTCError> Future() { return promise_.get_future(); }
  void OnSetRemoteDescriptionComplete(RTCError error) override {
    promise_.set_value(std::move(error));
  }

 private:
  std::promise<RTCError> promise_;
};

class SyncStatsObserver : public RTCStatsCollectorCallback {
 public:
  std::future<scoped_refptr<const RTCStatsReport>> Future() {
    return promise_.get_future();
  }
  void OnStatsDelivered(
      const scoped_refptr<const RTCStatsReport>& report) override {
    promise_.set_value(report);
  }

 private:
  std::promise<scoped_refptr<const RTCStatsReport>> promise_;
};

class ChannelObserverAdapter final : public DataChannelObserver {
 public:
  ChannelObserverAdapter(std::shared_ptr<BridgeSharedState> shared,
                         scoped_refptr<DataChannelInterface> dc)
      : shared_(std::move(shared)), dc_(std::move(dc)), label_(dc_->label()) {}

  void OnStateChange() override {
    if (!shared_->alive.load(std::memory_order_acquire)) {
      return;
    }
    if (shared_->callbacks.on_data_channel_state) {
      shared_->callbacks.on_data_channel_state(
          shared_->callbacks.user_data, label_.c_str(),
          MapDataChannelState(dc_->state()));
    }
  }

  void OnMessage(const DataBuffer& buffer) override {
    if (!shared_->alive.load(std::memory_order_acquire)) {
      return;
    }
    if (shared_->callbacks.on_data_channel_message) {
      shared_->callbacks.on_data_channel_message(
          shared_->callbacks.user_data, label_.c_str(), buffer.data.data(),
          buffer.data.size(), buffer.binary);
    }
  }

 private:
  std::shared_ptr<BridgeSharedState> shared_;
  scoped_refptr<DataChannelInterface> dc_;
  std::string label_;
};

}  // namespace

struct XbxRtcSession final : public PeerConnectionObserver {
  std::shared_ptr<BridgeSharedState> shared;
  std::unique_ptr<webrtc::Thread> network_thread;
  std::unique_ptr<webrtc::Thread> worker_thread;
  std::unique_ptr<webrtc::Thread> signaling_thread;

  scoped_refptr<GuardedAudioDeviceModule> guarded_adm;
  scoped_refptr<PeerConnectionFactoryInterface> factory;
  scoped_refptr<PeerConnectionInterface> pc;

  std::shared_ptr<LoopbackSenderQueue> loopback_queue;
  scoped_refptr<LoopbackVideoTrackSource> loopback_source;
  scoped_refptr<webrtc::VideoTrackInterface> loopback_video_track;
  std::mutex dc_mu;
  struct ChannelEntry {
    scoped_refptr<DataChannelInterface> dc;
    std::unique_ptr<ChannelObserverAdapter> observer;
  };
  std::unordered_map<std::string, ChannelEntry> channels;

  std::mutex jitter_mu;
  std::optional<double> video_jitter_min_delay_sec;
  std::optional<double> audio_jitter_min_delay_sec;

  std::mutex audio_output_mu;
  bool audio_muted = false;
  double audio_volume = 1.0;

  std::mutex stats_mu;
  uint64_t prev_video_jb_emitted = 0;
  double prev_video_jb_delay_sec = 0.0;
  double prev_video_jb_target_sec = 0.0;
  double prev_video_jb_min_sec = 0.0;
  uint64_t prev_audio_jb_emitted = 0;
  double prev_audio_jb_delay_sec = 0.0;

  // 切入点 #5（G7）：懒加载本地麦克风上行音轨，默认未创建以防止蓝牙 HFP 降质。
  std::mutex mic_mu;
  scoped_refptr<webrtc::AudioSourceInterface> local_audio_source;
  scoped_refptr<webrtc::AudioTrackInterface> local_audio_track;
  scoped_refptr<webrtc::RtpSenderInterface> local_audio_sender;
  std::atomic<bool> local_audio_track_bound{false};

  void RegisterChannel(scoped_refptr<DataChannelInterface> dc) {
    const std::string label = dc->label();
    int32_t state_code = 0;
    {
      std::lock_guard<std::mutex> lock(dc_mu);
      auto it = channels.find(label);
      if (it != channels.end() && it->second.dc) {
        it->second.dc->UnregisterObserver();
      }
      auto obs = std::make_unique<ChannelObserverAdapter>(shared, dc);
      dc->RegisterObserver(obs.get());
      state_code = MapDataChannelState(dc->state());
      channels[label] = ChannelEntry{dc, std::move(obs)};
    }
    // 释放 dc_mu 后再触发 Rust 回调，防止回调同步发包重入 dc_mu 造成死锁。
    if (shared->alive.load(std::memory_order_acquire) &&
        shared->callbacks.on_data_channel_state) {
      shared->callbacks.on_data_channel_state(
          shared->callbacks.user_data, label.c_str(), state_code);
    }
  }

  void ApplyJitterDelaysToReceivers() {
    if (!pc) {
      return;
    }
    std::optional<double> v_delay;
    std::optional<double> a_delay;
    {
      std::lock_guard<std::mutex> lock(jitter_mu);
      v_delay = video_jitter_min_delay_sec;
      a_delay = audio_jitter_min_delay_sec;
    }
    for (const auto& receiver : pc->GetReceivers()) {
      if (!receiver) continue;
      if (receiver->media_type() == MediaType::VIDEO) {
        receiver->SetJitterBufferMinimumDelay(v_delay);
      } else if (receiver->media_type() == MediaType::AUDIO) {
        receiver->SetJitterBufferMinimumDelay(a_delay);
      }
    }
  }

  static void ApplyAudioOutputToTrack(
      const scoped_refptr<webrtc::MediaStreamTrackInterface>& track,
      bool muted,
      double volume) {
    if (!track || track->kind() != webrtc::MediaStreamTrackInterface::kAudioKind) {
      return;
    }
    auto* audio_track = static_cast<webrtc::AudioTrackInterface*>(track.get());
    const double clamped = std::clamp(volume, 0.0, 1.0);
    audio_track->set_enabled(!muted);
    audio_track->SetVolume(muted ? 0.0 : clamped);
  }

  void ApplyAudioOutputToReceivers() {
    if (!pc) {
      return;
    }
    bool muted = false;
    double volume = 1.0;
    {
      std::lock_guard<std::mutex> lock(audio_output_mu);
      muted = audio_muted;
      volume = audio_volume;
    }
    for (const auto& receiver : pc->GetReceivers()) {
      if (!receiver || receiver->media_type() != MediaType::AUDIO) continue;
      ApplyAudioOutputToTrack(receiver->track(), muted, volume);
    }
  }

  // PeerConnectionObserver 实现
  void OnSignalingChange(
      PeerConnectionInterface::SignalingState /*new_state*/) override {}

  void OnDataChannel(scoped_refptr<DataChannelInterface> data_channel) override {
    if (!shared->alive.load(std::memory_order_acquire) || !data_channel) {
      return;
    }
    RegisterChannel(std::move(data_channel));
  }

  void OnIceGatheringChange(
      PeerConnectionInterface::IceGatheringState new_state) override {
    if (!shared->alive.load(std::memory_order_acquire)) return;
    if (shared->callbacks.on_ice_gathering_state) {
      shared->callbacks.on_ice_gathering_state(
          shared->callbacks.user_data, MapIceGatheringState(new_state));
    }
  }

  void OnIceCandidate(const IceCandidate* candidate) override {
    if (!shared->alive.load(std::memory_order_acquire) || !candidate) return;
    if (shared->callbacks.on_ice_candidate) {
      std::string sdp = candidate->ToString();
      const std::string mid = candidate->sdp_mid();
      shared->callbacks.on_ice_candidate(shared->callbacks.user_data,
                                         sdp.c_str(), mid.c_str(),
                                         candidate->sdp_mline_index());
    }
  }

  void OnConnectionChange(
      PeerConnectionInterface::PeerConnectionState new_state) override {
    if (!shared->alive.load(std::memory_order_acquire)) return;
    if (shared->callbacks.on_connection_state) {
      shared->callbacks.on_connection_state(
          shared->callbacks.user_data, MapPeerConnectionState(new_state));
    }
  }

  void OnStandardizedIceConnectionChange(
      PeerConnectionInterface::IceConnectionState new_state) override {
    if (!shared->alive.load(std::memory_order_acquire)) return;
    if (shared->callbacks.on_ice_connection_state) {
      shared->callbacks.on_ice_connection_state(
          shared->callbacks.user_data, MapIceConnectionState(new_state));
    }
  }

  void OnTrack(scoped_refptr<RtpTransceiverInterface> transceiver) override {
    if (!shared->alive.load(std::memory_order_acquire) || !transceiver) return;
    auto receiver = transceiver->receiver();
    if (!receiver) return;
    std::optional<double> v_delay;
    std::optional<double> a_delay;
    {
      std::lock_guard<std::mutex> lock(jitter_mu);
      v_delay = video_jitter_min_delay_sec;
      a_delay = audio_jitter_min_delay_sec;
    }
    if (receiver->media_type() == MediaType::VIDEO) {
      receiver->SetJitterBufferMinimumDelay(v_delay);
    } else if (receiver->media_type() == MediaType::AUDIO) {
      receiver->SetJitterBufferMinimumDelay(a_delay);
    }
    if (receiver->media_type() == MediaType::AUDIO) {
      bool muted = false;
      double volume = 1.0;
      {
        std::lock_guard<std::mutex> lock(audio_output_mu);
        muted = audio_muted;
        volume = audio_volume;
      }
      ApplyAudioOutputToTrack(receiver->track(), muted, volume);
    }
  }
};

extern "C" {

XbxRtcSession* xbx_rtc_session_create(const XbxRtcSessionConfig* cfg,
                                      const XbxRtcCallbacks* callbacks,
                                      char* err_buf,
                                      size_t err_cap) {
  if (!cfg || !callbacks) {
    WriteError(err_buf, err_cap, "cfg 或 callbacks 为空");
    return nullptr;
  }

  if (const int error = EnsureRtcInitialized(); error != 0) {
    WriteError(err_buf, err_cap, "WSAStartup failed: " + std::to_string(error));
    return nullptr;
  }

  auto session = std::make_unique<XbxRtcSession>();
  session->shared = std::make_shared<BridgeSharedState>();
  session->shared->callbacks = *callbacks;
  session->shared->decoder_ack_mode.store(cfg->decoder_ack_mode,
                                          std::memory_order_relaxed);
  session->shared->pli_cooldown_ms.store(cfg->decoder_error_pli_cooldown_ms,
                                         std::memory_order_relaxed);

  if (cfg->video_jitter_min_delay_ms >= 0.0) {
    session->video_jitter_min_delay_sec = cfg->video_jitter_min_delay_ms / 1000.0;
  }
  if (cfg->audio_jitter_min_delay_ms >= 0.0) {
    session->audio_jitter_min_delay_sec = cfg->audio_jitter_min_delay_ms / 1000.0;
  }

  // 解析可控切入点 #2：FieldTrials（默认空串时保持标准行为）
  std::unique_ptr<FieldTrialsView> factory_trials;
  std::unique_ptr<FieldTrialsView> adm_trials;
  if (cfg->field_trials && cfg->field_trials[0] != '\0') {
    auto parsed = FieldTrials::Create(cfg->field_trials);
    if (!parsed) {
      WriteError(err_buf, err_cap,
                 std::string("FieldTrials 语法无效: ") + cfg->field_trials);
      return nullptr;
    }
    adm_trials = parsed->CreateCopy();
    factory_trials = std::move(parsed);
  }

  session->network_thread = webrtc::Thread::CreateWithSocketServer();
  session->worker_thread = webrtc::Thread::Create();
  session->signaling_thread = webrtc::Thread::Create();
  if (!session->network_thread || !session->worker_thread ||
      !session->signaling_thread) {
    WriteError(err_buf, err_cap, "创建 libwebrtc 线程失败");
    return nullptr;
  }
  session->network_thread->SetName("xbx_rtc_net", nullptr);
  session->worker_thread->SetName("xbx_rtc_work", nullptr);
  session->signaling_thread->SetName("xbx_rtc_sig", nullptr);

  if (!session->network_thread->Start() || !session->worker_thread->Start() ||
      !session->signaling_thread->Start()) {
    WriteError(err_buf, err_cap, "启动 libwebrtc 线程失败");
    return nullptr;
  }

  // 在 worker_thread 上创建 GuardedAudioDeviceModule
  const AudioDeviceModule::AudioLayer layer =
      (cfg->audio_device_mode == 1) ? AudioDeviceModule::kDummyAudio
                                    : AudioDeviceModule::kPlatformDefaultAudio;
  const bool mic_enabled = cfg->microphone_enabled;
  const bool bypass_vp = cfg->disable_audio_processing;

  session->worker_thread->BlockingCall([&]() {
    Environment env = adm_trials ? webrtc::CreateEnvironment(std::move(adm_trials))
                                 : webrtc::CreateEnvironment();
    scoped_refptr<AudioDeviceModule> raw_adm =
        webrtc::CreateAudioDeviceModule(env, layer, bypass_vp);
    if (!raw_adm && layer != AudioDeviceModule::kDummyAudio) {
      // 无音频硬件环境兜底到 DummyAudio，防止初始化直接崩溃
      raw_adm = webrtc::CreateAudioDeviceModule(
          env, AudioDeviceModule::kDummyAudio, bypass_vp);
    }
    if (raw_adm) {
      session->guarded_adm =
          webrtc::make_ref_counted<GuardedAudioDeviceModule>(
              std::move(raw_adm), mic_enabled);
    }
  });

  if (!session->guarded_adm) {
    WriteError(err_buf, err_cap, "创建 AudioDeviceModule 失败");
    xbx_rtc_session_destroy(session.release());
    return nullptr;
  }

  std::unique_ptr<VideoEncoderFactory> video_encoder_factory;
  if (cfg->enable_loopback_h264_sender) {
    session->loopback_queue = std::make_shared<LoopbackSenderQueue>();
    video_encoder_factory =
        std::make_unique<LoopbackH264VideoEncoderFactory>(session->loopback_queue);
  } else {
    video_encoder_factory = std::make_unique<NullVideoEncoderFactory>();
  }
  auto video_decoder_factory =
      std::make_unique<EncodedBridgeVideoDecoderFactory>(session->shared);

  // 切入点 #5：disable_audio_processing = true 时关闭全部 AEC/NS/AGC，保留纯净游戏音质
  webrtc::AudioProcessing::Config apm_cfg;
  if (cfg->disable_audio_processing) {
    apm_cfg.echo_canceller.enabled = false;
    apm_cfg.noise_suppression.enabled = false;
    apm_cfg.gain_controller1.enabled = false;
    apm_cfg.gain_controller2.enabled = false;
    apm_cfg.high_pass_filter.enabled = false;
  }
  auto apm = webrtc::BuiltinAudioProcessingBuilder(apm_cfg).Build(
      webrtc::CreateEnvironment());

  session->factory = webrtc::CreatePeerConnectionFactory(
      session->network_thread.get(), session->worker_thread.get(),
      session->signaling_thread.get(), session->guarded_adm,
      webrtc::CreateBuiltinAudioEncoderFactory(),
      webrtc::CreateBuiltinAudioDecoderFactory(),
      std::move(video_encoder_factory), std::move(video_decoder_factory),
      /*audio_mixer=*/nullptr, std::move(apm),
      /*audio_frame_processor=*/nullptr, std::move(factory_trials));

  if (!session->factory) {
    WriteError(err_buf, err_cap, "CreatePeerConnectionFactory 返回空");
    xbx_rtc_session_destroy(session.release());
    return nullptr;
  }

  PeerConnectionInterface::RTCConfiguration rtc_cfg;
  rtc_cfg.sdp_semantics = webrtc::SdpSemantics::kUnifiedPlan;
  rtc_cfg.bundle_policy = PeerConnectionInterface::kBundlePolicyMaxBundle;
  rtc_cfg.rtcp_mux_policy = PeerConnectionInterface::kRtcpMuxPolicyRequire;

  if (cfg->ice_servers && cfg->ice_server_count > 0) {
    for (size_t i = 0; i < cfg->ice_server_count; ++i) {
      const XbxIceServer& in = cfg->ice_servers[i];
      PeerConnectionInterface::IceServer server;
      for (size_t u = 0; u < in.url_count; ++u) {
        if (in.urls && in.urls[u]) {
          server.urls.emplace_back(in.urls[u]);
        }
      }
      if (in.username) server.username = in.username;
      if (in.credential) server.password = in.credential;
      if (!server.urls.empty()) {
        rtc_cfg.servers.push_back(std::move(server));
      }
    }
  }

  PeerConnectionDependencies deps(session.get());
  auto pc_or_err =
      session->factory->CreatePeerConnectionOrError(rtc_cfg, std::move(deps));
  if (!pc_or_err.ok()) {
    WriteError(err_buf, err_cap,
               std::string("CreatePeerConnectionOrError 失败: ") +
                   pc_or_err.error().message());
    xbx_rtc_session_destroy(session.release());
    return nullptr;
  }
  session->pc = pc_or_err.MoveValue();

  // 回环自测发送端：提前挂好 H.264 视频轨，便于发真实 RTP 帧
  if (cfg->enable_loopback_h264_sender) {
    session->loopback_source =
        webrtc::make_ref_counted<LoopbackVideoTrackSource>();
    session->loopback_video_track = session->factory->CreateVideoTrack(
        session->loopback_source, "xbx_loopback_video");
  }

  return session.release();
}

void xbx_rtc_session_destroy(XbxRtcSession* session) {
  if (!session) {
    return;
  }
  if (session->shared) {
    session->shared->alive.store(false, std::memory_order_release);
  }

  {
    std::lock_guard<std::mutex> lock(session->dc_mu);
    for (auto& kv : session->channels) {
      if (kv.second.dc) {
        kv.second.dc->UnregisterObserver();
        kv.second.dc->Close();
      }
    }
    session->channels.clear();
  }

  {
    std::lock_guard<std::mutex> lock(session->mic_mu);
    if (session->local_audio_sender) {
      session->local_audio_sender->SetTrack(nullptr);
      session->local_audio_sender = nullptr;
    }
    if (session->local_audio_track) {
      session->local_audio_track->set_enabled(false);
      session->local_audio_track = nullptr;
    }
    session->local_audio_source = nullptr;
    session->local_audio_track_bound.store(false, std::memory_order_release);
  }
  if (session->pc) {
    session->pc->Close();
    session->pc = nullptr;
  }
  session->loopback_video_track = nullptr;
  session->loopback_source = nullptr;
  session->factory = nullptr;

  if (session->guarded_adm && session->worker_thread) {
    session->worker_thread->BlockingCall(
        [&]() { session->guarded_adm = nullptr; });
  } else {
    session->guarded_adm = nullptr;
  }

  if (session->signaling_thread) {
    session->signaling_thread->Stop();
    session->signaling_thread.reset();
  }
  if (session->worker_thread) {
    session->worker_thread->Stop();
    session->worker_thread.reset();
  }
  if (session->network_thread) {
    session->network_thread->Stop();
    session->network_thread.reset();
  }

  delete session;
}

int32_t xbx_rtc_session_add_recv_transceivers(XbxRtcSession* session,
                                              bool video_recvonly,
                                              bool audio_sendrecv,
                                              char* err_buf,
                                              size_t err_cap) {
  if (!session || !session->pc) {
    WriteError(err_buf, err_cap, "session 未初始化");
    return -1;
  }
  if (video_recvonly) {
    RtpTransceiverInit v_init;
    v_init.direction = RtpTransceiverDirection::kRecvOnly;
    auto res = session->pc->AddTransceiver(MediaType::VIDEO, v_init);
    if (!res.ok()) {
      WriteError(err_buf, err_cap,
                 std::string("添加 video transceiver 失败: ") +
                     res.error().message());
      return -1;
    }
  }
  {
    RtpTransceiverInit a_init;
    a_init.direction = audio_sendrecv ? RtpTransceiverDirection::kSendRecv
                                      : RtpTransceiverDirection::kRecvOnly;
    auto res = session->pc->AddTransceiver(MediaType::AUDIO, a_init);
    if (!res.ok()) {
      WriteError(err_buf, err_cap,
                 std::string("添加 audio transceiver 失败: ") +
                     res.error().message());
      return -1;
    }
  }
  return 0;
}

int32_t xbx_rtc_session_create_data_channel(XbxRtcSession* session,
                                            const char* label,
                                            const char* protocol,
                                            bool ordered,
                                            int32_t max_retransmits,
                                            char* err_buf,
                                            size_t err_cap) {
  if (!session || !session->pc || !label) {
    WriteError(err_buf, err_cap, "参数无效");
    return -1;
  }
  webrtc::DataChannelInit init;
  init.ordered = ordered;
  if (protocol && protocol[0] != '\0') {
    init.protocol = protocol;
  }
  if (max_retransmits >= 0) {
    init.maxRetransmits = max_retransmits;
  }
  auto dc_or_err = session->pc->CreateDataChannelOrError(label, &init);
  if (!dc_or_err.ok()) {
    WriteError(err_buf, err_cap,
               std::string("创建 DataChannel 失败: ") +
                   dc_or_err.error().message());
    return -1;
  }
  session->RegisterChannel(dc_or_err.MoveValue());
  return 0;
}

int32_t xbx_rtc_session_create_offer(XbxRtcSession* session,
                                     bool ice_restart,
                                     char** out_sdp,
                                     char* err_buf,
                                     size_t err_cap) {
  if (!session || !session->pc || !out_sdp) {
    WriteError(err_buf, err_cap, "参数无效");
    return -1;
  }
  auto obs = webrtc::make_ref_counted<SyncCreateSdpObserver>();
  auto fut = obs->Future();
  PeerConnectionInterface::RTCOfferAnswerOptions opts;
  opts.ice_restart = ice_restart;
  session->pc->CreateOffer(obs.get(), opts);

  if (fut.wait_for(kAsyncOpTimeout) != std::future_status::ready) {
    WriteError(err_buf, err_cap, "CreateOffer 超时");
    return -1;
  }
  auto res = fut.get();
  if (!res.ok) {
    WriteError(err_buf, err_cap, res.error);
    return -1;
  }
  *out_sdp = AllocCString(res.sdp);
  return *out_sdp ? 0 : -1;
}

int32_t xbx_rtc_session_create_answer(XbxRtcSession* session,
                                      char** out_sdp,
                                      char* err_buf,
                                      size_t err_cap) {
  if (!session || !session->pc || !out_sdp) {
    WriteError(err_buf, err_cap, "参数无效");
    return -1;
  }
  auto obs = webrtc::make_ref_counted<SyncCreateSdpObserver>();
  auto fut = obs->Future();
  PeerConnectionInterface::RTCOfferAnswerOptions opts;
  session->pc->CreateAnswer(obs.get(), opts);

  if (fut.wait_for(kAsyncOpTimeout) != std::future_status::ready) {
    WriteError(err_buf, err_cap, "CreateAnswer 超时");
    return -1;
  }
  auto res = fut.get();
  if (!res.ok) {
    WriteError(err_buf, err_cap, res.error);
    return -1;
  }
  *out_sdp = AllocCString(res.sdp);
  return *out_sdp ? 0 : -1;
}

int32_t xbx_rtc_session_set_local_description(XbxRtcSession* session,
                                              const char* sdp_type,
                                              const char* sdp,
                                              char* err_buf,
                                              size_t err_cap) {
  if (!session || !session->pc || !sdp_type || !sdp) {
    WriteError(err_buf, err_cap, "参数无效");
    return -1;
  }
  auto parsed_type = ParseSdpType(sdp_type);
  if (!parsed_type.has_value()) {
    WriteError(err_buf, err_cap, std::string("无效 SDP 类型: ") + sdp_type);
    return -1;
  }
  SdpParseError parse_err;
  auto desc = webrtc::CreateSessionDescription(*parsed_type, sdp, &parse_err);
  if (!desc) {
    WriteError(err_buf, err_cap,
               std::string("解析 Local SDP 失败: ") + parse_err.description);
    return -1;
  }
  auto obs = webrtc::make_ref_counted<SyncSetLocalObserver>();
  auto fut = obs->Future();
  session->pc->SetLocalDescription(std::move(desc), obs);
  if (fut.wait_for(kAsyncOpTimeout) != std::future_status::ready) {
    WriteError(err_buf, err_cap, "SetLocalDescription 超时");
    return -1;
  }
  RTCError err = fut.get();
  if (!err.ok()) {
    WriteError(err_buf, err_cap, err.message());
    return -1;
  }
  return 0;
}

int32_t xbx_rtc_session_set_remote_description(XbxRtcSession* session,
                                               const char* sdp_type,
                                               const char* sdp,
                                               char* err_buf,
                                               size_t err_cap) {
  if (!session || !session->pc || !sdp_type || !sdp) {
    WriteError(err_buf, err_cap, "参数无效");
    return -1;
  }
  auto parsed_type = ParseSdpType(sdp_type);
  if (!parsed_type.has_value()) {
    WriteError(err_buf, err_cap, std::string("无效 SDP 类型: ") + sdp_type);
    return -1;
  }
  SdpParseError parse_err;
  auto desc = webrtc::CreateSessionDescription(*parsed_type, sdp, &parse_err);
  if (!desc) {
    WriteError(err_buf, err_cap,
               std::string("解析 Remote SDP 失败: ") + parse_err.description);
    return -1;
  }
  auto obs = webrtc::make_ref_counted<SyncSetRemoteObserver>();
  auto fut = obs->Future();
  session->pc->SetRemoteDescription(std::move(desc), obs);
  if (fut.wait_for(kAsyncOpTimeout) != std::future_status::ready) {
    WriteError(err_buf, err_cap, "SetRemoteDescription 超时");
    return -1;
  }
  RTCError err = fut.get();
  if (!err.ok()) {
    WriteError(err_buf, err_cap, err.message());
    return -1;
  }
  if (*parsed_type == SdpType::kOffer && session->loopback_video_track) {
    for (const auto& transceiver : session->pc->GetTransceivers()) {
      if (transceiver && transceiver->media_type() == MediaType::VIDEO) {
        if (auto sender = transceiver->sender()) {
          sender->SetTrack(session->loopback_video_track.get());
        }
        transceiver->SetDirectionWithError(RtpTransceiverDirection::kSendOnly);
        break;
      }
    }
  }
  session->ApplyJitterDelaysToReceivers();
  session->ApplyAudioOutputToReceivers();
  return 0;
}

int32_t xbx_rtc_session_add_ice_candidate(XbxRtcSession* session,
                                          const char* candidate,
                                          const char* sdp_mid,
                                          int32_t sdp_mline_index,
                                          char* err_buf,
                                          size_t err_cap) {
  if (!session || !session->pc || !candidate) {
    WriteError(err_buf, err_cap, "参数无效");
    return -1;
  }
  SdpParseError parse_err;
  std::unique_ptr<IceCandidate> ice(webrtc::CreateIceCandidate(
      sdp_mid ? sdp_mid : "", sdp_mline_index, candidate, &parse_err));
  if (!ice) {
    WriteError(err_buf, err_cap,
               std::string("解析 ICE 候选失败: ") + parse_err.description);
    return -1;
  }
  if (!session->pc->AddIceCandidate(ice.get())) {
    WriteError(err_buf, err_cap, "AddIceCandidate 返回 false");
    return -1;
  }
  return 0;
}

int32_t xbx_rtc_session_send_data(XbxRtcSession* session,
                                  const char* label,
                                  const uint8_t* data,
                                  size_t len,
                                  bool is_binary,
                                  char* err_buf,
                                  size_t err_cap) {
  if (!session || !label || (!data && len > 0)) {
    WriteError(err_buf, err_cap, "参数无效");
    return -1;
  }
  scoped_refptr<DataChannelInterface> dc;
  {
    std::lock_guard<std::mutex> lock(session->dc_mu);
    auto it = session->channels.find(label);
    if (it != session->channels.end()) {
      dc = it->second.dc;
    }
  }
  if (!dc) {
    WriteError(err_buf, err_cap, std::string("未找到 DataChannel: ") + label);
    return -1;
  }
  if (dc->state() != DataChannelInterface::kOpen) {
    WriteError(err_buf, err_cap,
               std::string("DataChannel 未打开: ") + label);
    return -1;
  }
  webrtc::CopyOnWriteBuffer buf(data, len);
  DataBuffer db(std::move(buf), is_binary);
  if (!dc->Send(db)) {
    WriteError(err_buf, err_cap,
               std::string("DataChannel 发送失败: ") + label);
    return -1;
  }
  return 0;
}

uint64_t xbx_rtc_session_data_channel_buffered_amount(XbxRtcSession* session,
                                                      const char* label) {
  if (!session || !label) return 0;
  std::lock_guard<std::mutex> lock(session->dc_mu);
  auto it = session->channels.find(label);
  if (it == session->channels.end() || !it->second.dc) {
    return 0;
  }
  return it->second.dc->buffered_amount();
}

int32_t xbx_rtc_session_set_video_jitter_min_delay_ms(XbxRtcSession* session,
                                                      double delay_ms) {
  if (!session) return -1;
  {
    std::lock_guard<std::mutex> lock(session->jitter_mu);
    if (delay_ms < 0.0) {
      session->video_jitter_min_delay_sec = std::nullopt;
    } else {
      session->video_jitter_min_delay_sec = delay_ms / 1000.0;
    }
  }
  session->ApplyJitterDelaysToReceivers();
  return 0;
}

int32_t xbx_rtc_session_set_audio_jitter_min_delay_ms(XbxRtcSession* session,
                                                      double delay_ms) {
  if (!session) return -1;
  {
    std::lock_guard<std::mutex> lock(session->jitter_mu);
    if (delay_ms < 0.0) {
      session->audio_jitter_min_delay_sec = std::nullopt;
    } else {
      session->audio_jitter_min_delay_sec = delay_ms / 1000.0;
    }
  }
  session->ApplyJitterDelaysToReceivers();
  return 0;
}

int32_t xbx_rtc_session_request_keyframe(XbxRtcSession* session) {
  if (!session || !session->shared) return -1;
  session->shared->keyframe_requested.store(true, std::memory_order_release);
  return 0;
}

int32_t xbx_rtc_session_set_microphone_enabled(XbxRtcSession* session,
                                               bool enabled) {
  if (!session || !session->guarded_adm) return -1;
  std::lock_guard<std::mutex> lock(session->mic_mu);

  if (enabled) {
    // 1. 先开启 Guarded ADM 门禁，仅在用户主动开麦时允许延迟初始化录音设备。
    if (session->worker_thread) {
      session->worker_thread->BlockingCall(
          [&]() { session->guarded_adm->SetMicrophoneEnabled(true); });
    } else {
      session->guarded_adm->SetMicrophoneEnabled(true);
    }

    // 2. 懒加载创建本地语音源与音轨，并通过现有 AUDIO Transceiver Sender 替换/绑定发送。
    if (!session->local_audio_track && session->factory) {
      webrtc::AudioOptions opts;
      opts.echo_cancellation = true;
      opts.auto_gain_control = true;
      opts.noise_suppression = true;
      session->local_audio_source = session->factory->CreateAudioSource(opts);
      if (session->local_audio_source) {
        session->local_audio_track = session->factory->CreateAudioTrack(
            "xbx_local_mic", session->local_audio_source.get());
      }
    }

    bool bound = false;
    if (session->local_audio_track) {
      session->local_audio_track->set_enabled(true);
      if (session->pc) {
        for (const auto& transceiver : session->pc->GetTransceivers()) {
          if (!transceiver || transceiver->media_type() != MediaType::AUDIO) {
            continue;
          }
          auto sender = transceiver->sender();
          if (!sender) continue;
          if (transceiver->direction() == RtpTransceiverDirection::kRecvOnly) {
            (void)transceiver->SetDirectionWithError(
                RtpTransceiverDirection::kSendRecv);
          }
          if (sender->SetTrack(session->local_audio_track.get())) {
            session->local_audio_sender = sender;
            bound = true;
            break;
          }
        }
        if (!bound) {
          auto added = session->pc->AddTrack(session->local_audio_track,
                                             {"xbx_local_mic_stream"});
          if (added.ok()) {
            session->local_audio_sender = added.MoveValue();
            bound = true;
          }
        }
      }
    }
    session->local_audio_track_bound.store(bound, std::memory_order_release);
    return 0;
  }

  // 闭麦：立即解绑上行发送轨、销毁本地采集源并在 worker 线程停止 ADM 录音会话（恢复蓝牙 A2DP）。
  if (session->local_audio_sender) {
    session->local_audio_sender->SetTrack(nullptr);
    session->local_audio_sender = nullptr;
  }
  if (session->pc) {
    for (const auto& transceiver : session->pc->GetTransceivers()) {
      if (!transceiver || transceiver->media_type() != MediaType::AUDIO) {
        continue;
      }
      if (auto sender = transceiver->sender()) {
        if (sender->track() != nullptr) {
          sender->SetTrack(nullptr);
        }
      }
    }
  }
  if (session->local_audio_track) {
    session->local_audio_track->set_enabled(false);
    session->local_audio_track = nullptr;
  }
  session->local_audio_source = nullptr;
  session->local_audio_track_bound.store(false, std::memory_order_release);

  if (session->worker_thread) {
    session->worker_thread->BlockingCall(
        [&]() { session->guarded_adm->SetMicrophoneEnabled(false); });
  } else {
    session->guarded_adm->SetMicrophoneEnabled(false);
  }
  return 0;
}

int32_t xbx_rtc_session_set_audio_output(XbxRtcSession* session,
                                         bool muted,
                                         double volume) {
  if (!session) return -1;
  const double normalized =
      std::isfinite(volume) ? std::clamp(volume, 0.0, 1.0) : 1.0;
  {
    std::lock_guard<std::mutex> lock(session->audio_output_mu);
    session->audio_muted = muted;
    session->audio_volume = normalized;
  }
  session->ApplyAudioOutputToReceivers();
  return 0;
}

int32_t xbx_rtc_session_get_audio_guard_state(XbxRtcSession* session,
                                              XbxAudioGuardState* out_state) {
  if (!session || !session->guarded_adm || !out_state) return -1;
  if (session->worker_thread && !session->worker_thread->IsCurrent()) {
    *out_state = session->worker_thread->BlockingCall(
        [&]() { return session->guarded_adm->SnapshotState(); });
  } else {
    *out_state = session->guarded_adm->SnapshotState();
  }
  out_state->local_audio_track_bound =
      session->local_audio_track_bound.load(std::memory_order_acquire);
  return 0;
}

int32_t xbx_rtc_session_get_stats(XbxRtcSession* session,
                                  XbxRtcStatsSnapshot* out_stats,
                                  char* err_buf,
                                  size_t err_cap) {
  if (!session || !session->pc || !out_stats) {
    WriteError(err_buf, err_cap, "参数无效");
    return -1;
  }
  std::memset(out_stats, 0, sizeof(XbxRtcStatsSnapshot));

  auto obs = webrtc::make_ref_counted<SyncStatsObserver>();
  auto fut = obs->Future();
  session->pc->GetStats(obs.get());
  if (fut.wait_for(kAsyncOpTimeout) != std::future_status::ready) {
    WriteError(err_buf, err_cap, "GetStats 超时");
    return -1;
  }
  auto report = fut.get();
  if (!report) {
    return 0;
  }

  uint64_t total_video_jb_emitted = 0;
  double total_video_jb_delay = 0.0;
  double total_video_jb_target = 0.0;
  double total_video_jb_min = 0.0;
  uint64_t total_audio_jb_emitted = 0;
  double total_audio_jb_delay = 0.0;

  for (const auto* inbound : report->GetStatsOfType<RTCInboundRtpStreamStats>()) {
    if (!inbound || !inbound->kind.has_value()) continue;
    const uint64_t emitted =
        inbound->jitter_buffer_emitted_count.value_or(0);
    if (*inbound->kind == "video") {
      out_stats->video_frames_received += inbound->frames_received.value_or(0);
      out_stats->video_frames_decoded += inbound->frames_decoded.value_or(0);
      out_stats->video_frames_dropped += inbound->frames_dropped.value_or(0);
      out_stats->video_key_frames_decoded +=
          inbound->key_frames_decoded.value_or(0);
      out_stats->video_packets_received +=
          inbound->packets_received.value_or(0);
      out_stats->video_packets_lost += inbound->packets_lost.value_or(0);
      out_stats->video_nack_count += inbound->nack_count.value_or(0);
      out_stats->video_pli_count += inbound->pli_count.value_or(0);
      out_stats->video_fir_count += inbound->fir_count.value_or(0);
      out_stats->video_bytes_received += inbound->bytes_received.value_or(0);
      out_stats->video_fps = inbound->frames_per_second.value_or(0.0);
      out_stats->video_jitter_ms = inbound->jitter.value_or(0.0) * 1000.0;
      total_video_jb_emitted += emitted;
      total_video_jb_delay += inbound->jitter_buffer_delay.value_or(0.0);
      total_video_jb_target += inbound->jitter_buffer_target_delay.value_or(0.0);
      total_video_jb_min += inbound->jitter_buffer_minimum_delay.value_or(0.0);
      out_stats->video_freeze_count += inbound->freeze_count.value_or(0);
      out_stats->video_total_freezes_duration_ms +=
          inbound->total_freezes_duration.value_or(0.0) * 1000.0;
    } else if (*inbound->kind == "audio") {
      out_stats->audio_packets_received +=
          inbound->packets_received.value_or(0);
      out_stats->audio_packets_lost += inbound->packets_lost.value_or(0);
      out_stats->audio_jitter_ms = inbound->jitter.value_or(0.0) * 1000.0;
      total_audio_jb_emitted += emitted;
      total_audio_jb_delay += inbound->jitter_buffer_delay.value_or(0.0);
    }
  }

  {
    std::lock_guard<std::mutex> lock(session->stats_mu);
    if (total_video_jb_emitted > 0) {
      if (total_video_jb_emitted > session->prev_video_jb_emitted &&
          total_video_jb_delay >= session->prev_video_jb_delay_sec) {
        const double d_emitted =
            static_cast<double>(total_video_jb_emitted - session->prev_video_jb_emitted);
        out_stats->video_jitter_buffer_delay_ms =
            ((total_video_jb_delay - session->prev_video_jb_delay_sec) / d_emitted) * 1000.0;
        out_stats->video_jitter_buffer_target_delay_ms =
            ((total_video_jb_target - session->prev_video_jb_target_sec) / d_emitted) * 1000.0;
        out_stats->video_jitter_buffer_min_delay_ms =
            ((total_video_jb_min - session->prev_video_jb_min_sec) / d_emitted) * 1000.0;
      } else {
        const double denom = static_cast<double>(total_video_jb_emitted);
        out_stats->video_jitter_buffer_delay_ms = (total_video_jb_delay / denom) * 1000.0;
        out_stats->video_jitter_buffer_target_delay_ms = (total_video_jb_target / denom) * 1000.0;
        out_stats->video_jitter_buffer_min_delay_ms = (total_video_jb_min / denom) * 1000.0;
      }
      session->prev_video_jb_emitted = total_video_jb_emitted;
      session->prev_video_jb_delay_sec = total_video_jb_delay;
      session->prev_video_jb_target_sec = total_video_jb_target;
      session->prev_video_jb_min_sec = total_video_jb_min;
    }
    if (total_audio_jb_emitted > 0) {
      if (total_audio_jb_emitted > session->prev_audio_jb_emitted &&
          total_audio_jb_delay >= session->prev_audio_jb_delay_sec) {
        const double d_emitted =
            static_cast<double>(total_audio_jb_emitted - session->prev_audio_jb_emitted);
        out_stats->audio_jitter_buffer_delay_ms =
            ((total_audio_jb_delay - session->prev_audio_jb_delay_sec) / d_emitted) * 1000.0;
      } else {
        out_stats->audio_jitter_buffer_delay_ms =
            (total_audio_jb_delay / static_cast<double>(total_audio_jb_emitted)) * 1000.0;
      }
      session->prev_audio_jb_emitted = total_audio_jb_emitted;
      session->prev_audio_jb_delay_sec = total_audio_jb_delay;
    }
  }

  for (const auto* pair : report->GetStatsOfType<RTCIceCandidatePairStats>()) {
    if (!pair) continue;
    const bool is_selected = pair->nominated.value_or(false) &&
                             pair->state.value_or("") == "succeeded";
    if (is_selected || !out_stats->has_selected_candidate_pair) {
      if (pair->current_round_trip_time.has_value()) {
        out_stats->current_rtt_ms = *pair->current_round_trip_time * 1000.0;
      }
      if (pair->available_incoming_bitrate.has_value()) {
        out_stats->available_incoming_bitrate_bps =
            *pair->available_incoming_bitrate;
      }
      if (is_selected) {
        out_stats->has_selected_candidate_pair = true;
      }
    }
  }

  return 0;
}

int32_t xbx_rtc_session_push_loopback_h264_frame(XbxRtcSession* session,
                                                 const uint8_t* annexb_data,
                                                 size_t len,
                                                 uint32_t width,
                                                 uint32_t height,
                                                 bool is_keyframe,
                                                 uint32_t rtp_timestamp,
                                                 char* err_buf,
                                                 size_t err_cap) {
  if (!session || !session->loopback_queue || !session->loopback_source) {
    WriteError(err_buf, err_cap, "未启用 enable_loopback_h264_sender");
    return -1;
  }
  if (!annexb_data || len == 0) {
    WriteError(err_buf, err_cap, "H.264 帧数据为空");
    return -1;
  }
  LoopbackQueuedFrame item;
  item.annexb.assign(annexb_data, annexb_data + len);
  item.width = width;
  item.height = height;
  item.is_keyframe = is_keyframe;
  item.rtp_timestamp = rtp_timestamp;
  {
    std::lock_guard<std::mutex> lock(session->loopback_queue->mu);
    session->loopback_queue->frames.push_back(std::move(item));
  }
  session->loopback_source->PushTriggerFrame(width, height);
  return 0;
}

void xbx_rtc_free_string(char* ptr) {
  if (ptr) {
    std::free(ptr);
  }
}

}  // extern "C"
