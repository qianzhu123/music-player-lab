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
import os
import re
import socket
import sys
import threading
import time
import urllib.parse
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools"))

import ingest  # noqa: E402  (reuse search/download/tag pipeline)
import qr_login as qrl  # noqa: E402  (QR scan login for netease MUSIC_U)

LIB = ROOT / "library"
ORDER_FILE = ROOT / "temp" / "server_order.json"

# job registry: id -> {name, state}; 完成时间戳（GC 用）
_jobs: dict[str, dict] = {}
_job_done_at: dict[str, float] = {}
_lock = threading.Lock()


def _lan_ip() -> str:
    try:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.connect(("8.8.8.8", 80))
        ip = s.getsockname()[0]
        s.close()
        return ip
    except Exception:
        return "127.0.0.1"


def _nav_songs() -> list[dict]:
    """从 Navidrome 拉全量曲库（web 管理页排序用）。
    注意：本机有 Clash TUN（fake-ip 198.18.0.1 网段），urllib 默认走系统代理
    会被 502 —— 局域网请求必须绕开代理直连。"""
    server = os.environ.get("NAVDROME_URL") or "http://192.168.43.30:4533"
    user = os.environ.get("NAVDROME_USER", "admin")
    pwd = os.environ.get("NAVDROME_PASS", "admin123")
    q = urllib.parse.urlencode({"u": user, "p": pwd, "v": "1.16.1",
                                "c": "web_admin", "f": "json", "query": "",
                                "songCount": "1000", "albumCount": "0",
                                "artistCount": "0"})
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    req = urllib.request.Request(f"{server}/rest/search3.view?{q}",
                                 headers={"User-Agent": "web_admin"})
    d = json.loads(opener.open(req, timeout=20).read())
    songs = (d.get("subsonic-response", {}).get("searchResult3", {}).get("song")
             or [])
    out = [{"id": s["id"], "title": s.get("title", ""),
            "artist": s.get("artist", ""), "duration": s.get("duration"),
            "created": s.get("created", "")} for s in songs]
    out.sort(key=lambda s: s["created"], reverse=True)
    return out


def _load_order() -> list[str]:
    try:
        return json.loads(ORDER_FILE.read_text(encoding="utf-8"))
    except Exception:
        return []


def _save_order(order: list[str]):
    ORDER_FILE.parent.mkdir(parents=True, exist_ok=True)
    ORDER_FILE.write_text(json.dumps(order, ensure_ascii=False), encoding="utf-8")


# ---- QR 登录（网易云 MUSIC_U）----------------------------------------------

_qr_state = {"status": "idle", "msg": ""}
_qr_thread: threading.Thread | None = None


def _qr_loop():
    try:
        key = qrl.qr_key()
        _qr_state.update(status="waiting", msg="等待扫码…",
                         qr=f"https://music.163.com/login?codekey={key}")
        while _qr_state["status"] == "waiting":
            d = qrl.qr_check(key)
            code = d.get("code")
            if code == 800:  # expired -> rotate
                key = qrl.qr_key()
                _qr_state["qr"] = f"https://music.163.com/login?codekey={key}"
                _qr_state["msg"] = "二维码已刷新，请重新扫码"
            elif code == 802:
                _qr_state["msg"] = "已扫码，请在手机上确认"
            elif code == 803:
                cookie = d.get("cookie", "")
                m = re.search(r"MUSIC_U=([^;]+)", cookie)
                if m:
                    val = m.group(1)
                    os.environ["NETEASE_COOKIE"] = val
                    ingest.NETEASE_COOKIE = val  # 已导入的模块内立即生效
                    env_f = ROOT / "tools" / ".env"
                    lines = [l for l in env_f.read_text(encoding="utf-8").splitlines()
                             if l and not l.startswith("NETEASE_COOKIE=")] \
                        if env_f.exists() else []
                    lines.append(f"NETEASE_COOKIE={val}")
                    env_f.write_text("\n".join(lines) + "\n", encoding="utf-8")
                    _qr_state.update(status="done", msg="登录成功，本页可以关了")
                else:
                    _qr_state.update(status="failed", msg="登录成功但未取到凭证")
                return
            time.sleep(1.5)
    except Exception as e:
        _qr_state.update(status="failed", msg=f"出错: {e}")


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
        if u.path == "/" or u.path == "/admin" or u.path == "/admin/":
            body = ADMIN_PAGE.encode("utf-8")
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
        elif u.path == "/health":
            self._send(200, {"ok": True})
        elif u.path == "/library":
            order = _load_order()
            songs = _nav_songs()
            idx = {sid: i for i, sid in enumerate(order)}
            # 已排序过的歌按 order 位置；新入库的不在 order 里排最前（组内 created 倒序）
            songs.sort(key=lambda s: (idx[s["id"]],) if s["id"] in idx
                       else (-1, 0))
            self._send(200, {"songs": songs})
        elif u.path == "/order":
            if self.command == "GET":
                self._send(200, {"order": _load_order()})
            else:
                self._send(405, {"error": "POST only"})
        elif u.path == "/qr_start":
            global _qr_thread
            if _qr_thread is None or not _qr_thread.is_alive():
                _qr_state.update(status="starting", msg="生成二维码中…")
                _qr_thread = threading.Thread(target=_qr_loop, daemon=True)
                _qr_thread.start()
            self._send(200, {"ok": True})
        elif u.path == "/qr_state":
            st = dict(_qr_state)
            st.pop("qr", None)  # qr 数据量大，单独走 /qr.png
            self._send(200, st)
        elif u.path == "/qr.png":
            if _qr_state.get("qr"):
                try:
                    import qrcode
                    import io
                    img = qrcode.make(_qr_state["qr"])
                    buf = io.BytesIO()
                    img.save(buf, format="PNG")
                    body = buf.getvalue()
                    self.send_response(200)
                    self.send_header("Content-Type", "image/png")
                    self.send_header("Cache-Control", "no-store")
                    self.send_header("Content-Length", str(len(body)))
                    self.end_headers()
                    self.wfile.write(body)
                    return
                except ImportError:
                    self._send(500, {"error": "qrcode module missing"})
                    return
            self._send(404, {"error": "no qr session"})
        elif u.path == "/admin":
            body = ADMIN_PAGE.encode("utf-8")
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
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
        if self.path == "/order":
            try:
                body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
                order = [str(x) for x in body.get("order", [])]
                _save_order(order)
                self._send(200, {"ok": True})
            except Exception as e:
                self._send(400, {"error": f"bad order: {e}"})
            return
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


