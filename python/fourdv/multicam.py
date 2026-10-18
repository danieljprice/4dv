"""Build a 4DV from several cameras filming the same scene (parameter = camera).

Clips are synchronised by cross-correlating their audio, trimmed to the time
they all cover, converted to SDR BT.709 if needed (HDR iPhone footage),
rotated upright, optionally cropped so the face is framed alike in every
angle, resampled to a common frame rate and size, and packed with one audio
track.
"""
import json
import os
import subprocess
import tempfile

import numpy as np

from .pack import encoder_args, pack, ENCODER_ENV

AUDIO_RATE = 8000           # Hz used for synchronisation
# Camera footage (grass, foliage, sensor noise) needs a lower quality setting than the
# general defaults (tuned for sharp scientific renders) to stay a sensible size.
CAMERA_CRF = {"h264": 23, "av1": 20}
HDR_TRANSFERS = ("arib-std-b67", "smpte2084")   # HLG, PQ


# ---------------------------------------------------------------- probing

def clip_info(path):
    """Dict with duration, coded width/height, rotation (degrees), hdr flag."""
    out = subprocess.run(
        ["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries",
         "stream=width,height,color_transfer:stream_side_data=rotation:format=duration",
         "-of", "json", path], capture_output=True, text=True, check=True).stdout
    d = json.loads(out)
    s = d["streams"][0]
    rotation = next((int(x["rotation"]) for x in s.get("side_data_list", []) if "rotation" in x), 0)
    return {"path": path, "duration": float(d["format"]["duration"]),
            "width": s["width"], "height": s["height"], "rotation": rotation,
            "hdr": s.get("color_transfer") in HDR_TRANSFERS}


def display_size(info):
    """(width, height) as shown, after applying the rotation."""
    w, h = info["width"], info["height"]
    return (h, w) if info["rotation"] % 180 else (w, h)


# ---------------------------------------------------------------- audio sync

def read_audio(path, rate=AUDIO_RATE):
    """Mono float32 samples of a clip's audio at `rate` Hz."""
    raw = subprocess.run(["ffmpeg", "-v", "error", "-i", path, "-vn", "-ac", "1", "-ar", str(rate),
                          "-f", "f32le", "-"], capture_output=True, check=True).stdout
    return np.frombuffer(raw, np.float32)


HOP = AUDIO_RATE // 100     # 10 ms loudness-envelope step


def creation_time(path):
    """Recording start time from the container metadata (seconds since epoch), or None."""
    out = subprocess.run(["ffprobe", "-v", "error", "-show_entries", "format_tags=creation_time",
                          "-of", "default=nw=1:nk=1", path], capture_output=True, text=True).stdout.strip()
    if not out:
        return None
    from datetime import datetime
    return datetime.fromisoformat(out.replace("Z", "+00:00")).timestamp()


