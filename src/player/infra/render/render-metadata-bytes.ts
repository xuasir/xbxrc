// 字段名/短枚举只缓存长度，正文与帧资源保持原归属；缓存上限防止扩展协议积累字符串。
const keys = new Map<string, number>()
const strings = new Map<string, number>()

function stringLength(value: string, cache: Map<string, number>): number {
  const previous = cache.get(value)
  if (previous !== undefined)
    return previous
  const length = JSON.stringify(value).length
  if (value.length <= 64 && cache.size < 256)
    cache.set(value, length)
  return length
}

function primitiveLength(value: unknown): number | undefined {
  if (value === null)
    return 4
  if (typeof value === 'number')
    return Number.isFinite(value) ? String(value).length : 4
  if (typeof value === 'boolean')
    return value ? 4 : 5
  if (typeof value === 'string')
    return stringLength(value, strings)
  return undefined
}

const MAX_FAST_DEPTH = 8

function arrayLength(value: unknown[], depth: number): number | undefined {
  if (depth > MAX_FAST_DEPTH)
    return undefined
  let size = 2
  for (let i = 0; i < value.length; i++) {
    const item = value[i]
    let length: number | undefined
    if (item === undefined || typeof item === 'function' || typeof item === 'symbol')
      length = 4
    else
      length = valueLength(item, depth + 1, false)
    if (length === undefined)
      return undefined
    size += length + Number(i > 0)
  }
  return size
}

function valueLength(item: unknown, depth: number, omitResources: boolean): number | undefined {
  const primitive = primitiveLength(item)
  if (primitive !== undefined)
    return primitive
  if (Array.isArray(item))
    return arrayLength(item, depth)
  if (item && typeof item === 'object')
    return objectLength(item as Record<string, unknown>, depth, omitResources)
  return undefined
}

function objectLength(value: Record<string, unknown>, depth: number, omitResources = false): number | undefined {
  if (depth > MAX_FAST_DEPTH || Object.getPrototypeOf(value) !== Object.prototype || 'toJSON' in value)
    return undefined
  let size = 2
  let fields = 0
  for (const key of Object.keys(value)) {
    if (omitResources && (key === 'frame' || key === 'track' || key === 'port'))
      continue
    const item = value[key]
    if (item === undefined || typeof item === 'function' || typeof item === 'symbol')
      continue
    const length = valueLength(item, depth + 1, false)
    if (length === undefined)
      return undefined
    size += stringLength(key, keys) + 1 + length + Number(fields++ > 0)
  }
  return size
}
/** 精确保持 JSON 元数据 UTF-16 长度×2，复杂扩展继续走原算法。 */
export function renderMetadataBytes(message: object): number {
  const length = objectLength(message as Record<string, unknown>, 0, true)
  if (length !== undefined)
    return length * 2
  const { frame: _frame, track: _track, port: _port, ...metadata } = message as Record<string, unknown>
  return JSON.stringify(metadata).length * 2
}
