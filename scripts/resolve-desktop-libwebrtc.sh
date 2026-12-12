#!/usr/bin/env bash
set -euo pipefail

# 桌面预编译 libwebrtc 供应链解析与校验脚本（macOS arm64 / Windows x64）。
# 用法：
#   ./scripts/resolve-desktop-libwebrtc.sh [mac-arm64|win-x64] [--verify-only]

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MANIFEST="${REPO_ROOT}/crates/xbox-native-rtc/webrtc-manifest.json"

PLATFORM="${1:-}"
VERIFY_ONLY="0"
if [[ "${PLATFORM}" == "--verify-only" ]]; then
  PLATFORM=""
  VERIFY_ONLY="1"
elif [[ "${2:-}" == "--verify-only" ]]; then
  VERIFY_ONLY="1"
fi

if [[ -z "${PLATFORM}" ]]; then
  OS="$(uname -s)"
  ARCH="$(uname -m)"
  case "${OS}:${ARCH}" in
    Darwin:arm64) PLATFORM="mac-arm64" ;;
    MINGW*:x86_64|MSYS*:x86_64|CYGWIN*:x86_64) PLATFORM="win-x64" ;;
    *)
      echo "不支持的宿主平台: ${OS}:${ARCH}（请显式传入 mac-arm64 或 win-x64）" >&2
      exit 1
      ;;
  esac
fi

eval "$(python3 - "${MANIFEST}" "${PLATFORM}" <<'PY'
import json, shlex, sys
manifest_path, platform = sys.argv[1], sys.argv[2]
with open(manifest_path, "r", encoding="utf-8") as f:
    data = json.load(f)
artifact = data["artifacts"].get(platform)
if not artifact:
    sys.stderr.write(f"manifest 中未找到平台配置: {platform}\n")
    sys.exit(1)
print("RELEASE_TAG=" + shlex.quote(data["releaseTag"]))
print("ARCHIVE_NAME=" + shlex.quote(artifact["archiveName"]))
print("EXTRACTED_ROOT=" + shlex.quote(artifact["extractedRoot"]))
print("LIB_REL=" + shlex.quote(artifact["libraryRelativePath"]))
print("DOWNLOAD_URL=" + shlex.quote(artifact["url"]))
print("EXPECTED_SHA256=" + shlex.quote(artifact["sha256"]))
PY
)"

CACHE_BASE="${REPO_ROOT}/target/webrtc-prebuilt/${RELEASE_TAG}"
ARCHIVE_PATH="${CACHE_BASE}/${ARCHIVE_NAME}"
EXTRACT_PARENT="${CACHE_BASE}/${PLATFORM}"
SDK_ROOT="${EXTRACT_PARENT}/${EXTRACTED_ROOT}"

compute_sha256() {
  if command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | awk '{print $1}'
  elif command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  else
    python3 -c 'import hashlib,sys; h=hashlib.sha256();
with open(sys.argv[1],"rb") as f:
    for b in iter(lambda:f.read(1<<20), b""): h.update(b)
print(h.hexdigest())' "$1"
  fi
}

mkdir -p "${CACHE_BASE}"

if [[ -f "${SDK_ROOT}/${LIB_REL}" && -f "${SDK_ROOT}/webrtc.ninja" && -d "${SDK_ROOT}/include" ]]; then
  if [[ -f "${ARCHIVE_PATH}" ]]; then
    ACTUAL_SHA="$(compute_sha256 "${ARCHIVE_PATH}")"
    if [[ "${ACTUAL_SHA}" != "${EXPECTED_SHA256}" ]]; then
      echo "归档校验失败: 期望 ${EXPECTED_SHA256}, 实际 ${ACTUAL_SHA}" >&2
      exit 1
    fi
  fi
  echo "${SDK_ROOT}"
  exit 0
fi

if [[ "${VERIFY_ONLY}" == "1" ]]; then
  echo "预编译 libwebrtc 未就绪: ${SDK_ROOT}" >&2
  exit 1
fi

if [[ ! -f "${ARCHIVE_PATH}" ]]; then
  echo "正在下载 ${ARCHIVE_NAME} (${RELEASE_TAG})..." >&2
  TMP_ARCHIVE="${ARCHIVE_PATH}.tmp.$$"
  trap 'rm -f "${TMP_ARCHIVE}"' EXIT
  curl -sSfL -o "${TMP_ARCHIVE}" "${DOWNLOAD_URL}"
  mv "${TMP_ARCHIVE}" "${ARCHIVE_PATH}"
  trap - EXIT
fi

ACTUAL_SHA="$(compute_sha256 "${ARCHIVE_PATH}")"
if [[ "${ACTUAL_SHA}" != "${EXPECTED_SHA256}" ]]; then
  echo "SHA-256 校验失败: 期望 ${EXPECTED_SHA256}, 实际 ${ACTUAL_SHA}" >&2
  rm -f "${ARCHIVE_PATH}"
  exit 1
fi

mkdir -p "${EXTRACT_PARENT}"
echo "正在解压 ${ARCHIVE_NAME}（约 4 万个文件，Windows 下可能需要数分钟）..." >&2
unzip -o "${ARCHIVE_PATH}" -d "${EXTRACT_PARENT}" | awk 'NR % 5000 == 0 { printf "已解压 %d 个条目\n", NR }'

if [[ ! -f "${SDK_ROOT}/${LIB_REL}" || ! -f "${SDK_ROOT}/webrtc.ninja" ]]; then
  echo "解压后缺少关键产物: ${SDK_ROOT}/${LIB_REL} 或 webrtc.ninja" >&2
  exit 1
fi

echo "${SDK_ROOT}"
