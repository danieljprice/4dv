"""Tests for `fourdv present` (serving files to the web player) and `fourdv poster`."""
import os
import sys
import tempfile
import threading
import unittest
import urllib.error
import urllib.request

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))

from fourdv.container import read_bundle  # noqa: E402
from fourdv.poster import nearest_stream, poster  # noqa: E402
from fourdv.serve import WEB_DIR, file_map, make_server, present_handler, present_url  # noqa: E402

EXAMPLE = os.path.join(os.path.dirname(__file__), "..", "..", "examples", "synth.4dv")


def synth_file(tmp):
    """examples/synth.4dv, or a freshly generated test pattern if it is missing."""
    if os.path.exists(EXAMPLE):
        return EXAMPLE
    from fourdv.manifest import param_values
    from fourdv.synth import synth_array
    from fourdv.writer import write_4dv
    path = os.path.join(tmp, "synth.4dv")
    write_4dv(path, synth_array(60, 5), param_values(1.0, 100.0, 5, "log"), 10, "synthetic", "arb", "log")
    return path


class TestPresent(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.file = synth_file(self.tmp.name)

    def tearDown(self):
        self.tmp.cleanup()

    def test_urls_and_file_map(self):
        self.assertTrue(os.path.isfile(os.path.join(WEB_DIR, "index.html")))
        self.assertEqual(present_url("my talk.4dv", 8000),
                         "http://localhost:8000/web/?present=1&src=/files/my%20talk.4dv")
        self.assertEqual(file_map([self.file]), {"synth.4dv": os.path.abspath(self.file)})
        with self.assertRaises(ValueError):
            file_map([self.file, self.file])
        with self.assertRaises(FileNotFoundError):
            file_map([os.path.join(self.tmp.name, "missing.4dv")])

    def test_serves_player_and_files_with_ranges(self):
        server = make_server(0, present_handler(file_map([self.file])))
        threading.Thread(target=server.serve_forever, daemon=True).start()
        base = f"http://localhost:{server.server_address[1]}"
        get = lambda path, **headers: urllib.request.urlopen(  # noqa: E731
            urllib.request.Request(base + path, headers=headers))
        try:
            with get("/web/?present=1&src=/files/synth.4dv") as r:
                self.assertIn(b"4DV Player", r.read())
            with get("/web/lib/options.js") as r:
                self.assertEqual(r.headers["Content-Type"], "text/javascript")
            with get("/files/synth.4dv", Range="bytes=30-37") as r:
                self.assertEqual(r.status, 206)
                self.assertEqual(r.read(), b"mimetype")
            for path in ("/files/other.4dv", "/examples/synth.4dv", "/web/../README.md"):
                with self.assertRaises(urllib.error.HTTPError, msg=path) as cm:
                    get(path)
                self.assertEqual(cm.exception.code, 404, path)
        finally:
            server.shutdown()
            server.server_close()

    def test_poster(self):
        m, _ = read_bundle(self.file)
        self.assertEqual(nearest_stream(m), 2)
        self.assertEqual(nearest_stream(m, 4.0), 1)     # log axis: 4 is nearer 3.16 than 10
        self.assertEqual(nearest_stream(m, -1.0), 0)
        from PIL import Image
        out = os.path.join(self.tmp.name, "poster.png")
        self.assertEqual(poster(self.file, out, 10, 3.0), (10.0, 30))
        img = Image.open(out).convert("RGB")
        self.assertEqual(img.size, (640, 360))
        near = lambda got, want: all(abs(g - w) <= 10 for g, w in zip(got, want))  # noqa: E731
        self.assertTrue(near(img.getpixel((600, 300)), (56, 140, 89)))   # stream 2 background
        bar = 30 * 624 // 59                                             # frame 30's time bar
        self.assertTrue(near(img.getpixel((bar + 4, 300)), (255, 255, 255)))
        self.assertTrue(near(img.getpixel((bar - 4, 300)), (56, 140, 89)))


if __name__ == "__main__":
    unittest.main()
