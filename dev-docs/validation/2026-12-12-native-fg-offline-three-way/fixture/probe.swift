import Foundation
import Metal
import CoreVideo
import QuartzCore
import RifeMetal
import RifeMetalCore

func emit(_ object: Any) {
    let data = try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    FileHandle.standardOutput.write(data); FileHandle.standardOutput.write(Data([10]))
}
struct U {
    var r0=SIMD4<Float>(1.164383,0,1.792741,0)
    var r1=SIMD4<Float>(1.164383,-0.213249,-0.532909,0)
    var r2=SIMD4<Float>(1.164383,2.112402,0,0)
    var off=SIMD4<Float>(16.0/255.0,128.0/255.0,128.0/255.0,0)
    var src=SIMD2<UInt32>(0,0), work=SIMD2<UInt32>(0,0)
    var level=SIMD2<UInt32>(0,0), previous=SIMD2<UInt32>(0,0)
    var phase:Float=0.5, scale:Float=2, decay:Float=0.88, cut:Float=0.24
}
let base=CommandLine.arguments[1]
let h=Int(CommandLine.arguments[2])!
let method=CommandLine.arguments[3]
let w=h*16/9
let device=MTLCreateSystemDefaultDevice()!
let queue=device.makeCommandQueue()!
let library=try device.makeLibrary(source:String(contentsOfFile:base+"/probe.metal",encoding:.utf8),options:nil)
var psos:[String:MTLComputePipelineState]=[:]
func pso(_ name:String)->MTLComputePipelineState {
    if let p=psos[name] {return p}
    let p=try! device.makeComputePipelineState(function:library.makeFunction(name:name)!)
    psos[name]=p; return p
}
func tex(_ format:MTLPixelFormat,_ width:Int,_ height:Int)->MTLTexture {
    let d=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:format,width:max(1,width),height:max(1,height),mipmapped:false)
    d.storageMode = .shared; d.usage=[.shaderRead,.shaderWrite]
    return device.makeTexture(descriptor:d)!
}
func dispatch(_ e:MTLComputeCommandEncoder,_ width:Int,_ height:Int) {
    e.dispatchThreadgroups(MTLSize(width:(width+15)/16,height:(height+15)/16,depth:1),threadsPerThreadgroup:MTLSize(width:16,height:16,depth:1))
}
func bind(_ e:MTLComputeCommandEncoder,_ name:String,_ textures:[MTLTexture],_ u:inout U,_ index:Int=0) {
    e.setComputePipelineState(pso(name))
    for (i,t) in textures.enumerated(){e.setTexture(t,index:i)}
    e.setBytes(&u,length:MemoryLayout<U>.stride,index:index)
}
func commit(_ cb:MTLCommandBuffer)->Double {
    cb.commit(); cb.waitUntilCompleted()
    precondition(cb.status == .completed,String(describing:cb.error))
    precondition(cb.gpuStartTime>0&&cb.gpuEndTime>cb.gpuStartTime,"GPU timing unavailable")
    return (cb.gpuEndTime-cb.gpuStartTime)*1000
}
func pixelBuffer()->CVPixelBuffer {
    var p:CVPixelBuffer?
    let a:[String:Any]=[kCVPixelBufferIOSurfacePropertiesKey as String:[:],kCVPixelBufferMetalCompatibilityKey as String:true]
    precondition(CVPixelBufferCreate(nil,w,h,kCVPixelFormatType_32BGRA,a as CFDictionary,&p)==kCVReturnSuccess)
    return p!
}
var cache:CVMetalTextureCache?
precondition(CVMetalTextureCacheCreate(nil,nil,device,nil,&cache)==kCVReturnSuccess)
func pbTexture(_ pb:CVPixelBuffer)->MTLTexture {
    var ref:CVMetalTexture?
    precondition(CVMetalTextureCacheCreateTextureFromImage(nil,cache!,pb,nil,.bgra8Unorm,w,h,0,&ref)==kCVReturnSuccess)
    return CVMetalTextureGetTexture(ref!)!
}
struct Frame { let y:MTLTexture;let uv:MTLTexture }
func frames(_ path:String)->[Frame] {
    let data=try! Data(contentsOf:URL(fileURLWithPath:path))
    let stride=w*h*3/2
    precondition(data.count%stride==0)
    return (0..<data.count/stride).map { i in
        let y=tex(.r8Unorm,w,h), uv=tex(.rg8Unorm,w/2,h/2)
        data.withUnsafeBytes { raw in
            y.replace(region:MTLRegionMake2D(0,0,w,h),mipmapLevel:0,withBytes:raw.baseAddress!.advanced(by:i*stride),bytesPerRow:w)
            uv.replace(region:MTLRegionMake2D(0,0,w/2,h/2),mipmapLevel:0,withBytes:raw.baseAddress!.advanced(by:i*stride+w*h),bytesPerRow:w)
        }
        return Frame(y:y,uv:uv)
    }
}
func rgba(_ f:Frame,_ dst:MTLTexture)->Double {
    let cb=queue.makeCommandBuffer()!,e=cb.makeComputeCommandEncoder()!
    var u=U();u.src=SIMD2(UInt32(w),UInt32(h));u.work=u.src
    bind(e,"probe_convert",[f.y,f.uv,dst],&u);dispatch(e,w,h);e.endEncoding()
    return commit(cb)
}
func raw(_ t:MTLTexture)->Data {
    var d=Data(count:w*h*4)
    d.withUnsafeMutableBytes { b in t.getBytes(b.baseAddress!,bytesPerRow:w*4,from:MTLRegionMake2D(0,0,w,h),mipmapLevel:0) }
    return d
}
func raw(_ p:CVPixelBuffer)->Data {
    CVPixelBufferLockBaseAddress(p,.readOnly);defer{CVPixelBufferUnlockBaseAddress(p,.readOnly)}
    var d=Data(count:w*h*4)
    d.withUnsafeMutableBytes { b in
        for row in 0..<h { memcpy(b.baseAddress!.advanced(by:row*w*4),CVPixelBufferGetBaseAddress(p)!.advanced(by:row*CVPixelBufferGetBytesPerRow(p)),w*4) }
    }
    return d
}

