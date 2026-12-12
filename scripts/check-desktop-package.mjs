#!/usr/bin/env node
import { execFileSync } from 'node:child_process'
import { join, resolve } from 'node:path'
import { readReleaseIdentity, repositoryRoot } from './release-edition.mjs'
import { checkMacosRuntime } from './macos-runtime-lib.mjs'

const identity = readReleaseIdentity()
const target = resolve(repositoryRoot, process.env.CARGO_TARGET_DIR ?? identity.targetDirectory, 'release')
const architecture = process.argv[2]
if (!['aarch64', 'x86_64'].includes(architecture))
  throw new Error('安装包检查需要明确架构 aarch64 / x86_64')
if (process.platform === 'darwin') {
  const app = join(target, 'bundle/macos', `${identity.productName}.app`)
  const plist = key => execFileSync('plutil', ['-extract', key, 'raw', '-o', '-', join(app, 'Contents/Info.plist')], { encoding: 'utf8' }).trim()
  if (plist('CFBundleIdentifier') !== identity.identifier || plist('CFBundleShortVersionString') !== identity.version)
    throw new Error('app 的安装身份或版本与当前 edition 不符')
  const closure = checkMacosRuntime(app, { architectures: [architecture === 'aarch64' ? 'arm64' : 'x86_64'] })
  console.log(JSON.stringify({ edition: identity.edition, identifier: identity.identifier, version: identity.version, app, closure }, null, 2))
}
else if (process.platform === 'win32') {
  if (architecture !== 'x86_64')
    throw new Error('Windows 发行架构必须为 x86_64')
  const binary = join(target, 'xbxrc.exe')
  const path = binary.replaceAll("'", "''")
  const details = JSON.parse(execFileSync('powershell', ['-NoProfile', '-Command', `(Get-Item -LiteralPath '${path}').VersionInfo | Select-Object ProductName,ProductVersion | ConvertTo-Json -Compress`], { encoding: 'utf8' }))
  if (details.ProductName !== identity.productName || details.ProductVersion !== identity.version)
    throw new Error('exe 的产品名称或版本与当前 edition 不符')
  const dependencies = execFileSync('dumpbin', ['/dependents', binary], { encoding: 'utf8' })
  console.log(JSON.stringify({ edition: identity.edition, details, binary }, null, 2))
}
else {
  throw new Error('桌面发行检查支持 macOS 和 Windows')
}
