"""生成一次带 24 位帧号、校验条和同期光声脉冲的原画样片。"""
import hashlib
import pathlib
import subprocess
import sys

output = pathlib.Path(sys.argv[1])
if output.exists():
    raise SystemExit("请选择新的样片路径，已有文件可直接回放")
# 8 秒预热，30 秒计量，2 秒尾部。编码器固定 GOP，Opus delay 由容器携带。
filters = ["drawbox=x=0:y=0:w=1024:h=64:color=black:t=fill"]
for bit in range(32):
    enabled = f"mod(floor(n/{2**bit}),2)" if bit < 24 else str((0xD3 >> (bit - 24)) & 1)
    filters.append(f"drawbox=x={bit*32}:y=0:w=32:h=64:color=white:t=fill:enable='{enabled}'")
filters.append("drawbox=x=1100:y=0:w=256:h=128:color=white:t=fill:enable='eq(mod(n,60),0)'")
subprocess.run([
    "ffmpeg", "-hide_banner", "-loglevel", "error", "-n",
    "-f", "lavfi", "-i", "testsrc2=size=2560x1440:rate=60:duration=40",
    "-f", "lavfi", "-i", "aevalsrc='if(lt(mod(n,48000),960),0.25*sin(2*PI*1000*n/48000),0)':s=48000:d=40",
    "-vf", ",".join(filters), "-c:v", "libx264", "-preset", "ultrafast", "-tune", "zerolatency",
    "-threads", "4", "-profile:v", "baseline", "-b:v", "14M", "-maxrate", "18M", "-bufsize", "2M",
    "-g", "60", "-keyint_min", "60", "-sc_threshold", "0", "-pix_fmt", "yuv420p",
    "-c:a", "libopus", "-ar", "48000", "-frame_duration", "20", "-f", "matroska", str(output)
], check=True)
with output.open("rb") as stream:
    print(hashlib.file_digest(stream, "sha256").hexdigest(), output)
