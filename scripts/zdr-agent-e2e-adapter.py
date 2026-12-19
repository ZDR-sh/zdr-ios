#!/usr/bin/env python3
"""Minimal zdr.sh account-API adapter for live hosted-zdrAgent iOS E2E tests.

The iOS client speaks the zdr.sh account API (`/api/agents`, `/api/chat/turns`)
while the zdrAgent cloud daemon speaks `/v1/run`. This adapter implements only
the account routes the iOS hosted-agent store needs and relays turns to a real
zdrAgent runtime. It is test scaffolding, never production code.

Usage:
  ZDR_AGENT_BASE=http://127.0.0.1:18090 ZDR_AGENT_TOKEN=ios-e2e-token \
    python3 scripts/zdr-agent-e2e-adapter.py --port 18091
"""
from __future__ import annotations

import argparse
import json
import os
import threading
import time
import urllib.error
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

UPSTREAM = os.environ.get("ZDR_AGENT_BASE", "http://127.0.0.1:18090").rstrip("/")
TOKEN = os.environ.get("ZDR_AGENT_TOKEN", "ios-e2e-token")
LOCK = threading.Lock()
STATE = {
    "agent_id": "e2e-agent-0001",
    "conversation_id": "e2e-conv-0001",
    "name": "Atlas E2E",
    "purpose": "Verify hosted zdrAgent on iOS",
    "model": os.environ.get("ZDR_AGENT_MODEL", "deepseek-dgx"),
    "vault_id": None,
    "reasoning_effort": "low",
    "external_effects": "allow",
    "instructions": "",
    "box_size": "micro",
    "keep_awake": True,
    "messages": [],
    "next_seq": 1,
    "requests": [],
}


def snapshot():
    with LOCK:
        return json.loads(json.dumps(STATE))


def home_payload():
    with LOCK:
        return {
            "agent": {
                "id": STATE["agent_id"],
                "name": STATE["name"],
                "purpose": STATE["purpose"],
                "state": "ready",
                "kind": "zdr-agent",
                "conversation_id": STATE["conversation_id"],
                "created_at": "2026-12-19T06:00:00Z",
                "health": "healthy",
                "last_checked_at": "2026-12-19T06:00:00Z",
                "box": {"name": "e2e-box", "state": "running", "size": STATE["box_size"]},
            },
            "product": {"fee_eur": "0.00", "period": "month", "model": STATE["model"]},
            "kinds": [
                {
                    "id": "zdr-agent",
                    "name": "zdrAgent",
                    "summary": "Live zdrAgent runtime with shell and file tools.",
                    "available": True,
                    "capabilities": ["agentkit.tools.v1", "shell", "file"],
                }
            ],
            "default_kind": "zdr-agent",
        }


