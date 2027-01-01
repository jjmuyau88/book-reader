#!/usr/bin/env python3
"""Zero-dependency local Wi-Fi server for running Book Reader on iPhone & iPad Safari."""

import http.server
import mimetypes
import os
import socket
import socketserver
import sys
from pathlib import Path

ROOT_DIR = Path(__file__).resolve().parent.parent
WEB_DIR = ROOT_DIR / "web"
PORT = int(os.environ.get("BOOKREADER_PORT", "8765"))

# Ensure Safari recognizes .mjs ES modules and .webmanifest cleanly.
mimetypes.add_type("application/javascript", ".mjs")
mimetypes.add_type("application/manifest+json", ".webmanifest")


class ReusableTCPServer(socketserver.ThreadingMixIn, socketserver.TCPServer):
    allow_reuse_address = True
    daemon_threads = True


class BookReaderHandler(http.server.SimpleHTTPRequestHandler):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, directory=str(WEB_DIR), **kwargs)

    def end_headers(self):
        # Allow service worker scope and prevent stale caching during local updates.
        self.send_header("Cache-Control", "no-cache")
        self.send_header("Service-Worker-Allowed", "/")
        super().end_headers()

    def log_message(self, format, *args):
        sys.stdout.write(f"[Web App Server] {self.address_string()} - {format % args}\n")
        sys.stdout.flush()


def detect_lan_ip() -> str:
    try:
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
            s.connect(("8.8.8.8", 80))
            return s.getsockname()[0]
    except Exception:
        return "127.0.0.1"


def main():
    if not WEB_DIR.is_dir():
        print(f"Error: web directory not found at {WEB_DIR}", file=sys.stderr)
        sys.exit(1)

    lan_ip = detect_lan_ip()
    url = f"http://{lan_ip}:{PORT}"

    print("=" * 62)
    print("  Book Reader — iPhone & iPad Web App Server (No Xcode Needed)")
    print("=" * 62)
    print("  Open in Safari on your iPhone or iPad (same Wi-Fi):")
    print(f"    {url}")
    print(f"  Or test locally on this Mac (Service Worker enabled):")
    print(f"    http://localhost:{PORT}")
    print("")
    print("  Add to Home Screen:")
    print("    1. Open the link above in Safari on iPhone or iPad")
    print("    2. Tap Share (bottom bar on iPhone, top bar on iPad)")
    print("    3. Tap Add to Home Screen -> Add")
    print("")
    print("  Want 100% offline use away from home Wi-Fi (no Mac needed)?")
    print("    Run ./scripts/build_pwa.sh (or double-click 'Build Standalone Web App.command')")
    print("    and drop build/BookReader-PWA onto Netlify Drop, Cloudflare Pages,")
    print("    or GitHub Pages for a free permanent HTTPS link.")
    print("=" * 62)
    sys.stdout.flush()

    with ReusableTCPServer(("0.0.0.0", PORT), BookReaderHandler) as httpd:
        try:
            httpd.serve_forever()
        except KeyboardInterrupt:
            print("\nStopping Book Reader web app server.")


if __name__ == "__main__":
    main()
