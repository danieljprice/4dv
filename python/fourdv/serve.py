"""HTTP serving for the web player, with Range support (standard library only).

Python's built-in http.server ignores Range headers; the player then still
works but downloads whole files. RangeHandler adds single byte ranges, turns
off caching (a development server should always serve fresh files) and saves
test reports POSTed to /report under REPORT_DIR.

present() serves the web player at /web/ plus any .4dv files from anywhere on
disk at /files/<basename>, for opening movies full screen during a talk.
"""
import http.server
import json
import os
import re
import tempfile
import urllib.parse
import webbrowser

REPORT_DIR = os.path.join(tempfile.gettempdir(), "fourdv-reports")
# The web player, located from the package: python/fourdv/ and web/ are siblings two levels up
WEB_DIR = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "web"))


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


RangeHandler.extensions_map[".4dv"] = "application/x-4dv"
RangeHandler.extensions_map[".js"] = "text/javascript"


def make_server(port, handler=RangeHandler):
    """A threaded HTTP server on all interfaces (port 0 picks a free one)."""
    # Browsers open many connections at once when loading a module graph; the
    # default listen backlog of 5 can drop some of them and stall the page.
    http.server.ThreadingHTTPServer.request_queue_size = 64
    return http.server.ThreadingHTTPServer(("", port), handler)


def file_map(paths):
    """{basename: absolute path} for the files to serve; basenames must be unique."""
    files = {}
    for p in paths:
        name = os.path.basename(p)
        if name in files:
            raise ValueError(f"two files are named {name}: {files[name]} and {p}")
        if not os.path.isfile(p):
            raise FileNotFoundError(p)
        files[name] = os.path.abspath(p)
    return files


def present_url(name, port, host="localhost"):
    """Player link that opens /files/<name> in presentation mode."""
    return f"http://{host}:{port}/web/?present=1&src=/files/{urllib.parse.quote(name)}"


def present_handler(files, web_dir=WEB_DIR):
    """RangeHandler subclass serving web_dir at /web/ and files ({name: path}) at /files/<name>."""
    class PresentHandler(RangeHandler):
        def __init__(self, *args, **kwargs):
            super().__init__(*args, directory=web_dir, **kwargs)

        def translate_path(self, path):
            route = urllib.parse.unquote(urllib.parse.urlsplit(path).path)
            if route.startswith("/files/"):
                return files.get(route[len("/files/"):], "")
            if route == "/web" or route.startswith("/web/"):
                return super().translate_path(path[len("/web"):])   # /web/x is web_dir/x
            return ""   # nothing else is served (404)

        def log_message(self, *args):
            pass   # keep the terminal for the links

    return PresentHandler


def present(paths, port=8000, open_browser=False):
    """Serve the player and the given .4dv files until Ctrl-C, printing one link per file."""
    files = file_map(paths)
    server = make_server(port, present_handler(files))
    port = server.server_address[1]
    urls = [present_url(name, port) for name in files]
    print("Paste a link into a slide (press F in the player for full screen; Ctrl-C to stop):")
    for url in urls:
        print(f"  {url}", flush=True)
        if open_browser:
            webbrowser.open(url)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()