def settings_payload():
    with LOCK:
        return {
            "model": {
                "value": STATE["model"],
                "default": STATE["model"],
                "in_effect": STATE["model"],
                "options": [],
                "applies_at": "",
            },
            "runtime": {
                "kind": "zdr-agent",
                "name": "zdrAgent",
                "changeable": False,
                "reason": "The runtime is fixed for this agent.",
            },
            "external_effects": {
                "value": STATE["external_effects"],
                "default": "allow",
                "options": ["ask", "allow", "deny"],
                "applies_at": "",
            },
            "instructions": STATE["instructions"],
            "reasoning_effort": STATE["reasoning_effort"],
            "box_size": STATE["box_size"],
            "keep_awake": STATE["keep_awake"],
            "vault_id": STATE["vault_id"],
            "applies": "",
        }


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):
        print("adapter:", fmt % args, flush=True)

    def _body(self):
        n = int(self.headers.get("Content-Length") or 0)
        return self.rfile.read(n) if n else b""

    def _json(self, status, payload):
        data = json.dumps(payload).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)
        self.wfile.flush()

    def _record(self, method, path):
        with LOCK:
            STATE["requests"].append({"method": method, "path": path, "at": time.time()})
            if len(STATE["requests"]) > 200:
                STATE["requests"] = STATE["requests"][-200:]

    def do_GET(self):
        path = self.path.split("?", 1)[0]
        self._record("GET", path)
        if path == "/healthz":
            return self._json(200, {"status": "ok", "adapter": "zdr-ios-e2e"})
        if path == "/api/agents":
            return self._json(200, home_payload())
        if path.startswith("/api/chat/conversations/") and path.endswith("/messages"):
            after = 0
            if "after=" in self.path:
                try:
                    after = int(self.path.split("after=", 1)[1].split("&", 1)[0])
                except ValueError:
                    after = 0
            with LOCK:
                msgs = [m for m in STATE["messages"] if m.get("seq", 0) > after]
            return self._json(200, msgs)
        if path.startswith("/api/agents/") and path.endswith("/runs"):
            return self._json(200, {"runs": []})
        if path.startswith("/api/agents/") and path.endswith("/events"):
            return self._json(200, {"events": []})
        if path.startswith("/api/agents/") and path.endswith("/settings"):
            return self._json(200, settings_payload())
        if path == "/__e2e/state":
            return self._json(200, snapshot())
        return self._json(404, {"error": {"code": "not_found", "message": "adapter: " + path}})

    def do_POST(self):
        path = self.path.split("?", 1)[0]
        self._record("POST", path)
        body = self._body()
        if path == "/api/auth/session":
            return self._json(404, {"error": {"code": "not_found", "message": "adapter uses API-key loopback"}})
        if path == "/__e2e/config":
            try:
                cfg = json.loads(body or b"{}")
            except Exception:
                return self._json(400, {"error": {"code": "bad_json", "message": "bad config"}})
            with LOCK:
                for key in ("model", "vault_id", "reasoning_effort", "external_effects"):
                    if key in cfg:
                        STATE[key] = cfg[key]
            return self._json(200, {"ok": True})
        if path == "/api/agents":
            try:
                req = json.loads(body or b"{}")
            except Exception:
                return self._json(400, {"error": {"code": "bad_json", "message": "bad agent create"}})
            with LOCK:
                STATE["name"] = req.get("name") or STATE["name"]
                STATE["purpose"] = req.get("purpose") or STATE["purpose"]
                STATE["agent_id"] = "e2e-agent-%04d" % (int(time.time()) % 10000)
                STATE["conversation_id"] = "e2e-conv-%04d" % (int(time.time()) % 10000)
                STATE["messages"] = []
                STATE["next_seq"] = 1
            return self._json(200, home_payload())
        if path.startswith("/api/agents/") and path.endswith("/conversation"):
            with LOCK:
                return self._json(200, {"conversation_id": STATE["conversation_id"]})
        if path == "/api/chat/turns":
            return self._turn(body)
        if path.startswith("/api/agents/") and (path.endswith("/pause") or path.endswith("/resume")):
            return self._json(200, {"state": "ready"})
        if path.startswith("/api/agents/") and path.endswith("/rebuild"):
            return self._json(200, home_payload())
        return self._json(404, {"error": {"code": "not_found", "message": "adapter: " + path}})

    def do_PATCH(self):
        path = self.path.split("?", 1)[0]
        self._record("PATCH", path)
        body = self._body()
        if path.startswith("/api/agents/") and path.endswith("/settings"):
            try:
                patch = json.loads(body or b"{}")
            except Exception:
                return self._json(400, {"error": {"code": "bad_json", "message": "bad settings patch"}})
            with LOCK:
                if "model" in patch:
                    STATE["model"] = patch["model"]
                if "instructions" in patch:
                    STATE["instructions"] = patch["instructions"]
                if "reasoning_effort" in patch:
                    STATE["reasoning_effort"] = patch["reasoning_effort"]
                if "external_effects" in patch:
                    STATE["external_effects"] = patch["external_effects"]
                if "box_size" in patch:
                    STATE["box_size"] = patch["box_size"]
                if "keep_awake" in patch:
                    STATE["keep_awake"] = bool(patch["keep_awake"])
                if "vault_id" in patch:
                    STATE["vault_id"] = patch["vault_id"]
            return self._json(200, settings_payload())
        if path.startswith("/api/agents/"):
            try:
                req = json.loads(body or b"{}")
            except Exception:
                req = {}
            with LOCK:
                if req.get("name"):
                    STATE["name"] = req["name"]
                if req.get("purpose"):
                    STATE["purpose"] = req["purpose"]
            return self._json(200, home_payload())
        return self._json(404, {"error": {"code": "not_found", "message": "adapter: " + path}})

    def do_DELETE(self):
        path = self.path.split("?", 1)[0]
        self._record("DELETE", path)
        if path.startswith("/api/agents/"):
            with LOCK:
                STATE["messages"] = []
                STATE["next_seq"] = 1
            return self._json(200, {"ok": True})
        return self._json(404, {"error": {"code": "not_found", "message": "adapter: " + path}})

    # ---- live turn relay ----

    def _turn(self, body):
        try:
            req = json.loads(body or b"{}")
        except Exception:
            return self._json(400, {"error": {"code": "bad_json", "message": "bad turn body"}})
        messages = req.get("messages") or []
        text = ""
        for m in reversed(messages):
            if isinstance(m, dict) and m.get("role") == "user":
                c = m.get("content")
                if isinstance(c, str):
                    text = c
                elif isinstance(c, list):
                    text = "".join(p.get("text", "") for p in c if isinstance(p, dict))
                break
        if not text.strip():
            return self._json(400, {"error": {"code": "empty_input", "message": "no user text"}})
        conversation_id = req.get("conversation_id") or "e2e-conv-0001"
        turn_id = req.get("turn_id") or ("turn-%d" % int(time.time() * 1000))
        with LOCK:
            model = req.get("model") or STATE["model"]
            effort = STATE["reasoning_effort"]
            effects = STATE["external_effects"]
            name = STATE["name"]
            purpose = STATE["purpose"]
            instructions = STATE["instructions"]
            seq = STATE["next_seq"]
            STATE["next_seq"] += 1
            STATE["messages"].append({"id": "e2e-user-" + turn_id, "seq": seq, "turn_id": turn_id, "role": "user", "text": text, "state": "done"})
        upstream_body = json.dumps({"input": text, "conversation_id": conversation_id, "run_key": turn_id}).encode()
        headers = {
            "Authorization": "Bearer " + TOKEN,
            "Content-Type": "application/json",
            "X-Duckling-Model": model,
            "X-Duckling-External-Effects": effects,
            "X-Duckling-Agent-Name": name,
            "X-Duckling-Agent-Purpose": purpose,
        }
        if effort:
            headers["X-Duckling-Reasoning-Effort"] = effort
        if instructions:
            headers["X-Duckling-Agent-Instructions"] = instructions
        upstream_req = urllib.request.Request(UPSTREAM + "/v1/run", data=upstream_body, headers=headers)
        try:
            upstream = urllib.request.urlopen(upstream_req, timeout=1800)
        except urllib.error.HTTPError as e:
            data = e.read()
            self.send_response(e.code)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
            return
        except Exception as e:
            return self._json(502, {"error": {"code": "upstream_unreachable", "message": str(e)}})

        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.send_header("Cache-Control", "no-cache")
        self.send_header("Transfer-Encoding", "chunked")
        self.send_header("Connection", "close")
        self.end_headers()
        self.close_connection = True

        def chunk(data: bytes):
            self.wfile.write(("%x\r\n" % len(data)).encode() + data + b"\r\n")
            self.wfile.flush()

        event = None
        data_lines = []
        assembled = ""
        state = "done"
        failed = False
        try:
            while True:
                raw = upstream.readline()
                if not raw:
                    break
                line = raw.decode("utf-8", "replace").rstrip("\r\n")
                chunk(raw)
                if line.startswith("event:"):
                    event = line[6:].strip()
                elif line.startswith("data:"):
                    data_lines.append(line[5:].strip())
                elif line == "":
                    if data_lines:
                        try:
                            payload = json.loads("\n".join(data_lines))
                        except Exception:
                            payload = {}
                        typ = event or payload.get("type")
                        if typ == "delta":
                            assembled += payload.get("text", "") or payload.get("content", "")
                        elif typ == "run.failed":
                            state = "failed"
                            failed = True
                        elif typ == "run.stopped":
                            state = "stopped"
                    event = None
                    data_lines = []
            chunk(b"0\r\n\r\n")
        except (BrokenPipeError, ConnectionResetError):
            state = "stopped"
            self.close_connection = True
        finally:
            try:
                upstream.close()
            except Exception:
                pass
            with LOCK:
                seq2 = STATE["next_seq"]
                STATE["next_seq"] += 1
                if assembled or state in ("stopped", "failed"):
                    STATE["messages"].append({
                        "id": "e2e-assistant-" + turn_id,
                        "seq": seq2,
                        "turn_id": turn_id,
                        "role": "assistant",
                        "text": assembled,
                        "state": state,
                    })


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--port", type=int, default=18091)
    ap.add_argument("--host", default="127.0.0.1")
    args = ap.parse_args()
    server = ThreadingHTTPServer((args.host, args.port), Handler)
    server.daemon_threads = True
    print("adapter listening on http://%s:%d -> %s" % (args.host, args.port, UPSTREAM), flush=True)
    server.serve_forever()


if __name__ == "__main__":
    main()