def envelope(x):
    """Log loudness in 10 ms steps, high-passed: the rhythm of the speech, independent of
    each microphone's phase response and gain."""
    frames = x[:len(x) // HOP * HOP].reshape(-1, HOP)
    e = np.log(np.sqrt((frames ** 2).mean(axis=1)) + 1e-4)
    return e - np.convolve(e, np.ones(50) / 50, mode="same")   # remove 0.5 s trends


def correlate(ref, x):
    """Normalised cross-correlation c[lag] for lags -(len(x)-1) .. len(ref)-1 (x[n] ~ ref[n+lag])."""
    n = len(ref) + len(x) - 1
    size = 1 << (n - 1).bit_length()
    norm = lambda a: (a - a.mean()) / (a.std() * np.sqrt(min(len(ref), len(x))) + 1e-12)
    c = np.fft.irfft(np.fft.rfft(norm(ref), size) * np.conj(np.fft.rfft(norm(x), size)), size)
    return np.concatenate([c[-(len(x) - 1):], c[:len(ref)]]), len(x) - 1


def peak(c, lo, hi, guard):
    """Index of the maximum of c within [lo, hi), sub-sample refined, and its confidence
    (peak over the largest value at least `guard` away from it, within the range)."""
    lo, hi = max(lo, 0), min(hi, len(c))
    k = lo + int(np.argmax(c[lo:hi]))
    frac = 0.0
    if 0 < k < len(c) - 1:
        a, b, d = c[k - 1], c[k], c[k + 1]
        frac = 0.5 * (a - d) / (a - 2 * b + d) if a - 2 * b + d else 0.0
    rest = np.concatenate([c[lo:max(k - guard, lo)], c[k + guard:hi]])
    return k + frac, float(c[k] / np.max(np.abs(rest))) if rest.size else float("inf")


def clip_lag(ref, x, prior=None, search=5.0, rate=AUDIO_RATE):
    """Start of x relative to ref (seconds) and a confidence.

    Coarse: correlate loudness envelopes, within +-`search` s of `prior` if given.
    Fine: correlate the waveforms within +-20 ms of the coarse result.
    """
    c, zero = correlate(envelope(ref), envelope(x))
    centre = zero + (prior * rate / HOP if prior is not None else 0)
    span = search * rate / HOP if prior is not None else len(c)
    k, confidence = peak(c, int(centre - span), int(centre + span) + 1, guard=20)
    coarse = (k - zero) * HOP
    # waveform refinement around the coarse lag (samples)
    lo = int(max(coarse, 0))
    seg = slice(lo, lo + min(len(x), len(ref) - lo))
    xs = x[max(-int(coarse), 0):][:seg.stop - seg.start]
    if len(xs) > rate:
        cw, zw = correlate(ref[seg], xs)
        guard = rate // 50
        kf, _ = peak(cw, zw - guard, zw + guard + 1, guard=rate // 1000)
        coarse = int(coarse) + (kf - zw)
    return coarse / rate, confidence


def audio_offsets(paths, rate=AUDIO_RATE, log=print):
    """Start time (s) of every clip on a shared timeline (first clip at 0), with confidences.

    Every pair of clips is measured and the offsets fitted to all pairs by least
    squares, so one poor measurement cannot shift a clip. Creation times in the
    metadata narrow the search when every clip has one.
    """
    tracks = [read_audio(p, rate) for p in paths]
    times = [creation_time(p) for p in paths]
    prior = (lambda i, j: times[j] - times[i]) if None not in times else (lambda i, j: None)
    n = len(tracks)
    rows, lags, confidence = [], [], np.zeros(n)
    for i in range(n):
        for j in range(i + 1, n):
            lag, conf = clip_lag(tracks[i], tracks[j], prior(i, j), rate=rate)
            row = np.zeros(n)
            row[i], row[j] = -1, 1
            rows.append(row)
            lags.append(lag)
            confidence[[i, j]] = np.maximum(confidence[[i, j]], conf)
    a = np.array(rows)[:, 1:]           # clip 0 fixed at time 0
    fit = np.linalg.lstsq(a, np.array(lags), rcond=None)[0]
    offsets = np.concatenate([[0.0], fit])
    worst = np.max(np.abs(a @ fit - lags))
    log(f"audio sync: {n * (n - 1) // 2} pairs, worst disagreement {worst * 1000:.1f} ms")
    return list(offsets), list(confidence)


def common_window(offsets, durations):
    """(start, length) in shared-timeline seconds covered by every clip."""
    start = max(offsets)
    end = min(o + d for o, d in zip(offsets, durations))
    if end <= start:
        raise ValueError("the clips do not overlap in time")
    return start, end - start


# ---------------------------------------------------------------- rendering

def rotate_filter(rotation):
    """Filter turning coded frames upright, from the display-matrix rotation (degrees)."""
    r = rotation % 360
    return {0: [], 90: ["transpose=cclock"], 180: ["hflip", "vflip"], 270: ["transpose=clock"]}[r]


def decode_args(info, start):
    """ffmpeg input options: accurate seek to `start`, VideoToolbox decode for HDR clips."""
    hw = ["-hwaccel", "videotoolbox", "-hwaccel_output_format", "videotoolbox_vld"] if info["hdr"] else []
    return hw + ["-noautorotate", "-ss", f"{start:.6f}", "-i", info["path"]]


def frame_filters(info, fps, size, crop=None, pix_fmt="yuv420p"):
    """Filter chain: HDR->SDR BT.709, upright, optional crop, common frame rate and size."""
    chain = []
    if info["hdr"]:
        # VideoToolbox tone-maps HLG/PQ to SDR when converting to BT.709
        chain += ["scale_vt=color_matrix=bt709:color_primaries=bt709:color_transfer=bt709",
                  "hwdownload", "format=p010le"]
    chain += rotate_filter(info["rotation"])
    if crop:
        x, y, w, h = crop
        chain.append(f"crop={w}:{h}:{x}:{y}")
    # start_time=0: output frame 0 is at the window start even if the first decoded
    # frame after the seek lands slightly later
    chain += [f"fps=fps={fps}:start_time=0", f"scale={size[0]}:{size[1]}:flags=lanczos", "setsar=1", f"format={pix_fmt}",
              # frames are now upright: drop the source's rotation so players don't rotate again
              "sidedata=mode=delete:type=DISPLAYMATRIX"]
    return ",".join(chain)


BT709_TAGS = ["-colorspace", "bt709", "-color_primaries", "bt709", "-color_trc", "bt709"]


def render_clip(info, start, frames, dst, fps=30, size=(1080, 1920), crop=None,
                codec="h264", crf=None):
    """Encode `frames` frames of a clip from `start` seconds into an MP4 (no audio)."""
    cmd = (["ffmpeg", "-y", "-v", "error"] + decode_args(info, start)
           + ["-vf", frame_filters(info, fps, size, crop), "-frames:v", str(frames)]
           + BT709_TAGS + encoder_args(codec, keyint=round(fps), crf=crf) + [dst])
    subprocess.run(cmd, check=True, env=ENCODER_ENV)


def decode_frames(path, size):
    """Yield RGB uint8 frames of a video file scaled to `size` (width, height)."""
    w, h = size
    p = subprocess.Popen(["ffmpeg", "-v", "quiet", "-i", path, "-vf", f"scale={w}:{h}", "-f", "rawvideo",
                          "-pix_fmt", "rgb24", "-"], stdout=subprocess.PIPE)
    try:
        while True:
            buf = p.stdout.read(w * h * 3)
            if len(buf) < w * h * 3:
                break
            yield np.frombuffer(buf, np.uint8).reshape(h, w, 3)
    finally:
        p.stdout.close()
        p.terminate()
        p.wait()


def stabilise_clip(src, dst, fps, size, codec="h264", crf=None, log=print):
    """Steady a rendered clip (handheld phones drift and shake); see stabilize.stabilising_warps.
    Motion is measured at half resolution and applied at full resolution."""
    import cv2
    from .stabilize import frame_homographies, stabilising_warps
    half = (size[0] // 2, size[1] // 2)
    homs = frame_homographies(list(decode_frames(src, half)))
    up, down = np.diag([2.0, 2.0, 1.0]), np.diag([0.5, 0.5, 1.0])
    warps, how = stabilising_warps([up @ m @ down for m in homs], size)
    log(f"  stabilised: {how}")
    enc = subprocess.Popen(["ffmpeg", "-y", "-v", "error", "-f", "rawvideo", "-pix_fmt", "rgb24",
                            "-s", f"{size[0]}x{size[1]}", "-r", str(fps), "-i", "-"]
                           + BT709_TAGS + encoder_args(codec, keyint=round(fps), crf=crf) + [dst],
                           stdin=subprocess.PIPE, env=ENCODER_ENV)
    try:
        for frame, m in zip(decode_frames(src, size), warps):
            enc.stdin.write(cv2.warpPerspective(frame, m, size, flags=cv2.INTER_LANCZOS4,
                                                borderMode=cv2.BORDER_REPLICATE).tobytes())
    finally:
        enc.stdin.close()
    if enc.wait():
        raise RuntimeError(f"ffmpeg failed encoding {dst}")


def grab_frame(info, t, dst, size=(270, 480), crop=None):
    """Save the frame at clip time t (seconds) as an image, through the same filters."""
    cmd = (["ffmpeg", "-y", "-v", "error"] + decode_args(info, t)
           + ["-vf", frame_filters(info, 30, size, crop), "-frames:v", "1", dst])
    subprocess.run(cmd, check=True)


# ---------------------------------------------------------------- face alignment

FACES_SCRIPT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "faces.swift")


def detect_people(paths, step=0.1):
    """Per clip, Vision face/body samples [{t, face, body}] (boxes normalised, top-left origin).
    Needs macOS and Swift (faces.swift)."""
    out = subprocess.run(["swift", "-suppress-warnings", FACES_SCRIPT, str(step), *paths],
                         capture_output=True, text=True, check=True).stdout
    data = json.loads(out)
    return [data[p] for p in paths]


def face_series(samples):
    """Face centre (cx, cy) and height h over time, normalised to the frame.

    Where no face is found (profile, distance), the face is estimated from the
    body box using the face/body proportions measured in this clip.
    Returns arrays t, cx, cy, h (NaN where nothing was detected).
    """
    t = np.array([s["t"] for s in samples])
    face = np.array([s["face"] or [np.nan] * 4 for s in samples], float)
    body = np.array([s["body"] or [np.nan] * 4 for s in samples], float)
    fcx, fcy, fh = face[:, 0] + face[:, 2] / 2, face[:, 1] + face[:, 3] / 2, face[:, 3]
    bcx, btop, bh = body[:, 0] + body[:, 2] / 2, body[:, 1], body[:, 3]
    both = ~np.isnan(fh) & ~np.isnan(bh)
    if both.any():
        size_ratio = np.median(fh[both] / bh[both])
        depth = np.median((fcy[both] - btop[both]) / bh[both])
    else:   # typical adult proportions
        size_ratio, depth = 0.11, 0.06
    missing = np.isnan(fh)
    fcx[missing] = bcx[missing]
    fcy[missing] = btop[missing] + depth * bh[missing]
    fh[missing] = size_ratio * bh[missing]
    return t, fcx, fcy, fh


def smooth_track(t, values, times, window=0.8):
    """Values resampled at `times`: outliers removed with a running median, gaps
    interpolated, then a running mean over `window` seconds."""
    ok = ~np.isnan(values)
    if not ok.any():
        raise ValueError("no face or body detected in a clip")
    v = values.copy()
    for i in np.flatnonzero(ok):      # running median over 5 samples
        v[i] = np.nanmedian(values[max(i - 2, 0):i + 3])
    resampled = np.interp(times, t[ok], v[ok])
    n = max(int(window / np.median(np.diff(times))) | 1, 1) if len(times) > 1 else 1
    padded = np.pad(resampled, n // 2, mode="edge")
    return np.convolve(padded, np.ones(n) / n, mode="valid")


def face_crops(cx, cy, h, src_size, out_aspect, face_fraction=0.12, eye_line=0.33):
    """Crop boxes (x0, y0, x1, y1) in source pixels putting the face at the same place
    and size in every frame: centred horizontally, its centre at `eye_line` of the
    height, its height `face_fraction` of the frame. Boxes stay inside the source:
    when the face is too large or near an edge the framing gives way instead."""
    sw, sh = src_size
    ch = h * sh / face_fraction
    ch = np.minimum(ch, np.minimum(sh, sw / out_aspect))
    cw = ch * out_aspect
    x0 = np.clip(cx * sw - cw / 2, 0, sw - cw)
    y0 = np.clip(cy * sh - eye_line * ch, 0, sh - ch)
    return np.stack([x0, y0, x0 + cw, y0 + ch], axis=1)


def render_clip_cropped(info, start, frames, dst, boxes, fps=30, size=(1080, 1920),
                        codec="h264", crf=None):
    """Like render_clip, with a per-frame crop box: frames go through Pillow
    (crop and resize) between an ffmpeg decoder and an ffmpeg encoder."""
    from PIL import Image   # optional dependency, only needed for face alignment
    src = display_size(info)
    dec = subprocess.Popen(["ffmpeg", "-v", "error"] + decode_args(info, start)
                           + ["-vf", frame_filters(info, fps, src, pix_fmt="rgb24"),
                              "-frames:v", str(frames), "-f", "rawvideo", "-"],
                           stdout=subprocess.PIPE)
    enc = subprocess.Popen(["ffmpeg", "-y", "-v", "error", "-f", "rawvideo", "-pix_fmt", "rgb24",
                            "-s", f"{size[0]}x{size[1]}", "-r", str(fps), "-i", "-"]
                           + BT709_TAGS + encoder_args(codec, keyint=round(fps), crf=crf) + [dst],
                           stdin=subprocess.PIPE, env=ENCODER_ENV)
    nbytes = src[0] * src[1] * 3
    try:
        for box in boxes[:frames]:
            buf = dec.stdout.read(nbytes)
            if len(buf) < nbytes:
                break
            img = Image.frombuffer("RGB", src, buf, "raw", "RGB", 0, 1)
            enc.stdin.write(img.resize(size, Image.LANCZOS, box=tuple(box)).tobytes())
    finally:
        enc.stdin.close()
        dec.stdout.close()
        dec.wait()
    if enc.wait():
        raise RuntimeError(f"ffmpeg failed encoding {dst}")


# ---------------------------------------------------------------- audio

def loudest(paths, starts, length, rate=AUDIO_RATE):
    """Index of the clip whose audio is loudest over its shared window (the closest microphone)."""
    def rms(p, s):
        a = read_audio(p, rate)[int(s * rate):int((s + length) * rate)]
        return float(np.sqrt(np.mean(a ** 2))) if a.size else 0.0
    return int(np.argmax([rms(p, s) for p, s in zip(paths, starts)]))


def extract_audio(path, start, length, dst, bitrate="160k"):
    """AAC audio of a clip from `start` for `length` seconds."""
    subprocess.run(["ffmpeg", "-y", "-v", "error", "-ss", f"{start:.6f}", "-i", path,
                    "-t", f"{length:.6f}", "-vn", "-c:a", "aac", "-b:a", bitrate,
                    "-movflags", "+faststart", dst], check=True)


# ---------------------------------------------------------------- whole pipeline

def multicam(paths, out, values, name="camera angle", units="°", fps=30, size=(1080, 1920),
             align_faces=False, face_fraction=0.12, audio_from=None, codec="h264", crf=None,
             stabilise=True, log=print, **pack_kw):
    """Synchronise, normalise and pack clips of one scene from several cameras.

    paths  -- clips in parameter order (e.g. left to right)
    values -- parameter value of each clip (e.g. camera angle in degrees)
    audio_from -- path of the clip whose sound to use (default: the loudest)
    stabilise -- steady handheld clips (still view, or shake removed if that would crop too much)
    pack_kw -- passed to pack() (interpolation, metadata, poster, ...)
    """
    crf = CAMERA_CRF[codec] if crf is None else crf
    infos = [clip_info(p) for p in paths]
    offsets, confidence = audio_offsets(paths, log=log)
    start, length = common_window(offsets, [i["duration"] for i in infos])
    frames = int(np.floor(length * fps)) - 1      # every clip still has a frame for the last one
    starts = [start - o for o in offsets]          # window start in each clip's own time
    for p, o, c in zip(paths, offsets, confidence):
        log(f"  {os.path.basename(p)}: starts at {o:+.3f} s (sync confidence {c:.1f})")
    log(f"shared window: {length:.2f} s -> {frames} frames at {fps} fps")
    tracks = detect_people(paths) if align_faces else None

    with tempfile.TemporaryDirectory() as tmp:
        streams = []
        for k, (info, s) in enumerate(zip(infos, starts)):
            dst = os.path.join(tmp, f"{k:03d}.mp4")
            log(f"rendering {os.path.basename(info['path'])}"
                + (" (HDR -> SDR)" if info["hdr"] else ""))
            # when stabilising, this pass is re-encoded: keep it near lossless
            first = ("h264", 12) if stabilise else (codec, crf)
            if tracks:
                t, cx, cy, h = face_series(tracks[k])
                times = s + np.arange(frames) / fps
                boxes = face_crops(*(smooth_track(t, v, times) for v in (cx, cy, h)),
                                   display_size(info), size[0] / size[1], face_fraction)
                render_clip_cropped(info, s, frames, dst, boxes, fps, size, *first)
            else:
                render_clip(info, s, frames, dst, fps, size, None, *first)
            if stabilise:
                steady = os.path.join(tmp, f"{k:03d}s.mp4")
                stabilise_clip(dst, steady, fps, size, codec, crf, log)
                dst = steady
            streams.append(dst)
        a = paths.index(audio_from) if audio_from else loudest(paths, starts, length)
        log(f"audio from {os.path.basename(paths[a])}")
        audio = os.path.join(tmp, "audio.m4a")
        extract_audio(paths[a], starts[a], frames / fps, audio)
        return pack(streams, out, values, name, units, "linear", audio=audio, log=log, **pack_kw)
