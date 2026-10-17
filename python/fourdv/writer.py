"""Write a .4dv file from a numpy array of shape (time, parameter, y, x[, 3])."""
import os
import subprocess
import tempfile

import numpy as np

from .pack import pack, encoder_args, ENCODER_ENV


def to_rgb(frame, vmin, vmax, cmap=None, log=False):
    """Map a 2D scalar frame to uint8 RGB.

    cmap -- None (greyscale), a callable mapping [0,1] floats to RGB(A) floats
            (e.g. a matplotlib colormap), or a matplotlib colormap name.
    """
    x = np.asarray(frame, dtype=np.float64)
    if log:
        x, vmin, vmax = np.log10(np.maximum(x, vmin)), np.log10(vmin), np.log10(vmax)
    x = np.nan_to_num(np.clip((x - vmin) / (vmax - vmin), 0.0, 1.0))
    if cmap is None:
        rgb = np.repeat(x[..., None], 3, axis=-1)
    else:
        if isinstance(cmap, str):
            import matplotlib  # optional dependency, only needed for named colormaps
            cmap = matplotlib.colormaps[cmap]
        rgb = np.asarray(cmap(x))[..., :3]
    return (rgb * 255 + 0.5).astype(np.uint8)


def encode_frames(frames, dst, fps, codec="h264", keyint=10, crf=None):
    """Pipe an iterable of uint8 (y, x, 3) RGB frames through ffmpeg into an MP4."""
    frames = iter(frames)
    first = next(frames)
    h, w = first.shape[:2]
    cmd = ["ffmpeg", "-y", "-v", "error", "-f", "rawvideo", "-pix_fmt", "rgb24",
           "-s", f"{w}x{h}", "-r", str(fps), "-i", "-",
           # yuv420p needs even dimensions: pad odd sizes by one pixel
           "-vf", "pad=ceil(iw/2)*2:ceil(ih/2)*2", "-colorspace", "bt709",
           "-color_primaries", "bt709", "-color_trc", "bt709"]
    cmd += encoder_args(codec, keyint, crf) + [dst]
    proc = subprocess.Popen(cmd, stdin=subprocess.PIPE, env=ENCODER_ENV)
    try:
        proc.stdin.write(np.ascontiguousarray(first).tobytes())
        for f in frames:
            proc.stdin.write(np.ascontiguousarray(f).tobytes())
    finally:
        proc.stdin.close()
    if proc.wait():
        raise RuntimeError(f"ffmpeg failed encoding {dst}")


def write_4dv(path, data, param_values, fps, name, units="", scale="linear",
              vmin=None, vmax=None, cmap=None, log_norm=False, codec="h264", keyint=10, crf=None,
              log=print, **pack_kw):
    """Encode data[t, p] frames into one stream per parameter value and bundle them.

    data -- array (time, parameter, y, x) of scalars, mapped via vmin/vmax/cmap,
            or (time, parameter, y, x, 3) uint8 RGB used as is.
    pack_kw -- passed to pack() (interpolation, time_values, metadata, ...)
    """
    data = np.asarray(data)
    rgb_input = data.ndim == 5
    if data.ndim not in (4, 5) or data.shape[1] != len(param_values):
        raise ValueError("data must be (time, parameter, y, x[, 3]) with one slice per value")
    if not rgb_input:
        vmin = np.nanmin(data) if vmin is None else vmin
        vmax = np.nanmax(data) if vmax is None else vmax

    def frames(p):
        for t in range(data.shape[0]):
            f = data[t, p]
            yield f.astype(np.uint8) if rgb_input else to_rgb(f, vmin, vmax, cmap, log_norm)

    with tempfile.TemporaryDirectory() as tmp:
        files = []
        for p in range(data.shape[1]):
            dst = os.path.join(tmp, f"{p:03d}.mp4")
            log(f"encoding stream {p + 1}/{data.shape[1]}")
            encode_frames(frames(p), dst, fps, codec, keyint, crf)
            files.append(dst)
        return pack(files, path, param_values, name, units, scale, log=log, **pack_kw)
