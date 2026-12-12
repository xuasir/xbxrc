//! 切入点 3：纯 Rust Xbox SDP 协商策略与 ICE 候选过滤。
//!
//! 职责对齐主线 `SdpManipulator.ts` 与 `WebRtcTransport.ts`：
//! - H.264 profile 优先级排序（High > Main > Constrained Baseline）与可选码率/分辨率约束；
//! - Opus 音频单/双声道（Stereo + In-Band FEC）偏好改写；
//! - 过滤 Xbox 偶发非法 UDP+tcptype ICE 候选及归一化 `a=end-of-candidates`。

use crate::controls::SdpAndFeedbackControl;
use crate::types::IceCandidateInit;

/// 归一化后的远端 ICE 候选动作。
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum NormalizedIceCandidate {
    /// 合法候选，正常注入 PeerConnection。
    Apply(IceCandidateInit),
    /// 候选流结束标记（空 candidate）。
    EndOfCandidates {
        sdp_mid: Option<String>,
        sdp_mline_index: Option<i32>,
    },
    /// 非法候选（如 UDP 带 tcptype），安全丢弃并计数。
    Ignored(&'static str),
}

/// 过滤与归一化来自 Xbox 信令的 ICE 候选。
pub fn normalize_remote_ice_candidate(candidate: &IceCandidateInit) -> NormalizedIceCandidate {
    let trimmed = candidate.candidate.trim();
    if trimmed.is_empty() || trimmed == "a=end-of-candidates" {
        return NormalizedIceCandidate::EndOfCandidates {
            sdp_mid: candidate.sdp_mid.clone(),
            sdp_mline_index: candidate.sdp_mline_index,
        };
    }
    if trimmed.contains("UDP") && trimmed.contains("tcptype") {
        return NormalizedIceCandidate::Ignored("invalid-udp-tcptype");
    }
    let normalized = trimmed.strip_prefix("a=").unwrap_or(trimmed).to_string();
    NormalizedIceCandidate::Apply(IceCandidateInit {
        candidate: normalized,
        sdp_mid: candidate.sdp_mid.clone(),
        sdp_mline_index: candidate.sdp_mline_index,
    })
}

/// 将 `SdpAndFeedbackControl` 策略应用到本地 Offer SDP。
pub fn apply_offer_sdp_policy(sdp: &str, policy: &SdpAndFeedbackControl) -> String {
    let mut result = prioritize_h264_profiles(sdp, &policy.preferred_h264_profiles);
    if let Some(max_kbps) = policy.max_video_bitrate_kbps {
        if max_kbps > 0 {
            result = set_media_bitrate_as(&result, "video", max_kbps);
        }
    }
    if let (Some(max_fs), Some(max_fps)) =
        (policy.max_frame_size_macroblocks, policy.max_frame_rate)
    {
        if max_fs > 0 && max_fps > 0 {
            result = apply_h264_fmtp_constraints(&result, max_fs, max_fps);
        }
    }
    result = set_opus_channel_preference(&result, policy.audio_channels);
    result
}

/// 按首选 profile 前缀与 H.264 等级（High > Main > Baseline）重排 `m=video` payload 列表。
pub fn prioritize_h264_profiles(sdp: &str, preferred_profiles: &[String]) -> String {
    let sep = if sdp.contains("\r\n") { "\r\n" } else { "\n" };
    let mut lines: Vec<String> = sdp.lines().map(str::to_string).collect();
    let Some((video_start, video_end)) = find_media_section(&lines, "video") else {
        return sdp.to_string();
    };

    // 找出所有 H.264 payload type 及其关联的 RTX payload type。
    let mut h264_pts: Vec<(String, i32, bool, usize)> = Vec::new();
    let mut rtx_apt_map: Vec<(String, String)> = Vec::new();

    for (idx, line) in lines[video_start..video_end].iter().enumerate() {
        if let Some(rest) = line.strip_prefix("a=rtpmap:") {
            if let Some((pt, codec)) = rest.split_once(' ') {
                let upper = codec.to_ascii_uppercase();
                if upper.starts_with("H264/") {
                    h264_pts.push((pt.to_string(), 0, false, idx));
                }
            }
        }
    }

    if h264_pts.is_empty() {
        return sdp.to_string();
    }

    for line in &lines[video_start..video_end] {
        if let Some(rest) = line.strip_prefix("a=fmtp:") {
            if let Some((pt, params)) = rest.split_once(' ') {
                if let Some(apt) = extract_param(params, "apt=") {
                    rtx_apt_map.push((pt.to_string(), apt.to_string()));
                }
                if let Some(profile_id) = extract_param(params, "profile-level-id=") {
                    let lower = profile_id.to_ascii_lowercase();
                    if let Some(entry) = h264_pts.iter_mut().find(|(p, _, _, _)| p == pt) {
                        entry.1 = rank_h264_profile(&lower);
                        entry.2 = preferred_profiles.iter().any(|pref| {
                            let p = pref.trim().to_ascii_lowercase();
                            !p.is_empty() && lower.starts_with(&p)
                        });
                    }
                }
            }
        }
    }

    h264_pts.sort_by(|a, b| {
        b.2.cmp(&a.2)
            .then_with(|| b.1.cmp(&a.1))
            .then_with(|| a.3.cmp(&b.3))
    });

    let mut ordered_preferred: Vec<String> = Vec::new();
    for (pt, _, _, _) in &h264_pts {
        ordered_preferred.push(pt.clone());
        for (rtx_pt, apt) in &rtx_apt_map {
            if apt == pt && !ordered_preferred.contains(rtx_pt) {
                ordered_preferred.push(rtx_pt.clone());
            }
        }
    }

    let m_parts: Vec<&str> = lines[video_start].split_whitespace().collect();
    if m_parts.len() <= 3 {
        return sdp.to_string();
    }
    let existing: Vec<String> = m_parts[3..].iter().map(|s| (*s).to_string()).collect();
    let mut new_pts: Vec<String> = ordered_preferred
        .into_iter()
        .filter(|pt| existing.contains(pt))
        .collect();
    for pt in existing {
        if !new_pts.contains(&pt) {
            new_pts.push(pt);
        }
    }

    let mut rebuilt = m_parts[..3].join(" ");
    rebuilt.push(' ');
    rebuilt.push_str(&new_pts.join(" "));
    lines[video_start] = rebuilt;

    let mut out = lines.join(sep);
    if sdp.ends_with('\n') {
        out.push_str(sep);
    }
    out
}

/// 在指定媒体段注入或替换 `b=AS:<kbps>`。
pub fn set_media_bitrate_as(sdp: &str, media: &str, bitrate_kbps: u32) -> String {
    let sep = if sdp.contains("\r\n") { "\r\n" } else { "\n" };
    let mut lines: Vec<String> = sdp.lines().map(str::to_string).collect();
    let Some((start, end)) = find_media_section(&lines, media) else {
        return sdp.to_string();
    };

    let mut section: Vec<String> = lines[start..end]
        .iter()
        .filter(|line| !line.starts_with("b=AS:") && !line.starts_with("b=TIAS:"))
        .cloned()
        .collect();

    let mut insert_at = 1usize;
    while insert_at < section.len()
        && (section[insert_at].starts_with("i=") || section[insert_at].starts_with("c="))
    {
        insert_at += 1;
    }
    section.insert(insert_at, format!("b=AS:{bitrate_kbps}"));
    lines.splice(start..end, section);

    let mut out = lines.join(sep);
    if sdp.ends_with('\n') {
        out.push_str(sep);
    }
    out
}

/// 为 H.264 `a=fmtp` 附加 `max-fs` 与 `max-fr` 约束。
pub fn apply_h264_fmtp_constraints(sdp: &str, max_fs: u32, max_fps: u32) -> String {
    let sep = if sdp.contains("\r\n") { "\r\n" } else { "\n" };
    let mut lines: Vec<String> = sdp.lines().map(str::to_string).collect();
    let Some((start, end)) = find_media_section(&lines, "video") else {
        return sdp.to_string();
    };

    let mut h264_pts = Vec::new();
    for line in &lines[start..end] {
        if let Some(rest) = line.strip_prefix("a=rtpmap:") {
            if let Some((pt, codec)) = rest.split_once(' ') {
                if codec.to_ascii_uppercase().starts_with("H264/") {
                    h264_pts.push(pt.to_string());
                }
            }
        }
    }

    for line in &mut lines[start..end] {
        if let Some(rest) = line.strip_prefix("a=fmtp:") {
            if let Some((pt, params)) = rest.split_once(' ') {
                if h264_pts.iter().any(|p| p == pt) {
                    let mut updated = params.to_string();
                    if !updated.contains("max-fs=") {
                        updated.push_str(&format!(";max-fs={max_fs}"));
                    }
                    if !updated.contains("max-fr=") {
                        updated.push_str(&format!(";max-fr={max_fps}"));
                    }
                    *line = format!("a=fmtp:{pt} {updated}");
                }
            }
        }
    }

    let mut out = lines.join(sep);
    if sdp.ends_with('\n') {
        out.push_str(sep);
    }
    out
}

/// 配置 Opus `a=fmtp` 的 Stereo / In-Band FEC 偏好。
pub fn set_opus_channel_preference(sdp: &str, channels: u8) -> String {
    let sep = if sdp.contains("\r\n") { "\r\n" } else { "\n" };
    let mut lines: Vec<String> = sdp.lines().map(str::to_string).collect();
    let Some((start, end)) = find_media_section(&lines, "audio") else {
        return sdp.to_string();
    };

    let mut opus_pt: Option<String> = None;
    for line in &lines[start..end] {
        if let Some(rest) = line.strip_prefix("a=rtpmap:") {
            if let Some((pt, codec)) = rest.split_once(' ') {
                if codec.to_ascii_lowercase().starts_with("opus/") {
                    opus_pt = Some(pt.to_string());
                    break;
                }
            }
        }
    }
    let Some(pt) = opus_pt else {
        return sdp.to_string();
    };

    let stereo_val = if channels >= 2 { "1" } else { "0" };
    let prefix = format!("a=fmtp:{pt} ");
    let mut patched = false;
    for line in &mut lines[start..end] {
        if let Some(params) = line.strip_prefix(&prefix) {
            let mut kvs: Vec<String> = params
                .split(';')
                .filter(|item| {
                    let trimmed = item.trim();
                    !trimmed.is_empty()
                        && !trimmed.starts_with("stereo=")
                        && !trimmed.starts_with("sprop-stereo=")
                })
                .map(|s| s.trim().to_string())
                .collect();
            kvs.push(format!("stereo={stereo_val}"));
            kvs.push(format!("sprop-stereo={stereo_val}"));
            if !kvs.iter().any(|item| item.starts_with("useinbandfec=")) {
                kvs.push("useinbandfec=1".to_string());
            }
            *line = format!("{prefix}{}", kvs.join(";"));
            patched = true;
            break;
        }
    }

    if !patched {
        lines.insert(
            end,
            format!(
                "{prefix}minptime=10;useinbandfec=1;stereo={stereo_val};sprop-stereo={stereo_val}"
            ),
        );
    }

    let mut out = lines.join(sep);
    if sdp.ends_with('\n') {
        out.push_str(sep);
    }
    out
}

fn find_media_section(lines: &[String], media: &str) -> Option<(usize, usize)> {
    let prefix = format!("m={media} ");
    let start = lines.iter().position(|line| line.starts_with(&prefix))?;
    let end = lines[start + 1..]
        .iter()
        .position(|line| line.starts_with("m="))
        .map(|offset| start + 1 + offset)
        .unwrap_or(lines.len());
    Some((start, end))
}

fn extract_param<'a>(params: &'a str, key: &str) -> Option<&'a str> {
    params.split(';').find_map(|segment| {
        segment
            .trim()
            .strip_prefix(key)
            .map(|val| val.trim_end_matches(';'))
    })
}

