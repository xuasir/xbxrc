from pathlib import Path
import json,random,subprocess,hashlib
from PIL import Image,ImageDraw,ImageFont
ROOT=Path('/Users/guo.xu/.codex/worktrees/macos-hybrid-present/xbxrc')
TMP=Path(__file__).parent
def call(args):
    subprocess.run(args,check=True,stdout=subprocess.DEVNULL,stderr=subprocess.PIPE)

def fixture():
    data=TMP/'data'; data.mkdir(exist_ok=True)
    rng=random.Random(20261212)
    base=Image.new('RGB',(1900,1000),(30,39,48)); d=ImageDraw.Draw(base)
    for n in range(4800):
        x=rng.randrange(1900);y=rng.randrange(1000);w=rng.randrange(3,38);h=rng.randrange(3,25)
        c=tuple(rng.randrange(35,190) for _ in range(3))
        d.rectangle((x,y,x+w,y+h),fill=c)
    for n in range(600):
        x=rng.randrange(1900);y=rng.randrange(1000)
        d.line((x,y,x+rng.randrange(-30,30),y+rng.randrange(8,65)),fill=(125,175,92),width=1)
    try: font=ImageFont.truetype('/System/Library/Fonts/Supplemental/Arial.ttf',18)
    except OSError: font=ImageFont.load_default()
    sprite=Image.new('RGB',(220,270),(190,53,43)); sd=ImageDraw.Draw(sprite)
    for y in range(0,270,14):
        for x in range(0,220,14):
            sd.rectangle((x,y,x+7,y+7),fill=(245,166,60))
    scenes=['pan','fast_pan','occlusion_hud']
    for h in [720,1080,1440]:
        w=h*16//9
        for scene in scenes:
            out=data/f'{h}/{scene}'; out.mkdir(parents=True,exist_ok=True)
            for k in range(9):
                step=8 if scene=='pan' else 36 if scene=='fast_pan' else 10
                im=base.crop((100+k*step,110+k*2,1380+k*step,830+k*2))
                draw=ImageDraw.Draw(im)
                if scene=='occlusion_hud':
                    im.paste(sprite,(230+k*18,200))
                    draw.rectangle((820-k*20,310,990-k*20,500),fill=(45,91,220))
                    draw.line((90+k*10,630,1190-k*3,300),fill=(240,245,250),width=2)
                    for n in range(45):
                        x=520+n*9+k*5;y=410+(n*17)%150-k*3
                        draw.ellipse((x,y,x+3,y+3),fill=(240,200,135))
                draw.rectangle((24,24,345,98),fill=(13,17,24))
                draw.text((38,36),'XBOX  |  HEALTH 100',font=font,fill=(246,246,246))
                draw.rectangle((38,70,260,81),fill=(72,206,102))
                draw.line((628,360,652,360),fill=(255,255,255),width=2)
                draw.line((640,348,640,372),fill=(255,255,255),width=2)
                im=im.resize((w,h),Image.Resampling.LANCZOS)
                kind='input' if k%2==0 else 'truth'
                im.save(out/f'{kind}-{k//2:02}.png')
            call(['ffmpeg','-v','error','-y','-framerate','30','-i',str(out/'input-%02d.png'),'-vf','scale=in_range=full:out_range=tv:out_color_matrix=bt709','-c:v','libx264','-preset','veryfast','-crf','22','-pix_fmt','yuv420p','-colorspace','bt709','-color_primaries','bt709','-color_trc','bt709',str(out/'input.mp4')])
            call(['ffmpeg','-v','error','-y','-i',str(out/'input.mp4'),'-pix_fmt','nv12','-f','rawvideo',str(out/'input.nv12')])
            call(['ffmpeg','-v','error','-y','-framerate','60','-i',str(out/'truth-%02d.png'),'-vf','scale=in_range=full:out_range=tv:out_color_matrix=bt709','-pix_fmt','nv12','-f','rawvideo',str(out/'truth.nv12')])
    (TMP/'fixture-manifest.json').write_text(json.dumps({'seed':20261212,'scenes':scenes,'sizes':[720,1080,1440],'pairs_per_scene':4,'phase':0.5,'input':'30FPS H264 CRF22 veryfast BT709 limited NV12','truth':'analytical 60FPS odd frames, uncompressed BT709 limited NV12','scope':'synthetic texture/pan/occlusion/HUD; real game footage qualification separate','native_shader_sha256':hashlib.sha256(shader.read_bytes()).hexdigest()},indent=2)+'\n')

if __name__=='__main__':
    shader=ROOT/'src-tauri/src/mods/native_video/macos/shaders/streaming.metal'
    fixture()
