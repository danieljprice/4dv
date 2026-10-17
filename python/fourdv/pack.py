"""Bundle frame-synchronised MP4 files into a .4dv file."""
import os
import subprocess
import tempfile
from datetime import datetime, timezone

from .container import write_bundle
from .manifest import Manifest, TimeAxis, ParameterAxis, VideoInfo, Stream
from .probe import probe, mismatches


def x264_args(keyint=10, crf=18):
    """ffmpeg output options for a 4DV-friendly H.264 stream (short fixed GOP, faststart)."""
    return ["-c:v", "libx264", "-preset", "medium", "-crf", str(crf),
            "-g", str(keyint), "-keyint_min", str(keyint), "-sc_threshold", "0",
            "-pix_fmt", "yuv420p", "-movflags", "+faststart", "-an"]


def reencode(src, dst, keyint=10, crf=18):
    """Re-encode src to dst with x264_args (keeps size and frame rate)."""
    subprocess.run(["ffmpeg", "-y", "-v", "error", "-i", src] + x264_args(keyint, crf) + [dst],
                   check=True)


def _number(x):
    """Store integral floats as ints in the manifest (10.0 -> 10)."""
    return int(x) if float(x).is_integer() else x


def build_manifest(info, values, name, units="", scale="linear", interpolation="linear",
                   time_values=None, time_label="time", time_units="s", metadata=None,
                   poster=None):
    """Manifest for len(values) streams whose common properties are given by a probe dict."""
    meta = {"created": datetime.now(timezone.utc).isoformat(timespec="seconds")}
    meta.update(metadata or {})
    return Manifest(
        time=TimeAxis(frame_rate=_number(info["fps"]), frame_count=info["frame_count"],
                      label=time_label, units=time_units, values=time_values),
        parameter=ParameterAxis(name=name, units=units, scale=scale, interpolation=interpolation),
        video=VideoInfo(width=info["width"], height=info["height"], codec=info["codec"],
                        pix_fmt=info["pix_fmt"] or "yuv420p"),
        streams=[Stream(path=f"streams/{i:03d}.mp4", value=float(v)) for i, v in enumerate(values)],
        metadata=meta,
        poster=poster,
    )


def keyframe_warnings(probes, fps):
    """Warn about streams whose keyframe spacing exceeds one second (slow seeking)."""
    out = []
    for i, p in enumerate(probes):
        k = p["keyframes"] + [p["frame_count"]]
        gap = max(b - a for a, b in zip(k, k[1:]))
        if gap > fps:
            out.append(f"stream {i}: keyframe interval up to {gap} frames (> 1 s); "
                       "consider --reencode")
    return out


def pack(inputs, out, values, name, units="", scale="linear", interpolation="linear",
         reencode_streams=False, keyint=10, crf=18, log=print, **manifest_kw):
    """Validate inputs, optionally re-encode them, and write the .4dv bundle to out.

    inputs -- MP4 paths ordered by increasing parameter value
    values -- parameter value of each input
    manifest_kw -- passed to build_manifest (time_values, metadata, ...)
    """
    if len(inputs) != len(values):
        raise ValueError(f"{len(inputs)} inputs but {len(values)} parameter values")
    with tempfile.TemporaryDirectory() as tmp:
        if reencode_streams:
            encoded = []
            for i, src in enumerate(inputs):
                dst = os.path.join(tmp, f"{i:03d}.mp4")
                log(f"re-encoding {src} (keyint={keyint}, crf={crf})")
                reencode(src, dst, keyint, crf)
                encoded.append(dst)
            inputs = encoded
        probes = [probe(f) for f in inputs]
        errs = mismatches(probes)
        if errs:
            raise ValueError("inputs are not mutually consistent:\n  " + "\n  ".join(errs))
        for w in keyframe_warnings(probes, probes[0]["fps"]):
            log("warning: " + w)
        manifest = build_manifest(probes[0], values, name, units, scale, interpolation,
                                  **manifest_kw)
        errs = manifest.validate()
        if errs:
            raise ValueError("invalid manifest:\n  " + "\n  ".join(errs))
        write_bundle(out, manifest, inputs)
    return manifest
