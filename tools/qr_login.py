#!/usr/bin/env python3
"""NetEase QR login helper: plaintext /api/login/qrcode/unikey (POST type=1),
serve QR locally, poll client/login, save MUSIC_U cookie to .env.

Usage:
  python tools/qr_login.py            # open http://127.0.0.1:8768 and scan
"""
from __future__ import annotations

import http.server
import io
import json
import socketserver
import time
import urllib.parse
import urllib.request

import qrcode

HEADERS = {
    "User-Agent": "Mozilla/5.0 (Windows NT 10.0) Chrome/120.0",
    "Referer": "https://music.163.com/",
}

_state = {"status": "waiting", "msg": "等待扫码…", "qr_data": ""}


def _post_form(url: str, data: dict) -> dict:
    body = urllib.parse.urlencode(data).encode()
    req = urllib.request.Request(url, data=body, headers=HEADERS)
    return json.loads(urllib.request.urlopen(req, timeout=20).read())


def qr_key() -> str:
    d = _post_form("https://music.163.com/api/login/qrcode/unikey", {"type": "1"})
    return d["unikey"]


def qr_check(key: str) -> dict:
    ts = int(time.time() * 1000)
    return _post_form(
        f"https://music.163.com/api/login/qrcode/client/login?timestamp={ts}",
        {"key": key, "type": "1"},
    )


PAGE = """<!doctype html><meta charset="utf-8"><title>网易云扫码登录</title>
<script>
// Poll state; auto-reload page when server rotated the QR (msg changes to refreshed)
let last = '';
setInterval(async () => {
  try {
    const j = await (await fetch('/state')).json();
    document.getElementById('st').textContent = j.msg;
    if (j.status === 'done') { document.body.innerHTML = '<h2>✅ 登录成功，可以关闭本页</h2>'; clearInterval(this); }
    if (j.msg !== last && last && j.msg.includes('刷新')) location.reload();
    last = j.msg;
  } catch (e) {}
}, 2000);
</script>
</head>
<body style="font-family:sans-serif;text-align:center;padding-top:48px;background:#fafafa">
<h2>用网易云音乐 App 扫码</h2>
<img id="qr" src="/qr.png" width="240" style="border:1px solid #ddd;background:#fff;padding:12px;border-radius:8px">
<p id="st">{MSG}</p>
<p style="color:#888;font-size:12px">如提示过期，等 2 秒页面会自动换新码，无需手动刷新</p>
<script>
// if server rotated the key, /qr.png content changes; force image reload on msg '刷新'
</script>"""


class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def _send(self, code, body, ctype):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if self.path == "/":
            self._send(200, PAGE.replace("{MSG}", _state["msg"]).encode(), "text/html; charset=utf-8")
        elif self.path == "/state":
            self._send(200, json.dumps({k: _state[k] for k in ("status", "msg")}).encode(), "application/json")
        elif self.path == "/qr.png":
            # no-cache so the browser always re-fetches the current key's QR
            img = qrcode.make(_state["qr_data"])
            buf = io.BytesIO()
            img.save(buf, format="PNG")
            self.send_response(200)
            self.send_header("Content-Type", "image/png")
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(buf.getvalue())
        else:
            self._send(404, b"{}", "application/json")


def poll_loop():
    while _state["status"] not in ("done", "expired"):
        try:
            d = qr_check(_state["key"])
            code = d.get("code")
            if code == 800:
                # expired: generate a fresh key so the page auto-recovers
                _state["key"] = qr_key()
                _state["qr_data"] = f"https://music.163.com/login?codekey={_state['key']}"
                _state["msg"] = "二维码已刷新，请重新扫码"
            elif code == 802:
                _state["msg"] = "已扫码，请在手机上确认"
            elif code == 803:
                cookie = d.get("cookie", "")
                mu = [p for p in cookie.split(";") if "MUSIC_U=" in p]
                if mu:
                    val = mu[0].split("=", 1)[1].strip()
                    _state.update(status="done", msg="登录成功！本页可以关了", cookie=val)
                    _save_env(val)
                    print("login ok, MUSIC_U saved to .env")
                    return
                _state["msg"] = "登录成功但未取到 MUSIC_U"
                print("803 without MUSIC_U:", json.dumps(d, ensure_ascii=False)[:300])
            if code not in (801, 802, 803):
                print("poll code", code, d.get("message", ""))
        except Exception as e:
            _state["msg"] = f"poll error: {e}"
        time.sleep(1.5)


def _save_env(val: str):
    try:
        lines = []
        try:
            lines = [l for l in open(".env", encoding="utf-8").read().splitlines()
                     if l and not l.startswith("NETEASE_COOKIE=")]
        except FileNotFoundError:
            pass
        lines.append(f"NETEASE_COOKIE={val}")
        open(".env", "w", encoding="utf-8").write("\n".join(lines) + "\n")
    except Exception as e:
        print("save .env failed:", e)


def main():
    key = qr_key()
    _state["key"] = key
    _state["qr_data"] = f"https://music.163.com/login?codekey={key}"
    print(f"unikey: {key}")
    print("open http://127.0.0.1:8768 in a browser and scan with NetEase app")
    import threading
    threading.Thread(target=poll_loop, daemon=True).start()
    with socketserver.TCPServer(("127.0.0.1", 8768), H) as httpd:
        httpd.serve_forever()


if __name__ == "__main__":
    main()
