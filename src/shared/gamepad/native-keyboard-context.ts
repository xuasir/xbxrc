let nativeKeyboardAvailable = false

export function hasNativeKeyboard(): boolean {
  return nativeKeyboardAvailable
}

export function setNativeKeyboardAvailable(available: boolean): void {
  if (nativeKeyboardAvailable === available)
    return
  nativeKeyboardAvailable = available
  if (typeof window !== 'undefined')
    window.dispatchEvent(new Event('native-keyboard-owner-changed'))
}
