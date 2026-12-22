#!/usr/bin/env python3
"""serve_web.py
Serve web/ on localhost for local testing of the map.

Why not `python3 -m http.server`: PMTiles files are read with HTTP Range
requests (a few KB at a time), and the standard server ignores Range and
sends the whole file with status 200, so the browser library stops with
"Server returned no content-length header or content-length exceeding
request". This is the same server plus Range support (status 206).

Usage (run from the repo root):
    python3 scripts/serve_web.py [port]        # default port 8000
Then open http://localhost:8000/

Local testing only: it binds to 127.0.0.1 and sends no-cache headers.
"""
import functools
import io
import os
import re
import sys
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer

WEB_DIR = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "web")


class RangeHandler(SimpleHTTPRequestHandler):
    def end_headers(self):
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("Cache-Control", "no-cache")
        super().end_headers()

    def send_head(self):
        header = self.headers.get("Range")
        path = self.translate_path(self.path)
        if not header or not os.path.isfile(path):
            return super().send_head()
        match = re.fullmatch(r"bytes=(\d*)-(\d*)", header.strip())
        size = os.path.getsize(path)
        if not match or (match.group(1) == "" and match.group(2) == ""):
            self.send_error(416, "Bad Range header")
            return None
        first, last = match.groups()
        if first == "":                      # suffix range: the last N bytes
            start, end = max(0, size - int(last)), size - 1
        else:
            start = int(first)
            end = int(last) if last else size - 1
        end = min(end, size - 1)
        if start > end or start >= size:
            self.send_response(416)
            self.send_header("Content-Range", f"bytes */{size}")
            self.end_headers()
            return None
        with open(path, "rb") as f:
            f.seek(start)
            data = f.read(end - start + 1)
        self.send_response(206)
        self.send_header("Content-Type", self.guess_type(path))
        self.send_header("Content-Range", f"bytes {start}-{end}/{size}")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        return io.BytesIO(data)


def main():
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 8000
    handler = functools.partial(RangeHandler, directory=WEB_DIR)
    with ThreadingHTTPServer(("127.0.0.1", port), handler) as server:
        print(f"Serving {os.path.normpath(WEB_DIR)} at http://localhost:{port}/  (Ctrl-C to stop)")
        server.serve_forever()


if __name__ == "__main__":
    main()
