"""Development server for the web player, with HTTP Range support.

Python's built-in http.server ignores Range headers; the player then still
works but downloads whole files. Serves the repository root so that both
web/ and examples/ are reachable. Test pages opened in any browser POST their
results to /report, which are saved under REPORT_DIR (printed at start-up):

    python3 web/serve.py            # http://localhost:8000/web/?src=/examples/synth.4dv
"""
import http.server
import json
import os
import re
import sys
import tempfile

REPORT_DIR = os.path.join(tempfile.gettempdir(), "fourdv-reports")


class RangeHandler(http.server.SimpleHTTPRequestHandler):
    def send_head(self):
        match = re.fullmatch(r"bytes=(\d*)-(\d*)", self.headers.get("Range", ""))
        path = self.translate_path(self.path)
        if not match or not os.path.isfile(path):
            return super().send_head()
        size = os.path.getsize(path)
        first, last = match.groups()
        if first:
            start, end = int(first), min(int(last) if last else size - 1, size - 1)
        else:   # suffix range: the last N bytes
            start, end = max(size - int(last), 0), size - 1
        if start > end:
            self.send_error(416, "Range not satisfiable")
            return None
        f = open(path, "rb")
        f.seek(start)
        self.send_response(206)
        self.send_header("Content-Type", self.guess_type(path))
        self.send_header("Content-Range", f"bytes {start}-{end}/{size}")
        self.send_header("Content-Length", str(end - start + 1))
        self.send_header("Accept-Ranges", "bytes")
        self.end_headers()
        self.range_left = end - start + 1
        return f

    def end_headers(self):
        # development server: always fetch fresh files (edited modules, regenerated data)
        self.send_header("Cache-Control", "no-store")
        super().end_headers()

    def do_POST(self):
        """Save a test report: POST /report?name=NAME with a JSON body."""
        match = re.fullmatch(r"/report\?name=([\w.-]+)", self.path)
        if not match:
            self.send_error(404)
            return
        body = self.rfile.read(int(self.headers.get("Content-Length", 0)))
        os.makedirs(REPORT_DIR, exist_ok=True)
        dst = os.path.join(REPORT_DIR, match.group(1) + ".json")
        with open(dst, "w") as f:
            json.dump(json.loads(body), f, indent=1)
        print(f"report saved to {dst}", flush=True)
        self.send_response(204)
        self.end_headers()

    def copyfile(self, source, outputfile):
        left = getattr(self, "range_left", None)
        if left is None:
            return super().copyfile(source, outputfile)
        while left > 0:
            chunk = source.read(min(left, 1 << 16))
            if not chunk:
                break
            outputfile.write(chunk)
            left -= len(chunk)


if __name__ == "__main__":
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 8000
    os.chdir(os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
    RangeHandler.extensions_map[".4dv"] = "application/x-4dv"
    RangeHandler.extensions_map[".js"] = "text/javascript"
    print(f"serving {os.getcwd()} at http://localhost:{port}/web/ (reports in {REPORT_DIR})", flush=True)
    # Browsers open many connections at once when loading a module graph; the
    # default listen backlog of 5 can drop some of them and stall the page.
    http.server.ThreadingHTTPServer.request_queue_size = 64
    http.server.ThreadingHTTPServer(("", port), RangeHandler).serve_forever()
