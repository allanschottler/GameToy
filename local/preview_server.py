#!/usr/bin/env python3
"""Serve the GameToy preview without requiring a third-party package."""

from __future__ import annotations

import argparse
import functools
import http.server
import pathlib
import subprocess
import urllib.parse


HOST = "127.0.0.1"
PORT = 8000


class NoCacheHandler(http.server.SimpleHTTPRequestHandler):
    baseline: str | None = None
    baseline_files = {
        "common.glsl", "buf_a.glsl", "buf_b.glsl", "buf_c.glsl", "image.glsl",
    }

    def do_GET(self) -> None:
        path = urllib.parse.urlsplit(self.path).path
        if not path.startswith("/baseline/"):
            super().do_GET()
            return
        name = path.removeprefix("/baseline/")
        if self.baseline is None or name not in self.baseline_files:
            self.send_error(404, "No baseline shader at this path")
            return
        result = subprocess.run(
            ["git", "show", f"{self.baseline}:local/{name}"],
            cwd=pathlib.Path(__file__).resolve().parent.parent,
            capture_output=True,
        )
        if result.returncode != 0:
            self.log_error("Could not read baseline shader: %s", result.stderr.decode())
            self.send_error(500, "Could not read baseline shader")
            return
        self.send_response(200)
        self.send_header("Content-Type", "text/plain; charset=utf-8")
        self.send_header("Content-Length", str(len(result.stdout)))
        self.end_headers()
        self.wfile.write(result.stdout)

    def end_headers(self) -> None:
        self.send_header("Cache-Control", "no-store")
        super().end_headers()


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", help="Git revision served at /baseline/ for regression tests")
    args = parser.parse_args()
    root = pathlib.Path(__file__).resolve().parent
    if args.baseline:
        revision = subprocess.run(
            ["git", "rev-parse", "--verify", "--end-of-options", f"{args.baseline}^{{commit}}"],
            cwd=root.parent, capture_output=True, text=True,
        )
        if revision.returncode != 0:
            parser.error(f"Invalid baseline revision: {revision.stderr.strip()}")
        NoCacheHandler.baseline = revision.stdout.strip()
    handler = functools.partial(NoCacheHandler, directory=root)
    server = http.server.ThreadingHTTPServer((HOST, PORT), handler)
    print(f"GameToy preview: http://{HOST}:{PORT}/")
    print("Press Ctrl+C to stop.")
    server.serve_forever()


if __name__ == "__main__":
    main()
