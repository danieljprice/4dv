"""Development server for the web player, with HTTP Range support.

Serves the repository root so that both web/ and examples/ are reachable.
Test pages opened in any browser POST their results to /report, which are
saved under REPORT_DIR (printed at start-up). The handler lives in
python/fourdv/serve.py (standard library only, no install needed):

    python3 web/serve.py            # http://localhost:8000/web/?src=/examples/synth.4dv
"""
import os
import sys

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
sys.path.insert(0, os.path.join(ROOT, "python"))

from fourdv.serve import REPORT_DIR, make_server  # noqa: E402

if __name__ == "__main__":
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 8000
    os.chdir(ROOT)
    print(f"serving {os.getcwd()} at http://localhost:{port}/web/ (reports in {REPORT_DIR})", flush=True)
    make_server(port).serve_forever()
