import { describe, expect, it } from 'vitest'
import { streamExitPath } from './stream-source'

describe('串流来源路径', () => {
  it('保留主机安装库、游戏详情及云游戏详情的来源参数', () => {
    expect(streamExitPath('home', '/xhome/console/games?from=%2Fxhome')).toBe('/xhome/console/games?from=%2Fxhome')
    expect(streamExitPath('home', '/xhome/console/games/item')).toBe('/xhome/console/games/item')
    expect(streamExitPath('cloud', '/xcloud/games/product')).toBe('/xcloud/games/product')
  })
  it('跨类型、串流、登录、外部及非法来源回退对应列表', () => {
    for (const from of [null, ['xhome'], '//example.com', '/login', '/xhome/stream/id', '/xcloud/stream/id', '/xhome#hash', '/my/account', '/xhome/console/other'])
      expect(streamExitPath('home', from)).toBe('/xhome')
    expect(streamExitPath('cloud', '/xhome/console/games')).toBe('/xcloud')
  })
})
