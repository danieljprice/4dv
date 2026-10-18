"""Thin ffprobe wrapper returning the stream properties 4DV cares about."""
import json
import subprocess
from fractions import Fraction


def _ffprobe(args):
    out = subprocess.run(["ffprobe", "-v", "error", "-of", "json"] + args,
                         check=True, capture_output=True, text=True).stdout
    return json.loads(out)


def subfile_url(bundle, offset, size):
    """ffmpeg URL reading a byte range of a file (a STORED entry inside a .4dv)."""
    return f"subfile,,start,{offset},end,{offset + size},,:{bundle}"


def probe(url, keyframes=True):
    """Return dict(codec, width, height, fps, frame_count, pix_fmt, keyframes, start_time).

    url may be a plain path or a subfile_url(). keyframes lists the frame indices
    of keyframes in presentation order (read from packets, no decoding needed).
    """
    info = _ffprobe(["-select_streams", "v:0", "-show_entries",
                     "stream=codec_tag_string,width,height,r_frame_rate,pix_fmt,start_time",
                     url])
    if not info.get("streams"):
        raise ValueError(f"no video stream in {url}")
    s = info["streams"][0]
    pkts = _ffprobe(["-select_streams", "v:0", "-show_entries", "packet=pts,flags", url])["packets"]
    order = sorted(pkts, key=lambda p: int(p["pts"]))
    return {
        "codec": s["codec_tag_string"],
        "width": int(s["width"]),
        "height": int(s["height"]),
        "fps": float(Fraction(s["r_frame_rate"])),
        "frame_count": len(order),
        "pix_fmt": s.get("pix_fmt", ""),
        "start_time": float(s.get("start_time", 0) or 0),
        "keyframes": [i for i, p in enumerate(order) if "K" in p["flags"]] if keyframes else None,
    }


def audio_probe(url):
    """dict(codec, sample_rate, channels, duration) of the first audio track, or None."""
    info = _ffprobe(["-select_streams", "a:0", "-show_entries",
                     "stream=codec_tag_string,sample_rate,channels:format=duration", url])
    if not info.get("streams"):
        return None
    s = info["streams"][0]
    return {"codec": s["codec_tag_string"], "sample_rate": int(s["sample_rate"]),
            "channels": int(s["channels"]), "duration": float(info["format"]["duration"])}


def mismatches(probes, ref=None):
    """List the properties in which a sequence of probe dicts disagree."""
    ref = ref or probes[0]
    errs = []
    for i, p in enumerate(probes):
        for key in ("codec", "width", "height", "frame_count"):
            if p[key] != ref[key]:
                errs.append(f"stream {i}: {key} = {p[key]} (expected {ref[key]})")
        if abs(p["fps"] - ref["fps"]) > 1e-6 * ref["fps"]:
            errs.append(f"stream {i}: fps = {p['fps']} (expected {ref['fps']})")
    return errs
