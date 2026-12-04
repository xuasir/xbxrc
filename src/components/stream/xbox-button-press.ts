export function createXboxButtonPress(shortPress: () => void, longPress: () => void) {
  let timer: ReturnType<typeof setTimeout> | undefined
  let pressing = false
  let longTriggered = false
  function cancel() {
    clearTimeout(timer)
    timer = undefined
    pressing = false
    longTriggered = false
  }
  return {
    start() {
      if (pressing)
        return
      pressing = true
      longTriggered = false
      timer = setTimeout(() => {
        timer = undefined
        if (pressing) {
          longTriggered = true
          longPress()
        }
      }, 600)
    },
    release() {
      const short = pressing && !longTriggered
      cancel()
      if (short)
        shortPress()
    },
    cancel,
  }
}
