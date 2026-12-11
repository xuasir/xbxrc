/**
 * Probe 1 · WebView2 (Chromium) RTCRtpScriptTransform + 48B 哑 IDR 零自发 PLI 核验辅助脚本。
 *
 * 在 WebView2 DevTools / 集成夹具中复用 `src/player/infra/render/native-hybrid/worker.ts` 导出的
 * `KEEPALIVE_IDR`，运行本地 30 秒 H.264 环回并统计 `pliCount` 与 `framesDecoded` 增量。
 */
export const KEEPALIVE_IDR_BYTES = [
  0, 0, 0, 1, 103, 66, 192, 10, 218, 123, 1, 16, 0, 0, 3, 0, 16, 0, 0, 3, 3, 192, 241, 34, 106,
  0, 0, 0, 1, 104, 206, 15, 44, 128,
  0, 0, 0, 1, 101, 136, 132, 11, 242, 98, 128, 0, 171, 206,
]

export function evaluateProbe1Stats(startStats, endStats) {
  const pliDelta = (endStats.pliCount ?? 0) - (startStats.pliCount ?? 0)
  const audioPacketsDelta = (endStats.audioPacketsReceived ?? 0) - (startStats.audioPacketsReceived ?? 0)
  const encodedFramesDelta = (endStats.encodedVideoFrames ?? 0) - (startStats.encodedVideoFrames ?? 0)
  return {
    pass: pliDelta === 0 && audioPacketsDelta > 0 && encodedFramesDelta > 0,
    pliDelta,
    audioPacketsDelta,
    encodedFramesDelta,
  }
}
