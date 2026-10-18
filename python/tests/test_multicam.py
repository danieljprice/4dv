"""Tests for multi-camera synchronisation, framing and packing: python3 -m unittest discover python/tests"""
import os
import subprocess
import sys
import tempfile
import unittest

import numpy as np

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))

from fourdv.container import read_bundle  # noqa: E402
from fourdv.manifest import Manifest  # noqa: E402
from fourdv.multicam import (AUDIO_RATE, audio_offsets, clip_lag, common_window,  # noqa: E402
                             face_crops, multicam, smooth_track)
from fourdv.validate import validate  # noqa: E402


def speech_like(seconds, seed=0, rate=AUDIO_RATE):
    """Noise with a syllable-like loudness envelope (bursts of 0.1-0.4 s)."""
    rng = np.random.default_rng(seed)
    n = int(seconds * rate)
    env = np.repeat(rng.uniform(0, 1, n // 800 + 1) ** 3, 800)[:n]
    return (rng.normal(size=n) * env).astype(np.float32)


class TestSync(unittest.TestCase):
    def test_lag_recovered_to_a_millisecond(self):
        ref = speech_like(30)
        for shift in (3.2731, 0.0123, 7.5):
            x = ref[int(shift * AUDIO_RATE):][:15 * AUDIO_RATE]
            # a different "microphone": filtered, quieter, with its own noise
            x = 0.5 * np.convolve(x, [0.6, 0.3, 0.1], mode="same") + 0.01 * np.random.default_rng(1).normal(size=len(x))
            lag, conf = clip_lag(ref, x.astype(np.float32))
            self.assertAlmostEqual(lag, shift, delta=0.001)
            self.assertGreater(conf, 1.5)

    def test_prior_limits_search(self):
        ref = speech_like(20, seed=2)
        x = ref[4 * AUDIO_RATE:]
        lag, _ = clip_lag(ref, x, prior=3.5, search=1.0)
        self.assertAlmostEqual(lag, 4.0, delta=0.001)

    def test_common_window(self):
        self.assertEqual(common_window([0, 2, -1], [10, 10, 10]), (2, 7))
        with self.assertRaises(ValueError):
            common_window([0, 20], [10, 10])


class TestFraming(unittest.TestCase):
    def test_face_lands_at_same_place_and_size(self):
        sw, sh, aspect = 1080, 1920, 9 / 16
        cx, cy, h = np.array([0.5, 0.3]), np.array([0.4, 0.5]), np.array([0.03, 0.02])
        boxes = face_crops(cx, cy, h, (sw, sh), aspect, face_fraction=0.12, eye_line=0.33)
        for (x0, y0, x1, y1), fx, fy, fh in zip(boxes, cx * sw, cy * sh, h * sh):
            self.assertTrue(0 <= x0 and x1 <= sw and 0 <= y0 and y1 <= sh)
            self.assertAlmostEqual((x1 - x0) / (y1 - y0), aspect)
            self.assertAlmostEqual(fh / (y1 - y0), 0.12)                 # same face size
            self.assertAlmostEqual((fx - x0) / (x1 - x0), 0.5)           # centred
            self.assertAlmostEqual((fy - y0) / (y1 - y0), 0.33)          # same eye line

    def test_crop_stays_inside_when_face_is_large_or_at_edge(self):
        boxes = face_crops(np.array([0.02]), np.array([0.05]), np.array([0.5]), (1080, 1920), 9 / 16)
        x0, y0, x1, y1 = boxes[0]
        self.assertTrue(0 <= x0 and x1 <= 1080 and 0 <= y0 and y1 <= 1920)

    def test_smoothing_fills_gaps_and_rejects_outliers(self):
        t = np.arange(0, 3, 0.1)
        v = np.full(len(t), 0.5)
        v[5] = 0.9            # a single wrong detection
        v[10:14] = np.nan     # no detection
        out = smooth_track(t, v, np.arange(0, 3, 1 / 30))
        self.assertTrue(np.allclose(out, 0.5, atol=0.01))


class TestStabilise(unittest.TestCase):
    @staticmethod
    def shifts(dx):
        """Homographies of pure horizontal shifts."""
        return [np.array([[1, 0, x], [0, 1, 0], [0, 0, 1.0]]) for x in dx]

    def test_keep_fraction_of_shifted_frames(self):
        from fourdv.stabilize import keep_fraction
        self.assertAlmostEqual(keep_fraction(self.shifts([-20, 0, 20]), (200, 400)), 0.8, delta=0.01)

    def test_small_shake_is_held_still(self):
        from fourdv.stabilize import stabilising_warps
        jitter = 3 * np.sin(np.arange(100))
        _, how = stabilising_warps(self.shifts(jitter), (540, 960))
        self.assertTrue(how.startswith("still"), how)

    def test_large_drift_only_loses_its_shake(self):
        from fourdv.stabilize import keep_fraction, stabilising_warps
        drift = np.linspace(-200, 200, 300) + 3 * np.sin(np.arange(300))
        warps, how = stabilising_warps(self.shifts(drift), (540, 960))
        self.assertIn("shake removed", how)
        self.assertGreater(keep_fraction(warps, (540, 960)), 0.99)   # zoom already applied


class TestMulticam(unittest.TestCase):
    """Two synthetic 'cameras' with different sizes, rates and start times."""

    def test_pipeline(self):
        with tempfile.TemporaryDirectory() as tmp:
            audio = os.path.join(tmp, "scene.wav")
            # shared sound: syllable-like noise at 48 kHz written via ffmpeg
            pcm = np.repeat(speech_like(12, seed=3), 6)
            subprocess.run(["ffmpeg", "-v", "error", "-f", "f32le", "-ar", "48000", "-ac", "1",
                            "-i", "-", audio], input=pcm.tobytes(), check=True)
            clips = []
            for k, (start, length, rate, size) in enumerate([(0.0, 10, 24, "320x240"),
                                                              (1.37, 9, 30, "240x320")]):
                dst = os.path.join(tmp, f"cam{k}.mov")
                subprocess.run(["ffmpeg", "-v", "error", "-f", "lavfi", "-i",
                                f"testsrc2=size={size}:rate={rate}", "-ss", str(start), "-i", audio,
                                "-t", str(length), "-c:v", "libx264", "-pix_fmt", "yuv420p",
                                "-c:a", "aac", "-shortest", dst], check=True)
                clips.append(dst)
            offsets, _ = audio_offsets(clips, log=lambda *_: None)
            self.assertAlmostEqual(offsets[1], 1.37, delta=0.002)
            out = os.path.join(tmp, "scene.4dv")
            m = multicam(clips, out, [-30, 30], fps=10, size=(160, 280), log=lambda *_: None)
            self.assertEqual((m.video.width, m.video.height), (160, 280))
            self.assertEqual(m.time.frame_count, 85)          # 8.63 s overlap at 10 fps, less 1
            self.assertEqual(m.audio, {"path": "audio.m4a", "codec": "mp4a"})
            errs, _ = validate(out)
            self.assertEqual(errs, [])


class TestAudioManifest(unittest.TestCase):
    def test_round_trip_and_validation(self):
        d = {"format": "4dv", "version": "0.1", "time": {"frame_rate": 10, "frame_count": 2},
             "parameter": {"name": "p"}, "video": {"width": 2, "height": 2},
             "streams": [{"path": "s0", "value": 0}], "audio": {"path": "audio.m4a", "codec": "mp4a"}}
        m = Manifest.from_dict(d)
        self.assertEqual(m.validate(), [])
        self.assertEqual(Manifest.from_json(m.to_json()).audio, d["audio"])
        d["audio"] = {"path": "s0", "codec": "opus"}
        errs = " ".join(Manifest.from_dict(d).validate())
        self.assertIn("audio.codec", errs)
        self.assertIn("differ", errs)


if __name__ == "__main__":
    unittest.main()
