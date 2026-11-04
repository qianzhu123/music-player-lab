#!/usr/bin/env python3
"""Tiny static file server for app self-updates.

Serves dist/apk/ on http://<LAN_IP>:45330/. The app fetches
/version.json at startup and downloads the APK it points to.

Usage: python updater_server.py [port]
Install as an auto-start scheduled task (see docs or run once manually).
"""
import http.server
import socket
import sys
from pathlib import Path

ROOT = Path(__file__).parent.parent / "dist" / "apk"
PORT = int(sys.argv[1]) if len(sys.argv) > 1 else 45330


def lan_ip() -> str:
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        s.connect(("8.8.8.8", 80))
        return s.getsockname()[0]
    except Exception:
        return "127.0.0.1"
    finally:
        s.close()


class Handler(http.server.SimpleHTTPRequestHandler):
    def __init__(self, *a, **kw):
        super().__init__(*a, directory=str(ROOT), **kw)

    def log_message(self, fmt, *args):  # quiet
        pass


if __name__ == "__main__":
    print(f"serving {ROOT} at http://{lan_ip()}:{PORT}/")
    http.server.ThreadingHTTPServer(("0.0.0.0", PORT), Handler).serve_forever()
