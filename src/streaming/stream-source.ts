export function streamExitPath(type: 'home' | 'cloud', from: unknown): string {
  const fallback = type === 'home' ? '/xhome' : '/xcloud'
  if (typeof from !== 'string' || from.length > 2048 || from.includes('#'))
    return fallback
  const path = from.split('?', 1)[0]
  const allowed = type === 'home'
    ? /^\/xhome(?:\/[^/?#]+\/games(?:\/[^/?#]+)?)?$/
    : /^\/xcloud(?:\/games\/[^/?#]+)?$/
  return allowed.test(path) ? from : fallback
}