fn rank_h264_profile(profile_level_id: &str) -> i32 {
    if profile_level_id.starts_with("6400") {
        30 // High
    } else if profile_level_id.starts_with("4d00") {
        20 // Main
    } else if profile_level_id.starts_with("42e0") {
        15 // Constrained Baseline
    } else if profile_level_id.starts_with("4200") {
        10 // Baseline
    } else {
        5
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const SAMPLE_SDP: &str = "\
v=0\r\n\
o=- 123 2 IN IP4 127.0.0.1\r\n\
s=-\r\n\
t=0 0\r\n\
m=audio 9 UDP/TLS/RTP/SAVPF 111\r\n\
c=IN IP4 0.0.0.0\r\n\
a=rtpmap:111 opus/48000/2\r\n\
a=fmtp:111 minptime=10;useinbandfec=1\r\n\
m=video 9 UDP/TLS/RTP/SAVPF 96 97 102 103 104 105\r\n\
c=IN IP4 0.0.0.0\r\n\
a=rtpmap:96 VP8/90000\r\n\
a=rtpmap:97 rtx/90000\r\n\
a=fmtp:97 apt=96\r\n\
a=rtpmap:102 H264/90000\r\n\
a=fmtp:102 level-asymmetry-allowed=1;packetization-mode=1;profile-level-id=42e01f\r\n\
a=rtpmap:103 rtx/90000\r\n\
a=fmtp:103 apt=102\r\n\
a=rtpmap:104 H264/90000\r\n\
a=fmtp:104 level-asymmetry-allowed=1;packetization-mode=1;profile-level-id=4d001f\r\n\
a=rtpmap:105 rtx/90000\r\n\
a=fmtp:105 apt=104\r\n";

    #[test]
    fn prioritizes_h264_with_rtx_and_sets_stereo_opus() {
        let mut policy = SdpAndFeedbackControl::default();
        policy.max_video_bitrate_kbps = Some(20_000);
        let patched = apply_offer_sdp_policy(SAMPLE_SDP, &policy);
        assert!(patched.contains("m=video 9 UDP/TLS/RTP/SAVPF 104 105 102 103 96 97\r\n"));
        assert!(patched.contains("b=AS:20000\r\n"));
        assert!(patched.contains("stereo=1;sprop-stereo=1"));
    }

    #[test]
    fn filters_invalid_udp_tcptype_and_handles_end_of_candidates() {
        let bad = IceCandidateInit {
            candidate: "candidate:1 1 UDP 2122260223 192.168.1.2 50000 typ host tcptype passive"
                .into(),
            sdp_mid: Some("0".into()),
            sdp_mline_index: Some(0),
        };
        assert_eq!(
            normalize_remote_ice_candidate(&bad),
            NormalizedIceCandidate::Ignored("invalid-udp-tcptype")
        );

        let eoc = IceCandidateInit {
            candidate: "a=end-of-candidates".into(),
            sdp_mid: Some("0".into()),
            sdp_mline_index: Some(0),
        };
        assert_eq!(
            normalize_remote_ice_candidate(&eoc),
            NormalizedIceCandidate::EndOfCandidates {
                sdp_mid: Some("0".into()),
                sdp_mline_index: Some(0),
            }
        );
    }
}
