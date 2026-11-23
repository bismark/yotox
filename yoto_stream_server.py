#!/usr/bin/env python3

from __future__ import annotations

import argparse
import os
import subprocess
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Serve a looping AAC stream that supports both HEAD and GET."
    )
    parser.add_argument("--host", default="0.0.0.0")
    parser.add_argument("--port", type=int, default=8765)
    parser.add_argument("--path", default="/tmp/yoto_loop.aac")
    parser.add_argument(
        "--producer-cmd",
        default=None,
        help="Shell command that writes AAC/ADTS bytes to stdout (used for live streaming).",
    )
    parser.add_argument("--route", default="/stream.aac")
    parser.add_argument("--chunk-size", type=int, default=1024)
    parser.add_argument("--bytes-per-sec", type=int, default=12_000)
    return parser.parse_args()


def build_handler(
    stream_path: str,
    route: str,
    chunk_size: int,
    bytes_per_sec: int,
    producer_cmd: str | None,
) -> type[BaseHTTPRequestHandler]:
    class StreamHandler(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def _is_route_match(self) -> bool:
            return self.path.split("?", 1)[0] == route

        def _send_ok_headers(self) -> None:
            self.send_response(200)
            self.send_header("Content-Type", "audio/aac")
            self.send_header("Cache-Control", "no-store")
            self.send_header("Connection", "close")
            self.end_headers()

        def do_HEAD(self) -> None:
            if not self._is_route_match():
                self.send_error(404)
                return
            self._send_ok_headers()

        def do_GET(self) -> None:
            if not self._is_route_match():
                self.send_error(404)
                return

            if producer_cmd:
                self._stream_from_producer()
                return

            self._send_ok_headers()

            try:
                while True:
                    with open(stream_path, "rb") as fh:
                        while True:
                            chunk = fh.read(chunk_size)
                            if not chunk:
                                break
                            self.wfile.write(chunk)
                            time.sleep(len(chunk) / bytes_per_sec)
            except (BrokenPipeError, ConnectionResetError):
                pass

        def _stream_from_producer(self) -> None:
            process = subprocess.Popen(
                producer_cmd,
                executable="/bin/zsh",
                shell=True,
                stdout=subprocess.PIPE,
                stderr=None,
            )

            if process.stdout is None:
                self.send_error(500, "Producer did not expose stdout")
                return

            self._send_ok_headers()

            try:
                while True:
                    chunk = process.stdout.read(chunk_size)
                    if not chunk:
                        break
                    self.wfile.write(chunk)
            except (BrokenPipeError, ConnectionResetError):
                pass
            finally:
                if process.poll() is None:
                    process.terminate()
                    try:
                        process.wait(timeout=1)
                    except subprocess.TimeoutExpired:
                        process.kill()
                        process.wait(timeout=1)

        def log_message(self, fmt: str, *args: object) -> None:
            print(f"{self.client_address[0]} - {fmt % args}")

    return StreamHandler


def main() -> int:
    args = parse_args()

    if not args.route.startswith("/"):
        print("--route must start with '/'", file=sys.stderr)
        return 2

    if args.chunk_size <= 0:
        print("--chunk-size must be > 0", file=sys.stderr)
        return 2

    if args.bytes_per_sec <= 0:
        print("--bytes-per-sec must be > 0", file=sys.stderr)
        return 2

    if args.producer_cmd is None and not os.path.isfile(args.path):
        print(
            f"Stream source file not found: {args.path}\n"
            "Create it first, for example:\n"
            "  ffmpeg -y -hide_banner -loglevel error -i audio.wav "
            "-c:a aac -b:a 96k -f adts /tmp/yoto_loop.aac",
            file=sys.stderr,
        )
        return 1

    handler = build_handler(
        stream_path=args.path,
        route=args.route,
        chunk_size=args.chunk_size,
        bytes_per_sec=args.bytes_per_sec,
        producer_cmd=args.producer_cmd,
    )

    print(f"Serving on http://{args.host}:{args.port}{args.route}")
    if args.producer_cmd:
        print(f"Live producer command: {args.producer_cmd}")
    else:
        print(f"Source: {args.path}")

    try:
        ThreadingHTTPServer((args.host, args.port), handler).serve_forever()
    except KeyboardInterrupt:
        print("\nStopped.")
        return 0


if __name__ == "__main__":
    raise SystemExit(main())
