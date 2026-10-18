"""Synthetic test pattern for checking players.

Each frame shows its time index ("F") and parameter index ("P") as 7-segment
digits, a vertical bar whose position follows time, and a background hue set
by the parameter index. Mis-synchronised time, wrong stream order or a broken
blend (ghosted digits half-way between streams) are visible at a glance.
"""
import colorsys
import subprocess

import numpy as np

# Segments lit for each digit, using the usual a-g naming (a = top, g = middle)
DIGIT_SEGMENTS = {
    "0": "abcdef", "1": "bc", "2": "abdeg", "3": "abcdg", "4": "bcfg",
    "5": "acdfg", "6": "acdefg", "7": "abc", "8": "abcdefg", "9": "abcdfg",
    "F": "aefg", "P": "abefg",
}


def _segment_boxes(x, y, s):
    """(y0, y1, x0, x1) of each segment for a glyph at (x, y) with stroke s (glyph 4s x 7s)."""
    w, h, m = 4 * s, 7 * s, 3 * s
    return {
        "a": (y, y + s, x, x + w),             "d": (y + h - s, y + h, x, x + w),
        "g": (m + y, m + y + s, x, x + w),
        "f": (y, y + m + s, x, x + s),         "b": (y, y + m + s, x + w - s, x + w),
        "e": (y + m, y + h, x, x + s),         "c": (y + m, y + h, x + w - s, x + w),
    }


def draw_text(img, text, x, y, s, color):
    """Draw text (digits, 'F', 'P') into img in place; returns the x after the last glyph."""
    for ch in text:
        if ch != " ":
            boxes = _segment_boxes(x, y, s)
            for seg in DIGIT_SEGMENTS[ch]:
                y0, y1, x0, x1 = boxes[seg]
                img[y0:y1, x0:x1] = color
        x += 6 * s
    return x


def synth_frame(t, p, nt, nparam, height=360, width=640):
    """One uint8 RGB frame of the test pattern for time index t and parameter index p."""
    hue = p / max(nparam, 1)
    bg = np.array(colorsys.hsv_to_rgb(hue, 0.6, 0.55)) * 255
    img = np.empty((height, width, 3), dtype=np.uint8)
    img[:] = bg.astype(np.uint8)
    # bar sweeping left to right with time
    bx = int(t / max(nt - 1, 1) * (width - width // 40))
    img[:, bx:bx + width // 40] = 255
    s = max(height // 40, 2)
    draw_text(img, f"F{t:03d}", s * 2, s * 2, s, (255, 255, 255))
    draw_text(img, f"P{p:02d}", s * 2, s * 11, s, (0, 0, 0))
    return img


def synth_array(nt=60, nparam=5, height=360, width=640):
    """Full (time, parameter, y, x, 3) uint8 array of the test pattern."""
    return np.stack([np.stack([synth_frame(t, p, nt, nparam, height, width)
                               for p in range(nparam)]) for t in range(nt)])


def synth_audio(duration, dst):
    """AAC test tone: 440 Hz, with a 1 kHz beep at the start of every second."""
    subprocess.run(["ffmpeg", "-y", "-v", "error", "-f", "lavfi", "-i",
                    f"aevalsrc=0.3*sin(2*PI*if(lt(mod(t\\,1)\\,0.1)\\,1000\\,440)*t):d={duration}:s=48000",
                    "-c:a", "aac", "-b:a", "96k", dst], check=True)
    return dst
