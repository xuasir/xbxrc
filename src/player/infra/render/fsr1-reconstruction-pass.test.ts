import { describe, expect, it } from 'vitest'
import { buildEasuFragmentSource } from './fsr1-reconstruction-pass'

describe('eASU sample budget', () => {
  it.each([true, false])('retains twelve spatial taps with 12-tap compat fetches or native textureGather (compat=%s)', (compatibility) => {
    const shader = buildEasuFragmentSource(compatibility)
    const main = shader.split('void main(){')[1]!
    expect(main.match(/FsrEasuTapF\(/g)).toHaveLength(12)
    if (compatibility) {
      expect(main.match(/FsrEasuGatherTopRGB\(/g)).toHaveLength(1)
      expect(main.match(/FsrEasuGatherRGB\(/g)).toHaveLength(2)
      expect(main.match(/FsrEasuGatherBottomRGB\(/g)).toHaveLength(1)
      // 兼容模式按首组 2 + 中间两组各 4 + 末组 2 计 12 次有效 texelFetch。
      const topBody = shader.split('void FsrEasuGatherTopRGB')[1]!.split('void FsrEasuGatherRGB')[0]!
      const midBody = shader.split('void FsrEasuGatherRGB')[1]!.split('void FsrEasuGatherBottomRGB')[0]!
      const bottomBody = shader.split('void FsrEasuGatherBottomRGB')[1]!.split('void FsrEasuTapF')[0]!
      const runtimeFetches = (topBody.match(/texelFetch\(/g)?.length ?? 0)
        + 2 * (midBody.match(/texelFetch\(/g)?.length ?? 0)
        + (bottomBody.match(/texelFetch\(/g)?.length ?? 0)
      expect(runtimeFetches).toBe(12)
      expect(shader.match(/textureGather\(/g) ?? []).toHaveLength(0)
    }
    else {
      expect(main.match(/FsrEasuGatherRGB\(/g)).toHaveLength(4)
      expect(shader.match(/texelFetch\(/g) ?? []).toHaveLength(0)
      expect(shader.match(/textureGather\(/g) ?? []).toHaveLength(3)
    }
  })
})
