#!/usr/bin/env node
import { spawnSync } from 'node:child_process'
import { existsSync, readFileSync } from 'node:fs'
import { resolve } from 'node:path'

const root = resolve(import.meta.dirname, '..')
const platform = process.platform === 'darwin' && process.arch === 'arm64'
  ? 'mac-arm64'
  : process.platform === 'win32' && process.arch === 'x64' ? 'win-x64' : null
if (!platform)
  throw new Error('原生桌面构建支持 macOS arm64 与 Windows x64')

const manifest = JSON.parse(readFileSync(resolve(root, 'crates/xbox-native-rtc/webrtc-manifest.json'), 'utf8'))
const requiredEntries = [manifest.artifacts[platform].libraryRelativePath, 'include', 'webrtc.ninja']
const isReady = sdk => requiredEntries.every(entry => existsSync(resolve(sdk, entry)))

if (process.env.XBX_LIBWEBRTC_DIR?.trim()) {
  const sdk = resolve(process.env.XBX_LIBWEBRTC_DIR.trim())
  for (const entry of requiredEntries) {
    if (!existsSync(resolve(sdk, entry)))
      throw new Error(`指定的 libwebrtc SDK 缺少 ${entry}: ${sdk}`)
  }
  console.log(sdk)
}
else {
  // 本地缓存已就绪时直接复用，避免在 Windows 上依赖 bash
  const cached = resolve(root, 'target/webrtc-prebuilt', manifest.releaseTag, platform, manifest.artifacts[platform].extractedRoot)
  if (isReady(cached)) {
    console.log(cached)
  }
  else {
    const result = spawnSync('bash', [resolve(root, 'scripts/resolve-desktop-libwebrtc.sh'), platform, ...process.argv.slice(2)], { cwd: root, stdio: 'inherit' })
    if (result.error?.code === 'ENOENT')
      throw new Error('未找到 bash：Windows 请安装 Git Bash，或设置 XBX_LIBWEBRTC_DIR 指向已解压的 libwebrtc SDK')
    if (result.error)
      throw result.error
    process.exitCode = result.status ?? 1
  }
}
