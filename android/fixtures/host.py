"""Loopback-only mobile fixture. Requests are recorded; no actions are executed."""

import argparse
import base64
import hashlib
import json
import select
import secrets
import socket
import ssl
import struct
import threading
import time
from datetime import datetime, timedelta, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path


def iso(value):
    return value.isoformat().replace("+00:00", "Z")


parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--cert", required=True)
parser.add_argument("--key", required=True)
parser.add_argument("--port", type=int, default=18443)
parser.add_argument("--record", type=Path)
parser.add_argument("--window-seconds", type=int, default=5 * 60 * 60)
args = parser.parse_args()
if not 1 <= args.window_seconds <= 5 * 60 * 60:
    parser.error("window-seconds must be between 1 and 18000")
commands = []
commands_lock = threading.Lock()
pairings = {}
pairings_lock = threading.Lock()


def record(data):
    with commands_lock:
        commands.append(data)
        if args.record:
            args.record.write_text(json.dumps(commands, indent=2))


now = datetime.now(timezone.utc)
network = {
    "hostname": "macRC Fixture Mac",
    "interfaces": [{
        "name": "fixture", "ip": "10.0.2.2", "mac": "02:00:00:00:00:00",
        "broadcast": "10.0.2.255",
    }],
}
processes = [
    {"pid": 100 + i, "name": name, "cpu_percent": cpu, "memory_mb": mem, "user": "fixture"}
    for i, (name, cpu, mem) in enumerate([
        ("Fixture Editor", 14.5, 420), ("Fixture Browser", 8, 780), ("Fixture Daemon", 1, 24),
    ])
]
quotas = [
    {
        "provider": "codex", "available": True, "source": "UI fixture only",
        "updated_at": iso(now), "estimated": False, "triggering": False,
        "five_hour": {"used_percent": 25, "remaining_percent": 75, "resets_at": iso(now + timedelta(hours=2))},
        "weekly": {"used_percent": 40, "remaining_percent": 60, "resets_at": iso(now + timedelta(days=5))},
    },
    {
        "provider": "antigravity", "available": False, "source": "UI fixture only",
        "error": "Provider quota unavailable (fixture)", "updated_at": iso(now),
        "five_hour": None, "weekly": None, "estimated": False, "triggering": False,
    },
]
state = {
    "system": {
        "network": network, "battery_percent": 82, "charging": "Charging",
        "thermal": "nominal", "cpu_percent": 19, "memory_used_gb": 8.5,
        "memory_total_gb": 32, "uptime_seconds": 12345, "top_processes": processes,
        "top_memory_processes": sorted(processes, key=lambda p: -p["memory_mb"]),
    },
    "hardware": {
        "status": "ready", "volume": .45, "muted": False, "brightness": .7,
        "input_devices": [{"id": "1", "name": "Fixture microphone"}],
        "output_devices": [{"id": "2", "name": "Fixture speakers"}],
        "input_device": "1", "output_device": "2",
        "media": {"title": "Fixture title", "artist": "Fixture artist", "playing": False},
        "accessibility": True, "unlock_available": False,
    },
    "quotas": quotas,
}


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def reply(self, data, code=200):
        body = json.dumps(data).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def authorized(self):
        return self.headers.get("Authorization") == "Bearer " + "b" * 64

    def do_POST(self):
        length = int(self.headers.get("Content-Length", "0"))
        if length < 0 or length > 65536:
            self.close_connection = True
            return self.reply({"error": "Body too large"}, 413)
        body = self.rfile.read(length)
        if self.path == "/api/v1/pair":
            commitment = json.loads(body).get("commitment")
            if not commitment:
                return self.reply({"id": "a" * 64, "code": "123456", "status": "pending"}, 202)
            pair_id = secrets.token_hex(32)
            with pairings_lock:
                pairings[pair_id] = commitment
            return self.reply({"id": pair_id, "status": "committed"}, 202)
        if self.path.startswith("/api/v1/pair/") and self.path.endswith("/verify"):
            pair_id = self.path.split("/")[-2]
            nonce = json.loads(body).get("nonce", "")
            with pairings_lock:
                valid = pairings.get(pair_id) == hashlib.sha256(nonce.encode()).hexdigest()
                if valid:
                    pairings[pair_id] = True
            return self.reply({"status": "pending"} if valid else {"error": "Invalid proof"},
                              202 if valid else 403)
        if not self.authorized():
            return self.reply({"error": "Fixture credential required"}, 401)
        if self.path == "/api/v1/command":
            record(json.loads(body))
            return self.reply({"ok": True})  # No forwarding or execution exists.
        if self.path in ("/api/v1/quotas/codex/start", "/api/v1/quotas/antigravity/start"):
            provider = self.path.split("/")[-2]
            record({"fixture_trigger": provider})
            trigger_time = datetime.now(timezone.utc)
            next(q for q in quotas if q["provider"] == provider).update(
                started_at=iso(trigger_time), expires_at=iso(trigger_time + timedelta(seconds=args.window_seconds)),
                estimated=True, triggering=False,
            )
            return self.reply({"status": "starting"}, 202)
        self.reply({"error": "Fixture does not execute actions"}, 503)

    def do_GET(self):
        if self.path == "/fixture/commands":
            with commands_lock:
                snapshot = list(commands)
            return self.reply(snapshot)
        if self.path.startswith("/api/v1/pair/"):
            pair_id = self.path.rsplit("/", 1)[-1]
            with pairings_lock:
                approved = pair_id == "a" * 64 or pairings.get(pair_id) is True
                if approved:
                    pairings.pop(pair_id, None)
            if approved:
                return self.reply({"token": "b" * 64, "device_id": "fixture-device", "network": network})
            return self.reply({"status": "pending"}, 202)
        if not self.authorized():
            return self.reply({"error": "Fixture credential required"}, 401)
        if self.path == "/api/v1/state":
            return self.reply(state)
        if self.path.startswith("/api/v1/processes"):
            return self.reply(processes)
        if self.path == "/api/v1/quotas":
            return self.reply(quotas)
        if self.path == "/api/v1/ws":
            return self.ws()
        self.reply({"error": "Not found"}, 404)

    def ws(self):
        key = self.headers["Sec-WebSocket-Key"] + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
        accept = base64.b64encode(hashlib.sha1(key.encode()).digest()).decode()
        self.send_response(101)
        self.send_header("Upgrade", "websocket")
        self.send_header("Connection", "Upgrade")
        self.send_header("Sec-WebSocket-Accept", accept)
        self.end_headers()

        def send(payload, opcode=1):
            data = payload if isinstance(payload, bytes) else json.dumps(payload).encode()
            count = len(data)
            header = (bytes([128 | opcode, count]) if count < 126
                      else bytes([128 | opcode, 126]) + struct.pack("!H", count))
            self.wfile.write(header + data)
            self.wfile.flush()

        def read(count):
            data = b""
            while len(data) < count:
                chunk = self.rfile.read(count - len(data))
                if not chunk:
                    raise EOFError()
                data += chunk
            return data

        send({"type": "state", "data": state})
        self.connection.settimeout(2)
        tick = time.monotonic()
        try:
            while True:
                readable = self.connection.pending() or select.select([self.connection], [], [], .2)[0]
                if readable:
                    try:
                        header = read(2)
                        opcode, count = header[0] & 15, header[1] & 127
                        if count == 126:
                            count = struct.unpack("!H", read(2))[0]
                        elif count == 127:
                            count = struct.unpack("!Q", read(8))[0]
                        if count > 65536:
                            return
                        mask = read(4) if header[1] & 128 else None
                        data = read(count)
                        if mask:
                            data = bytes(value ^ mask[i % 4] for i, value in enumerate(data))
                        if opcode == 8:
                            return
                        if opcode == 9:
                            send(data, 10)
                        if opcode in (1, 2):
                            message = json.loads(data)
                            response = {"type": "ack", "id": message.get("id"), "ok": True}
                            if message.get("type") == "ping":
                                response = {"type": "pong", "id": message.get("id")}
                            send(response)
                    except (TimeoutError, socket.timeout):
                        pass
                if time.monotonic() - tick > 2:
                    send({"type": "state", "data": state})
                    tick = time.monotonic()
        except (OSError, EOFError, ValueError):
            return


server = ThreadingHTTPServer(("127.0.0.1", args.port), Handler)
context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
context.load_cert_chain(args.cert, args.key)
server.socket = context.wrap_socket(server.socket, server_side=True)
print(f"Fixture HTTPS listening on loopback :{args.port}; no hardware/provider actions exist", flush=True)
server.serve_forever()
