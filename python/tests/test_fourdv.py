"""Unit tests for the fourdv package: python3 -m unittest discover python/tests"""
import json
import os
import sys
import tempfile
import unittest
import zipfile

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))

from fourdv.container import ALIGN, entry_offsets, write_bundle  # noqa: E402
from fourdv.manifest import Manifest, param_values, MIMETYPE  # noqa: E402
from fourdv.pack import pack  # noqa: E402
from fourdv.probe import probe, subfile_url  # noqa: E402
from fourdv.synth import synth_array  # noqa: E402
from fourdv.validate import validate  # noqa: E402
from fourdv.writer import encode_frames, write_4dv  # noqa: E402

NT, NP = 12, 3


def quiet(*_):
    pass


class TestManifest(unittest.TestCase):
    def sample(self):
        return {
            "format": "4dv", "version": "0.1",
            "time": {"frame_rate": 10, "frame_count": 5},
            "parameter": {"name": "x", "scale": "log"},
            "video": {"width": 64, "height": 32, "codec": "avc1"},
            "streams": [{"path": "streams/000.mp4", "value": 1.0},
                        {"path": "streams/001.mp4", "value": 2.0}],
            "future_key": {"ignored": True},
        }

    def test_round_trip(self):
        m = Manifest.from_dict(self.sample())
        self.assertEqual(m.validate(), [])
        m2 = Manifest.from_json(m.to_json())
        self.assertEqual(m2.to_dict(), m.to_dict())
        self.assertEqual(list(json.loads(m.to_json()))[:2], ["format", "version"])

    def test_rejects_bad_values(self):
        d = self.sample()
        d["streams"][1]["value"] = 1.0
        self.assertIn("strictly increasing", " ".join(Manifest.from_dict(d).validate()))
        d = self.sample()
        d["streams"][0]["value"] = -1.0
        self.assertIn("log scale", " ".join(Manifest.from_dict(d).validate()))

    def test_rejects_unknown_encoding_and_version(self):
        d = self.sample()
        d["streams"][0]["encoding"] = "residual"
        d["version"] = "1.0"
        errs = " ".join(Manifest.from_dict(d).validate())
        self.assertIn("encoding", errs)
        self.assertIn("major version", errs)

    def test_codecs(self):
        """Any sample entry code is allowed (avc1 is the baseline); malformed ones are not."""
        for codec, ok in (("hvc1", True), ("av01", True), ("h.264", False), ("", False)):
            d = self.sample()
            d["video"]["codec"] = codec
            self.assertEqual(Manifest.from_dict(d).validate() == [], ok, codec)

    def test_poster(self):
        d = self.sample()
        d["poster"] = {"frame": 3, "value": 1.5}
        m = Manifest.from_dict(d)
        self.assertEqual(m.validate(), [])
        self.assertEqual(Manifest.from_json(m.to_json()).poster, d["poster"])
        self.assertNotIn("poster", Manifest.from_dict(self.sample()).to_dict())
        d["poster"] = {"frame": 5, "value": 9.0}
        errs = " ".join(Manifest.from_dict(d).validate())
        self.assertIn("poster.frame", errs)
        self.assertIn("poster.value", errs)

    def test_param_values(self):
        self.assertEqual(param_values(0, 10, 3), [0, 5, 10])
        v = param_values(1, 1000, 4, "log")
        for a, b in zip(v, [1, 10, 100, 1000]):
            self.assertAlmostEqual(a, b)


class TestBundle(unittest.TestCase):
    """End-to-end: encode a small synthetic file, then inspect it."""

    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory()
        cls.path = os.path.join(cls.tmp.name, "t.4dv")
        cls.manifest = write_4dv(cls.path, synth_array(NT, NP, 36, 66), [1, 2, 4], 10,
                                 "p", "u", "log", log=quiet)

    @classmethod
    def tearDownClass(cls):
        cls.tmp.cleanup()

    def test_container_layout(self):
        with zipfile.ZipFile(self.path) as zf:
            infos = zf.infolist()
            self.assertEqual([i.filename for i in infos[:2]], ["mimetype", "manifest.json"])
            self.assertEqual(zf.read("mimetype"), MIMETYPE.encode())
            self.assertTrue(all(i.compress_type == zipfile.ZIP_STORED for i in infos))
        with open(self.path, "rb") as f:
            self.assertEqual(f.read(38 + len(MIMETYPE))[30:], b"mimetype" + MIMETYPE.encode())

    def test_alignment(self):
        offsets = entry_offsets(self.path)
        for s in self.manifest.streams:
            self.assertEqual(offsets[s.path][0] % ALIGN, 0)

    def test_streams(self):
        m = self.manifest
        self.assertEqual((m.time.frame_count, m.video.width, m.video.height), (NT, 66, 36))
        off, size, _ = entry_offsets(self.path)[m.streams[1].path]
        p = probe(subfile_url(self.path, off, size))
        self.assertEqual(p["frame_count"], NT)
        self.assertEqual(p["keyframes"], [0, 10])

    def test_validate_ok(self):
        errs, _ = validate(self.path)
        self.assertEqual(errs, [])

    def test_pack_rejects_mismatched_frame_counts(self):
        frames = synth_array(NT, 1, 36, 66)[:, 0]
        a, b = (os.path.join(self.tmp.name, n) for n in ("a.mp4", "b.mp4"))
        encode_frames(frames, a, 10)
        encode_frames(frames[:-2], b, 10)
        with self.assertRaisesRegex(ValueError, "frame_count"):
            pack([a, b], os.path.join(self.tmp.name, "bad.4dv"), [1, 2], "p", log=quiet)

    def test_validate_detects_compressed_entry(self):
        bad = os.path.join(self.tmp.name, "deflated.4dv")
        with zipfile.ZipFile(self.path) as src, zipfile.ZipFile(bad, "w") as dst:
            for zi in src.infolist():
                dst.writestr(zi.filename, src.read(zi), zipfile.ZIP_DEFLATED)
        errs, _ = validate(bad)
        self.assertTrue(any("STORED" in e for e in errs))


class TestAV1(unittest.TestCase):
    def test_av1_bundle(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = os.path.join(tmp, "av1.4dv")
            m = write_4dv(path, synth_array(NT, 2, 36, 66), [1, 2], 10, "p", codec="av1", log=quiet)
            self.assertEqual(m.video.codec, "av01")
            errs, _ = validate(path)
            self.assertEqual(errs, [])


class TestPadding(unittest.TestCase):
    def test_padding_for_all_offsets(self):
        """Alignment padding must work whatever the entry name length."""
        with tempfile.TemporaryDirectory() as tmp:
            src = os.path.join(tmp, "x.bin")
            with open(src, "wb") as f:
                f.write(b"x" * 100)
            for n in range(1, 70, 7):
                m = Manifest.from_dict({
                    "format": "4dv", "version": "0.1",
                    "time": {"frame_rate": 1, "frame_count": 1},
                    "parameter": {"name": "p"}, "video": {"width": 2, "height": 2},
                    "streams": [{"path": "s" * n, "value": 0}]})
                out = os.path.join(tmp, f"{n}.4dv")
                write_bundle(out, m, [src])  # raises if misaligned
                data_off = entry_offsets(out)["s" * n][0]
                self.assertEqual(data_off % ALIGN, 0)
                with open(out, "rb") as f:
                    f.seek(data_off)
                    self.assertEqual(f.read(100), b"x" * 100)


if __name__ == "__main__":
    unittest.main()
