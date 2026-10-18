"""Bundle frame-synchronised MP4 files into a .4dv file."""
import os
import subprocess
import tempfile
from datetime import datetime, timezone

from .container import write_bundle
from .manifest import Manifest, TimeAxis, ParameterAxis, VideoInfo, Stream
from .probe import probe, mismatches


# Stream encoders: (ffmpeg codec options, default CRF). The default CRFs give similar
# quality (about 49 dB PSNR on the PDS 70 movies; see experiments/RESULTS.md), where
# AV1 files are about 20% smaller. H.264 plays everywhere; AV1 is royalty-free but needs
# a recent decoder (not available to web players in Safari, which lacks AV1 in WebCodecs).
ENCODERS = {
    "h264": (["-c:v", "libx264", "-preset", "medium", "-sc_threshold", "0"], 18),
    "av1": (["-c:v", "libsvtav1", "-preset", "6"], 10),
}


# Environment for ffmpeg encodes: SVT-AV1 otherwise prints its configuration banner
ENCODER_ENV = {**os.environ, "SVT_LOG": "1"}


def encoder_args(codec="h264", keyint=10, crf=None):
    """ffmpeg output options for a 4DV stream: fixed keyframe interval, faststart, no audio."""
    opts, default_crf = ENCODERS[codec]
    fixed_gop = ["-keyint_min", str(keyint)] if codec == "h264" else []
    return opts + ["-crf", str(default_crf if crf is None else crf), "-g", str(keyint)] + fixed_gop \
        + ["-pix_fmt", "yuv420p", "-movflags", "+faststart", "-an"]


def reencode(src, dst, codec="h264", keyint=10, crf=None):
    """Re-encode src to dst with encoder_args (keeps size and frame rate)."""
    subprocess.run(["ffmpeg", "-y", "-v", "error", "-i", src] + encoder_args(codec, keyint, crf)
                   + [dst], check=True, env=ENCODER_ENV)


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
         reencode_streams=False, codec="h264", keyint=10, crf=None, audio=None, log=print,
         **manifest_kw):
    """Validate inputs, optionally re-encode them, and write the .4dv bundle to out.

    inputs -- MP4 paths ordered by increasing parameter value
    values -- parameter value of each input
    audio -- optional AAC audio file (MP4/M4A); its time 0 is frame 0
    manifest_kw -- passed to build_manifest (time_values, metadata, ...)
    """
    if len(inputs) != len(values):
        raise ValueError(f"{len(inputs)} inputs but {len(values)} parameter values")
    with tempfile.TemporaryDirectory() as tmp:
        if reencode_streams:
            encoded = []
            for i, src in enumerate(inputs):
                dst = os.path.join(tmp, f"{i:03d}.mp4")
                log(f"re-encoding {src} ({codec}, keyint={keyint})")
                reencode(src, dst, codec, keyint, crf)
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
        if audio:
            manifest.audio = {"path": "audio.m4a", "codec": "mp4a"}
        errs = manifest.validate()
        if errs:
            raise ValueError("invalid manifest:\n  " + "\n  ".join(errs))
        write_bundle(out, manifest, inputs, audio)
    return manifest
