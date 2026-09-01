#!/usr/bin/env python3
"""Dependency-free TLS 1.3 + RFC 6455 smoke probe for the Ignite testee."""

from __future__ import annotations

import base64
import hashlib
import os
import socket
import ssl
import struct


HOST = os.environ.get("IGNITE_WSS_PROBE_HOST", "localhost")
PORT = int(os.environ.get("IGNITE_WSS_PORT", "19484"))
CERT = os.environ["IGNITE_WSS_CERT"]
PATH = "/autobahn"
ALPN_MODE = os.environ.get("IGNITE_WSS_PROBE_ALPN", "http/1.1").strip().lower()
KEY = base64.b64encode(bytes(range(16))).decode("ascii")
GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"


def recv_exact(sock: ssl.SSLSocket, size: int) -> bytes:
    data = bytearray()
    while len(data) < size:
        chunk = sock.recv(size - len(data))
        if not chunk:
            raise RuntimeError(f"socket closed after {len(data)}/{size} bytes")
        data.extend(chunk)
    return bytes(data)


def read_http_head(sock: ssl.SSLSocket) -> bytes:
    data = bytearray()
    while b"\r\n\r\n" not in data:
        data.extend(sock.recv(4096))
        if len(data) > 65536:
            raise RuntimeError("HTTP upgrade response head exceeds 64 KiB")
    return bytes(data)


def masked_frame(opcode: int, payload: bytes) -> bytes:
    mask = b"\x11\x22\x33\x44"
    length = len(payload)
    if length < 126:
        head = bytes((0x80 | opcode, 0x80 | length))
    elif length <= 65535:
        head = bytes((0x80 | opcode, 0xFE)) + struct.pack("!H", length)
    else:
        head = bytes((0x80 | opcode, 0xFF)) + struct.pack("!Q", length)
    encoded = bytes(value ^ mask[index % 4] for index, value in enumerate(payload))
    return head + mask + encoded


def read_frame(sock: ssl.SSLSocket) -> tuple[int, bytes]:
    first, second = recv_exact(sock, 2)
    if first & 0x70:
        raise RuntimeError("server set an unnegotiated RSV bit")
    if second & 0x80:
        raise RuntimeError("server frame must not be masked")
    length = second & 0x7F
    if length == 126:
        length = struct.unpack("!H", recv_exact(sock, 2))[0]
    elif length == 127:
        length = struct.unpack("!Q", recv_exact(sock, 8))[0]
    return first & 0x0F, recv_exact(sock, length)


def main() -> None:
    context = ssl.create_default_context(cafile=CERT)
    context.minimum_version = ssl.TLSVersion.TLSv1_3
    context.maximum_version = ssl.TLSVersion.TLSv1_3
    if ALPN_MODE == "http/1.1":
        context.set_alpn_protocols(["http/1.1"])
    elif ALPN_MODE != "none":
        raise RuntimeError(
            "IGNITE_WSS_PROBE_ALPN must be 'http/1.1' or 'none'"
        )
    with socket.create_connection((HOST, PORT), timeout=5) as raw:
        with context.wrap_socket(raw, server_hostname="localhost") as sock:
            sock.settimeout(5)
            selected_alpn = sock.selected_alpn_protocol()
            if ALPN_MODE == "http/1.1" and selected_alpn != "http/1.1":
                raise RuntimeError(f"ALPN mismatch: selected={selected_alpn!r}")
            if ALPN_MODE == "none" and selected_alpn is not None:
                raise RuntimeError(f"expected no ALPN: selected={selected_alpn!r}")
            request = (
                f"GET {PATH} HTTP/1.1\r\n"
                f"Host: localhost:{PORT}\r\n"
                "Upgrade: websocket\r\n"
                "Connection: Upgrade\r\n"
                "Sec-WebSocket-Version: 13\r\n"
                f"Sec-WebSocket-Key: {KEY}\r\n\r\n"
            ).encode("ascii")
            sock.sendall(request)
            head = read_http_head(sock)
            expected_accept = base64.b64encode(
                hashlib.sha1((KEY + GUID).encode("ascii")).digest()
            )
            if b"HTTP/1.1 101 Switching Protocols\r\n" not in head:
                raise RuntimeError(f"upgrade failed: {head!r}")
            if b"Sec-WebSocket-Accept: " + expected_accept + b"\r\n" not in head:
                raise RuntimeError("Sec-WebSocket-Accept mismatch")

            sock.sendall(masked_frame(0x9, b"probe-ping"))
            opcode, payload = read_frame(sock)
            if (opcode, payload) != (0xA, b"probe-ping"):
                raise RuntimeError(f"pong mismatch: opcode={opcode} payload={payload!r}")

            sock.sendall(masked_frame(0x1, "仓颉-WSS".encode("utf-8")))
            opcode, payload = read_frame(sock)
            if (opcode, payload) != (0x1, "仓颉-WSS".encode("utf-8")):
                raise RuntimeError(f"text echo mismatch: opcode={opcode} payload={payload!r}")

            binary = bytes(range(32))
            sock.sendall(masked_frame(0x2, binary))
            opcode, payload = read_frame(sock)
            if (opcode, payload) != (0x2, binary):
                raise RuntimeError(f"binary echo mismatch: opcode={opcode}")

            sock.sendall(masked_frame(0x8, struct.pack("!H", 1000)))
            opcode, payload = read_frame(sock)
            if opcode != 0x8 or payload[:2] != struct.pack("!H", 1000):
                raise RuntimeError(f"close mismatch: opcode={opcode} payload={payload!r}")
            print(
                f"tls=TLSv1.3;alpn={selected_alpn or 'none'};upgrade=101;ping=pong;"
                "text=echo;binary=echo;close=1000;result=accepted"
            )


if __name__ == "__main__":
    main()
