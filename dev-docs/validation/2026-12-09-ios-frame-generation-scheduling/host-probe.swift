func emit(_ values: Any...) { FileHandle.standardOutput.write(Data((values.map { String(describing: $0) }.joined(separator: " ")+"\n").utf8)) }
import Foundation
import CoreVideo
import Metal
import MetalFX
import QuartzCore
import simd

struct StreamingVertexUniforms: Sendable {
    var scale: SIMD2<Float>
    var padding: SIMD2<Float> = .zero
    var texCoordTransform: simd_float3x3
}
struct StreamingFragmentUniforms: Sendable {
    static let smoothBanding: UInt32 = 1 << 0
    static let ditherOutput: UInt32 = 1 << 1

    var colorMatrix: simd_float3x3
    var colorOffset: SIMD3<Float>
    var pictureFlags: UInt32 = 0
    var effects = SIMD4<Float>(1, 1, 1, 0)
}
struct StreamingRenderPipelines: @unchecked Sendable {
    let device: MTLDevice
    let commandQueue: MTLCommandQueue
    let nv12: MTLRenderPipelineState
    let i420: MTLRenderPipelineState
    let bgra: MTLRenderPipelineState
}
enum StreamingFrameFeedbackClock {
    static var nowMilliseconds: Double { CACurrentMediaTime() * 1_000 }
}

enum ProbeStorage { case pixelBuffer(CVPixelBuffer) }
struct ProbeColor { var conversion: (matrix: simd_float3x3, offset: SIMD3<Float>) = (matrix_identity_float3x3,.zero) }
struct StreamingDecodedFrameRef { let identifier: UInt64; let storage: ProbeStorage; var colorConfiguration = ProbeColor() }

import Foundation
@preconcurrency import Metal

/// 三级亮度金字塔估计当前像素指向上一帧的位置；最终场为源尺寸的四分之一。
final class StreamingFrameMotionEstimator {
    let motion: any MTLTexture
    private let lumaPipeline: any MTLComputePipelineState
    private let flowPipeline: any MTLComputePipelineState
    private var previous: [any MTLTexture]
    private var current: [any MTLTexture]
    private let flows: [any MTLTexture]

    init(device: any MTLDevice, library: any MTLLibrary, width: Int, height: Int,
         motionUsage: MTLTextureUsage) throws {
        guard let luma = library.makeFunction(name: "streamingFrameLuma"),
              let flow = library.makeFunction(name: "streamingFrameFlow") else {
            throw NSError(domain: "StreamingFrameMotion", code: 1)
        }
        lumaPipeline = try device.makeComputePipelineState(function: luma)
        flowPipeline = try device.makeComputePipelineState(function: flow)
        func pyramid(_ format: MTLPixelFormat, usage: MTLTextureUsage = []) throws -> [any MTLTexture] {
            try [4, 8, 16].map { divisor in
                let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                    pixelFormat: format, width: max(1, width / divisor),
                    height: max(1, height / divisor), mipmapped: false)
                descriptor.storageMode = .private
                descriptor.usage = usage.union([.shaderRead, .shaderWrite])
                guard let texture = device.makeTexture(descriptor: descriptor) else {
                    throw NSError(domain: "StreamingFrameMotion", code: 2)
                }
                return texture
            }
        }
        previous = try pyramid(.r16Float)
        current = try pyramid(.r16Float)
        flows = try pyramid(.rg16Float, usage: motionUsage)
        motion = flows[0]
    }

    func encode(command: any MTLCommandBuffer, previousColor: any MTLTexture,
                currentColor: any MTLTexture, reusePrevious: Bool = false) throws {
        if reusePrevious { swap(&previous, &current) }
        let inputs = reusePrevious ? [(currentColor, current)] : [(previousColor, previous), (currentColor, current)]
        for (color, levels) in inputs {
            for level in 0..<3 {
                guard let encoder = command.makeComputeCommandEncoder() else {
                    throw NSError(domain: "StreamingFrameMotion", code: 3)
                }
                var parameters = SIMD4<UInt32>(level == 0 ? 1 : 0, level == 0 ? 4 : 2, 0, 0)
                encoder.setComputePipelineState(lumaPipeline)
                encoder.setTexture(level == 0 ? color : levels[level - 1], index: 0)
                encoder.setTexture(levels[level], index: 1)
                encoder.setBytes(&parameters, length: MemoryLayout<SIMD4<UInt32>>.stride, index: 0)
                dispatch(encoder, texture: levels[level])
                encoder.endEncoding()
            }
        }
        for level in (0..<3).reversed() {
            guard let encoder = command.makeComputeCommandEncoder() else {
                throw NSError(domain: "StreamingFrameMotion", code: 3)
            }
            var parameters = SIMD4<UInt32>(level == 2 ? 0 : 2, level == 2 ? 4 : level == 1 ? 2 : 1, 0, 0)
            encoder.setComputePipelineState(flowPipeline)
            encoder.setTexture(current[level], index: 0)
            encoder.setTexture(previous[level], index: 1)
            encoder.setTexture(flows[level == 2 ? 0 : level + 1], index: 2)
            encoder.setTexture(flows[level], index: 3)
            encoder.setBytes(&parameters, length: MemoryLayout<SIMD4<UInt32>>.stride, index: 0)
            dispatch(encoder, texture: flows[level])
            encoder.endEncoding()
        }
    }

    private func dispatch(_ encoder: any MTLComputeCommandEncoder, texture: any MTLTexture) {
        encoder.dispatchThreads(
            MTLSize(width: texture.width, height: texture.height, depth: 1),
            threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
    }
}