final class ShaderRun {
    let ffx:Bool
    var a:[MTLTexture],b:[MTLTexture]
    var f:[MTLTexture],v:[MTLTexture],ff:[MTLTexture],vv:[MTLTexture],predF:[MTLTexture],predB:[MTLTexture]
    let denseF:MTLTexture,denseB:MTLTexture,smoothF:MTLTexture,smoothB:MTLTexture
    var hud:[MTLTexture];var hudIndex=0
    let stats:MTLBuffer
    let output:MTLTexture,final:MTLTexture,colors:[MTLTexture]
    var u=U()
    var previous:Frame?
    init(ffx:Bool){
        self.ffx=ffx
        let levels=ffx ? 7 : 4
        a=(0..<levels).map{tex(ffx ? .r8Unorm : .r16Float,w>>$0,h>>$0)}
        b=(0..<levels).map{tex(ffx ? .r8Unorm : .r16Float,w>>$0,h>>$0)}
        f=(0..<levels).map{tex(.rg16Float,ffx ? ((w>>$0)+7)/8 : w>>$0,ffx ? ((h>>$0)+7)/8 : h>>$0)}
        v=(0..<levels).map{tex(.rg16Float,ffx ? ((w>>$0)+7)/8 : w>>$0,ffx ? ((h>>$0)+7)/8 : h>>$0)}
        ff=(0..<levels).map{tex(.rg16Float,ffx ? ((w>>$0)+7)/8 : w>>$0,ffx ? ((h>>$0)+7)/8 : h>>$0)}
        vv=(0..<levels).map{tex(.rg16Float,ffx ? ((w>>$0)+7)/8 : w>>$0,ffx ? ((h>>$0)+7)/8 : h>>$0)}
        predF=(0..<levels).map{tex(.rg16Float,ffx ? ((w>>$0)+7)/8 : w>>$0,ffx ? ((h>>$0)+7)/8 : h>>$0)}
        predB=(0..<levels).map{tex(.rg16Float,ffx ? ((w>>$0)+7)/8 : w>>$0,ffx ? ((h>>$0)+7)/8 : h>>$0)}
        denseF=tex(.rg16Float,w,h);denseB=tex(.rg16Float,w,h)
        smoothF=tex(.rg16Float,w,h);smoothB=tex(.rg16Float,w,h)
        hud=[tex(.r16Float,w,h),tex(.r16Float,w,h)]
        stats=device.makeBuffer(length:16,options:.storageModeShared)!
        output=tex(.rgba16Float,w,h);final=tex(.bgra8Unorm,w,h)
        colors=[tex(.bgra8Unorm,w,h),tex(.bgra8Unorm,w,h)]
        u.src=SIMD2(UInt32(w),UInt32(h));u.work=u.src
    }
    func pyramid(_ e:MTLComputeCommandEncoder,_ frame:Frame,_ levels:[MTLTexture],_ rgb:MTLTexture){
        if ffx {
            bind(e,"probe_convert",[frame.y,frame.uv,rgb],&u);dispatch(e,w,h)
            bind(e,"ffx_prepare",[rgb,levels[0]],&u);dispatch(e,w,h)
        } else {
            bind(e,"xbx_fg_pyramid_l0",[frame.y,levels[0]],&u);dispatch(e,w,h)
        }
        for lv in 1..<levels.count {
            u.level=SIMD2(UInt32(levels[lv].width),UInt32(levels[lv].height))
            u.previous=SIMD2(UInt32(levels[lv-1].width),UInt32(levels[lv-1].height))
            bind(e,ffx ? "ffx_down" : "xbx_fg_pyramid_down",[levels[lv-1],levels[lv]],&u)
            dispatch(e,levels[lv].width,levels[lv].height)
        }
    }
    func prime(_ frame:Frame)->Double {
        previous=frame
        let cb=queue.makeCommandBuffer()!,e=cb.makeComputeCommandEncoder()!
        pyramid(e,frame,a,colors[0]);e.endEncoding();return commit(cb)
    }
    func flow(_ e:MTLComputeCommandEncoder){
        if ffx {
            for lv in (0..<7).reversed(){
                for (first,second,pred,out,filtered) in [(a[lv],b[lv],predF[lv],f[lv],ff[lv]),(b[lv],a[lv],predB[lv],v[lv],vv[lv])]{
                    e.setComputePipelineState(pso("ffx_search"))
                    for (i,t) in [first,second,pred,out].enumerated(){e.setTexture(t,index:i)}
                    var flags:UInt32=(lv==6 ? 1 : 0)|(lv==0 ? 2 : 0)
                    e.setBytes(&flags,length:4,index:0)
                    e.dispatchThreadgroups(MTLSize(width:out.width,height:out.height,depth:1),threadsPerThreadgroup:MTLSize(width:64,height:1,depth:1))
                    bind(e,"ffx_filter",[out,filtered],&u);dispatch(e,out.width,out.height)
                }
                if lv>0 {
                    bind(e,"ffx_scale",[a[lv],b[lv],ff[lv],predF[lv-1]],&u);dispatch(e,predF[lv-1].width,predF[lv-1].height)
                    bind(e,"ffx_scale",[b[lv],a[lv],vv[lv],predB[lv-1]],&u);dispatch(e,predB[lv-1].width,predB[lv-1].height)
                }
            }
            u.level=u.work;u.scale=1
            bind(e,"xbx_fg_refine_lk",[a[0],b[0],ff[0],vv[0],denseF,denseB],&u);dispatch(e,w,h)
        }else{
            u.level=SIMD2(UInt32(a[3].width),UInt32(a[3].height))
            bind(e,"xbx_fg_coarse_census",[a[3],b[3],f[3],v[3]],&u);dispatch(e,a[3].width,a[3].height)
            for lv in (0..<3).reversed(){
                u.level=SIMD2(UInt32(a[lv].width),UInt32(a[lv].height));u.scale=2
                bind(e,"xbx_fg_refine_lk",[a[lv],b[lv],f[lv+1],v[lv+1],f[lv],v[lv]],&u);dispatch(e,a[lv].width,a[lv].height)
            }
        }
    }
    func reconstruct(_ e:MTLComputeCommandEncoder,_ current:Frame){
        u.level=u.work
        bind(e,"xbx_fg_bilateral_smooth",[a[0],b[0],ffx ? denseF : f[0],ffx ? denseB : v[0],smoothF,smoothB],&u);dispatch(e,w,h)
        let next=1-hudIndex
        bind(e,"xbx_fg_hud_mask",[a[0],b[0],smoothF,smoothB,hud[hudIndex],hud[next]],&u,1)
        e.setBuffer(stats,offset:0,index:0);dispatch(e,w,h)
        let prev=previous!
        bind(e,"xbx_fg_warp_compose",[prev.y,prev.uv,current.y,current.uv,smoothF,smoothB,hud[next],output],&u,1)
        e.setBuffer(stats,offset:0,index:0);dispatch(e,w,h)
        bind(e,"probe_finish",[output,final],&u);dispatch(e,w,h)
        hudIndex=next
    }
    func generate(_ frame:Frame,split:Bool=false)->(Double,[Double]){
        memset(stats.contents(),0,16)
        var stages:[Double]=[]
        if split {
            let cb=queue.makeCommandBuffer()!,e=cb.makeComputeCommandEncoder()!
            pyramid(e,frame,b,colors[1]);e.endEncoding();stages.append(commit(cb))
            let cb2=queue.makeCommandBuffer()!,e2=cb2.makeComputeCommandEncoder()!
            flow(e2);e2.endEncoding();stages.append(commit(cb2))
            let cb3=queue.makeCommandBuffer()!,e3=cb3.makeComputeCommandEncoder()!
            reconstruct(e3,frame);e3.endEncoding();stages.append(commit(cb3))
        }else{
            let cb=queue.makeCommandBuffer()!,e=cb.makeComputeCommandEncoder()!
            pyramid(e,frame,b,colors[1]);flow(e);reconstruct(e,frame);e.endEncoding();stages.append(commit(cb))
        }
        swap(&a,&b);previous=frame
        return (stages.reduce(0,+),stages)
    }
}

