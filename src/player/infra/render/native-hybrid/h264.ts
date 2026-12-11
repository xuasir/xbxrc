// WebKit 可交付 Annex B 或四字节长度前缀。只在 Worker 内重排压缩字节。
function hasAnnexBStartCode(bytes: Uint8Array): boolean {
  return (bytes.length >= 4 && bytes[0] === 0 && bytes[1] === 0 && (bytes[2] === 1 || (bytes[2] === 0 && bytes[3] === 1)))
    || (bytes.length >= 3 && bytes[0] === 0 && bytes[1] === 0 && bytes[2] === 1)
}

function nalUnits(bytes: Uint8Array): Uint8Array[] {
  const units: Uint8Array[] = []
  let i = 0
  // 优先识别 Annex B 起始码，避免极短 5 字节 Annex B 包被误判为 4 字节 AVCC 长度前缀。
  if (!hasAnnexBStartCode(bytes)) {
    const lengths = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength)
    while (i + 4 < bytes.length) {
      const size = lengths.getUint32(i)
      if (!size || size > bytes.length - i - 4 || bytes[i + 4] & 0x80)
        break
      units.push(bytes.subarray(i + 4, i + 4 + size))
      i += 4 + size
    }
    if (i === bytes.length && units.length)
      return units
    units.length = 0
  }
  let start = -1
  let zeros = 0
  for (i = 0; i < bytes.length; i++) {
    const byte = bytes[i]
    if (byte === 1 && zeros >= 2) {
      if (start >= 0 && i - zeros > start)
        units.push(bytes.subarray(start, i - zeros))
      start = i + 1
    }
    else if (start < 0 && byte !== 0) {
      return []
    }
    zeros = byte === 0 ? zeros + 1 : 0
  }
  if (start >= 0 && start < bytes.length)
    units.push(bytes.subarray(start))
  return units
}

export class H264AccessUnits {
  private sps?: Uint8Array
  private pps?: Uint8Array

  read(data: ArrayBuffer) {
    if (!data.byteLength || data.byteLength > 8 * 1024 * 1024 - 32)
      return
    const units = nalUnits(new Uint8Array(data))
    if (!units.length)
      return
    let picture = false
    let idr = false
    for (const unit of units) {
      const type = unit[0] & 31
      if (type === 7 && unit.length <= 65535)
        this.sps = unit.slice()
      if (type === 8 && unit.length <= 65535)
        this.pps = unit.slice()
      picture ||= type >= 1 && type <= 5
      idr ||= type === 5
    }
    const key = Boolean(idr && this.sps && this.pps)
    const payload = key
      ? [this.sps!, this.pps!, ...units.filter(u => ![7, 8].includes(u[0] & 31))]
      : units
    return { key, picture, payload }
  }
}

export function packAccessUnit(units: Uint8Array[], epoch: number, rtp: number, ssrc: number, key: boolean, ingress: number) {
  const length = units.reduce((size, unit) => size + 4 + unit.length, 32)
  if (length > 8 * 1024 * 1024)
    throw new Error('accessUnitTooLarge')
  const packet = new Uint8Array(length)
  const view = new DataView(packet.buffer)
  view.setUint32(0, epoch, true)
  view.setUint32(4, rtp, true)
  view.setUint32(8, ssrc, true)
  view.setUint32(12, Number(key), true)
  view.setFloat64(16, ingress, true)
  let offset = 32
  for (const unit of units) {
    view.setUint32(offset, unit.length)
    packet.set(unit, offset + 4)
    offset += unit.length + 4
  }
  return packet.buffer
}