import CoreVideo
import Foundation
@preconcurrency import Metal

struct StreamingFrameGenerationTiming {
    let conversionMs: Double
    let inferenceMs: Double
    var motionMs = 0.0
    var outputMs = 0.0
    var nativeGPUMs = 0.0
    var primeGPUMs = 0.0
    var queueWaitMs = 0.0
    var reusedHistory = false
}

#if !targetEnvironment(simulator)
    @preconcurrency import MetalFX
    import simd

    enum StreamingFrameGenerationOutput: @unchecked Sendable {
        case pixelBuffer(CVPixelBuffer)
        case texture(StreamingGeneratedTextureLease)
    }

    struct StreamingFrameGenerationResult {
        let output: StreamingFrameGenerationOutput
        let timing: StreamingFrameGenerationTiming
    }

    /// 候选与呈现票据共同持有 lease，最后一个引用释放时归还纹理。
    final class StreamingGeneratedTextureLease: @unchecked Sendable {
        let texture: any MTLTexture
        private let release: @Sendable () -> Void
        init(texture: any MTLTexture, release: @escaping @Sendable () -> Void) {
            self.texture = texture
            self.release = release
        }
        deinit { release() }
    }

    final class StreamingGeneratedTexturePool: @unchecked Sendable {
        private let lock = NSLock()
        private let textures: [any MTLTexture]
        private var occupied: Set<Int> = []
        init(textures: [any MTLTexture]) { self.textures = textures }
        func acquire() -> StreamingGeneratedTextureLease? {
            lock.withLock {
                guard let index = textures.indices.first(where: { !occupied.contains($0) }) else {
                    return nil
                }
                occupied.insert(index)
                return StreamingGeneratedTextureLease(texture: textures[index]) { [self] in
                    _ = lock.withLock { occupied.remove(index) }
                }
            }
        }
    }

    protocol StreamingFrameGenerationProcessor: AnyObject {
        func warmUp() throws
        func generate(
            previous: StreamingDecodedFrameRef, current: StreamingDecodedFrameRef,
            intervalSeconds: Float
        ) throws -> StreamingFrameGenerationResult
    }

    /// processingQueue 独占。Metal 4 完成回报后才能重用 allocator 或交出输出缓冲。
    final class StreamingMetal4FrameProcessor: StreamingFrameGenerationProcessor {
        private let pipelines: StreamingRenderPipelines
        private let interpolator: any MTL4FXFrameInterpolator
        private let queue: any MTL4CommandQueue
        private let command: any MTL4CommandBuffer
        private let allocator: any MTL4CommandAllocator
        private let residency: any MTLResidencySet
        private var colors: [any MTLTexture]
        private let targets: [any MTLTexture]
        private let outputPool: StreamingGeneratedTexturePool
        private let preprocessingQueue: any MTLCommandQueue
        private let preprocessingEvent: any MTLSharedEvent
        private var eventValue: UInt64 = 0
        private let depth: any MTLTexture
        private let zeroMotion: any MTLTexture
        private let motion: StreamingFrameMotionEstimator
        private let depthPipeline: any MTLComputePipelineState
        private let textureCache: CVMetalTextureCache
        private let pass = MTLRenderPassDescriptor()
        private var cachedFrameID: UInt64?

        init(width: Int, height: Int, pipelines: StreamingRenderPipelines) throws {
            self.pipelines = pipelines
            let device = pipelines.device
            guard MTLFXFrameInterpolatorDescriptor.supportsMetal4FX(device),
                let queue = device.makeMTL4CommandQueue(), let command = device.makeCommandBuffer(),
                let allocator = device.makeCommandAllocator(),
                let preprocessingQueue = device.makeCommandQueue(),
                let preprocessingEvent = device.makeSharedEvent(),
                let library = device.makeDefaultLibrary(),
                let function = library.makeFunction(name: "streamingFrameFlatDepth")
            else {
                throw NSError(domain: "StreamingMetal4Frame", code: 1)
            }
            self.queue = queue
            self.command = command
            self.allocator = allocator
            self.preprocessingQueue = preprocessingQueue
            self.preprocessingEvent = preprocessingEvent
            let compiler = try device.makeCompiler(descriptor: MTL4CompilerDescriptor())
            let descriptor = MTLFXFrameInterpolatorDescriptor()
            descriptor.colorTextureFormat = .bgra8Unorm
            descriptor.outputTextureFormat = .bgra8Unorm
            descriptor.depthTextureFormat = .r32Float
            descriptor.motionTextureFormat = .rg16Float
            descriptor.uiTextureFormat = .bgra8Unorm
            descriptor.inputWidth = width / 4
            descriptor.inputHeight = height / 4
            descriptor.outputWidth = width
            descriptor.outputHeight = height
            guard
                let interpolator = descriptor.makeFrameInterpolator(
                    device: device, compiler: compiler)
            else {
                throw NSError(domain: "StreamingMetal4Frame", code: 2)
            }
            self.interpolator = interpolator
            func texture(
                _ format: MTLPixelFormat, _ width: Int, _ height: Int,
                _ usage: MTLTextureUsage
            ) throws -> any MTLTexture {
                let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                    pixelFormat: format, width: width, height: height, mipmapped: false)
                descriptor.storageMode = .private
                descriptor.usage = usage
                guard let texture = device.makeTexture(descriptor: descriptor) else {
                    throw NSError(domain: "StreamingMetal4Frame", code: 3)
                }
                return texture
            }
            colors = try (0..<2).map { _ in
                try texture(
                    .bgra8Unorm, width, height,
                    interpolator.colorTextureUsage.union([.renderTarget, .shaderRead]))
            }
            targets = try (0..<2).map { _ in
                try texture(
                    .bgra8Unorm, width, height, interpolator.outputTextureUsage.union(.shaderRead))
            }
            outputPool = StreamingGeneratedTexturePool(textures: targets)
            depth = try texture(
                .r32Float, width / 4, height / 4,
                interpolator.depthTextureUsage.union(.shaderWrite))
            zeroMotion = try texture(
                .rg16Float, width / 4, height / 4,
                interpolator.motionTextureUsage.union(.shaderWrite))
            motion = try StreamingFrameMotionEstimator(
                device: device, library: library, width: width, height: height,
                motionUsage: interpolator.motionTextureUsage)
            depthPipeline = try device.makeComputePipelineState(function: function)
            residency = try device.makeResidencySet(descriptor: MTLResidencySetDescriptor())
            for texture in colors + targets + [depth, zeroMotion, motion.motion] {
                residency.addAllocation(texture)
            }
            residency.commit()
            queue.addResidencySet(residency)
            var cache: CVMetalTextureCache?
            guard
                CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache)
                    == kCVReturnSuccess,
                let cache
            else { throw NSError(domain: "StreamingMetal4Frame", code: 4) }
            textureCache = cache
            interpolator.depthTexture = depth
            interpolator.motionTexture = motion.motion
            interpolator.outputTexture = targets[0]
            // 二维视频适配：运动采用四分之一网格；深度为实验性平面，零抖动。
            interpolator.motionVectorScaleX = 4
            interpolator.motionVectorScaleY = 4
            interpolator.nearPlane = 0.1
            interpolator.farPlane = 1_000
            interpolator.fieldOfView = 60
            interpolator.aspectRatio = Float(width) / Float(height)
            interpolator.isDepthReversed = false
            interpolator.jitterOffsetX = 0
            interpolator.jitterOffsetY = 0
            interpolator.uiTexture = nil
            interpolator.isUITextureComposited = false
            if #available(iOS 27, macOS 27, *) {
                interpolator.worldToViewMatrix = matrix_identity_float4x4
                interpolator.viewToClipMatrix = matrix_identity_float4x4
            }
        }

        deinit { queue.removeResidencySet(residency) }

        func warmUp() throws {
            let command = try makeCommand()
            for color in colors {
                pass.colorAttachments[0].texture = color
                pass.colorAttachments[0].loadAction = .clear
                pass.colorAttachments[0].storeAction = .store
                pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1)
                guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else {
                    throw NSError(domain: "StreamingMetal4Frame", code: 5)
                }
                encoder.endEncoding()
            }
            pass.colorAttachments[0].texture = nil
            guard let encoder = command.makeComputeCommandEncoder() else {
                throw NSError(domain: "StreamingMetal4Frame", code: 5)
            }
            encoder.setComputePipelineState(depthPipeline)
            encoder.setTexture(depth, index: 0)
            encoder.setTexture(zeroMotion, index: 1)
            encoder.dispatchThreads(
                MTLSize(width: depth.width, height: depth.height, depth: 1),
                threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
            encoder.endEncoding()
            try motion.encode(command: command, previousColor: colors[0], currentColor: colors[1])
            try complete(command)
            _ = try interpolate(
                previous: colors[0], current: colors[0], reset: true, deltaTime: 1 / 30)
            _ = try interpolate(
                previous: colors[0], current: colors[1], reset: false, deltaTime: 1 / 30)
            cachedFrameID = nil
        }

        func generate(
            previous: StreamingDecodedFrameRef, current: StreamingDecodedFrameRef,
            intervalSeconds: Float
        ) throws -> StreamingFrameGenerationResult {
            guard let output = outputPool.acquire() else {
                throw NSError(domain: "StreamingMetal4Frame", code: 10)
            }
            var completed = false
            defer { if !completed { cachedFrameID = nil } }
            let reused = cachedFrameID == previous.identifier
            if reused { colors.swapAt(0, 1) }
            var retained: [CVMetalTexture] = []
            let conversion = try makeCommand()
            if !reused {
                try convert(previous, into: colors[0], command: conversion, retained: &retained)
            }
            try convert(current, into: colors[1], command: conversion, retained: &retained)
            let motionCommand = try makeCommand()
            try motion.encode(
                command: motionCommand, previousColor: colors[0], currentColor: colors[1],
                reusePrevious: reused)
            eventValue &+= 1
            let value = eventValue
            let event = preprocessingEvent
            motionCommand.encodeSignalEvent(event, value: value)
            // GPU 错误也解除消费者的事件等待；完成后统一检查生产者状态。
            conversion.addCompletedHandler { buffer in
                if buffer.status == .error { event.signaledValue = max(event.signaledValue, value) }
            }
            motionCommand.addCompletedHandler { buffer in
                if buffer.status == .error { event.signaledValue = max(event.signaledValue, value) }
            }
            let committedAt = StreamingFrameFeedbackClock.nowMilliseconds
            conversion.commit()
            motionCommand.commit()
            defer {
                // 错误事件释放可能早于生产者结束，错误路径也等待完整资源退役。
                if conversion.status != .completed, conversion.status != .error {
                    conversion.waitUntilCompleted()
                }
                if motionCommand.status != .completed, motionCommand.status != .error {
                    motionCommand.waitUntilCompleted()
                }
                withExtendedLifetime((previous, current, retained)) {}
            }
            queue.waitForEvent(event, value: value)
            interpolator.outputTexture = output.texture
            let startedAt = StreamingFrameFeedbackClock.nowMilliseconds
            var primeGPU = 0.0
            if !reused {
                // 只有历史跳跃才 prime；保持 SDK 历史完成边界。
                let prime = try interpolate(
                    previous: colors[0], current: colors[0], reset: true,
                    deltaTime: intervalSeconds)
                primeGPU = prime
            }
            let native = try interpolate(
                previous: colors[0], current: colors[1], reset: false,
                deltaTime: intervalSeconds)
            // Metal4 完成回报发生在事件依赖之后，输入/allocator 此时才安全复用。
            // 最终 GPU 汇合后等待经典队列状态发布，避免回报线程时序造成误判。
            conversion.waitUntilCompleted()
            motionCommand.waitUntilCompleted()
            withExtendedLifetime((previous, current, retained)) {}
            guard conversion.status == .completed, motionCommand.status == .completed else {
                throw conversion.error ?? motionCommand.error
                    ?? NSError(domain: "StreamingMetal4Frame", code: 7)
            }
            cachedFrameID = current.identifier
            completed = true
            let conversionGPU = max(0, (conversion.gpuEndTime - conversion.gpuStartTime) * 1_000)
            let motionGPU = max(0, (motionCommand.gpuEndTime - motionCommand.gpuStartTime) * 1_000)
            let wait = max(0, conversion.gpuStartTime * 1_000 - committedAt)
            return .init(
                output: .texture(output),
                timing: .init(
                    conversionMs: conversionGPU,
                    inferenceMs: StreamingFrameFeedbackClock.nowMilliseconds - startedAt,
                    motionMs: motionGPU, nativeGPUMs: native, primeGPUMs: primeGPU,
                    queueWaitMs: wait, reusedHistory: reused))
        }

        private final class Feedback: @unchecked Sendable {
            let semaphore = DispatchSemaphore(value: 0)
            private let lock = NSLock()
            private var error: NSError?
            private var gpuMs = 0.0
            func finish(_ result: any MTL4CommitFeedback) {
                lock.withLock {
                    error = result.error as NSError?
                    gpuMs = max(0, (result.gpuEndTime - result.gpuStartTime) * 1_000)
                }
                semaphore.signal()
            }
            var durationMs: Double { lock.withLock { gpuMs } }
            func check() throws { if let error = lock.withLock({ error }) { throw error } }
        }

        private func interpolate(
            previous: any MTLTexture, current: any MTLTexture,
            reset: Bool, deltaTime: Float
        ) throws -> Double {
            interpolator.prevColorTexture = previous
            interpolator.colorTexture = current
            interpolator.deltaTime = deltaTime
            interpolator.motionTexture = reset ? zeroMotion : motion.motion
            interpolator.shouldResetHistory = reset
            command.beginCommandBuffer(allocator: allocator)
            interpolator.encode(commandBuffer: command)
            command.endCommandBuffer()
            let feedback = Feedback()
            let options = MTL4CommitOptions()
            options.addFeedbackHandler { result in feedback.finish(result) }
            queue.commit([command], options: options)
            feedback.semaphore.wait()
            allocator.reset()
            try feedback.check()
            return feedback.durationMs
        }

        private func makeCommand() throws -> any MTLCommandBuffer {
            guard let command = preprocessingQueue.makeCommandBuffer() else {
                throw NSError(domain: "StreamingMetal4Frame", code: 6)
            }
            return command
        }

        private func complete(_ command: any MTLCommandBuffer) throws {
            command.commit()
            command.waitUntilCompleted()
            guard command.status == .completed else {
                throw command.error ?? NSError(domain: "StreamingMetal4Frame", code: 7)
            }
        }

        private func texture(
            _ buffer: CVPixelBuffer, format: MTLPixelFormat, plane: Int,
            retained: inout [CVMetalTexture]
        ) throws -> any MTLTexture {
            let planar = CVPixelBufferIsPlanar(buffer)
            let width =
                planar ? CVPixelBufferGetWidthOfPlane(buffer, plane) : CVPixelBufferGetWidth(buffer)
            let height =
                planar
                ? CVPixelBufferGetHeightOfPlane(buffer, plane) : CVPixelBufferGetHeight(buffer)
            var reference: CVMetalTexture?
            guard
                CVMetalTextureCacheCreateTextureFromImage(
                    kCFAllocatorDefault, textureCache, buffer, nil,
                    format, width, height, plane, &reference) == kCVReturnSuccess, let reference,
                let texture = CVMetalTextureGetTexture(reference)
            else {
                throw NSError(domain: "StreamingMetal4Frame", code: 8)
            }
            retained.append(reference)
            return texture
        }

        private func convert(
            _ frame: StreamingDecodedFrameRef, into output: any MTLTexture,
            command: any MTLCommandBuffer, retained: inout [CVMetalTexture]
        ) throws {
            guard case .pixelBuffer(let buffer) = frame.storage else {
                throw NSError(domain: "StreamingMetal4Frame", code: 9)
            }
            let bgra = CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA
            let primary = try texture(
                buffer, format: bgra ? .bgra8Unorm : .r8Unorm, plane: 0, retained: &retained)
            let chroma =
                bgra ? nil : try texture(buffer, format: .rg8Unorm, plane: 1, retained: &retained)
            pass.colorAttachments[0].texture = output
            pass.colorAttachments[0].loadAction = .dontCare
            pass.colorAttachments[0].storeAction = .store
            let encoder = command.makeRenderCommandEncoder(descriptor: pass)
            pass.colorAttachments[0].texture = nil
            guard let encoder else { throw NSError(domain: "StreamingMetal4Frame", code: 5) }
            var vertex = StreamingVertexUniforms(
                scale: .init(1, 1), texCoordTransform: matrix_identity_float3x3)
            let conversion = frame.colorConfiguration.conversion
            var fragment = StreamingFragmentUniforms(
                colorMatrix: conversion.matrix, colorOffset: conversion.offset)
            encoder.setRenderPipelineState(bgra ? pipelines.bgra : pipelines.nv12)
            encoder.setVertexBytes(
                &vertex, length: MemoryLayout<StreamingVertexUniforms>.stride, index: 0)
            encoder.setFragmentBytes(
                &fragment, length: MemoryLayout<StreamingFragmentUniforms>.stride, index: 0)
            encoder.setFragmentTexture(primary, index: 0)
            encoder.setFragmentTexture(chroma, index: 1)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            encoder.endEncoding()
        }

    }
