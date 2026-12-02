/**
 * Read the current WebGL2 default framebuffer into a 2D canvas.
 * Must run in the same synchronous turn as the last draw to that framebuffer
 * when `preserveDrawingBuffer` is false.
 */
export function readWebglDefaultFramebufferToPixels(
  gl: WebGL2RenderingContext,
  width: number,
  height: number,
): { width: number, height: number, pixels: Uint8ClampedArray<ArrayBuffer> } {
  const rowBytes = width * 4
  const raw = new Uint8ClampedArray(rowBytes * height)
  gl.readPixels(0, 0, width, height, gl.RGBA, gl.UNSIGNED_BYTE, raw)
  flipPixelRows(raw, rowBytes, height)
  return { width, height, pixels: raw }
}

/** 一份像素数组配一行暂存，控制全尺寸截图的JS内存峰值。 */
export function flipPixelRows(pixels: Uint8ClampedArray<ArrayBuffer>, rowBytes: number, height: number): void {
  const row = new Uint8ClampedArray(rowBytes)
  for (let top = 0; top < Math.floor(height / 2); top++) {
    const a = top * rowBytes
    const b = (height - top - 1) * rowBytes
    row.set(pixels.subarray(a, a + rowBytes))
    pixels.copyWithin(a, b, b + rowBytes)
    pixels.set(row, b)
  }
}

export function readWebglDefaultFramebufferToCanvas(gl: WebGL2RenderingContext, width: number, height: number): HTMLCanvasElement {
  const { pixels } = readWebglDefaultFramebufferToPixels(gl, width, height)
  const canvas = document.createElement('canvas')
  canvas.width = width
  canvas.height = height
  const ctx = canvas.getContext('2d')
  if (ctx === null) {
    throw new Error('readback2dContextUnavailable')
  }
  ctx.putImageData(new ImageData(pixels, width, height), 0, 0)
  return canvas
}

export function captureVideoElementToCanvas(video: HTMLVideoElement): HTMLCanvasElement | null {
  const w = video.videoWidth
  const h = video.videoHeight
  if (w < 2 || h < 2) {
    return null
  }
  const canvas = document.createElement('canvas')
  canvas.width = w
  canvas.height = h
  const ctx = canvas.getContext('2d')
  if (ctx === null) {
    return null
  }
  ctx.drawImage(video, 0, 0, w, h)
  return canvas
}
