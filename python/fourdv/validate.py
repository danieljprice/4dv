"""Conformance checks for a .4dv file (spec section 7)."""
from .container import ALIGN, container_errors, read_bundle
from .manifest import BASELINE_CODEC
from .pack import keyframe_warnings
from .probe import audio_probe, probe, subfile_url


def validate(path):
    """Return (errors, warnings) for the .4dv file at path."""
    errs = container_errors(path)
    if errs:
        return errs, []
    manifest, offsets = read_bundle(path)
    errs = manifest.validate()
    probes = []
    for s in manifest.streams:
        if s.path not in offsets:
            errs.append(f"{s.path}: missing from archive")
            continue
        off, size, _ = offsets[s.path]
        if off % ALIGN:
            errs.append(f"{s.path}: data offset {off} not {ALIGN}-byte aligned")
        p = probe(subfile_url(path, off, size))
        probes.append(p)
        errs += _stream_errors(s.path, p, manifest)
    warns = keyframe_warnings(probes, manifest.time.frame_rate) if probes else []
    if manifest.video.codec != BASELINE_CODEC:
        warns.append(f"not a baseline file: codec {manifest.video.codec} is not supported by every "
                     f"reader (spec 4.1); use {BASELINE_CODEC} for files meant to be shared")
    if manifest.audio:
        errs += _audio_errors(path, manifest, offsets)
    return errs, warns


def _audio_errors(path, m, offsets):
    """The audio entry must exist, be aligned and hold an audio track of the declared codec."""
    name = m.audio["path"]
    if name not in offsets:
        return [f"{name}: missing from archive"]
    off, size, _ = offsets[name]
    if off % ALIGN:
        return [f"{name}: data offset {off} not {ALIGN}-byte aligned"]
    a = audio_probe(subfile_url(path, off, size))
    if a is None:
        return [f"{name}: no audio track"]
    return [] if a["codec"] == m.audio["codec"] else [
        f"{name}: codec {a['codec']} (manifest says {m.audio['codec']})"]


def _stream_errors(name, p, m):
    """Compare one probed stream against the manifest's shared properties."""
    want = {"codec": m.video.codec, "width": m.video.width, "height": m.video.height,
            "frame_count": m.time.frame_count}
    errs = [f"{name}: {k} = {p[k]} (manifest says {v})" for k, v in want.items() if p[k] != v]
    if abs(p["fps"] - m.time.frame_rate) > 1e-6 * m.time.frame_rate:
        errs.append(f"{name}: fps = {p['fps']} (manifest says {m.time.frame_rate})")
    if abs(p["start_time"]) > 0.5 / m.time.frame_rate:
        errs.append(f"{name}: first frame at {p['start_time']} s (must be 0)")
    return errs
