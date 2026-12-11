import Foundation
import CoreVideo
@preconcurrency import Metal
import MetalFX
import QuartzCore
import simd

enum StreamingDecodedFrameStorage: @unchecked Sendable { case pixelBuffer(CVPixelBuffer) }
struct ProbeColor: Sendable { var conversion: (matrix: simd_float3x3, offset: SIMD3<Float>) { (matrix_identity_float3x3, .zero) } }
struct StreamingDecodedFrameRef: Sendable { let identifier: UInt64; let storage: StreamingDecodedFrameStorage; var colorConfiguration = ProbeColor() }
import CoreVideo
import Foundation
@preconcurrency import Metal
import QuartzCore
import simd

struct StreamingFrameGenerationTiming: Sendable {
    let pyramidMs: Double
    let opticalFlowMs: Double
    let warpMs: Double
    let reusedPyramid: Bool
    let sceneCut: Bool
    var gpuTotalMs: Double? = nil
    var stageTimingsAvailable = true
    var cpuEncodeMs: Double = 0
    var gpuQueueMs: Double = 0

    var totalGPUMs: Double { gpuTotalMs ?? (pyramidMs + opticalFlowMs + warpMs) }
}

#if !targetEnvironment(simulator)
    /// 候选与呈现票据共同持有 lease，最后一个引用释放时归还私密纹理。
    final class StreamingGeneratedTextureLease: @unchecked Sendable {
        let texture: any MTLTexture
        let width: Int
        let height: Int
        private let release: @Sendable () -> Void

        init(texture: any MTLTexture, release: @escaping @Sendable () -> Void) {
            self.texture = texture
            width = texture.width
            height = texture.height
            self.release = release
        }

        deinit { release() }
    }

    final class StreamingGeneratedTexturePool: @unchecked Sendable {
        private let lock = NSLock()
        private let textures: [any MTLTexture]
        private var occupied: UInt8 = 0

        init(textures: [any MTLTexture]) {
            precondition(textures.count <= 8)
            self.textures = textures
        }

        func acquire() -> StreamingGeneratedTextureLease? {
            lock.withLock {
                for index in textures.indices {
                    let bit: UInt8 = 1 << index
                    guard occupied & bit == 0 else { continue }
                    occupied |= bit
                    return StreamingGeneratedTextureLease(texture: textures[index]) { [self] in
                        lock.withLock { occupied &= ~bit }
                    }
                }
                return nil
            }
        }
    }

    struct StreamingFrameGenerationResult: Sendable {
        let output: StreamingGeneratedTextureLease?
        let timing: StreamingFrameGenerationTiming
    }

    /// 纯 Metal 轻量双向光流插帧处理器。
    /// 直接消费硬件解码 NV12（或 BGRA）帧，在独立工作分辨率上完成金字塔、双向光流与直接 Warp 输出。
    final class StreamingOpticalFlowFrameProcessor: @unchecked Sendable {
        enum Failure: Int, Error {
            case library = 1
            case commandQueue
            case textureAllocation
            case textureCache
            case textureImport
            case commandBuffer
            case encoder
            case outputPoolExhausted
            case invalidStorage
            case gpuFailed
        }

        private struct OpticalFlowParams {
            var coarseToFineScale: SIMD2<Float>
            var radius: Int32
            var hasCoarse: Int32
        }

        private struct OpticalFlowSceneCutState {
            var meanAbsDiff: Float
            var changedRatio: Float
            var isSceneCut: UInt32
            var padding: UInt32
        }

        private struct OpticalFlowWarpUniforms {
            var colorMatrix: simd_float3x3
            var colorOffsetAndPhase: SIMD4<Float>
            var flowToUvScale: SIMD2<Float>
            var isBgra: UInt32
            var padding: UInt32
        }

        /// 最多缓存一张解码源映射；CV引用与帧共同持有IOSurface，连续对直接复用。
        private struct ImportedSource: @unchecked Sendable {
            let frame: StreamingDecodedFrameRef
            let primary: any MTLTexture
            let chroma: (any MTLTexture)?
            let isBgra: Bool
            let references: [CVMetalTexture]
        }

        let workWidth: Int
        let workHeight: Int
        private let commandQueue: any MTLCommandQueue
        private let textureCache: CVMetalTextureCache
        private let pyramidFromNV12: any MTLComputePipelineState
        private let pyramidFromBGRA: any MTLComputePipelineState
        private let pyramidDownsample: any MTLComputePipelineState
        private let sceneCutReduce: any MTLComputePipelineState
        private let flowCoarse: any MTLComputePipelineState
        private let flowRefineLK: any MTLComputePipelineState
        private let flowSmooth: any MTLComputePipelineState
        private let warpPipeline: any MTLComputePipelineState
        private var prevPyramid: [any MTLTexture]
        private var currPyramid: [any MTLTexture]
        private let flowFwd: [any MTLTexture]
        private let flowBwd: [any MTLTexture]
        private let flowFwdSmooth: any MTLTexture
        private let flowBwdSmooth: any MTLTexture
        private let sceneCutBuffer: any MTLBuffer
        private let outputPool: StreamingGeneratedTexturePool
        private var cachedFrameID: UInt64?
        private var cachedSource: ImportedSource?

        init(device: any MTLDevice, workWidth: Int, workHeight: Int) throws {
            self.workWidth = workWidth
            self.workHeight = workHeight
            let library = ProbeLibrary.value
            guard let commandQueue = device.makeCommandQueue() else { throw Failure.commandQueue }
            self.commandQueue = commandQueue

            func compute(_ name: String) throws -> any MTLComputePipelineState {
                guard let fn = library.makeFunction(name: name) else { throw Failure.library }
                return try device.makeComputePipelineState(function: fn)
            }
            pyramidFromNV12 = try compute("streamingPyramidFromNV12")
            pyramidFromBGRA = try compute("streamingPyramidFromBGRA")
            pyramidDownsample = try compute("streamingPyramidDownsample")
            sceneCutReduce = try compute("streamingSceneCutReduce")
            flowCoarse = try compute("streamingOpticalFlowCoarse")
            flowRefineLK = try compute("streamingOpticalFlowRefineLK")
            flowSmooth = try compute("streamingOpticalFlowSmooth")
            warpPipeline = try compute("streamingOpticalFlowWarp")

            var cache: CVMetalTextureCache?
            guard
                CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache)
                    == kCVReturnSuccess, let cache
            else { throw Failure.textureCache }
            textureCache = cache

            func makeTexture(
                format: MTLPixelFormat, width: Int, height: Int, usage: MTLTextureUsage
            ) throws -> any MTLTexture {
                let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                    pixelFormat: format, width: max(1, width), height: max(1, height),
                    mipmapped: false)
                descriptor.storageMode = .private
                descriptor.usage = usage
                guard let texture = device.makeTexture(descriptor: descriptor) else {
                    throw Failure.textureAllocation
                }
                return texture
            }

            // 4 级亮度/流场金字塔（1/4, 1/8, 1/16, 1/32 工作尺寸），与原帧分辨率完全解耦。
            let divisors = [4, 8, 16, 32]
            func makePyramid(_ format: MTLPixelFormat) throws -> [any MTLTexture] {
                try divisors.map { div in
                    try makeTexture(
                        format: format,
                        width: max(8, workWidth / div),
                        height: max(8, workHeight / div),
                        usage: [.shaderRead, .shaderWrite])
                }
            }
            prevPyramid = try makePyramid(.r16Float)
            currPyramid = try makePyramid(.r16Float)
            flowFwd = try makePyramid(.rg16Float)
            flowBwd = try makePyramid(.rg16Float)
            flowFwdSmooth = try makeTexture(
                format: .rg16Float, width: flowFwd[0].width, height: flowFwd[0].height,
                usage: [.shaderRead, .shaderWrite])
            flowBwdSmooth = try makeTexture(
                format: .rg16Float, width: flowBwd[0].width, height: flowBwd[0].height,
                usage: [.shaderRead, .shaderWrite])

            guard
                let sceneCutBuffer = device.makeBuffer(
                    length: MemoryLayout<OpticalFlowSceneCutState>.stride,
                    options: .storageModeShared)
            else { throw Failure.textureAllocation }
            self.sceneCutBuffer = sceneCutBuffer

            // 3 槽私密输出纹理池，适配 60/120Hz 呈现流水线并防止持帧覆盖。
            let outputs = try (0..<3).map { _ in
                try makeTexture(
                    format: .bgra8Unorm, width: workWidth, height: workHeight,
                    usage: [.shaderRead, .shaderWrite])
            }
            outputPool = StreamingGeneratedTexturePool(textures: outputs)
        }

        func invalidateHistory() {
            cachedFrameID = nil
            cachedSource = nil
        }

        /// 异步编码并在单一专用 Metal 队列提交一个 CommandBuffer，零阻塞等待 GPU。
        func generateAsync(
            previous: StreamingDecodedFrameRef,
            current: StreamingDecodedFrameRef,
            isHighFrameRate: Bool,
            phase: Float = 0.5,
            completion: @escaping @Sendable (Result<StreamingFrameGenerationResult, Error>) -> Void
        ) {
            let encodeStartedAt = CACurrentMediaTime() * 1_000
            guard let output = outputPool.acquire() else {
                completion(.failure(Failure.outputPoolExhausted))
                return
            }
            let reused = cachedFrameID == previous.identifier
            if reused { swap(&prevPyramid, &currPyramid) }

            do {
                let prevImported: ImportedSource
                if reused, let cachedSource {
                    prevImported = cachedSource
                } else {
                    prevImported = try importPlanes(previous)
                }
                let currImported = try importPlanes(current)

                guard let pyramidCB = commandQueue.makeCommandBuffer()
                else { throw Failure.commandBuffer }

                // 1. 构建亮度金字塔（连续帧复用前帧金字塔，仅建当前帧）
                guard let pyrEncoder = pyramidCB.makeComputeCommandEncoder() else {
                    throw Failure.encoder
                }
                if !reused {
                    encodePyramid(
                        encoder: pyrEncoder, source: prevImported.primary,
                        isBgra: prevImported.isBgra, levels: prevPyramid)
                }
                encodePyramid(
                    encoder: pyrEncoder, source: currImported.primary,
                    isBgra: currImported.isBgra, levels: currPyramid)
                // 在 L3 上顺带完成场景切换归约，0 额外 CPU 往返
                pyrEncoder.setComputePipelineState(sceneCutReduce)
                pyrEncoder.setTexture(prevPyramid[3], index: 0)
                pyrEncoder.setTexture(currPyramid[3], index: 1)
                pyrEncoder.setBuffer(sceneCutBuffer, offset: 0, index: 0)
                pyrEncoder.dispatchThreadgroups(
                    MTLSize(width: 1, height: 1, depth: 1),
                    threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
                pyrEncoder.memoryBarrier(scope: [.textures, .buffers])

                // 2. 双向粗到细光流估计 + L0 双边空间平滑（单 ComputeEncoder 顺序编码）
                let flowEncoder = pyrEncoder
                // 60->120 帧间位移减半，粗层搜索半径收缩以进一步压低 GPU 耗时。
                let coarseRadii: [Int32] = isHighFrameRate ? [0, 1, 1, 2] : [0, 1, 2, 3]
                // Forward: curr -> prev
                encodeFlowDirection(
                    encoder: flowEncoder, sourceLevels: currPyramid, targetLevels: prevPyramid,
                    flowLevels: flowFwd, smoothOutput: flowFwdSmooth, coarseRadii: coarseRadii)
                // Backward: prev -> curr
                encodeFlowDirection(
                    encoder: flowEncoder, sourceLevels: prevPyramid, targetLevels: currPyramid,
                    flowLevels: flowBwd, smoothOutput: flowBwdSmooth, coarseRadii: coarseRadii)
                flowEncoder.memoryBarrier(scope: [.textures, .buffers])

                // 3. 单 Pass 双向 NV12/BGRA 直接 Warp + 遮挡融合 + 静态 HUD 保护
                let warpEncoder = flowEncoder
                let conversion = current.colorConfiguration.conversion
                var uniforms = OpticalFlowWarpUniforms(
                    colorMatrix: conversion.matrix,
                    colorOffsetAndPhase: SIMD4<Float>(
                        conversion.offset.x, conversion.offset.y, conversion.offset.z, phase),
                    flowToUvScale: SIMD2<Float>(
                        1.0 / Float(flowFwdSmooth.width), 1.0 / Float(flowFwdSmooth.height)),
                    isBgra: currImported.isBgra ? 1 : 0,
                    padding: 0)
                warpEncoder.setComputePipelineState(warpPipeline)
                warpEncoder.setTexture(prevImported.primary, index: 0)
                warpEncoder.setTexture(prevImported.chroma ?? prevImported.primary, index: 1)
                warpEncoder.setTexture(currImported.primary, index: 2)
                warpEncoder.setTexture(currImported.chroma ?? currImported.primary, index: 3)
                warpEncoder.setTexture(flowFwdSmooth, index: 4)
                warpEncoder.setTexture(flowBwdSmooth, index: 5)
                warpEncoder.setTexture(output.texture, index: 6)
                warpEncoder.setBytes(
                    &uniforms, length: MemoryLayout<OpticalFlowWarpUniforms>.stride, index: 0)
                warpEncoder.setBuffer(sceneCutBuffer, offset: 0, index: 1)
                dispatch2D(encoder: warpEncoder, width: workWidth, height: workHeight)
                warpEncoder.endEncoding()

                cachedFrameID = current.identifier
                cachedSource = currImported
                let retainedRefs = (prevImported, currImported)
                let submittedAt = CACurrentMediaTime() * 1_000
                let encodeMs = submittedAt - encodeStartedAt

                pyramidCB.addCompletedHandler { [self] finalBuffer in
                    withExtendedLifetime(retainedRefs) {}
                    guard finalBuffer.status == .completed
                    else {
                        let error =
                            finalBuffer.error
                            ?? Failure.gpuFailed
                        completion(.failure(error))
                        return
                    }
                    let isSceneCut = sceneCutBuffer.contents()
                        .assumingMemoryBound(to: OpticalFlowSceneCutState.self).pointee.isSceneCut != 0
                    let timing = StreamingFrameGenerationTiming(
                        pyramidMs: 0, opticalFlowMs: 0, warpMs: 0,
                        reusedPyramid: reused, sceneCut: isSceneCut,
                        gpuTotalMs: Self.gpuDurationMs(finalBuffer), stageTimingsAvailable: false,
                        cpuEncodeMs: encodeMs,
                        gpuQueueMs: finalBuffer.gpuStartTime > 0
                            ? max(0, finalBuffer.gpuStartTime * 1_000 - submittedAt) : 0)
                    completion(
                        .success(
                            .init(output: isSceneCut ? nil : output, timing: timing)))
                }

                pyramidCB.commit()
            } catch {
                invalidateHistory()
                completion(.failure(error))
            }
        }

        private func encodePyramid(
            encoder: any MTLComputeCommandEncoder,
            source: any MTLTexture,
            isBgra: Bool,
            levels: [any MTLTexture]
        ) {
            encoder.setComputePipelineState(isBgra ? pyramidFromBGRA : pyramidFromNV12)
            encoder.setTexture(source, index: 0)
            encoder.setTexture(levels[0], index: 1)
            dispatch2D(encoder: encoder, width: levels[0].width, height: levels[0].height)

            encoder.setComputePipelineState(pyramidDownsample)
            for level in 1..<levels.count {
                encoder.setTexture(levels[level - 1], index: 0)
                encoder.setTexture(levels[level], index: 1)
                dispatch2D(
                    encoder: encoder, width: levels[level].width, height: levels[level].height)
            }
        }

        private func encodeFlowDirection(
            encoder: any MTLComputeCommandEncoder,
            sourceLevels: [any MTLTexture],
            targetLevels: [any MTLTexture],
            flowLevels: [any MTLTexture],
            smoothOutput: any MTLTexture,
            coarseRadii: [Int32]
        ) {
            // L3 -> L2 -> L1 粗层搜索 + 亚像素抛物线拟合
            encoder.setComputePipelineState(flowCoarse)
            for level in stride(from: 3, through: 1, by: -1) {
                let hasCoarse: Int32 = level == 3 ? 0 : 1
                let coarseTex = level == 3 ? flowLevels[0] : flowLevels[level + 1]
                let scale =
                    level == 3
                    ? SIMD2<Float>(1, 1)
                    : SIMD2<Float>(
                        Float(flowLevels[level].width) / Float(coarseTex.width),
                        Float(flowLevels[level].height) / Float(coarseTex.height))
                var params = OpticalFlowParams(
                    coarseToFineScale: scale, radius: coarseRadii[level], hasCoarse: hasCoarse)
                encoder.setTexture(sourceLevels[level], index: 0)
                encoder.setTexture(targetLevels[level], index: 1)
                encoder.setTexture(coarseTex, index: 2)
                encoder.setTexture(flowLevels[level], index: 3)
                encoder.setBytes(
                    &params, length: MemoryLayout<OpticalFlowParams>.stride, index: 0)
                dispatchThreadgroups2D(
                    encoder: encoder, width: flowLevels[level].width,
                    height: flowLevels[level].height)
            }
            // L0 细层采用 2 步亚像素 Lucas-Kanade 精化
            let scale0 = SIMD2<Float>(
                Float(flowLevels[0].width) / Float(flowLevels[1].width),
                Float(flowLevels[0].height) / Float(flowLevels[1].height))
            var refineParams = OpticalFlowParams(
                coarseToFineScale: scale0, radius: 0, hasCoarse: 1)
            encoder.setComputePipelineState(flowRefineLK)
            encoder.setTexture(sourceLevels[0], index: 0)
            encoder.setTexture(targetLevels[0], index: 1)
            encoder.setTexture(flowLevels[1], index: 2)
            encoder.setTexture(flowLevels[0], index: 3)
            encoder.setBytes(
                &refineParams, length: MemoryLayout<OpticalFlowParams>.stride, index: 0)
            dispatchThreadgroups2D(
                encoder: encoder, width: flowLevels[0].width, height: flowLevels[0].height)

            // L0 3x3 边缘保持空间平滑
            encoder.setComputePipelineState(flowSmooth)
            encoder.setTexture(flowLevels[0], index: 0)
            encoder.setTexture(sourceLevels[0], index: 1)
            encoder.setTexture(smoothOutput, index: 2)
            dispatch2D(encoder: encoder, width: smoothOutput.width, height: smoothOutput.height)
        }

        private func importPlanes(
            _ frame: StreamingDecodedFrameRef
        ) throws -> ImportedSource {
            guard case .pixelBuffer(let buffer) = frame.storage else {
                throw Failure.invalidStorage
            }
            let pixelFormat = CVPixelBufferGetPixelFormatType(buffer)
            let isBgra = pixelFormat == kCVPixelFormatType_32BGRA
            var retained: [CVMetalTexture] = []
            retained.reserveCapacity(isBgra ? 1 : 2)
            let primary = try importTexture(
                buffer, format: isBgra ? .bgra8Unorm : .r8Unorm, plane: 0, retained: &retained)
            let chroma =
                isBgra
                ? nil
                : try importTexture(buffer, format: .rg8Unorm, plane: 1, retained: &retained)
            return .init(
                frame: frame, primary: primary, chroma: chroma, isBgra: isBgra, references: retained
            )
        }

        private func importTexture(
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
                    kCFAllocatorDefault, textureCache, buffer, nil, format, width, height, plane,
                    &reference) == kCVReturnSuccess,
                let reference, let texture = CVMetalTextureGetTexture(reference)
            else { throw Failure.textureImport }
            retained.append(reference)
            return texture
        }

        private func dispatch2D(
            encoder: any MTLComputeCommandEncoder, width: Int, height: Int
        ) {
            encoder.dispatchThreads(
                MTLSize(width: width, height: height, depth: 1),
                threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        }

        private func dispatchThreadgroups2D(
            encoder: any MTLComputeCommandEncoder, width: Int, height: Int
        ) {
            // 使用显式 threadgroup 网格，确保 threadgroup_barrier 在所有线程组内对全部 64 个线程一致执行。
            let groups = MTLSize(
                width: (width + 7) / 8, height: (height + 7) / 8, depth: 1)
            encoder.dispatchThreadgroups(
                groups, threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        }

        private static func gpuDurationMs(_ buffer: any MTLCommandBuffer) -> Double {
            guard buffer.gpuEndTime > buffer.gpuStartTime else { return 0 }
            return (buffer.gpuEndTime - buffer.gpuStartTime) * 1_000
        }
    }
#endif

    final class PreviousOpticalFlowFrameProcessor: @unchecked Sendable {
        enum Failure: Int, Error {
            case library = 1
            case commandQueue
            case textureAllocation
            case textureCache
            case textureImport
            case commandBuffer
            case encoder
            case outputPoolExhausted
            case invalidStorage
            case gpuFailed
        }

        private struct OpticalFlowParams {
            var coarseToFineScale: SIMD2<Float>
            var radius: Int32
            var hasCoarse: Int32
        }

        private struct OpticalFlowSceneCutState {
            var meanAbsDiff: Float
            var changedRatio: Float
            var isSceneCut: UInt32
            var padding: UInt32
        }

        private struct OpticalFlowWarpUniforms {
            var colorMatrix: simd_float3x3
            var colorOffsetAndPhase: SIMD4<Float>
            var flowToUvScale: SIMD2<Float>
            var isBgra: UInt32
            var padding: UInt32
        }

        let workWidth: Int
        let workHeight: Int
        private let commandQueue: any MTLCommandQueue
        private let textureCache: CVMetalTextureCache
        private let pyramidFromNV12: any MTLComputePipelineState
        private let pyramidFromBGRA: any MTLComputePipelineState
        private let pyramidDownsample: any MTLComputePipelineState
        private let sceneCutReduce: any MTLComputePipelineState
        private let flowCoarse: any MTLComputePipelineState
        private let flowRefineLK: any MTLComputePipelineState
        private let flowSmooth: any MTLComputePipelineState
        private let warpPipeline: any MTLComputePipelineState
        private var prevPyramid: [any MTLTexture]
        private var currPyramid: [any MTLTexture]
        private let flowFwd: [any MTLTexture]
        private let flowBwd: [any MTLTexture]
        private let flowFwdSmooth: any MTLTexture
        private let flowBwdSmooth: any MTLTexture
        private let sceneCutBuffer: any MTLBuffer
        private let outputPool: StreamingGeneratedTexturePool
        private var cachedFrameID: UInt64?

        init(device: any MTLDevice, workWidth: Int, workHeight: Int) throws {
            self.workWidth = workWidth
            self.workHeight = workHeight
            let library = ProbeLibrary.value
            guard let commandQueue = device.makeCommandQueue() else { throw Failure.commandQueue }
            self.commandQueue = commandQueue

            func compute(_ name: String) throws -> any MTLComputePipelineState {
                guard let fn = library.makeFunction(name: name) else { throw Failure.library }
                return try device.makeComputePipelineState(function: fn)
            }
            pyramidFromNV12 = try compute("streamingPyramidFromNV12")
            pyramidFromBGRA = try compute("streamingPyramidFromBGRA")
            pyramidDownsample = try compute("streamingPyramidDownsample")
            sceneCutReduce = try compute("streamingSceneCutReduce")
            flowCoarse = try compute("streamingOpticalFlowCoarse")
            flowRefineLK = try compute("streamingOpticalFlowRefineLK")
            flowSmooth = try compute("streamingOpticalFlowSmooth")
            warpPipeline = try compute("streamingOpticalFlowWarp")

            var cache: CVMetalTextureCache?
            guard
                CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache)
                    == kCVReturnSuccess, let cache
            else { throw Failure.textureCache }
            textureCache = cache

            func makeTexture(
                format: MTLPixelFormat, width: Int, height: Int, usage: MTLTextureUsage
            ) throws -> any MTLTexture {
                let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                    pixelFormat: format, width: max(1, width), height: max(1, height),
                    mipmapped: false)
                descriptor.storageMode = .private
                descriptor.usage = usage
                guard let texture = device.makeTexture(descriptor: descriptor) else {
                    throw Failure.textureAllocation
                }
                return texture
            }

            // 4 级亮度/流场金字塔（1/4, 1/8, 1/16, 1/32 工作尺寸），与原帧分辨率完全解耦。
            let divisors = [4, 8, 16, 32]
            func makePyramid(_ format: MTLPixelFormat) throws -> [any MTLTexture] {
                try divisors.map { div in
                    try makeTexture(
                        format: format,
                        width: max(8, workWidth / div),
                        height: max(8, workHeight / div),
                        usage: [.shaderRead, .shaderWrite])
                }
            }
            prevPyramid = try makePyramid(.r16Float)
            currPyramid = try makePyramid(.r16Float)
            flowFwd = try makePyramid(.rg16Float)
            flowBwd = try makePyramid(.rg16Float)
            flowFwdSmooth = try makeTexture(
                format: .rg16Float, width: flowFwd[0].width, height: flowFwd[0].height,
                usage: [.shaderRead, .shaderWrite])
            flowBwdSmooth = try makeTexture(
                format: .rg16Float, width: flowBwd[0].width, height: flowBwd[0].height,
                usage: [.shaderRead, .shaderWrite])

            guard
                let sceneCutBuffer = device.makeBuffer(
                    length: MemoryLayout<OpticalFlowSceneCutState>.stride,
                    options: .storageModeShared)
            else { throw Failure.textureAllocation }
            self.sceneCutBuffer = sceneCutBuffer

            // 3 槽私密输出纹理池，适配 60/120Hz 呈现流水线并防止持帧覆盖。
            let outputs = try (0..<3).map { _ in
                try makeTexture(
                    format: .bgra8Unorm, width: workWidth, height: workHeight,
                    usage: [.shaderRead, .shaderWrite])
            }
            outputPool = StreamingGeneratedTexturePool(textures: outputs)
        }

        func invalidateHistory() { cachedFrameID = nil }

        /// 异步编码并在单一专用 Metal 队列提交一个 CommandBuffer，零阻塞等待 GPU。
        func generateAsync(
            previous: StreamingDecodedFrameRef,
            current: StreamingDecodedFrameRef,
            isHighFrameRate: Bool,
            phase: Float = 0.5,
            completion: @escaping @Sendable (Result<StreamingFrameGenerationResult, Error>) -> Void
        ) {
            guard let output = outputPool.acquire() else {
                completion(.failure(Failure.outputPoolExhausted))
                return
            }
            let reused = cachedFrameID == previous.identifier
            if reused { swap(&prevPyramid, &currPyramid) }

            var retained: [CVMetalTexture] = []
            do {
                let prevImported = try importPlanes(previous, retained: &retained)
                let currImported = try importPlanes(current, retained: &retained)

                guard let pyramidCB = commandQueue.makeCommandBuffer()
                else { throw Failure.commandBuffer }

                // 1. 构建亮度金字塔（连续帧复用前帧金字塔，仅建当前帧）
                guard let pyrEncoder = pyramidCB.makeComputeCommandEncoder() else {
                    throw Failure.encoder
                }
                if !reused {
                    encodePyramid(
                        encoder: pyrEncoder, source: prevImported.primary,
                        isBgra: prevImported.isBgra, levels: prevPyramid)
                }
                encodePyramid(
                    encoder: pyrEncoder, source: currImported.primary,
                    isBgra: currImported.isBgra, levels: currPyramid)
                // 在 L3 上顺带完成场景切换归约，0 额外 CPU 往返
                pyrEncoder.setComputePipelineState(sceneCutReduce)
                pyrEncoder.setTexture(prevPyramid[3], index: 0)
                pyrEncoder.setTexture(currPyramid[3], index: 1)
                pyrEncoder.setBuffer(sceneCutBuffer, offset: 0, index: 0)
                pyrEncoder.dispatchThreadgroups(
                    MTLSize(width: 1, height: 1, depth: 1),
                    threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
                pyrEncoder.endEncoding()

                // 2. 双向粗到细光流估计 + L0 双边空间平滑（单 ComputeEncoder 顺序编码）
                guard let flowEncoder = pyramidCB.makeComputeCommandEncoder() else {
                    throw Failure.encoder
                }
                // 60->120 帧间位移减半，粗层搜索半径收缩以进一步压低 GPU 耗时。
                let coarseRadii: [Int32] = isHighFrameRate ? [0, 1, 1, 2] : [0, 1, 2, 3]
                // Forward: curr -> prev
                encodeFlowDirection(
                    encoder: flowEncoder, sourceLevels: currPyramid, targetLevels: prevPyramid,
                    flowLevels: flowFwd, smoothOutput: flowFwdSmooth, coarseRadii: coarseRadii)
                // Backward: prev -> curr
                encodeFlowDirection(
                    encoder: flowEncoder, sourceLevels: prevPyramid, targetLevels: currPyramid,
                    flowLevels: flowBwd, smoothOutput: flowBwdSmooth, coarseRadii: coarseRadii)
                flowEncoder.endEncoding()

                // 3. 单 Pass 双向 NV12/BGRA 直接 Warp + 遮挡融合 + 静态 HUD 保护
                guard let warpEncoder = pyramidCB.makeComputeCommandEncoder() else {
                    throw Failure.encoder
                }
                let conversion = current.colorConfiguration.conversion
                var uniforms = OpticalFlowWarpUniforms(
                    colorMatrix: conversion.matrix,
                    colorOffsetAndPhase: SIMD4<Float>(
                        conversion.offset.x, conversion.offset.y, conversion.offset.z, phase),
                    flowToUvScale: SIMD2<Float>(
                        1.0 / Float(flowFwdSmooth.width), 1.0 / Float(flowFwdSmooth.height)),
                    isBgra: currImported.isBgra ? 1 : 0,
                    padding: 0)
                warpEncoder.setComputePipelineState(warpPipeline)
                warpEncoder.setTexture(prevImported.primary, index: 0)
                warpEncoder.setTexture(prevImported.chroma ?? prevImported.primary, index: 1)
                warpEncoder.setTexture(currImported.primary, index: 2)
                warpEncoder.setTexture(currImported.chroma ?? currImported.primary, index: 3)
                warpEncoder.setTexture(flowFwdSmooth, index: 4)
                warpEncoder.setTexture(flowBwdSmooth, index: 5)
                warpEncoder.setTexture(output.texture, index: 6)
                warpEncoder.setBytes(
                    &uniforms, length: MemoryLayout<OpticalFlowWarpUniforms>.stride, index: 0)
                warpEncoder.setBuffer(sceneCutBuffer, offset: 0, index: 1)
                dispatch2D(encoder: warpEncoder, width: workWidth, height: workHeight)
                warpEncoder.endEncoding()

                cachedFrameID = current.identifier
                let sceneCutPtr = sceneCutBuffer.contents()
                    .assumingMemoryBound(to: OpticalFlowSceneCutState.self)
                let retainedRefs = (previous, current, retained)

                pyramidCB.addCompletedHandler { [self] finalBuffer in
                    withExtendedLifetime(retainedRefs) {}
                    guard finalBuffer.status == .completed
                    else {
                        let error =
                            finalBuffer.error
                            ?? Failure.gpuFailed
                        completion(.failure(error))
                        return
                    }
                    let isSceneCut = sceneCutPtr.pointee.isSceneCut != 0
                    let timing = StreamingFrameGenerationTiming(
                        pyramidMs: 0, opticalFlowMs: 0, warpMs: 0,
                        reusedPyramid: reused, sceneCut: isSceneCut,
                        gpuTotalMs: Self.gpuDurationMs(finalBuffer), stageTimingsAvailable: false)
                    completion(
                        .success(
                            .init(output: isSceneCut ? nil : output, timing: timing)))
                }

                pyramidCB.commit()
            } catch {
                cachedFrameID = nil
                completion(.failure(error))
            }
        }

        private func encodePyramid(
            encoder: any MTLComputeCommandEncoder,
            source: any MTLTexture,
            isBgra: Bool,
            levels: [any MTLTexture]
        ) {
            encoder.setComputePipelineState(isBgra ? pyramidFromBGRA : pyramidFromNV12)
            encoder.setTexture(source, index: 0)
            encoder.setTexture(levels[0], index: 1)
            dispatch2D(encoder: encoder, width: levels[0].width, height: levels[0].height)

            encoder.setComputePipelineState(pyramidDownsample)
            for level in 1..<levels.count {
                encoder.setTexture(levels[level - 1], index: 0)
                encoder.setTexture(levels[level], index: 1)
                dispatch2D(
                    encoder: encoder, width: levels[level].width, height: levels[level].height)
            }
        }

        private func encodeFlowDirection(
            encoder: any MTLComputeCommandEncoder,
            sourceLevels: [any MTLTexture],
            targetLevels: [any MTLTexture],
            flowLevels: [any MTLTexture],
            smoothOutput: any MTLTexture,
            coarseRadii: [Int32]
        ) {
            // L3 -> L2 -> L1 粗层搜索 + 亚像素抛物线拟合
            encoder.setComputePipelineState(flowCoarse)
            for level in stride(from: 3, through: 1, by: -1) {
                let hasCoarse: Int32 = level == 3 ? 0 : 1
                let coarseTex = level == 3 ? flowLevels[0] : flowLevels[level + 1]
                let scale =
                    level == 3
                    ? SIMD2<Float>(1, 1)
                    : SIMD2<Float>(
                        Float(flowLevels[level].width) / Float(coarseTex.width),
                        Float(flowLevels[level].height) / Float(coarseTex.height))
                var params = OpticalFlowParams(
                    coarseToFineScale: scale, radius: coarseRadii[level], hasCoarse: hasCoarse)
                encoder.setTexture(sourceLevels[level], index: 0)
                encoder.setTexture(targetLevels[level], index: 1)
                encoder.setTexture(coarseTex, index: 2)
                encoder.setTexture(flowLevels[level], index: 3)
                encoder.setBytes(
                    &params, length: MemoryLayout<OpticalFlowParams>.stride, index: 0)
                dispatchThreadgroups2D(
                    encoder: encoder, width: flowLevels[level].width,
                    height: flowLevels[level].height)
            }
            // L0 细层采用 2 步亚像素 Lucas-Kanade 精化
            let scale0 = SIMD2<Float>(
                Float(flowLevels[0].width) / Float(flowLevels[1].width),
                Float(flowLevels[0].height) / Float(flowLevels[1].height))
            var refineParams = OpticalFlowParams(
                coarseToFineScale: scale0, radius: 0, hasCoarse: 1)
            encoder.setComputePipelineState(flowRefineLK)
            encoder.setTexture(sourceLevels[0], index: 0)
            encoder.setTexture(targetLevels[0], index: 1)
            encoder.setTexture(flowLevels[1], index: 2)
            encoder.setTexture(flowLevels[0], index: 3)
            encoder.setBytes(
                &refineParams, length: MemoryLayout<OpticalFlowParams>.stride, index: 0)
            dispatchThreadgroups2D(
                encoder: encoder, width: flowLevels[0].width, height: flowLevels[0].height)

            // L0 3x3 边缘保持空间平滑
            encoder.setComputePipelineState(flowSmooth)
            encoder.setTexture(flowLevels[0], index: 0)
            encoder.setTexture(sourceLevels[0], index: 1)
            encoder.setTexture(smoothOutput, index: 2)
            dispatch2D(encoder: encoder, width: smoothOutput.width, height: smoothOutput.height)
        }

        private func importPlanes(
            _ frame: StreamingDecodedFrameRef, retained: inout [CVMetalTexture]
        ) throws -> (primary: any MTLTexture, chroma: (any MTLTexture)?, isBgra: Bool) {
            guard case .pixelBuffer(let buffer) = frame.storage else {
                throw Failure.invalidStorage
            }
            let pixelFormat = CVPixelBufferGetPixelFormatType(buffer)
            let isBgra = pixelFormat == kCVPixelFormatType_32BGRA
            let primary = try importTexture(
                buffer, format: isBgra ? .bgra8Unorm : .r8Unorm, plane: 0, retained: &retained)
            let chroma =
                isBgra
                ? nil
                : try importTexture(buffer, format: .rg8Unorm, plane: 1, retained: &retained)
            return (primary, chroma, isBgra)
        }

        private func importTexture(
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
                    kCFAllocatorDefault, textureCache, buffer, nil, format, width, height, plane,
                    &reference) == kCVReturnSuccess,
                let reference, let texture = CVMetalTextureGetTexture(reference)
            else { throw Failure.textureImport }
            retained.append(reference)
            return texture
        }

        private func dispatch2D(
            encoder: any MTLComputeCommandEncoder, width: Int, height: Int
        ) {
            encoder.dispatchThreads(
                MTLSize(width: width, height: height, depth: 1),
                threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        }

        private func dispatchThreadgroups2D(
            encoder: any MTLComputeCommandEncoder, width: Int, height: Int
        ) {
            // 使用显式 threadgroup 网格，确保 threadgroup_barrier 在所有线程组内对全部 64 个线程一致执行。
            let groups = MTLSize(
                width: (width + 7) / 8, height: (height + 7) / 8, depth: 1)
            encoder.dispatchThreadgroups(
                groups, threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        }

        private static func gpuDurationMs(_ buffer: any MTLCommandBuffer) -> Double {
            guard buffer.gpuEndTime > buffer.gpuStartTime else { return 0 }
            return (buffer.gpuEndTime - buffer.gpuStartTime) * 1_000
        }
    }

@main struct GPUProbe {
    static func frame(_ id: UInt64, value: UInt8? = nil, shift: Int = 0) -> StreamingDecodedFrameRef {
        var buffer: CVPixelBuffer?
        let w=960,h=540
        precondition(CVPixelBufferCreate(kCFAllocatorDefault,w,h,kCVPixelFormatType_32BGRA,
            [kCVPixelBufferIOSurfacePropertiesKey: [:],kCVPixelBufferMetalCompatibilityKey:true] as CFDictionary,&buffer)==kCVReturnSuccess)
        let b=buffer!;CVPixelBufferLockBaseAddress(b,[])
        let bytes=CVPixelBufferGetBaseAddress(b)!.assumingMemoryBound(to:UInt8.self),row=CVPixelBufferGetBytesPerRow(b)
        for y in 0..<h {for x in 0..<w {
            let v = value ?? UInt8(max(0,min(255,128 + 40*sin(Double(x-shift)*0.09) + 35*cos(Double(y)*0.12))))
            for c in 0..<3 {bytes[y*row+x*4+c]=v};bytes[y*row+x*4+3]=255
        }}
        CVPixelBufferUnlockBaseAddress(b,[])
        return .init(identifier:id,storage:.pixelBuffer(b))
    }

    static func nv12Frame(_ id: UInt64, shift: Int) -> StreamingDecodedFrameRef {
        var buffer: CVPixelBuffer?
        let w = 960, h = 540
        precondition(CVPixelBufferCreate(kCFAllocatorDefault, w, h, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            [kCVPixelBufferIOSurfacePropertiesKey: [:], kCVPixelBufferMetalCompatibilityKey: true] as CFDictionary, &buffer) == kCVReturnSuccess)
        let b = buffer!; CVPixelBufferLockBaseAddress(b, [])
        let yPlane = CVPixelBufferGetBaseAddressOfPlane(b, 0)!.assumingMemoryBound(to: UInt8.self)
        let yRow = CVPixelBufferGetBytesPerRowOfPlane(b, 0)
        for y in 0..<h { for x in 0..<w {
            yPlane[y*yRow+x] = UInt8(max(0, min(255, 128 + 40*sin(Double(x-shift)*0.09) + 35*cos(Double(y)*0.12))))
        } }
        let uvPlane = CVPixelBufferGetBaseAddressOfPlane(b, 1)!.assumingMemoryBound(to: UInt8.self)
        let uvRow = CVPixelBufferGetBytesPerRowOfPlane(b, 1)
        for y in 0..<(h/2) { for x in 0..<(w/2) { uvPlane[y*uvRow+x*2] = 96; uvPlane[y*uvRow+x*2+1] = 160 } }
        CVPixelBufferUnlockBaseAddress(b, [])
        return .init(identifier: id, storage: .pixelBuffer(b))
    }

    static func readback(_ texture: any MTLTexture, device: any MTLDevice) -> [UInt8] {
        let row=(texture.width*4+255)/256*256
        let buffer=device.makeBuffer(length:row*texture.height,options:.storageModeShared)!
        let cb=device.makeCommandQueue()!.makeCommandBuffer()!,blit=cb.makeBlitCommandEncoder()!
        blit.copy(from:texture,sourceSlice:0,sourceLevel:0,sourceOrigin:.init(),sourceSize:.init(width:texture.width,height:texture.height,depth:1),to:buffer,destinationOffset:0,destinationBytesPerRow:row,destinationBytesPerImage:row*texture.height)
        blit.endEncoding();cb.commit();cb.waitUntilCompleted();precondition(cb.status == .completed)
        let p=buffer.contents().assumingMemoryBound(to:UInt8.self)
        return (0..<texture.height).flatMap{Array(UnsafeBufferPointer(start:p+$0*row,count:texture.width*4))}
    }
    static func run(_ processor: StreamingOpticalFlowFrameProcessor, _ a: StreamingDecodedFrameRef,_ b:StreamingDecodedFrameRef) async throws -> StreamingFrameGenerationResult {
        try await withCheckedThrowingContinuation { c in processor.generateAsync(previous:a,current:b,isHighFrameRate:true){c.resume(with:$0)} }
    }
    static func runOld(_ processor: PreviousOpticalFlowFrameProcessor, _ a: StreamingDecodedFrameRef,_ b:StreamingDecodedFrameRef) async throws -> StreamingFrameGenerationResult {
        try await withCheckedThrowingContinuation { c in processor.generateAsync(previous:a,current:b,isHighFrameRate:true){c.resume(with:$0)} }
    }
    static func spatialSmoke(_ device: any MTLDevice) throws -> [String:Any] {
        guard MTLFXSpatialScalerDescriptor.supportsDevice(device) else {return ["available":false]}
        let library=ProbeLibrary.value,queue=device.makeCommandQueue()!
        let pipelineDescriptor=MTLRenderPipelineDescriptor()
        pipelineDescriptor.vertexFunction=library.makeFunction(name:"streamingVertex")
        pipelineDescriptor.fragmentFunction=library.makeFunction(name:"streamingBGRAFragment")
        pipelineDescriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        let pipeline=try device.makeRenderPipelineState(descriptor:pipelineDescriptor)
        func texture(_ w:Int,_ h:Int) -> any MTLTexture {
            let d=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:w,height:h,mipmapped:false)
            d.storageMode = .private;d.usage=[.shaderRead,.shaderWrite,.renderTarget];return device.makeTexture(descriptor:d)!
        }
        let d=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:64,height:64,mipmapped:false)
        d.storageMode = .shared;d.usage = .shaderRead
        let input=device.makeTexture(descriptor:d)!
        let pixel:[UInt8]=[64,128,192,255];let bytes=(0..<4096).flatMap{_ in pixel}
        bytes.withUnsafeBytes{input.replace(region:MTLRegionMake2D(0,0,64,64),mipmapLevel:0,withBytes:$0.baseAddress!,bytesPerRow:256)}
        let prepared=texture(64,64),scaled=texture(128,128),output=texture(128,128)
        let sd=MTLFXSpatialScalerDescriptor();sd.inputWidth=64;sd.inputHeight=64;sd.outputWidth=128;sd.outputHeight=128;sd.colorTextureFormat = .bgra8Unorm;sd.outputTextureFormat = .bgra8Unorm;sd.colorProcessingMode = .perceptual
        let scaler=sd.makeSpatialScaler(device:device)!
        struct Vertex {var scale=SIMD2<Float>(1,1);var padding=SIMD2<Float>.zero;var texCoordTransform=matrix_identity_float3x3}
        struct Fragment {var colorMatrix=matrix_identity_float3x3;var colorOffset=SIMD3<Float>.zero;var pictureFlags:UInt32=0;var effects=SIMD4<Float>(1,1,1,0)}
        func draw(_ cb:any MTLCommandBuffer, source:any MTLTexture,target:any MTLTexture,effects:SIMD4<Float>,flags:UInt32) {
            let pass=MTLRenderPassDescriptor();pass.colorAttachments[0].texture=target;pass.colorAttachments[0].loadAction = .dontCare;pass.colorAttachments[0].storeAction = .store
            let e=cb.makeRenderCommandEncoder(descriptor:pass)!
            var v=Vertex(),f=Fragment();f.effects=effects;f.pictureFlags=flags
            e.setRenderPipelineState(pipeline);e.setVertexBytes(&v,length:MemoryLayout<Vertex>.stride,index:0);e.setFragmentBytes(&f,length:MemoryLayout<Fragment>.stride,index:0);e.setFragmentTexture(source,index:0);e.drawPrimitives(type:.triangleStrip,vertexStart:0,vertexCount:4);e.endEncoding()
        }
        let cb=queue.makeCommandBuffer()!
        draw(cb,source:input,target:prepared,effects:.init(1.1,1.05,0.98,0),flags:1)
        scaler.colorTexture=prepared;scaler.outputTexture=scaled;scaler.inputContentWidth=64;scaler.inputContentHeight=64;scaler.encode(commandBuffer:cb)
        draw(cb,source:scaled,target:output,effects:.init(1,1,1,0.25),flags:2)
        cb.commit();cb.waitUntilCompleted();precondition(cb.status == .completed)
        let out=readback(output,device:device),i=(64*128+64)*4
        let rgb=SIMD3<Float>(192,128,64)/255,luma=simd_dot(rgb,.init(0.2126,0.7152,0.0722))
        let adjusted=((SIMD3<Float>(repeating:luma)+(rgb-SIMD3<Float>(repeating:luma))*1.1)-SIMD3<Float>(repeating:0.5))*1.05+SIMD3<Float>(repeating:0.5)
        let expected=adjusted*0.98*255
        let error=max(abs(Float(out[i])-expected.z),max(abs(Float(out[i+1])-expected.y),abs(Float(out[i+2])-expected.x)))
        precondition(error<3,"SR color/quantization error \(error)")
        return ["available":true,"solidColorMaxError8bit":error,"output":[128,128],"singleFinalDither":true]
    }
    static func main() async throws {
        guard let device=MTLCreateSystemDefaultDevice() else {fatalError("Metal unavailable")}
        let current=try StreamingOpticalFlowFrameProcessor(device:device,workWidth:960,workHeight:540)
        let old=try PreviousOpticalFlowFrameProcessor(device:device,workWidth:960,workHeight:540)
        var oldCosts:[Double]=[],newCosts:[Double]=[],oldWall:[Double]=[],newWall:[Double]=[]
        var previous=frame(1)
        for id in 2...10 {
            let next=frame(UInt64(id),shift: id > 6 ? id-6 : 0)
            var t=CACurrentMediaTime();let a=try await runOld(old,previous,next);oldWall.append((CACurrentMediaTime()-t)*1000)
            t=CACurrentMediaTime();let b=try await run(current,previous,next);newWall.append((CACurrentMediaTime()-t)*1000)
            precondition(!a.timing.sceneCut && !b.timing.sceneCut)
            let oldBytes=readback(a.output!.texture,device:device),newBytes=readback(b.output!.texture,device:device)
            precondition(oldBytes==newBytes,"single-encoder changed output")
            if id>2 {oldCosts.append(a.timing.totalGPUMs);newCosts.append(b.timing.totalGPUMs)}
            previous=next
        }
        let cut=try await run(current,previous,frame(11,value:255));precondition(cut.timing.sceneCut && cut.output==nil)

        current.invalidateHistory(); old.invalidateHistory()
        var nvPrevious = nv12Frame(100, shift: 0)
        var warmReuse = 0
        for id in 101...103 {
            let next = nv12Frame(UInt64(id), shift: id-100)
            let a = try await runOld(old, nvPrevious, next)
            let b = try await run(current, nvPrevious, next)
            precondition(!a.timing.sceneCut && !b.timing.sceneCut)
            precondition(readback(a.output!.texture, device: device) == readback(b.output!.texture, device: device), "NV12 plane-cache output changed")
            if b.timing.reusedPyramid { warmReuse += 1 }
            nvPrevious = next
        }
        precondition(warmReuse == 2)

        let td=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:16,height:16,mipmapped:false)
        let pool=StreamingGeneratedTexturePool(textures:(0..<3).map{_ in device.makeTexture(descriptor:td)!})
        var held=(0..<3).map{_ in pool.acquire()!};precondition(pool.acquire()==nil);held.removeLast();precondition(pool.acquire() != nil);held.removeAll()
        func median(_ v:[Double])->Double {let a=v.sorted();return a[a.count/2]}
        let result:[String:Any]=["device":device.name,"samples":newCosts.count,"workSize":[960,540],"identicalPixels":true,"bgraStaticAndMotionPairs":9,"nv12MotionPairs":3,"nv12WarmReuseCount":warmReuse,"sceneCut":true,"poolLease":true,"oldCommitsPerCandidate":1,"oldEncodersPerCandidate":3,"newEncodersPerCandidate":1,"decodedSourceCacheCapacity":1,"newCommitsPerCandidate":1,"oldGpuMedianMs":median(oldCosts),"newGpuMedianMs":median(newCosts),"oldWallMedianMs":median(Array(oldWall.dropFirst())),"newWallMedianMs":median(Array(newWall.dropFirst())),"spatial":try spatialSmoke(device)]
        print(String(data:try JSONSerialization.data(withJSONObject:result,options:[.sortedKeys,.prettyPrinted]),encoding:.utf8)!)
    }
}


