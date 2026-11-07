#!/usr/bin/env python3
"""Download service for mini_player: app submits search/download requests,
this server runs the ingest pipeline into library/ (Navidrome picks it up).

Port 45332. Endpoints:
  GET  /search?kw=...            -> [{provider,id,title,artist,album,fee,dl}]
  POST /download {provider,id}   -> starts background download, returns {ok}
  GET  /status                   -> {running:[...], done:[...], failed:[...]}
  GET  /health                   -> pong

Run:  python tools/download_server.py
Stop: Ctrl+C
"""
from __future__ import annotations

import json
import sys
import threading
import time
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools"))

import ingest  # noqa: E402  (reuse search/download/tag pipeline)

LIB = ROOT / "library"

# job registry: id -> {name, state}; 完成时间戳（GC 用）
_jobs: dict[str, dict] = {}
_job_done_at: dict[str, float] = {}
_lock = threading.Lock()


def _job_key(provider: str, song_id: str) -> str:
    return f"{provider}:{song_id}"


def _run_download(provider: str, pick: dict):
    key = _job_key(provider, pick["id"])
    try:
        with _lock:
            _jobs[key] = {"name": f"{pick['title']} - {pick['artist']}", "state": "downloading"}
        dest = ingest.download_one(pick, ingest.PROVIDERS[provider], LIB)
        with _lock:
            _jobs[key]["state"] = "done" if dest else "failed"
            _job_done_at[key] = time.time()
    except Exception as e:
        print(f"[job {key}] error: {e}")
        with _lock:
            _jobs[key]["state"] = "failed"
            _job_done_at[key] = time.time()


def _gc_jobs():
    """终态任务保留 90 秒后清除：避免"已下载"对号永远挂着（文件删了重搜还对号）。"""
    with _lock:
        stale = [k for k, v in _jobs.items()
                 if v["state"] in ("done", "failed")
                 and time.time() - _job_done_at.get(k, 0) > 90]
        for k in stale:
            _jobs.pop(k, None)
            _job_done_at.pop(k, None)


class Handler(BaseHTTPRequestHandler):
    def _send(self, code: int, obj):
        body = json.dumps(obj, ensure_ascii=False).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Access-Control-Allow-Origin", "*")
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, fmt, *args):  # quiet
        pass

    def do_GET(self):
        u = urllib.parse.urlparse(self.path)
        q = urllib.parse.parse_qs(u.query)
        if u.path == "/health":
            self._send(200, {"ok": True})
        elif u.path == "/search":
            kw = (q.get("kw") or [""])[0].strip()
            if not kw:
                self._send(400, {"error": "kw required"})
                return
            out = []
            for source in ("migu", "netease", "gdstudio"):
                try:
                    results = ingest.PROVIDERS[source]["search"](kw, 8)
                except Exception as e:
                    print(f"[search {source}] {e}")
                    results = []
                for r in results:
                    r["dl"] = _job_key(source, str(r["id"])) in {
                        k for k, v in _jobs.items() if v["state"] != "failed"}
                    out.append(r)
            self._send(200, {"results": out})
        elif u.path == "/status":
            _gc_jobs()
            with _lock:
                self._send(200, {"jobs": [
                    {"key": k, "name": v["name"], "state": v["state"]}
                    for k, v in _jobs.items()
                ][-50:]})
        else:
            self._send(404, {"error": "not found"})

    def do_POST(self):
        if self.path != "/download":
            self._send(404, {"error": "not found"})
            return
        try:
            body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
        except Exception:
            self._send(400, {"error": "bad json"})
            return
        provider, song_id = body.get("provider"), str(body.get("id", ""))
        if provider not in ingest.PROVIDERS or not song_id:
            self._send(400, {"error": "provider/id required"})
            return
        # re-search to rebuild the pick dict (ids are stable per provider)
        try:
            results = ingest.PROVIDERS[provider]["search"](body.get("kw", ""), 20)
        except Exception as e:
            self._send(500, {"error": f"search failed: {e}"})
            return
        pick = next((r for r in results if str(r["id"]) == song_id), None)
        if pick is None:
            self._send(404, {"error": "song not found in search results"})
            return
        key = _job_key(provider, song_id)
        with _lock:
            if key in _jobs and _jobs[key]["state"] == "downloading":
                self._send(200, {"ok": True, "already": True})
                return
            _jobs[key] = {"name": f"{pick['title']} - {pick['artist']}", "state": "downloading"}
        threading.Thread(target=_run_download, args=(provider, pick), daemon=True).start()
        self._send(200, {"ok": True})


if __name__ == "__main__":
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    print(f"download server on 0.0.0.0:45332, library={LIB}")
    ThreadingHTTPServer(("0.0.0.0", 45332), Handler).serve_forever()
