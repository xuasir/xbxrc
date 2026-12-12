from pathlib import Path
from PIL import Image,ImageChops,ImageStat,ImageDraw,ImageFont
import json,math,statistics,subprocess,hashlib
TMP=Path(__file__).parent
METHODS=['native','ffx_port','rife_fast']
SCENES=['pan','fast_pan','occlusion_hud']
def quantile(values,p):
    a=sorted(values);x=(len(a)-1)*p;i=int(x);return a[i]+(a[min(i+1,len(a)-1)]-a[i])*(x-i)
def error(a,b,roi=None):
    if roi:a=a.crop(roi);b=b.crop(roi)
    diff=ImageChops.difference(a.convert('RGB'),b.convert('RGB'));hist=diff.histogram()
    n=a.width*a.height*3;mse=sum(v*(i%256)**2 for i,v in enumerate(hist))/n
    mae=sum(v*(i%256) for i,v in enumerate(hist))/n
    return {'psnr_db':-10*math.log10(max(mse,1e-12)/255**2),'mae_8bit':mae,'mse':mse}
def images(path,w,h):
    b=path.read_bytes();size=w*h*4;assert len(b)==size*4,(path,len(b),size)
    return [Image.frombytes('RGBA',(w,h),b[i*size:(i+1)*size],'raw','BGRA').convert('RGB') for i in range(4)]
rows=[]
for h in [720,1080,1440]:
    w=h*16//9;s=h/720
    for method in METHODS:
        root=TMP/f'results/{h}/{method}'
        timing=json.loads((root/'metrics.json').read_text());samples=timing['samples'];quality=[]
        for scene in SCENES:
            outputs=images(root/f'{scene}.bgra',w,h);truths=images(TMP/f'data/{h}/{scene}/truth.bgra',w,h)
            for i,(a,b) in enumerate(zip(outputs,truths)):
                record={'scene':scene,'pair':i,'full':error(a,b)}
                record['hud']=error(a,b,tuple(int(v*s) for v in (24,24,346,99)))
                record['crosshair']=error(a,b,tuple(int(v*s) for v in (620,340,660,380)))
                if scene=='occlusion_hud':record['occlusion']=error(a,b,tuple(int(v*s) for v in (210,190,1010,530)))
                quality.append(record)
            cmd=['ffmpeg','-hide_banner','-v','info','-f','rawvideo','-pixel_format','bgra','-video_size',f'{w}x{h}','-i',str(root/f'{scene}.bgra'),'-f','rawvideo','-pixel_format','bgra','-video_size',f'{w}x{h}','-i',str(TMP/f'data/{h}/{scene}/truth.bgra'),'-lavfi',f'ssim=stats_file={root/scene}.ssim','-f','null','-']
            proc=subprocess.run(cmd,capture_output=True,text=True,check=True)
            (root/f'{scene}.ssim.log').write_text(proc.stderr)
        summary={'method':method,'height':h,'samples':len(samples)}
        for field in ['ready_ms','gpu_ms']:
            values=[x[field] for x in samples]
            summary[field]={'p50':statistics.median(values),'p95':quantile(values,.95),'max':max(values)}
        for threshold in [4,8.3333333,16.6666667]:summary[f'ready_within_{threshold:.3f}ms']=sum(x['ready_ms']<=threshold for x in samples)
        summary['quality']={}
        for roi in ['full','hud','crosshair','occlusion']:
            entries=[x[roi] for x in quality if roi in x]
            mse=statistics.mean(x['mse'] for x in entries)
            summary['quality'][roi]={'psnr_db':-10*math.log10(max(mse,1e-12)/255**2),'mae_8bit':statistics.mean(x['mae_8bit'] for x in entries)}
        ssim=[]
        for scene in SCENES:
            for line in (root/f'{scene}.ssim').read_text().splitlines():
                allvalue=next(x for x in line.split() if x.startswith('All:'));ssim.append(float(allvalue.split(':')[1]))
        summary['quality']['ssim_mean']=statistics.mean(ssim)
        summary['per_scene']={scene:{'psnr_db':-10*math.log10(statistics.mean(x['full']['mse'] for x in quality if x['scene']==scene)/255**2),'ready_p50_ms':statistics.median(x['ready_ms'] for x in samples if x['scene']==scene)} for scene in SCENES}
        summary['allocated_bytes_max']=max(x['allocated_bytes'] for x in samples)
        summary['split_diagnostics']=timing['split_diagnostics']
        if method=='rife_fast':
            summary['gpu_clock_qualification']='RIFE GPU pipeline span: initial CB GPU start to final CB GPU end, includes CPU supply gaps between MPS automatic CBs; shader GPU time is one CB'
            summary['cpu_stages_p50_ms']={key:statistics.median(x.get('cpu_stages_ms',{}).get(key,0) for x in samples) for key in ['padding_ms','crop_ms']}
            summary['inference_ready_p50_ms']=statistics.median(x['inference_ready_ms'] for x in samples)
            summary['conversion_gpu_p50_ms']=statistics.median(x['conversion_gpu_ms'] for x in samples)
        (root/'quality.json').write_text(json.dumps(quality,indent=2)+'\n')
        rows.append(summary)
        print(h,method,'ready p50/p95',round(summary['ready_ms']['p50'],3),round(summary['ready_ms']['p95'],3),'PSNR',round(summary['quality']['full']['psnr_db'],2),'SSIM',round(summary['quality']['ssim_mean'],4),flush=True)
(TMP/'summary.json').write_text(json.dumps({'rows':rows,'phase':0.5,'gpu':'Apple M2 Pro 16-core','samples_per_configuration':12,'source':'deterministic synthetic fixtures, H264 CRF22','qualification':'offline GPU-resident inputs; excludes decode/upload/IO/present/SR; synthetic quality and small-sample descriptive P95'},indent=2)+'\n')
canvas=Image.new('RGB',(4*640,3*400),(20,24,30));draw=ImageDraw.Draw(canvas)
try:font=ImageFont.truetype('/System/Library/Fonts/Supplemental/Arial.ttf',22)
except OSError:font=ImageFont.load_default()
for y,scene in enumerate(SCENES):
    for x,method in enumerate(['truth']+METHODS):
        path=TMP/f'data/720/{scene}/truth.bgra' if method=='truth' else TMP/f'results/720/{method}/{scene}.bgra'
        im=images(path,1280,720)[1].resize((640,360),Image.Resampling.LANCZOS)
        canvas.paste(im,(x*640,y*400+40));draw.text((x*640+10,y*400+9),f'{scene} | {method}',font=font,fill=(245,246,248))
canvas.save(TMP/'comparison-720.png')
cropcanvas=Image.new('RGB',(4*640,320),(20,24,30));draw=ImageDraw.Draw(cropcanvas)
for x,method in enumerate(['truth']+METHODS):
    path=TMP/'data/720/occlusion_hud/truth.bgra' if method=='truth' else TMP/f'results/720/{method}/occlusion_hud.bgra'
    im=images(path,1280,720)[1].crop((200,180,1080,560)).resize((640,276),Image.Resampling.LANCZOS)
    cropcanvas.paste(im,(x*640,40));draw.text((x*640+10,9),method,font=font,fill=(245,246,248))
cropcanvas.save(TMP/'comparison-occlusion-720.png')