#endif

@MainActor func probe() throws {
    guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { fatalError("Metal unavailable") }
    emit("DEVICE",device.name,"Metal4FX",MTLFXFrameInterpolatorDescriptor.supportsMetal4FX(device))
    let library = try device.makeLibrary(URL: Bundle.main.resourceURL!.appendingPathComponent("default.metallib"))
    let width=256, height=144
    func image(dx:Int,dy:Int) -> MTLTexture {
        let d=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:width,height:height,mipmapped:false)
        d.storageMode = .shared; d.usage = .shaderRead
        let t=device.makeTexture(descriptor:d)!
        var bytes=[UInt8](repeating:255,count:width*height*4)
        for y in 0..<height { for x in 0..<width {
            let sx=Double(min(width-1,max(0,x-dx))), sy=Double(min(height-1,max(0,y-dy)))
            let v=UInt8(max(0,min(255,128+40*sin(sx*0.09)+35*cos(sy*0.12)+25*sin((sx+sy)*0.045))))
            for c in 0..<3 { bytes[(y*width+x)*4+c]=v }
        }}
        bytes.withUnsafeBytes { t.replace(region:MTLRegionMake2D(0,0,width,height),mipmapLevel:0,withBytes:$0.baseAddress!,bytesPerRow:width*4) }
        return t
    }
    let estimator=try StreamingFrameMotionEstimator(device:device,library:library,width:width,height:height,motionUsage:.shaderRead)
    let previous=image(dx:0,dy:0)
    func runMotion(dx:Int,dy:Int) throws -> [Float] {
        let current=image(dx:dx,dy:dy);let command=queue.makeCommandBuffer()!
        try estimator.encode(command:command,previousColor:previous,currentColor:current)
        let w=estimator.motion.width, h=estimator.motion.height, rowBytes=256
        let buffer=device.makeBuffer(length:rowBytes*h,options:.storageModeShared)!
        let blit=command.makeBlitCommandEncoder()!
        blit.copy(from:estimator.motion,sourceSlice:0,sourceLevel:0,sourceOrigin:.init(),sourceSize:.init(width:w,height:h,depth:1),to:buffer,destinationOffset:0,destinationBytesPerRow:rowBytes,destinationBytesPerImage:rowBytes*h)
        blit.endEncoding();command.commit();command.waitUntilCompleted()
        precondition(command.status == .completed)
        let p=buffer.contents().assumingMemoryBound(to:UInt16.self)
        var result:[Float]=[]
        for y in 8..<(h-8) { for x in 8..<(w-8) {
            result.append(Float(Float16(bitPattern:p[y*rowBytes/2+x*2])))
            result.append(Float(Float16(bitPattern:p[y*rowBytes/2+x*2+1])))
        }}
        return result
    }
    let still=try runMotion(dx:0,dy:0);precondition(still.allSatisfy{abs($0)<0.01})
    let moved=try runMotion(dx:8,dy:-4)
    let xs=stride(from:0,to:moved.count,by:2).map{moved[$0]}.sorted()
    let ys=stride(from:1,to:moved.count,by:2).map{moved[$0]}.sorted()
    let good=stride(from:0,to:moved.count,by:2).filter{abs(moved[$0]+2)<0.1 && abs(moved[$0+1]-1)<0.1}.count
    let ratio=Double(good)/Double(xs.count)
    emit("MOTION static=0 translation=(8,-4) quarter-grid median=",xs[xs.count/2],ys[ys.count/2],"exactRatio=",ratio)
    emit("FLOW pairs",Dictionary(grouping: stride(from:0,to:moved.count,by:2).map { "\(moved[$0]),\(moved[$0+1])" }, by: {$0}).mapValues {$0.count})
    precondition(xs[xs.count/2] == -2 && ys[ys.count/2] == 1 && ratio > 0.70)
    if MTLFXFrameInterpolatorDescriptor.supportsMetal4FX(device) {
        func pipeline(_ name:String) throws -> MTLRenderPipelineState {
            let d=MTLRenderPipelineDescriptor();d.vertexFunction=library.makeFunction(name:"streamingVertex");d.fragmentFunction=library.makeFunction(name:name);d.colorAttachments[0].pixelFormat = .bgra8Unorm
            return try device.makeRenderPipelineState(descriptor:d)
        }
        let pipelines=try StreamingRenderPipelines(device:device,commandQueue:queue,nv12:pipeline("streamingNV12Fragment"),i420:pipeline("streamingI420Fragment"),bgra:pipeline("streamingBGRAFragment"))
        let processor=try StreamingMetal4FrameProcessor(width:1280,height:720,pipelines:pipelines)
        func pixelBuffer() -> CVPixelBuffer {
            var buffer:CVPixelBuffer?
            let attributes:[String:Any]=[kCVPixelBufferMetalCompatibilityKey as String:true,kCVPixelBufferIOSurfacePropertiesKey as String:[:]]
            precondition(CVPixelBufferCreate(kCFAllocatorDefault,1280,720,kCVPixelFormatType_32BGRA,attributes as CFDictionary,&buffer)==kCVReturnSuccess)
            return buffer!
        }
        try processor.warmUp()
        let frame=pixelBuffer();CVPixelBufferLockBaseAddress(frame,[])
        let p=CVPixelBufferGetBaseAddress(frame)!.assumingMemoryBound(to:UInt8.self);let stride=CVPixelBufferGetBytesPerRow(frame)
        for y in 0..<720 {for x in 0..<1280 {let i=y*stride+x*4;p[i]=32;p[i+1]=64;p[i+2]=96;p[i+3]=255}}
        CVPixelBufferUnlockBaseAddress(frame,[])
        for (previousID,currentID) in [(1,2),(2,3),(7,8)] {
            let result=try processor.generate(previous:.init(identifier:UInt64(previousID),storage:.pixelBuffer(frame)),current:.init(identifier:UInt64(currentID),storage:.pixelBuffer(frame)),intervalSeconds:1/30)
            guard case .texture(let lease) = result.output else {fatalError("native output path")}
            let rowBytes=1280*4
            let readback=device.makeBuffer(length:rowBytes*720,options:.storageModeShared)!
            let cb=queue.makeCommandBuffer()!;let blit=cb.makeBlitCommandEncoder()!
            blit.copy(from:lease.texture,sourceSlice:0,sourceLevel:0,sourceOrigin:.init(),sourceSize:.init(width:1280,height:720,depth:1),to:readback,destinationOffset:0,destinationBytesPerRow:rowBytes,destinationBytesPerImage:rowBytes*720)
            blit.endEncoding();cb.commit();cb.waitUntilCompleted();precondition(cb.status == .completed)
            let out=readback.contents().assumingMemoryBound(to:UInt8.self);let i=360*rowBytes+640*4
            let actual=[Int(out[i]),Int(out[i+1]),Int(out[i+2])]
            emit("NATIVE",previousID,currentID,"RGB",actual,"reuse",result.timing.reusedHistory,"GPU ms",result.timing.conversionMs,result.timing.motionMs,result.timing.nativeGPUMs,result.timing.primeGPUMs)
            precondition(result.timing.reusedHistory == (previousID == 2))
            precondition(zip(actual,[32,64,96]).allSatisfy{abs($0.0-$0.1)<=3})
        }
        let leaseTexture=image(dx:0,dy:0)
        let pool=StreamingGeneratedTexturePool(textures:[leaseTexture,leaseTexture])
        var first:StreamingGeneratedTextureLease?=pool.acquire()
        var gpuTicket=first
        var second=pool.acquire()
        precondition(pool.acquire() == nil)
        first=nil
        precondition(pool.acquire() == nil)
        withExtendedLifetime(gpuTicket) {}
        gpuTicket=nil
        var recycled=pool.acquire();precondition(recycled != nil)
        second=nil;recycled=nil
        precondition(pool.acquire() != nil)
        emit("LEASE bounded pool held through GPU ticket and recycled")
    }
    emit("PASS: GPU motion direction/static field; native Metal4FX runtime when supported")
}
do { try probe() } catch { emit("PROBE ERROR",String(describing:error));exit(1) }
