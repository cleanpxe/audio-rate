#!/usr/bin/env python3
"""Serve only the dashboard on this computer. No upload endpoint or folder listing."""
import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlsplit

HTML = Path(__file__).resolve().parent / 'AudioRate-demo.html'


class DashboardHandler(BaseHTTPRequestHandler):
    def do_GET(self):
        self.serve(head=False)

    def do_HEAD(self):
        self.serve(head=True)

    def serve(self, head):
        port = self.server.server_address[1]
        if self.headers.get('Host') not in {f'127.0.0.1:{port}', f'localhost:{port}'}:
            self.send_error(403)
            return
        if urlsplit(self.path).path not in ('/', '/AudioRate-demo.html'):
            self.send_error(404)
            return
        content = HTML.read_bytes()
        self.send_response(200)
        self.send_header('Content-Type', 'text/html; charset=utf-8')
        self.send_header('Content-Length', str(len(content)))
        self.send_header('Cache-Control', 'no-store')
        self.send_header('X-Content-Type-Options', 'nosniff')
        self.send_header('Referrer-Policy', 'no-referrer')
        self.end_headers()
        if not head:
            self.wfile.write(content)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--port', type=int, default=8765)
    args = parser.parse_args()
    if not 1 <= args.port <= 65535:
        parser.error('Choose a port from 1 to 65535.')
    if not HTML.is_file():
        parser.error('AudioRate-demo.html is missing; run python3 build.py first.')
    try:
        with ThreadingHTTPServer(('127.0.0.1', args.port), DashboardHandler) as server:
            print(f'Open http://127.0.0.1:{args.port} in desktop Chrome or Edge.', flush=True)
            print('Keep this terminal open. Press Ctrl+C to stop. No recordings are served or uploaded.', flush=True)
            server.serve_forever()
    except KeyboardInterrupt:
        pass
    except OSError as error:
        parser.exit(1, str(error) + '\nTry --port 8766 if the port is already in use.\n')


if __name__ == '__main__':
    main()
