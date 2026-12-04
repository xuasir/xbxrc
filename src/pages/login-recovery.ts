// 明确授权失效进入交互登录；临时恢复失败继续使用保留的凭据。
export function loginRecoveryAction(error: unknown): 'retry' | 'login' {
  if (typeof error !== 'object' || error === null)
    return 'retry'
  const failure = error as { code?: string, details?: { errorKind?: string, statusCode?: number } }
  return failure.code === 'AUTH_ERROR' || failure.details?.errorKind === 'auth' || failure.details?.statusCode === 401 ? 'login' : 'retry'
}

// 认证成功时 stateChanged 与 sessionReady 常在同一毫秒连发，用单飞守卫避免并发 router.replace 互相取消。
export function createSingleFlightRedirect<Args extends unknown[]>(
  perform: (...args: Args) => Promise<boolean>,
): (...args: Args) => Promise<boolean> {
  let inFlight: Promise<boolean> | null = null
  let completed = false
  return async (...args: Args) => {
    if (completed) {
      return true
    }
    if (inFlight !== null) {
      return await inFlight
    }
    const task = (async () => {
      try {
        const redirected = await perform(...args)
        if (redirected) {
          completed = true
        }
        return redirected
      }
      finally {
        inFlight = null
      }
    })()
    inFlight = task
    return await task
  }
}
