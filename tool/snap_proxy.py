#!/usr/bin/env python3
"""Tiny HTTP/HTTPS CONNECT proxy for Snapcraft's LXD build container.

Used only when the host's LXD bridge NAT/forwarding is broken (containers
have no internet, so snapcraft fails at "Installing build-snaps"). The host
itself still has internet, and containers can reach the bridge gateway
(10.175.35.1 by default). This proxy listens there and forwards traffic out
through the host's normal network.

Usage: snap_proxy.py [listen-ip] [port]
"""

import socket
import socketserver
import sys
import threading
import time
from urllib.parse import urlsplit

LISTEN_IP = sys.argv[1] if len(sys.argv) > 1 else "10.175.35.1"
LISTEN_PORT = int(sys.argv[2]) if len(sys.argv) > 2 else 3128

_log_lock = threading.Lock()


def log(message: str) -> None:
    with _log_lock:
        print(f"{time.strftime('%H:%M:%S')} {message}", flush=True)


def pump(src: socket.socket, dst: socket.socket) -> None:
    try:
        while True:
            data = src.recv(65536)
            if not data:
                break
            dst.sendall(data)
    except OSError:
        pass
    finally:
        try:
            dst.shutdown(socket.SHUT_WR)
        except OSError:
            pass


class Handler(socketserver.BaseRequestHandler):
    def handle(self) -> None:
        peer = self.client_address[0]
        self.request.settimeout(60)
        try:
            buf = b""
            while b"\r\n\r\n" not in buf:
                chunk = self.request.recv(8192)
                if not chunk:
                    return
                buf += chunk
                if len(buf) > 65536:
                    return
            head, rest = buf.split(b"\r\n\r\n", 1)
            lines = head.split(b"\r\n")
            method, target, version = lines[0].decode(errors="replace").split(" ", 2)
        except Exception as exc:  # noqa: BLE001
            log(f"bad request from {peer}: {exc}")
            return

        if method.upper() == "CONNECT":
            host, _, port_s = target.rpartition(":")
            port = int(port_s or "443")
            try:
                upstream = socket.create_connection((host, port), timeout=20)
            except Exception as exc:  # noqa: BLE001
                log(f"CONNECT {target} failed: {exc}")
                self.request.sendall(
                    b"HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\n\r\n"
                )
                return
            log(f"CONNECT {target} from {peer}")
            self.request.sendall(b"HTTP/1.1 200 Connection Established\r\n\r\n")
            if rest:
                upstream.sendall(rest)
            relay = threading.Thread(
                target=pump, args=(upstream, self.request), daemon=True
            )
            relay.start()
            pump(self.request, upstream)
            relay.join(timeout=2)
            upstream.close()
            return

        # Plain HTTP proxy request with an absolute URI.
        try:
            parsed = urlsplit(target)
            host = parsed.hostname
            port = parsed.port or 80
            path = parsed.path or "/"
            if parsed.query:
                path += "?" + parsed.query
            upstream = socket.create_connection((host, port), timeout=20)
        except Exception as exc:  # noqa: BLE001
            log(f"HTTP {target} failed: {exc}")
            self.request.sendall(b"HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\n\r\n")
            return
        log(f"{method} {target} from {peer}")
        request = f"{method} {path} {version}\r\n".encode()
        request += b"\r\n".join(lines[1:]) + b"\r\nConnection: close\r\n\r\n" + rest
        upstream.sendall(request)
        pump(upstream, self.request)
        upstream.close()


class Server(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True


if __name__ == "__main__":
    log(f"listening on {LISTEN_IP}:{LISTEN_PORT}")
    with Server((LISTEN_IP, LISTEN_PORT), Handler) as server:
        server.serve_forever()