# =====================================================================
# Web 管理页（/admin）：曲库排序（拖动）+ 搜索下载 + 网易云扫码登录。
# 纯静态 JS，fetch 本服务端点；手机/电脑浏览器直接开。
# =====================================================================
ADMIN_PAGE = """<!doctype html>
<html lang="zh"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>曲库管理</title>
<style>
body{font-family:system-ui,sans-serif;margin:0;background:#f5f6fa;color:#222}
header{background:#7c4dff;color:#fff;padding:12px 16px;font-size:17px;font-weight:600}
.tabs{display:flex;background:#fff;border-bottom:1px solid #e0e0e0}
.tabs button{flex:1;padding:10px;border:0;background:none;font-size:14px;color:#888;border-bottom:2px solid transparent;cursor:pointer}
.tabs button.on{color:#7c4dff;border-bottom-color:#7c4dff;font-weight:600}
.page{display:none;padding:12px;max-width:720px;margin:0 auto}
.page.on{display:block}
#q{width:100%;box-sizing:border-box;padding:10px;border:1px solid #ccc;border-radius:8px;font-size:14px}
#results .row,#lib .row{display:flex;align-items:center;gap:8px;padding:9px 4px;border-bottom:1px solid #eee;background:#fff}
.row .t{flex:1;min-width:0}
.row .t b{display:block;font-size:14px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.row .t span{font-size:12px;color:#999}
button.dl,button.del{border:0;background:#7c4dff;color:#fff;border-radius:6px;padding:6px 10px;cursor:pointer;font-size:12px}
button.del{background:#eee;color:#c33}
button.dl[disabled]{background:#bbb}
.drag{cursor:grab;color:#bbb;font-size:18px;padding:0 2px;user-select:none}
.librow.dragging{opacity:.4}
#toast{position:fixed;bottom:20px;left:50%;transform:translateX(-50%);background:#333;color:#fff;padding:8px 18px;border-radius:20px;font-size:13px;opacity:0;transition:.3s;pointer-events:none;max-width:86%}
#toast.show{opacity:.95}
#qrbox{text-align:center;padding:24px}
#qrbox img{background:#fff;padding:10px;border-radius:8px;border:1px solid #ddd}
.hint{font-size:12px;color:#999;margin:8px 0}
.stat{font-size:12px;color:#888;padding:4px}
</style>
</head><body>
<header>🎵 曲库管理</header>
<div class="tabs">
<button class="on" data-p="lib">曲库</button>
<button data-p="dl">搜索下载</button>
<button data-p="login">网易云登录</button>
</div>

<div class="page on" id="p-lib">
<div class="stat" id="libstat">加载中…</div>
<div id="lib"></div>
</div>

<div class="page" id="p-dl">
<input id="q" placeholder="歌名 / 歌手（咪咕 + 网易云 + 聚合源）">
<div id="results"></div>
</div>

<div class="page" id="p-login">
<div class="hint">每月 VIP 生效期间扫一次码，VIP 歌即可直接下载入库（已入库的永久保留）。</div>
<div id="qrbox"><button class="dl" onclick="qrStart()">生成登录二维码</button><div id="qrarea"></div><div id="qrmsg" class="stat"></div></div>
</div>

<div id="toast"></div>
<script>
function toast(m){const t=document.getElementById('toast');t.textContent=m;t.classList.add('show');clearTimeout(t._h);t._h=setTimeout(()=>t.classList.remove('show'),2200)}
document.querySelectorAll('.tabs button').forEach(b=>b.onclick=()=>{
 document.querySelectorAll('.tabs button,.page').forEach(x=>x.classList.remove('on'));
 b.classList.add('on');document.getElementById('p-'+b.dataset.p).classList.add('on');
 if(b.dataset.p==='lib')loadLib();
});

// ---- 曲库：列表 + 长按拖动排序 ----
let songs=[];
async function loadLib(){
 const r=await fetch('/library');const j=await r.json();songs=j.songs;
 document.getElementById('libstat').textContent='共 '+songs.length+' 首 · 上下拖动调整顺序，手机 app 下拉刷新即生效';
 render();
}
function render(){
 const box=document.getElementById('lib');box.innerHTML='';
 songs.forEach((s,i)=>{
  const d=document.createElement('div');d.className='row librow';d.draggable=true;
  d.innerHTML='<span class="drag">☰</span><div class="t"><b>'+esc(s.title)+'</b><span>'+esc(s.artist)+'</span></div>';
  d.addEventListener('dragstart',e=>{e.dataTransfer.setData('text/plain',i);d.classList.add('dragging')});
  d.addEventListener('dragend',()=>{d.classList.remove('dragging');saveOrder()});
  d.addEventListener('dragover',e=>e.preventDefault());
  d.addEventListener('drop',e=>{e.preventDefault();
   const from=+e.dataTransfer.getData('text/plain');
   const item=songs.splice(from,1)[0];songs.splice(i,0,item);render();saveOrder()});
  box.appendChild(d);
 });
}
let _saveT=null;
function saveOrder(){
 clearTimeout(_saveT);
 _saveT=setTimeout(()=>fetch('/order',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({order:songs.map(s=>s.id)})}).then(()=>toast('顺序已保存')),400);
}
function esc(s){return (s||'').replace(/&/g,'&amp;').replace(/</g,'&lt;').replace(/>/g,'&gt;').replace(/"/g,'&quot;')}

// ---- 搜索下载 ----
const jobs={};
document.getElementById('q').addEventListener('keydown',e=>{if(e.key==='Enter')doSearch()});
async function doSearch(){
 const kw=document.getElementById('q').value.trim();if(!kw)return;
 document.getElementById('results').innerHTML='<div class="stat">搜索中…</div>';
 try{
  const r=await fetch('/search?kw='+encodeURIComponent(kw));const j=await r.json();
  const box=document.getElementById('results');box.innerHTML='';
  (j.results||[]).forEach(x=>{
   const key=x.provider+':'+x.id;
   const d=document.createElement('div');d.className='row';
   d.innerHTML='<div class="t"><b>'+esc(x.title)+'</b><span>'+esc(x.artist)+' · '+esc(x.album)+' · '+x.provider+'</span></div>';
   const b=document.createElement('button');b.className='dl';b.textContent='下载';
   if(x.fee==1||x.fee==8){b.textContent='VIP';b.title='需网易云VIP生效期间下载'}
   b.onclick=()=>{b.disabled=true;b.textContent='提交中';
    fetch('/download',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({provider:x.provider,id:x.id,kw:kw})})
    .then(()=>{b.textContent='下载中';toast('已提交：'+x.title)});
   };
   d.appendChild(b);box.appendChild(d);
  });
  if(!(j.results||[]).length)box.innerHTML='<div class="stat">无结果</div>';
 }catch(e){document.getElementById('results').innerHTML='<div class="stat">搜索失败：'+e+'</div>'}
}

// ---- 网易云扫码 ----
async function qrStart(){
 document.getElementById('qrarea').innerHTML='';
 await fetch('/qr_start');
 pollQr();
}
let _qrPoll=null;
function pollQr(){
 clearInterval(_qrPoll);
 _qrPoll=setInterval(async()=>{
  const j=await (await fetch('/qr_state')).json();
  document.getElementById('qrmsg').textContent=j.msg||'';
  if(j.status==='waiting'&&!document.getElementById('qrimg')){
   document.getElementById('qrarea').innerHTML='<img id="qrimg" src="/qr.png?'+Date.now()+'" width="220">';
  }else if(j.msg&&j.msg.includes('刷新')&&document.getElementById('qrimg')){
   document.getElementById('qrimg').src='/qr.png?'+Date.now();
  }
  if(j.status==='done'||j.status==='failed'){clearInterval(_qrPoll);if(j.status==='done')document.getElementById('qrarea').innerHTML='<p style="color:green">✅ 登录成功</p>'}
 },2000);
}
</script></body></html>"""


if __name__ == "__main__":
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    print(f"download server on 0.0.0.0:45332, library={LIB}")
    ThreadingHTTPServer(("0.0.0.0", 45332), Handler).serve_forever()