let resultDirectory=base+"/results/\(h)/\(method)"
try FileManager.default.createDirectory(atPath:resultDirectory,withIntermediateDirectories:true)
emit(["event":"start","method":method,"height":h,"width":w,"device":device.name,"uniform_stride":MemoryLayout<U>.stride])
var samples:[[String:Any]]=[]
var priming:[Double]=[]
var splits:[[String:Any]]=[]
let startingBytes=device.currentAllocatedSize
var model:RifeInterpolator?
if method=="rife_fast" {
    let begin=CACurrentMediaTime()
    model=try RifeInterpolator(configuration:.bundled(qualityTier:.fast))
    emit(["event":"model_ready","ms":(CACurrentMediaTime()-begin)*1000])
}
for scene in ["pan","fast_pan","occlusion_hud"] {
    let inputs=frames(base+"/data/\(h)/\(scene)/input.nv12")
    let truth=frames(base+"/data/\(h)/\(scene)/truth.nv12")
    precondition(inputs.count==5&&truth.count==4)
    let truthTexture=tex(.bgra8Unorm,w,h)
    var truthData=Data()
    for f in truth {_ = rgba(f,truthTexture);truthData.append(raw(truthTexture))}
    try truthData.write(to:URL(fileURLWithPath:base+"/data/\(h)/\(scene)/truth.bgra"))
    var outputData=Data()
    if let model {
        let begin=CACurrentMediaTime()
        let stream=try model.makeStream(width:w,height:h)
        let current=pixelBuffer(),currentTexture=pbTexture(current),out=pixelBuffer()
        _=rgba(inputs[0],currentTexture);_ = try stream.push(current,into:out)
        for f in inputs.dropFirst(){_ = rgba(f,currentTexture);_ = try stream.push(current,into:out)}
        let coldMs=(CACurrentMediaTime()-begin)*1000
        stream.reset();OfflineProbeTrace.reset()
        let primeStart=CACurrentMediaTime();_ = rgba(inputs[0],currentTexture);_ = try stream.push(current,into:out)
        priming.append((CACurrentMediaTime()-primeStart)*1000)
        for i in 1..<inputs.count {
            OfflineProbeTrace.reset()
            let start=CACurrentMediaTime()
            let conversion=rgba(inputs[i],currentTexture)
            let infStart=CACurrentMediaTime()
            let generated = try stream.push(current,into:out);precondition(generated)
            let inference=(CACurrentMediaTime()-infStart)*1000
            let ready=(CACurrentMediaTime()-start)*1000
            let coreSamples=OfflineProbeTrace.samples()
            let gpuSpans=OfflineProbeTrace.spans();precondition(gpuSpans.count==coreSamples.count)
            let gpu=conversion+gpuSpans.reduce(0,+)
            samples.append(["scene":scene,"pair":i-1,"ready_ms":ready,"gpu_ms":gpu,"conversion_gpu_ms":conversion,"inference_ready_ms":inference,"inference_gpu_cbs_ms":coreSamples,"inference_gpu_spans_ms":gpuSpans,"cpu_stages_ms":OfflineProbeTrace.cpuSamples(),"gpu_clock_qualification":"initial-CB GPU start through final-CB GPU end; includes CPU encode gaps between automatic MPS CBs","first_cycle_with_compile_ms":coldMs,"allocated_bytes":device.currentAllocatedSize])
            outputData.append(raw(out))
        }
    }else{
        var run:ShaderRun?=ShaderRun(ffx:method=="ffx_port")
        _=run!.prime(inputs[0]);for f in inputs.dropFirst(){_ = run!.generate(f)}
        run=nil
        let actual=ShaderRun(ffx:method=="ffx_port")
        priming.append(actual.prime(inputs[0]))
        for i in 1..<inputs.count {
            let start=CACurrentMediaTime();let(gpu,_)=actual.generate(inputs[i]);let ready=(CACurrentMediaTime()-start)*1000
            samples.append(["scene":scene,"pair":i-1,"ready_ms":ready,"gpu_ms":gpu,"allocated_bytes":device.currentAllocatedSize])
            outputData.append(raw(actual.final))
        }
        if scene=="pan" {
            _=actual.prime(inputs[0]);let(gpu,stages)=actual.generate(inputs[1],split:true)
            splits.append(["scene":scene,"gpu_ms":gpu,"prepare_gpu_ms":stages[0],"flow_gpu_ms":stages[1],"reconstruction_gpu_ms":stages[2],"scope":"separate-CB diagnostic; primary samples use one CB"])
        }
    }
    try outputData.write(to:URL(fileURLWithPath:resultDirectory+"/\(scene).bgra"))
    emit(["event":"scene_done","scene":scene,"method":method,"height":h,"sample_count":samples.count])
}
let record:[String:Any]=["method":method,"height":h,"width":w,"device":device.name,"samples":samples,"priming_ms":priming,"split_diagnostics":splits,"starting_allocated_bytes":startingBytes,"ending_allocated_bytes":device.currentAllocatedSize,"input":"NV12 GPU-resident; upload/IO excluded","primary_clock":"CPU before encode to GPU complete; shader total uses one CB; RIFE includes RGB conversion and synchronous stream/padding/output","phase":0.5,"pyramid_policy":"continuous previous pyramid/features reused; native kernels unchanged; host is isolated optimized prototype","sr":"disabled, same-size BGRA output for all three" ]
let data=try JSONSerialization.data(withJSONObject:record,options:[.prettyPrinted,.sortedKeys])
try data.write(to:URL(fileURLWithPath:resultDirectory+"/metrics.json"))
emit(["event":"done","method":method,"height":h,"samples":samples.count])
