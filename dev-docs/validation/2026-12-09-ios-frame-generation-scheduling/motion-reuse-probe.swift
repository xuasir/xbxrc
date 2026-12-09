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

    init(
        device: any MTLDevice, library: any MTLLibrary, width: Int, height: Int,
        motionUsage: MTLTextureUsage
    ) throws {
        guard let luma = library.makeFunction(name: "streamingFrameLuma"),
            let flow = library.makeFunction(name: "streamingFrameFlow")
        else {
            throw NSError(domain: "StreamingFrameMotion", code: 1)
        }
        lumaPipeline = try device.makeComputePipelineState(function: luma)
        flowPipeline = try device.makeComputePipelineState(function: flow)
        func pyramid(_ format: MTLPixelFormat, usage: MTLTextureUsage = []) throws
            -> [any MTLTexture]
        {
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

    func encode(
        command: any MTLCommandBuffer, previousColor: any MTLTexture,
        currentColor: any MTLTexture, reusePrevious: Bool = false
    ) throws {
        if reusePrevious { swap(&previous, &current) }
        let inputs =
            reusePrevious
            ? [(currentColor, current)] : [(previousColor, previous), (currentColor, current)]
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
            var parameters = SIMD4<UInt32>(
                level == 2 ? 0 : 2, level == 2 ? 4 : level == 1 ? 2 : 1, 0, 0)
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
    func runMotion(dx:Int,dy:Int,previousColor:MTLTexture?=nil,reusePrevious:Bool=false) throws -> [Float] {
        let current=image(dx:dx,dy:dy);let command=queue.makeCommandBuffer()!
        try estimator.encode(command:command,previousColor:previousColor ?? previous,currentColor:current,reusePrevious:reusePrevious)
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
    let cached=try runMotion(dx:16,dy:-8,reusePrevious:true)
    let rebuilt=try runMotion(dx:16,dy:-8,previousColor:image(dx:8,dy:-4))
    precondition(cached==rebuilt)
    emit("PASS: cached previous luma pyramid equals rebuilt motion field for consecutive translated frames",cached.count/2,"vectors")
}
do {try probe()} catch {emit("ERROR",error);exit(1)}
