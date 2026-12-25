#!/usr/bin/env python3
"""Serve the GameToy preview without requiring a third-party package."""

from __future__ import annotations

import functools
import http.server
import pathlib


HOST = "127.0.0.1"
PORT = 8000


class NoCacheHandler(http.server.SimpleHTTPRequestHandler):
    def end_headers(self) -> None:
        self.send_header("Cache-Control", "no-store")
        super().end_headers()


def main() -> None:
    root = pathlib.Path(__file__).resolve().parent
    handler = functools.partial(NoCacheHandler, directory=root)
    server = http.server.ThreadingHTTPServer((HOST, PORT), handler)
    print(f"GameToy preview: http://{HOST}:{PORT}/")
    print("Press Ctrl+C to stop.")
    server.serve_forever()


if __name__ == "__main__":
    main()
