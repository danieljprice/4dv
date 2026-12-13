"""Extract one frame of a .4dv as a PNG (e.g. the clickable image on a slide)."""
import math
import subprocess

from .container import read_bundle
from .probe import subfile_url


def nearest_stream(manifest, value=None):
    """Index of the stream nearest to `value` (in scale space); the middle stream if None."""
    values = [s.value for s in manifest.streams]
    if value is None:
        return len(values) // 2
    log = manifest.parameter.scale == "log"
    if log and value <= 0:
        return 0   # below every stream of a log axis
    u = math.log10 if log else float
    return min(range(len(values)), key=lambda i: abs(u(values[i]) - u(value)))


def poster(path, out, value=None, seconds=0.0):
    """Write frame `seconds` (clamped to the movie) of the stream nearest `value` to PNG `out`."""
    m, offsets = read_bundle(path)
    stream = m.streams[nearest_stream(m, value)]
    frame = min(max(round(seconds * m.time.frame_rate), 0), m.time.frame_count - 1)
    # Seek a quarter frame early so rounding cannot skip past the wanted frame
    start = max(frame - 0.25, 0) / m.time.frame_rate
    off, size, _ = offsets[stream.path]
    subprocess.run(["ffmpeg", "-y", "-v", "error", "-ss", f"{start:.6f}",
                    "-i", subfile_url(path, off, size), "-frames:v", "1", out], check=True)
    return stream.value, frame
