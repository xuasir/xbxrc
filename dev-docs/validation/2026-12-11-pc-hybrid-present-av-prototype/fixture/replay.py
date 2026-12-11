"""本地测试发送器。标准 WebRTC 直接封包同一文件，标准输入/输出只交换会话描述。"""
import json
import sys
import threading
import time

import gi

for module in ("Gst", "GstRtp", "GstSdp", "GstWebRTC"):
    gi.require_version(module, "1.0")
from gi.repository import GLib, Gst, GstRtp, GstSdp, GstWebRTC

Gst.init(None)
loop = GLib.MainLoop()
threading.Thread(target=loop.run, daemon=True).start()
description = """
webrtcbin name=peer bundle-policy=max-bundle
filesrc name=source ! matroskademux name=d
d.video_0 ! queue ! h264parse config-interval=-1 ! tee name=v
v. ! queue ! identity sync=true ! rtph264pay name=pay pt=96 config-interval=-1 timestamp-offset=900000 !
application/x-rtp,media=video,encoding-name=H264,clock-rate=90000,payload=96 ! peer.
d.audio_0 ! queue ! opusparse ! identity sync=true ! rtpopuspay pt=111 !
application/x-rtp,media=audio,encoding-name=OPUS,clock-rate=48000,payload=111 ! peer.
"""
if "--reference" in sys.argv:
    description += "v. ! queue ! decodebin ! videoconvert ! autovideosink sync=true"
pipeline = Gst.parse_launch(description)
pipeline.get_by_name("source").set_property("location", sys.argv[1])
peer = pipeline.get_by_name("peer")
base = []


def record_first(pad, probe):
    buf = probe.get_buffer_list().get(0) if probe.type & Gst.PadProbeType.BUFFER_LIST else probe.get_buffer()
    ok, packet = GstRtp.RTPBuffer.map(buf, Gst.MapFlags.READ)
    if ok:
        base.append(packet.get_timestamp())
        packet.unmap()
    return Gst.PadProbeReturn.REMOVE if ok else Gst.PadProbeReturn.OK


pipeline.get_by_name("pay").get_static_pad("src").add_probe(Gst.PadProbeType.BUFFER | Gst.PadProbeType.BUFFER_LIST, record_first)


def wait_until(condition, label):
    until = time.monotonic() + 6
    bus = pipeline.get_bus()
    while not condition():
        failure = bus.pop_filtered(Gst.MessageType.ERROR)
        if failure:
            raise RuntimeError(str(failure.parse_error()[0]))
        if time.monotonic() > until:
            raise TimeoutError(label)
        time.sleep(0.01)


def apply(kind, description):
    promise = Gst.Promise.new()
    peer.emit(kind, description, promise)
    if promise.wait() != Gst.PromiseResult.REPLIED:
        raise RuntimeError(kind)
    reply = promise.get_reply()
    if reply and reply.has_field("error"):
        raise RuntimeError(str(reply.get_value("error")))


try:
    pipeline.set_state(Gst.State.PLAYING)
    wait_until(lambda: base and all(pad.get_current_caps() for pad in peer.sinkpads), "negotiated media caps")
    offer_request = Gst.Promise.new()
    peer.emit("create-offer", None, offer_request)
    offer_request.wait()
    offer_reply = offer_request.get_reply()
    if not offer_reply.has_field("offer"):
        raise RuntimeError(offer_reply.to_string())
    offer = offer_reply.get_value("offer").copy()
    if offer.type != GstWebRTC.WebRTCSDPType.OFFER:
        raise RuntimeError("invalid SDP offer type")
    apply("set-local-description", offer)
    wait_until(lambda: peer.get_property("ice-gathering-state") == GstWebRTC.WebRTCICEGatheringState.COMPLETE, "ICE")
    print(json.dumps({"sdp": peer.get_property("local-description").sdp.as_text(), "base": base[0]}), flush=True)
    answer = json.loads(sys.stdin.readline())
    code, sdp = GstSdp.SDPMessage.new_from_text(answer["sdp"])
    if code != GstSdp.SDPResult.OK:
        raise ValueError("invalid answer")
    apply("set-remote-description", GstWebRTC.WebRTCSessionDescription.new(GstWebRTC.WebRTCSDPType.ANSWER, sdp))
    print('{"connected":true}', flush=True)
    sys.stdin.readline()
finally:
    pipeline.set_state(Gst.State.NULL)
    loop.quit()