enum ProbeLibrary { nonisolated(unsafe) static let value: any MTLLibrary = try! MTLCreateSystemDefaultDevice()!.makeLibrary(source: #"""
#include <metal_stdlib>
using namespace metal;

// MARK: - 纯 Metal 轻量光流帧生成管线

struct OpticalFlowParams {
    float2 coarseToFineScale;
    int radius;
    int hasCoarse;
};

struct OpticalFlowSceneCutState {
    float meanAbsDiff;
    float changedRatio;
    uint isSceneCut;
    uint padding;
};

struct OpticalFlowWarpUniforms {
    float3x3 colorMatrix;
    float4 colorOffsetAndPhase;
    float2 flowToUvScale;
    uint isBgra;
    uint padding;
};
// 直接从 NV12 Plane 0 (Y) 做 2x2 硬件双线性抗混叠降采样，生成金字塔 L0，跳过全尺寸 BGRA 转换。
kernel void streamingPyramidFromNV12(
    texture2d<float, access::sample> sourceY [[texture(0)]],
    texture2d<half, access::write> output [[texture(1)]],
    uint2 gid [[thread_position_in_grid]]) {
    uint outW = output.get_width();
    uint outH = output.get_height();
    if (gid.x >= outW || gid.y >= outH) return;
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 invOut = 1.0 / float2(outW, outH);
    float2 base = (float2(gid) + 0.5) * invOut;
    float2 d = 0.25 * invOut;
    float y = 0.25 * (
        sourceY.sample(s, base + float2(-d.x, -d.y)).r +
        sourceY.sample(s, base + float2( d.x, -d.y)).r +
        sourceY.sample(s, base + float2(-d.x,  d.y)).r +
        sourceY.sample(s, base + float2( d.x,  d.y)).r);
    output.write(half4(half(y), 0, 0, 0), gid);
}

// 兼容 BGRA 源帧直接生成金字塔 L0。
kernel void streamingPyramidFromBGRA(
    texture2d<float, access::sample> sourceBGRA [[texture(0)]],
    texture2d<half, access::write> output [[texture(1)]],
    uint2 gid [[thread_position_in_grid]]) {
    uint outW = output.get_width();
    uint outH = output.get_height();
    if (gid.x >= outW || gid.y >= outH) return;
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 invOut = 1.0 / float2(outW, outH);
    float2 base = (float2(gid) + 0.5) * invOut;
    float2 d = 0.25 * invOut;
    constexpr float3 kLuma = float3(0.2126, 0.7152, 0.0722);
    float y = 0.25 * (
        dot(sourceBGRA.sample(s, base + float2(-d.x, -d.y)).rgb, kLuma) +
        dot(sourceBGRA.sample(s, base + float2( d.x, -d.y)).rgb, kLuma) +
        dot(sourceBGRA.sample(s, base + float2(-d.x,  d.y)).rgb, kLuma) +
        dot(sourceBGRA.sample(s, base + float2( d.x,  d.y)).rgb, kLuma));
    output.write(half4(half(y), 0, 0, 0), gid);
}

// 金字塔逐级 4-tap 抗混叠降采样（L0->L1->L2->L3）。
kernel void streamingPyramidDownsample(
    texture2d<half, access::sample> source [[texture(0)]],
    texture2d<half, access::write> output [[texture(1)]],
    uint2 gid [[thread_position_in_grid]]) {
    uint outW = output.get_width();
    uint outH = output.get_height();
    if (gid.x >= outW || gid.y >= outH) return;
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 invOut = 1.0 / float2(outW, outH);
    float2 base = (float2(gid) + 0.5) * invOut;
    float2 d = 0.25 * invOut;
    float y = 0.25 * (
        float(source.sample(s, base + float2(-d.x, -d.y)).r) +
        float(source.sample(s, base + float2( d.x, -d.y)).r) +
        float(source.sample(s, base + float2(-d.x,  d.y)).r) +
        float(source.sample(s, base + float2( d.x,  d.y)).r));
    output.write(half4(half(y), 0, 0, 0), gid);
}

// 在最粗层 L3 上单线程组归约检测场景切换（切镜/黑屏/菜单瞬切），零 CPU 往返。
kernel void streamingSceneCutReduce(
    texture2d<half, access::read> prevL3 [[texture(0)]],
    texture2d<half, access::read> currL3 [[texture(1)]],
    device OpticalFlowSceneCutState* state [[buffer(0)]],
    uint2 lid [[thread_position_in_threadgroup]],
    uint2 tsize [[threads_per_threadgroup]]) {
    threadgroup float diffAccum[64];
    threadgroup float changeAccum[64];
    uint width = currL3.get_width();
    uint height = currL3.get_height();
    uint tid = lid.y * tsize.x + lid.x;
    float sumDiff = 0.0;
    float sumChanged = 0.0;
    for (uint y = lid.y; y < height; y += tsize.y) {
        for (uint x = lid.x; x < width; x += tsize.x) {
            float d = abs(float(currL3.read(uint2(x, y)).r) - float(prevL3.read(uint2(x, y)).r));
            sumDiff += d;
            sumChanged += (d > 0.14) ? 1.0 : 0.0;
        }
    }
    diffAccum[tid] = sumDiff;
    changeAccum[tid] = sumChanged;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    for (uint stride = 32; stride > 0; stride >>= 1) {
        if (tid < stride) {
            diffAccum[tid] += diffAccum[tid + stride];
            changeAccum[tid] += changeAccum[tid + stride];
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }
    if (tid == 0) {
        float total = max(1.0, float(width * height));
        float meanDiff = diffAccum[0] / total;
        float changed = changeAccum[0] / total;
        state->meanAbsDiff = meanDiff;
        state->changedRatio = changed;
        state->isSceneCut = (meanDiff > 0.24 && changed > 0.55) ? 1u : 0u;
        state->padding = 0u;
    }
}

inline float opticalFlowPatchCost(
    thread const float patch[9],
    texture2d<half, access::sample> target,
    sampler s,
    float2 center,
    float2 invSize) {
    float c = 0.0;
    int k = 0;
    for (int py = -1; py <= 1; ++py) {
        for (int px = -1; px <= 1; ++px) {
            float b = float(target.sample(s, (center + float2(px, py)) * invSize).r);
            float d = patch[k++] - b;
            c += d * d;
        }
    }
    return c;
}

// 粗层（L3/L2/L1）使用 threadgroup 缓存参考块，执行局部搜索并附带亚像素抛物线拟合。
// 计算从 source 指向 target 的位移 flow：target(p + flow) ≈ source(p)。
kernel void streamingOpticalFlowCoarse(
    texture2d<half, access::read> source [[texture(0)]],
    texture2d<half, access::sample> target [[texture(1)]],
    texture2d<half, access::sample> coarseFlow [[texture(2)]],
    texture2d<half, access::write> outputFlow [[texture(3)]],
    constant OpticalFlowParams& params [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]],
    uint2 lid [[thread_position_in_threadgroup]],
    uint2 tgid [[threadgroup_position_in_grid]]) {
    // 8x8 线程组 + 四周 1 像素光环 = 10x10 共享亮度块，避免内层 3x3 patch 重复读取全局纹理。
    threadgroup half tile[10][10];
    int w = int(source.get_width());
    int h = int(source.get_height());
    int2 origin = int2(tgid) * 8 - int2(1, 1);
    uint linear = lid.y * 8 + lid.x;
    for (uint idx = linear; idx < 100; idx += 64) {
        int ty = int(idx / 10);
        int tx = int(idx % 10);
        int2 sp = clamp(origin + int2(tx, ty), int2(0), int2(w - 1, h - 1));
        tile[ty][tx] = source.read(uint2(sp)).r;
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (int(gid.x) >= w || int(gid.y) >= h) return;

    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 invSize = 1.0 / float2(w, h);
    float2 seed = float2(0.0);
    if (params.hasCoarse != 0) {
        float2 uv = (float2(gid) + 0.5) * invSize;
        seed = float2(coarseFlow.sample(s, uv).xy) * params.coarseToFineScale;
    }

    int lx = int(lid.x) + 1;
    int ly = int(lid.y) + 1;
    // 预取本像素 3x3 patch 到寄存器
    float patch[9];
    patch[0] = float(tile[ly - 1][lx - 1]);
    patch[1] = float(tile[ly - 1][lx]);
    patch[2] = float(tile[ly - 1][lx + 1]);
    patch[3] = float(tile[ly][lx - 1]);
    patch[4] = float(tile[ly][lx]);
    patch[5] = float(tile[ly][lx + 1]);
    patch[6] = float(tile[ly + 1][lx - 1]);
    patch[7] = float(tile[ly + 1][lx]);
    patch[8] = float(tile[ly + 1][lx + 1]);

    float2 basePos = float2(gid) + seed + 0.5;
    float bestCost = 1e9;
    int bestDx = 0;
    int bestDy = 0;
    int radius = params.radius;
    for (int dy = -radius; dy <= radius; ++dy) {
        for (int dx = -radius; dx <= radius; ++dx) {
            float2 cand = basePos + float2(dx, dy);
            float cost = 0.0;
            int k = 0;
            for (int py = -1; py <= 1; ++py) {
                for (int px = -1; px <= 1; ++px) {
                    float b = float(target.sample(s, (cand + float2(px, py)) * invSize).r);
                    float d = patch[k++] - b;
                    cost += d * d;
                }
            }
            float2 totalFlow = seed + float2(dx, dy);
            // 低纹理区偏向小位移，减少静态/平滑背景误漂移。
            cost += dot(totalFlow, totalFlow) * 1e-5;
            if (cost < bestCost) {
                bestCost = cost;
                bestDx = dx;
                bestDy = dy;
            }
        }
    }

    // 3x3 中心做单步亚像素抛物线拟合（仅额外采样左右上下 4 个半像素残差）
    float2 bestPos = basePos + float2(bestDx, bestDy);
    float c0 = opticalFlowPatchCost(patch, target, s, bestPos, invSize);
    float cxL = opticalFlowPatchCost(patch, target, s, bestPos + float2(-0.5, 0.0), invSize);
    float cxR = opticalFlowPatchCost(patch, target, s, bestPos + float2( 0.5, 0.0), invSize);
    float cyU = opticalFlowPatchCost(patch, target, s, bestPos + float2(0.0, -0.5), invSize);
    float cyD = opticalFlowPatchCost(patch, target, s, bestPos + float2(0.0,  0.5), invSize);
    float subX = 0.0;
    float subY = 0.0;
    float denomX = cxL + cxR - 2.0 * c0;
    if (denomX > 1e-5) subX = clamp(0.25 * (cxL - cxR) / denomX, -0.5, 0.5);
    float denomY = cyU + cyD - 2.0 * c0;
    if (denomY > 1e-5) subY = clamp(0.25 * (cyU - cyD) / denomY, -0.5, 0.5);

    float2 flow = seed + float2(float(bestDx) + subX, float(bestDy) + subY);
    outputFlow.write(half4(half2(flow), 0, 0), gid);
}

// 细层（L0）采用 2 次迭代式亚像素 Lucas-Kanade 精化，比暴力块匹配快 4~8 倍。
kernel void streamingOpticalFlowRefineLK(
    texture2d<half, access::read> source [[texture(0)]],
    texture2d<half, access::sample> target [[texture(1)]],
    texture2d<half, access::sample> coarseFlow [[texture(2)]],
    texture2d<half, access::write> outputFlow [[texture(3)]],
    constant OpticalFlowParams& params [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]],
    uint2 lid [[thread_position_in_threadgroup]],
    uint2 tgid [[threadgroup_position_in_grid]]) {
    // 8x8 线程组 + 2 像素光环 = 12x12（支持 3x3 窗口内每个像素算中心差分梯度）。
    threadgroup half tile[12][12];
    int w = int(source.get_width());
    int h = int(source.get_height());
    int2 origin = int2(tgid) * 8 - int2(2, 2);
    uint linear = lid.y * 8 + lid.x;
    for (uint idx = linear; idx < 144; idx += 64) {
        int ty = int(idx / 12);
        int tx = int(idx % 12);
        int2 sp = clamp(origin + int2(tx, ty), int2(0), int2(w - 1, h - 1));
        tile[ty][tx] = source.read(uint2(sp)).r;
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (int(gid.x) >= w || int(gid.y) >= h) return;

    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 invSize = 1.0 / float2(w, h);
    float2 uv = (float2(gid) + 0.5) * invSize;
    float2 flow = float2(coarseFlow.sample(s, uv).xy) * params.coarseToFineScale;

    int lx = int(lid.x) + 2;
    int ly = int(lid.y) + 2;
    // 预计算 source 3x3 邻域的像素值与结构张量 (Ix, Iy)
    float srcVal[9];
    float ixVal[9];
    float iyVal[9];
    float sxx = 1e-4;
    float syy = 1e-4;
    float sxy = 0.0;
    int k = 0;
    for (int py = -1; py <= 1; ++py) {
        for (int px = -1; px <= 1; ++px) {
            int cx = lx + px;
            int cy = ly + py;
            float c = float(tile[cy][cx]);
            float gx = 0.5 * (float(tile[cy][cx + 1]) - float(tile[cy][cx - 1]));
            float gy = 0.5 * (float(tile[cy + 1][cx]) - float(tile[cy - 1][cx]));
            srcVal[k] = c;
            ixVal[k] = gx;
            iyVal[k] = gy;
            sxx += gx * gx;
            syy += gy * gy;
            sxy += gx * gy;
            k++;
        }
    }
    float det = sxx * syy - sxy * sxy;
    if (det > 1e-6) {
        float invDet = 1.0 / det;
        // 2 次逆向合成高斯-牛顿迭代，每次更新限幅防止奇异发散。
        for (int iter = 0; iter < 2; ++iter) {
            float bx = 0.0;
            float by = 0.0;
            float2 center = float2(gid) + flow + 0.5;
            int idx = 0;
            for (int py = -1; py <= 1; ++py) {
                for (int px = -1; px <= 1; ++px) {
                    float t = float(target.sample(s, (center + float2(px, py)) * invSize).r);
                    float it = srcVal[idx] - t;
                    bx += ixVal[idx] * it;
                    by += iyVal[idx] * it;
                    idx++;
                }
            }
            float2 delta = float2(
                (syy * bx - sxy * by) * invDet,
                (sxx * by - sxy * bx) * invDet);
            float mag = length(delta);
            if (mag > 1.5) delta *= (1.5 / mag);
            flow += delta;
            if (mag < 0.05) break;
        }
    }
    outputFlow.write(half4(half2(flow), 0, 0), gid);
}

// 3x3 边缘保持空间平滑（向量中值近似），抑制流场噪点与边缘孤立异常向量。
kernel void streamingOpticalFlowSmooth(
    texture2d<half, access::read> flowIn [[texture(0)]],
    texture2d<half, access::read> luma [[texture(1)]],
    texture2d<half, access::write> flowOut [[texture(2)]],
    uint2 gid [[thread_position_in_grid]]) {
    int w = int(flowIn.get_width());
    int h = int(flowIn.get_height());
    if (int(gid.x) >= w || int(gid.y) >= h) return;
    float centerLuma = float(luma.read(gid).r);
    float2 centerFlow = float2(flowIn.read(gid).xy);
    float2 sumFlow = centerFlow * 1.5;
    float sumWeight = 1.5;
    for (int dy = -1; dy <= 1; ++dy) {
        for (int dx = -1; dx <= 1; ++dx) {
            if (dx == 0 && dy == 0) continue;
            uint2 p = uint2(clamp(int2(gid) + int2(dx, dy), int2(0), int2(w - 1, h - 1)));
            float dl = abs(float(luma.read(p).r) - centerLuma);
            float2 nf = float2(flowIn.read(p).xy);
            float df = length(nf - centerFlow);
            // 亮度和运动向量双边权重，既抹平内部噪点又保护物体边界不粘连。
            float weight = exp(-dl * 14.0 - df * 0.45);
            sumFlow += nf * weight;
            sumWeight += weight;
        }
    }
    flowOut.write(half4(half2(sumFlow / sumWeight), 0, 0), gid);
}

// 辅助函数：按 NV12 或 BGRA 统一采样 RGB 与亮度。
inline float4 sampleSourceFrame(
    float2 uv,
    texture2d<float, access::sample> primary,
    texture2d<float, access::sample> chroma,
    constant OpticalFlowWarpUniforms& u,
    sampler s) {
    if (u.isBgra != 0) {
        float3 rgb = primary.sample(s, uv).rgb;
        float luma = dot(rgb, float3(0.2126, 0.7152, 0.0722));
        return float4(rgb, luma);
    }
    float y = primary.sample(s, uv).r;
    float2 cbcr = chroma.sample(s, uv).rg;
    float3 yuv = float3(y, cbcr.x, cbcr.y) + u.colorOffsetAndPhase.xyz;
    float3 rgb = saturate(u.colorMatrix * yuv);
    return float4(rgb, y);
}

// 单 Pass 双向 NV12/BGRA 直接 Warp + 前后向一致性遮挡加权 + 静态 HUD 保护。
// flowFwd: curr -> prev；flowBwd: prev -> curr。
kernel void streamingOpticalFlowWarp(
    texture2d<float, access::sample> prevPrimary [[texture(0)]],
    texture2d<float, access::sample> prevChroma [[texture(1)]],
    texture2d<float, access::sample> currPrimary [[texture(2)]],
    texture2d<float, access::sample> currChroma [[texture(3)]],
    texture2d<half, access::sample> flowFwd [[texture(4)]],
    texture2d<half, access::sample> flowBwd [[texture(5)]],
    texture2d<half, access::write> output [[texture(6)]],
    constant OpticalFlowWarpUniforms& u [[buffer(0)]],
    device const OpticalFlowSceneCutState* sceneCut [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]]) {
    uint outW = output.get_width();
    uint outH = output.get_height();
    if (gid.x >= outW || gid.y >= outH) return;

    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 uv = (float2(gid) + 0.5) / float2(outW, outH);

    if (sceneCut->isSceneCut != 0) {
        float4 fallback = sampleSourceFrame(uv, currPrimary, currChroma, u, s);
        output.write(half4(half3(fallback.rgb), 1.0h), gid);
        return;
    }

    // 1. 中点一步回查，将定义在 prev/curr 上的双向流对齐到中间帧时刻 t = phase (0.5)。
    float2 f0 = float2(flowFwd.sample(s, uv).xy) * u.flowToUvScale;
    float2 b0 = float2(flowBwd.sample(s, uv).xy) * u.flowToUvScale;
    float2 v0 = 0.5 * (b0 - f0);
    float t = u.colorOffsetAndPhase.w;
    float2 bMid = float2(flowBwd.sample(s, clamp(uv - t * v0, 0.0, 1.0)).xy) * u.flowToUvScale;
    float2 fMid = float2(flowFwd.sample(s, clamp(uv + (1.0 - t) * v0, 0.0, 1.0)).xy) * u.flowToUvScale;

    // 2. 分别沿对称流、前向假设和后向假设评估遮挡与一致性。
    float2 vSym = 0.5 * (bMid - fMid);
    float2 uvPrevSym = clamp(uv - t * vSym, 0.0, 1.0);
    float2 uvCurrSym = clamp(uv + (1.0 - t) * vSym, 0.0, 1.0);

    float4 prevSample = sampleSourceFrame(uvPrevSym, prevPrimary, prevChroma, u, s);
    float4 currSample = sampleSourceFrame(uvCurrSym, currPrimary, currChroma, u, s);

    // 前后向流一致性误差（以 L0 像素为单位）
    float2 fbDiffPx = (fMid + bMid) / max(u.flowToUvScale, float2(1e-6));
    float fbErr = length(fbDiffPx);
    float photoErr = abs(prevSample.a - currSample.a);

    // 3. 静态 HUD/字幕保护：若流场提出较大位移但原位两帧几乎一致而 warp 后光度误差反增，回退静止采样。
    float motionPx = length(vSym / max(u.flowToUvScale, float2(1e-6)));
    float3 blended = mix(prevSample.rgb, currSample.rgb, t);
    if (motionPx > 0.75 && (photoErr > 0.08 || fbErr > 1.6)) {
        float4 prevStatic = sampleSourceFrame(uv, prevPrimary, prevChroma, u, s);
        float4 currStatic = sampleSourceFrame(uv, currPrimary, currChroma, u, s);
        float staticErr = abs(prevStatic.a - currStatic.a);
        if (staticErr + 0.03 < photoErr) {
            float keepStatic = smoothstep(0.03, 0.14, photoErr - staticErr);
            blended = mix(blended, mix(prevStatic.rgb, currStatic.rgb, t), keepStatic);
        } else if (fbErr > 1.6) {
            // 强遮挡边缘：根据单侧流场的光度残差偏向可见性更好的一侧，减少双影。
            float4 prevB = sampleSourceFrame(clamp(uv - t * bMid, 0.0, 1.0), prevPrimary, prevChroma, u, s);
            float4 currB = sampleSourceFrame(clamp(uv + (1.0 - t) * bMid, 0.0, 1.0), currPrimary, currChroma, u, s);
            float4 prevF = sampleSourceFrame(clamp(uv + t * fMid, 0.0, 1.0), prevPrimary, prevChroma, u, s);
            float4 currF = sampleSourceFrame(clamp(uv - (1.0 - t) * fMid, 0.0, 1.0), currPrimary, currChroma, u, s);
            float errB = abs(prevB.a - currB.a);
            float errF = abs(prevF.a - currF.a);
            float3 occColor = (errB <= errF) ? prevB.rgb : currF.rgb;
            float occWeight = smoothstep(1.6, 4.0, fbErr) * 0.75;
            blended = mix(blended, occColor, occWeight);
        }
    }

    output.write(half4(half3(blended), 1.0h), gid);
}

struct VertexUniforms {
    float2 scale;
    float2 padding;
    float3x3 texCoordTransform;
};

struct FragmentUniforms {
    float3x3 colorMatrix;
    float3 colorOffset;
    uint pictureFlags;
    float4 effects;
};

constant uint kSmoothBanding = 1u << 0;
constant uint kDitherOutput = 1u << 1;

struct VertexOut {
    float4 position [[position]];
    float2 texCoord;
};

vertex VertexOut streamingVertex(
    uint vertexID [[vertex_id]],
    constant VertexUniforms& uniforms [[buffer(0)]]
) {
    constexpr float2 positions[4] = {
        float2(-1.0, -1.0),
        float2(1.0, -1.0),
        float2(-1.0, 1.0),
        float2(1.0, 1.0)
    };
    constexpr float2 texCoords[4] = {
        float2(0.0, 1.0),
        float2(1.0, 1.0),
        float2(0.0, 0.0),
        float2(1.0, 0.0)
    };
    VertexOut out;
    out.position = float4(positions[vertexID] * uniforms.scale, 0.0, 1.0);
    float3 transformed = uniforms.texCoordTransform * float3(texCoords[vertexID], 1.0);
    out.texCoord = transformed.xy;
    return out;
}

float3 adjustedColor(float3 rgb, constant FragmentUniforms& uniforms) {
    float luma = dot(rgb, float3(0.2126, 0.7152, 0.0722));
    rgb = mix(float3(luma), rgb, uniforms.effects.x);
    rgb = (rgb - 0.5) * uniforms.effects.y + 0.5;
    return saturate(rgb * uniforms.effects.z);
}

float3 smoothBanding(texture2d<float> texture, float2 uv, float3 center, float3 sharpened) {
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 radius = 2.0 / float2(texture.get_width(), texture.get_height());
    float3 left = texture.sample(s, uv - float2(radius.x, 0)).rgb;
    float3 right = texture.sample(s, uv + float2(radius.x, 0)).rgb;
    float3 top = texture.sample(s, uv - float2(0, radius.y)).rgb;
    float3 bottom = texture.sample(s, uv + float2(0, radius.y)).rgb;
    float3 lo = min(center, min(min(left, right), min(top, bottom)));
    float3 hi = max(center, max(max(left, right), max(top, bottom)));
    float3 range = hi - lo;
    float contrast = max(range.r, max(range.g, range.b));
    // 低对比区域取平滑值并衰减锐化，保持边缘和纹理。
    float weight = 0.8 * (1.0 - smoothstep(1.0 / 255.0, 3.0 / 255.0, contrast));
    return mix(sharpened, (left + right + top + bottom) * 0.25, weight);
}

float4 outputColor(float3 rgb, float2 position, constant FragmentUniforms& uniforms) {
    rgb = adjustedColor(rgb, uniforms);
    if ((uniforms.pictureFlags & kDitherOutput) != 0) {
        // 固定在输出像素上的半级量化抖动，避免暗部逐帧闪烁。
        uint2 pixel = uint2(position);
        uint noise = (pixel.x * 0x1f123bb5u) ^ (pixel.y * 0x05491333u);
        noise ^= noise >> 16;
        noise *= 0x7feb352du;
        noise ^= noise >> 15;
        rgb = saturate(rgb + (float(noise & 1023u) / 1023.0 - 0.5) / 255.0);
    }
    return float4(rgb, 1.0);
}

float processedLuma(texture2d<float> texture, float2 uv, constant FragmentUniforms& uniforms) {
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float center = texture.sample(s, uv).r;
    float y = center;
    if (uniforms.effects.w > 0.0) {
        float2 step = 1.0 / float2(texture.get_width(), texture.get_height());
        float4 neighbors = float4(texture.sample(s, uv + float2(step.x, 0)).r,
            texture.sample(s, uv - float2(step.x, 0)).r,
            texture.sample(s, uv + float2(0, step.y)).r,
            texture.sample(s, uv - float2(0, step.y)).r);
        float lo = min(center, min(min(neighbors.x, neighbors.y), min(neighbors.z, neighbors.w)));
        float hi = max(center, max(max(neighbors.x, neighbors.y), max(neighbors.z, neighbors.w)));
        y = clamp(center + (center - dot(neighbors, float4(0.25))) * uniforms.effects.w, lo, hi);
    }
    if ((uniforms.pictureFlags & kSmoothBanding) != 0) {
        y = smoothBanding(texture, uv, float3(center, 0.0, 0.0), float3(y, 0.0, 0.0)).r;
    }
    return y;
}

fragment float4 streamingNV12Fragment(
    VertexOut in [[stage_in]],
    texture2d<float> lumaTexture [[texture(0)]],
    texture2d<float> chromaTexture [[texture(1)]],
    constant FragmentUniforms& uniforms [[buffer(0)]]
) {
    constexpr sampler textureSampler(
        coord::normalized,
        address::clamp_to_edge,
        filter::linear
    );
    float y = processedLuma(lumaTexture, in.texCoord, uniforms);
    float2 uv = chromaTexture.sample(textureSampler, in.texCoord).rg;
    float3 yuv = float3(y, uv.x, uv.y) + uniforms.colorOffset;
    float3 rgb = uniforms.colorMatrix * yuv;
    return outputColor(rgb, in.position.xy, uniforms);
}

fragment float4 streamingI420Fragment(
    VertexOut in [[stage_in]],
    texture2d<float> lumaTexture [[texture(0)]],
    texture2d<float> uTexture [[texture(1)]],
    texture2d<float> vTexture [[texture(2)]],
    constant FragmentUniforms& uniforms [[buffer(0)]]
) {
    constexpr sampler textureSampler(
        coord::normalized,
        address::clamp_to_edge,
        filter::linear
    );
    float y = processedLuma(lumaTexture, in.texCoord, uniforms);
    float u = uTexture.sample(textureSampler, in.texCoord).r;
    float v = vTexture.sample(textureSampler, in.texCoord).r;
    float3 yuv = float3(y, u, v) + uniforms.colorOffset;
    float3 rgb = uniforms.colorMatrix * yuv;
    return outputColor(rgb, in.position.xy, uniforms);
}

fragment float4 streamingBGRAFragment(
    VertexOut in [[stage_in]],
    texture2d<float> videoTexture [[texture(0)]],
    constant FragmentUniforms& uniforms [[buffer(0)]]
) {
    constexpr sampler textureSampler(
        coord::normalized,
        address::clamp_to_edge,
        filter::linear
    );
    float3 center = videoTexture.sample(textureSampler, in.texCoord).rgb;
    float3 rgb = center;
    if (uniforms.effects.w > 0.0) {
        float2 step = 1.0 / float2(videoTexture.get_width(), videoTexture.get_height());
        float3 a = videoTexture.sample(textureSampler, in.texCoord + float2(step.x, 0)).rgb;
        float3 b = videoTexture.sample(textureSampler, in.texCoord - float2(step.x, 0)).rgb;
        float3 c = videoTexture.sample(textureSampler, in.texCoord + float2(0, step.y)).rgb;
        float3 d = videoTexture.sample(textureSampler, in.texCoord - float2(0, step.y)).rgb;
        float3 lo = min(rgb, min(min(a, b), min(c, d)));
        float3 hi = max(rgb, max(max(a, b), max(c, d)));
        rgb = clamp(rgb + (rgb - (a + b + c + d) * 0.25) * uniforms.effects.w, lo, hi);
    }
    if ((uniforms.pictureFlags & kSmoothBanding) != 0) {
        rgb = smoothBanding(videoTexture, in.texCoord, center, rgb);
    }
    return outputColor(rgb, in.position.xy, uniforms);
}

"""#, options: nil) }
