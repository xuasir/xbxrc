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
            guard let library = device.makeDefaultLibrary() else { throw Failure.library }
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
                    let isSceneCut =
                        sceneCutBuffer.contents()
                        .assumingMemoryBound(to: OpticalFlowSceneCutState.self).pointee.isSceneCut
                        != 0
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
