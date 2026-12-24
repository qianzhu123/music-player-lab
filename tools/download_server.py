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
import subprocess
import sys
import threading
import time
import traceback
import urllib.parse
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools"))

# ---- crash-proof logging (v2.9.76) -------------------------------------
# Incident 2026-12-24: an instance launched with a dead console makes every
# print() raise OSError, which killed the job thread between "file saved" and
# "record done" -> app showed failed while the mp3 was fully on disk. A print
# must NEVER be able to kill a thread.
_LOG_FILE = ROOT / "temp" / "dl_server_live.log"
_LOG_LOCK = threading.Lock()
_LOG_MAX = 2 * 1024 * 1024  # 2 MB, rotated by truncation


def log(*parts) -> None:
    """Thread-safe, never-raising log: appends to temp/dl_server_live.log and
    best-effort print(). stdout failures are swallowed unconditionally."""
    line = time.strftime("%m-%d %H:%M:%S ") + " ".join(str(p) for p in parts)
    try:
        with _LOG_LOCK:
            try:
                if _LOG_FILE.exists() and _LOG_FILE.stat().st_size > _LOG_MAX:
                    data = _LOG_FILE.read_bytes()[-_LOG_MAX // 2:]
                    _LOG_FILE.write_bytes(data)
            except Exception:
                pass
            with _LOG_FILE.open("a", encoding="utf-8", errors="replace") as fh:
                fh.write(line + "\n")
    except Exception:
        pass
    try:
        print(line, flush=True)
    except Exception:
        pass


# Redirect the whole process so stray prints (libraries included) cannot kill
# anything either: give stdout/stderr a file even when launched windowless.
def _redirect_stdio() -> None:
    """Text-mode redirect: binary stdout would make every bare print() in
    library code raise TypeError (bytes-like required) - incident same day."""
    try:
        _LOG_FILE.parent.mkdir(parents=True, exist_ok=True)
        fh = _LOG_FILE.open("a", encoding="utf-8", errors="replace", buffering=1)
        sys.stdout = fh
        sys.stderr = fh
    except Exception:
        try:
            sys.stdout = open(os.devnull, "w", encoding="utf-8")
            sys.stderr = open(os.devnull, "w", encoding="utf-8")
        except Exception:
            pass

import ingest  # noqa: E402  (reuse search/download/tag pipeline)
import provider_jay  # noqa: E402  (Jay Chou catalog via ctfile, v2.9.31)
import qr_login as qrl  # noqa: E402  (QR scan login for netease MUSIC_U)

LIB = ROOT / "library"
# v2.9.74: word-level lyrics sidecars (netease yrc), same stem as the mp3
YRC_DIR = LIB / ".yrc"
TRASH_LIB = ROOT / "library_trash"  # 回收目录（不在 Navidrome 音乐目录内，扫描不可见）
TRASH_META = ROOT / "temp" / "song_trash.json"
ORDER_FILE = ROOT / "temp" / "server_order.json"

# job registry: id -> {name, state}; 完成时间戳（GC 用）
_jobs: dict[str, dict] = {}
_job_done_at: dict[str, float] = {}
# v2.9.62: downloading job 最后一次进度时间（僵尸回收用）
_job_touch: dict[str, float] = {}
_lock = threading.Lock()
# v2.9.55: gd pic_id -> resolved netease CDN URL cache (search-path backfill)
_gd_pic_cache: dict[str, str] = {}
# v2.9.60: /pic 封面代理缓存 (url -> (ts, bytes, content-type))
_pic_cache: dict[str, tuple] = {}
_pic_cache_lock = threading.Lock()


def _lan_ip() -> str:
    try:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.connect(("8.8.8.8", 80))
        ip = s.getsockname()[0]
        s.close()
        return ip
    except Exception:
        return "127.0.0.1"


def _nav_search(kw: str, count: int = 5) -> list[dict]:
    """Navidrome search3 按 keyword 查歌（v2.9.34：jay 源封面回查用）。"""
    server = os.environ.get("NAVDROME_URL") or "http://192.168.43.30:4533"
    user = os.environ.get("NAVDROME_USER", "admin")
    pwd = os.environ.get("NAVDROME_PASS", "admin123")
    q = urllib.parse.urlencode({"u": user, "p": pwd, "v": "1.16.1",
                                "c": "web_admin", "f": "json", "query": kw,
                                "songCount": str(count), "albumCount": "0",
                                "artistCount": "0"})
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    req = urllib.request.Request(f"{server}/rest/search3.view?{q}",
                                 headers={"User-Agent": "web_admin"})
    d = json.loads(opener.open(req, timeout=20).read())
    return (d.get("subsonic-response", {}).get("searchResult3", {}).get("song")
            or [])


def _nav_songs_base() -> str:
    return os.environ.get("NAVDROME_URL") or "http://192.168.43.30:4533"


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


def _sanitize(name: str) -> str:
    """与 ingest.sanitize 一致：Windows 文件名非法字符替换为下划线。"""
    return re.sub(r'[<>:"/\\|?*]', "_", name).strip()


def _fetch_yrc_sidecar(title: str, artist: str, netease_id: str) -> bool:
    """v2.9.74: fetch word-level yrc from netease (eapi) and save the sidecar.
    Returns True when a non-empty yrc was written. Sanitized names expected.
    """
    if not (title and artist and netease_id):
        return False
    try:
        from provider_eapi import eapi_yrc
        raw = eapi_yrc(netease_id)
    except Exception:
        return False
    if not raw:
        return False
    try:
        YRC_DIR.mkdir(parents=True, exist_ok=True)
        (YRC_DIR / f"{artist} - {title}.yrc").write_text(raw, encoding="utf-8")
        return True
    except Exception:
        return False


def _delete_song(sid: str) -> tuple[bool, str]:
    """按 Navidrome song id 删除曲库文件（mp3 + 同名 .lrc）。
    Navidrome 报的 path 是「歌手/专辑/歌名」虚拟结构，真实文件是平铺的
    「歌手 - 歌名.mp3」（ingest 落盘命名），按该映射定位；删除后从
    server_order.json 移除，让所有端列表同步消失。"""
    if not sid:
        return False, "missing id"
    try:
        server = os.environ.get("NAVDROME_URL") or "http://192.168.43.30:4533"
        q = urllib.parse.urlencode({"u": "admin", "p": "admin123", "v": "1.16.1",
                                    "c": "web_admin", "f": "json", "id": sid})
        opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
        d = json.loads(opener.open(f"{server}/rest/getSong.view?{q}", timeout=15).read())
        song = d.get("subsonic-response", {}).get("song")
        if not song:
            return False, "song not found"
        artist = _sanitize(song.get("artist", ""))
        title = _sanitize(song.get("title", ""))
        removed = []
        for ext in (".mp3", ".lrc", ".flac", ".m4a"):
            f = LIB / f"{artist} - {title}{ext}"
            if f.exists():
                f.unlink()
                removed.append(f.name)
        if not removed:
            return False, f"file not found for {artist} - {title}"
        # 同步清理排序表，其他端刷新后即消失
        order = _load_order()
        if sid in order:
            order.remove(sid)
            _save_order(order)
        return True, f"已删除 {len(removed)} 个文件"
    except Exception as e:
        return False, f"delete failed: {e}"


# ---- 服务端回收站（v2.9.39）：删除=移出音乐目录，恢复=移回 ----------
# 语义（用户 2026-11-21 定案）：禁止「隐藏导致找不到」——删除不再是
# 隐藏名单（v2.9.36 方案会因本地缓存回推出现复隐藏死循环），而是把
# 文件移进 library_trash/（Navidrome 扫描不到）+ 触发扫描，所有端
# 刷新后自然消失；恢复移回 library/ 再扫描。元数据（歌名/歌手/删除
# 时间）存 temp/song_trash.json。

def _load_trash_meta() -> list[dict]:
    try:
        return json.loads(TRASH_META.read_text(encoding="utf-8"))
    except Exception:
        return []


def _save_trash_meta(items: list[dict]):
    TRASH_META.parent.mkdir(parents=True, exist_ok=True)
    TRASH_META.write_text(
        json.dumps(items, ensure_ascii=False, indent=1), encoding="utf-8")


def _song_trash(sid: str) -> tuple[bool, str]:
    """把 song id 对应的库文件移进 library_trash/，登记元数据，触发扫描。"""
    try:
        server = os.environ.get("NAVDROME_URL") or "http://192.168.43.30:4533"
        q = urllib.parse.urlencode({"u": "admin", "p": "admin123", "v": "1.16.1",
                                    "c": "web_admin", "f": "json", "id": sid})
        opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
        d = json.loads(opener.open(f"{server}/rest/getSong.view?{q}", timeout=15).read())
        song = d.get("subsonic-response", {}).get("song")
        if not song:
            return False, "song not found"
        artist = _sanitize(song.get("artist", ""))
        title = _sanitize(song.get("title", ""))
        moved = []
        TRASH_LIB.mkdir(parents=True, exist_ok=True)
        for ext in (".mp3", ".lrc", ".flac", ".m4a"):
            f = LIB / f"{artist} - {title}{ext}"
            if f.exists():
                # 同名已入回收站：覆盖（重复删除同一首不报错）
                dest = TRASH_LIB / f.name
                if dest.exists():
                    dest.unlink()
                f.rename(dest)
                moved.append(f.name)
        if not moved:
            return False, f"file not found for {artist} - {title}"
        meta = _load_trash_meta()
        meta = [m for m in meta if m.get("id") != sid]
        meta.insert(0, {
            "id": sid,
            "title": song.get("title", ""),
            "artist": song.get("artist", ""),
            "album": song.get("album", ""),
            "file": moved[0],
            "ts": int(time.time()),
        })
        _save_trash_meta(meta)
        order = _load_order()
        if sid in order:
            order.remove(sid)
            _save_order(order)
        _trigger_scan()
        return True, f"已移入回收站: {moved[0]}"
    except Exception as e:
        return False, f"trash failed: {e}"


def _song_restore(sid: str) -> tuple[bool, str]:
    """从回收站移回 library/ 并触发扫描（App 回收站「恢复」）。"""
    try:
        meta = _load_trash_meta()
        item = next((m for m in meta if m.get("id") == sid), None)
        if item is None:
            return False, "not in trash"
        src = TRASH_LIB / item["file"]
        if not src.exists():
            return False, f"trash file missing: {item['file']}"
        # 同名安全：库里有新同名文件时后缀避让，不覆盖
        dest = LIB / item["file"]
        if dest.exists():
            stem, ext = src.stem, src.suffix
            dest = LIB / f"{stem} (恢复){ext}"
        src.rename(dest)
        _save_trash_meta([m for m in meta if m.get("id") != sid])
        _trigger_scan()
        return True, f"已恢复: {dest.name}"
    except Exception as e:
        return False, f"restore failed: {e}"


def _song_purge(sid: str) -> tuple[bool, str]:
    """回收站彻底删除：真删文件 + 清元数据（不可恢复）。"""
    try:
        meta = _load_trash_meta()
        item = next((m for m in meta if m.get("id") == sid), None)
        if item is None:
            return False, "not in trash"
        src = TRASH_LIB / item["file"]
        if src.exists():
            src.unlink()
        # 同名 lrc 一并清
        lrc = TRASH_LIB / (src.stem + ".lrc")
        if lrc.exists():
            lrc.unlink()
        _save_trash_meta([m for m in meta if m.get("id") != sid])
        return True, "已彻底删除"
    except Exception as e:
        return False, f"purge failed: {e}"


# ---- 自定义音频：上传 + 裁剪片段（v2.9.25）----------------------------------
# 上传：POST /upload_audio?title=&artist=  body=原始音频字节（任意格式）
#       ffmpeg 统一转 320k mp3 → library/「artist - title.mp3」→ startScan
# 裁剪：POST /trim_audio {id: <navidrome sid>, start: 秒, end: 秒,
#                         title/artist 可选（默认「原曲 (片段 a-b)」）}
#       对曲库现有歌用 ffmpeg -ss/-to 切片，产物作为独立曲目入库，原曲保留。

AUDIO_UPLOAD_MAX = 200 * 1024 * 1024  # 200MB 上传上限
_FFMPEG = "ffmpeg"


def _ffprobe_duration(path: Path) -> float | None:
    try:
        r = subprocess.run(
            ["ffprobe", "-v", "error", "-show_entries", "format=duration",
             "-of", "csv=p=0", str(path)],
            capture_output=True, text=True, timeout=30,
            creationflags=subprocess.CREATE_NO_WINDOW if os.name == "nt" else 0)
        return float(r.stdout.strip())
    except Exception:
        return None


def _ffmpeg_convert(src: Path, dest: Path) -> tuple[bool, str]:
    """任意音频 → 320k mp3（手机端 just_audio 兼容性最大化）。"""
    try:
        r = subprocess.run(
            [_FFMPEG, "-y", "-i", str(src), "-codec:a", "libmp3lame",
             "-b:a", "320k", "-vn", str(dest)],
            capture_output=True, text=True, timeout=300,
            creationflags=subprocess.CREATE_NO_WINDOW if os.name == "nt" else 0)
        if r.returncode != 0 or not dest.exists():
            return False, (r.stderr or "")[-500:]
        return True, ""
    except Exception as e:
        return False, str(e)


def _ffmpeg_trim(src: Path, dest: Path, start: float, end: float) -> tuple[bool, str]:
    """切片并统一转 320k mp3（-ss 放 -i 前快速定位，重编码保证时长精确）。"""
    try:
        r = subprocess.run(
            [_FFMPEG, "-y", "-ss", f"{start:.2f}", "-to", f"{end:.2f}",
             "-i", str(src), "-codec:a", "libmp3lame", "-b:a", "320k",
             "-vn", str(dest)],
            capture_output=True, text=True, timeout=300,
            creationflags=subprocess.CREATE_NO_WINDOW if os.name == "nt" else 0)
        if r.returncode != 0 or not dest.exists():
            return False, (r.stderr or "")[-500:]
        return True, ""
    except Exception as e:
        return False, str(e)


def _trigger_scan() -> None:
    """Trigger a Navidrome scan after ingest (Scanner.ScheduleMinutes=0, all
    manual). v2.9.75: verify getScanStatus afterwards - the scanner
    subprocess can die silently (0xc0000142, incident 2026-12-18..12-22:
    files landed on disk but never entered the library while the app still
    showed success). On scan error restart Navidrome (scheduled task) and
    rescan once."""
    server = os.environ.get("NAVDROME_URL") or "http://192.168.43.30:4533"
    q = urllib.parse.urlencode({"u": "admin", "p": "admin123", "v": "1.16.1",
                                "c": "web_admin", "f": "json"})
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))

    def _scan_once() -> dict:
        opener.open(f"{server}/rest/startScan.view?{q}", timeout=15).read()
        # scan is async - poll until it settles (max ~30s)
        for _ in range(15):
            time.sleep(2)
            d = json.loads(opener.open(
                f"{server}/rest/getScanStatus.view?{q}", timeout=15).read())
            st = d.get("subsonic-response", {}).get("scanStatus", {})
            if not st.get("scanning"):
                return st
        return {}

    try:
        st = _scan_once()
        if st.get("error"):
            log(f"[scan] scanner subprocess broken: {st['error'][:120]}")
            log("[scan] restarting Navidrome via scheduled task")
            subprocess.Popen(
                ["powershell", "-NoProfile", "-Command",
                 "Stop-Process -Name navidrome -Force -ErrorAction SilentlyContinue; "
                 "Start-Sleep 2; Start-ScheduledTask -TaskName 'MusicPlayerLab-Navidrome'"],
                creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
            # wait for the server to come back up
            for _ in range(30):
                time.sleep(2)
                try:
                    opener.open(f"{server}/rest/ping.view?{q}", timeout=5).read()
                    break
                except Exception:
                    pass
            st = _scan_once()
            log(f"[scan] post-restart: error={bool(st.get('error'))} "
                  f"count={st.get('count')}")
    except Exception as e:
        log(f"[scan] trigger failed: {e}")


def _handle_upload_audio(q: dict, body: bytes) -> tuple[int, dict]:
    """自定义音频上传：转 mp3 → 打标 → library/ → 扫描。"""
    title = _sanitize((q.get("title") or [""])[0].strip())
    artist = _sanitize((q.get("artist") or [""])[0].strip()) or "自定义音频"
    album = _sanitize((q.get("album") or [""])[0].strip()) or "我的上传"
    if not title:
        return 400, {"error": "title required"}
    if len(body) == 0:
        return 400, {"error": "empty body"}
    if len(body) > AUDIO_UPLOAD_MAX:
        return 400, {"error": f"too large ({len(body)} bytes, max {AUDIO_UPLOAD_MAX})"}
    tmp = LIB / f"_upload_tmp_{int(time.time())}.bin"
    dest = LIB / f"{artist} - {title}.mp3"
    if dest.exists():
        return 400, {"error": f"已存在同名曲目：{artist} - {title}"}
    try:
        tmp.write_bytes(body)
        ok, err = _ffmpeg_convert(tmp, dest)
        if not ok:
            tmp.unlink(missing_ok=True)
            return 500, {"error": f"ffmpeg 转码失败: {err}"}
    finally:
        tmp.unlink(missing_ok=True)
    dur = _ffprobe_duration(dest)
    if dur is None:
        dest.unlink(missing_ok=True)
        return 400, {"error": "不是可识别的音频文件（ffmpeg 解析失败）"}
    try:
        from tagger import write_tags
        write_tags(dest, {"title": title, "artist": artist, "album": album})
    except Exception as e:
        log(f"[upload] tag failed: {e}")
    _trigger_scan()
    return 200, {"ok": True, "file": dest.name, "duration": round(dur, 1)}


def _handle_trim_audio(body: dict) -> tuple[int, dict]:
    """曲库现有歌裁剪片段：ffmpeg 切片 → 独立曲目入库（原曲保留）。"""
    sid = str(body.get("id", ""))
    try:
        start = float(body.get("start", 0))
        end = float(body.get("end", 0))
    except (TypeError, ValueError):
        return 400, {"error": "start/end must be numbers"}
    if not (0 <= start < end) or end - start < 1:
        return 400, {"error": "片段无效（需 0<=start<end 且时长>=1 秒）"}
    if end - start > 3600:
        return 400, {"error": "片段过长（上限 1 小时）"}
    # 查 Navidrome 拿原曲信息 → 定位平铺文件（与 _delete_song 同映射）
    server = os.environ.get("NAVDROME_URL") or "http://192.168.43.30:4533"
    q = urllib.parse.urlencode({"u": "admin", "p": "admin123", "v": "1.16.1",
                                "c": "web_admin", "f": "json", "id": sid})
    try:
        opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
        d = json.loads(opener.open(f"{server}/rest/getSong.view?{q}", timeout=15).read())
        song = d.get("subsonic-response", {}).get("song")
    except Exception as e:
        return 502, {"error": f"查不到原曲: {e}"}
    if not song:
        return 404, {"error": "song not found"}
    src_artist = _sanitize(song.get("artist", ""))
    src_title = _sanitize(song.get("title", ""))
    src = None
    for ext in (".mp3", ".flac", ".m4a"):
        p = LIB / f"{src_artist} - {src_title}{ext}"
        if p.exists():
            src = p
            break
    if src is None:
        return 404, {"error": f"曲库文件不存在: {src_artist} - {src_title}"}
    dur = _ffprobe_duration(src) or 0
    if dur and end > dur + 1:
        return 400, {"error": f"end 超出曲长（{dur:.0f}s）"}
    # 产物命名：「原曲 (片段 0:58-1:32)」，artist 保留原歌手便于检索
    def _mmss(s: float) -> str:
        return f"{int(s) // 60}:{int(s) % 60:02d}"
    title = str(body.get("title") or "").strip() or \
        f"{src_title} (片段 {_mmss(start)}-{_mmss(end)})"
    title = _sanitize(title)  # ⚠️ 默认名含冒号（0:01），必须过 sanitize（Windows 禁冒号）
    artist = _sanitize(str(body.get("artist") or "").strip()) or src_artist
    dest = LIB / f"{artist} - {title}.mp3"
    if dest.exists():
        return 400, {"error": f"已存在同名片段：{dest.name}"}
    ok, err = _ffmpeg_trim(src, dest, start, end)
    if not ok:
        dest.unlink(missing_ok=True)
        return 500, {"error": f"ffmpeg 裁剪失败: {err}"}
    try:
        from tagger import write_tags
        write_tags(dest, {"title": title, "artist": artist,
                          "album": song.get("album", "") or "片段"})
    except Exception as e:
        log(f"[trim] tag failed: {e}")
    _trigger_scan()
    return 200, {"ok": True, "file": dest.name,
                 "duration": round(_ffprobe_duration(dest) or 0, 1)}


def _load_order() -> list[str]:
    try:
        return json.loads(ORDER_FILE.read_text(encoding="utf-8"))
    except Exception:
        return []


def _save_order(order: list[str]):
    ORDER_FILE.parent.mkdir(parents=True, exist_ok=True)
    ORDER_FILE.write_text(json.dumps(order, ensure_ascii=False), encoding="utf-8")


# ---- 全端隐藏名单（v2.9.36）--------------------------------------------------
# App 端「删除」= 进回收站（本机可恢复）+ 推服务端隐藏名单（所有设备刷新后
# 都看不到该歌，文件不删）。回收站撤销时从名单移除。
HIDDEN_FILE = ROOT / "temp" / "hidden_songs.json"


def _load_hidden() -> list[str]:
    try:
        return json.loads(HIDDEN_FILE.read_text(encoding="utf-8"))
    except Exception:
        return []


def _save_hidden(ids: list[str]):
    HIDDEN_FILE.parent.mkdir(parents=True, exist_ok=True)
    HIDDEN_FILE.write_text(json.dumps(ids, ensure_ascii=False), encoding="utf-8")


# ---- 播放统计合并（本地权威 + 连接时多设备合并） -----------------------------
# 模型：每台设备本地记自己的「流水」（每首歌播放次数 / 累计秒数 / 最近播放时间戳），
# 服务器只存各设备上次推上来的快照。
# v2.9.64：合并口径全链路改「按歌取各设备最大值」（旧加法口径在多设备下互相
# 回声放大——A 并 B 推快照、B 又并回，同一首播放被反复累加，手机每次重连都弹
# 「合并 N 万条」。max 单调收敛：重连后增量恒 0）。
# 快照写入/读取时统一净化：单歌播放次数/秒数封顶（历史污染数据 12192 次/首
# 明显是回声放大的产物，真实值 ~5-10），防污染快照借推送回灌。
STATS_DIR = ROOT / "temp" / "stats"

# 净化封顶（远高于真实收听量：真人一天单曲循环也到不了这个数）
_STATS_PLAY_CAP = 999
_STATS_SEC_CAP = 36000  # 单歌 10 小时
_STATS_TOTAL_PLAY_CAP = 20000
_STATS_TOTAL_SEC_CAP = 5000000


def _sanitize_snapshot(snap: dict) -> dict:
    """快照进出都过一遍封顶：单歌 plays/seconds 与 totals 超限截断。"""
    if not isinstance(snap, dict):
        return snap
    plays = snap.get("plays")
    if isinstance(plays, dict):
        snap["plays"] = {k: min(int(v or 0), _STATS_PLAY_CAP)
                         for k, v in plays.items()}
    secs = snap.get("seconds")
    if isinstance(secs, dict):
        snap["seconds"] = {k: min(int(v or 0), _STATS_SEC_CAP)
                           for k, v in secs.items()}
    try:
        snap["total_plays"] = min(int(snap.get("total_plays") or 0),
                                  _STATS_TOTAL_PLAY_CAP)
    except Exception:
        snap["total_plays"] = 0
    try:
        snap["total_seconds"] = min(int(snap.get("total_seconds") or 0),
                                    _STATS_TOTAL_SEC_CAP)
    except Exception:
        snap["total_seconds"] = 0
    return snap


def _stats_path(dev: str) -> Path:
    safe = re.sub(r'[^A-Za-z0-9_\-]', '_', dev) or "unknown"
    return STATS_DIR / f"{safe}.json"


def _load_stats(dev: str) -> dict:
    try:
        return _sanitize_snapshot(
            json.loads(_stats_path(dev).read_text(encoding="utf-8")))
    except Exception:
        return {}


def _save_stats(dev: str, data: dict):
    STATS_DIR.mkdir(parents=True, exist_ok=True)
    _stats_path(dev).write_text(json.dumps(data, ensure_ascii=False),
                                encoding="utf-8")


def _merge_stats(mine: dict, others: list[dict], play_count_epoch: str = "") -> dict:
    """Merge play counts from the requested epoch and all listening history."""
    out = {
        "play_count_epoch": play_count_epoch,
        "plays": {},
        "seconds": {},
        "total_plays": 0,
        "total_seconds": 0,
    }
    for snap in [mine, *others]:
        for k in ("plays", "seconds"):
            if k == "plays" and snap.get("play_count_epoch", "") != play_count_epoch:
                continue
            for sid, v in (snap.get(k) or {}).items():
                v = int(v or 0)
                if v > out[k].get(sid, 0):
                    out[k][sid] = v
        if snap.get("play_count_epoch", "") == play_count_epoch:
            out["total_plays"] = max(out["total_plays"],
                                     int(snap.get("total_plays") or 0))
        out["total_seconds"] = max(out["total_seconds"],
                                   int(snap.get("total_seconds") or 0))
    # 最近播放：按 ts 去重合并（同一首歌取最新时间戳），按新→旧排序
    recent: dict[str, dict] = {}
    for e in mine.get("recent", []):
        if isinstance(e, dict) and e.get("id"):
            recent[e["id"]] = e
    for snap in others:
        for e in snap.get("recent", []):
            if not (isinstance(e, dict) and e.get("id")):
                continue
            old = recent.get(e["id"])
            if old is None or int(e.get("ts") or 0) > int(old.get("ts") or 0):
                recent[e["id"]] = e
    out["recent"] = sorted(recent.values(),
                           key=lambda e: int(e.get("ts") or 0),
                           reverse=True)[:50]
    return out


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


# ---- 搜索结果正版评分（盗版/翻唱/伴奏沉底用） -------------------------------
# 背景：kuwo/eapi 源对热门歌手（周杰伦等）前几名常是翻唱/DJ版/伴奏，
# 用户下载到的是盗版。评分三因子：①标题精确匹配（原曲几乎总是精确同名）
# ②歌手名出现在结果里（cover 通常换歌手）③热度（netease/eapi pop 0-100，
# migu 播放数）——原曲热度碾压翻唱。坏标记（翻唱/伴奏/DJ/串烧）一票重罚。

_BAD_MARKS = ("翻唱", "翻自", "cover", "伴奏", "instrumental", "karaoke",
              "ktv", "纯音乐", "dj版", "dj ", "remix", "串烧", "medley",
              "live", "现场", "无人声", "八音盒", "钢琴版", "铃声", "抖音",
              "原唱", "女声版", "男声版", "弦乐版", "吉他", "弹唱", "片段",
              "版)", "完整版", "激情", "吃力", "小巨蛋", "演唱会", "前奏")


def _norm_txt(s: str) -> str:
    return re.sub(r"[\s（）()【】\[\]''\"\"·]+", "", (s or "").lower())


_VERSION_QUALIFIER = re.compile(
    r"live|ver\.?|version|remaster|remix|cover|acoustic|demo|"
    r"inst|karaoke|edit|mix|钢琴|吉他|伴奏|翻唱|女声|男声|现场|"
    r"演唱会|纯音乐|版|演出", re.I)
_BRACKETED_TEXT = re.compile(r"（[^）]*）|\([^)]*\)|【[^】]*】|\[[^\]]*\]")


def _track_text(value: str) -> str:
    return _norm_txt(_BRACKETED_TEXT.sub(
        lambda match: match[0] if _VERSION_QUALIFIER.search(match[0]) else "",
        value or ""))


def _track_identity(track: dict) -> tuple[str, frozenset[str]]:
    artists = re.split(r"[,/&,、，]", track.get("artist") or "")
    return (_track_text(track.get("title") or ""),
            frozenset(filter(None, map(_track_text, artists))))


def _same_track(requested: dict, candidate: dict) -> bool:
    title, artists = _track_identity(requested)
    return bool(title and artists and (title, artists) == _track_identity(candidate))


def _shares_any_char(a: str, b: str) -> bool:
    """True if the two normalized strings share at least one character.
    Used by the translated-title tier in _quality_score: a foreign title
    (하루하루) sharing zero characters with both the wanted title and artist
    is treated as an engine-resolved translation match, not noise."""
    if not a or not b:
        return False
    sa, sb = set(_norm_txt(a)), set(_norm_txt(b))
    return bool(sa & sb)


def _quality_score(kw: str, r: dict) -> float:
    """0-1000：越高越可能是正版原曲。kw 形如「晴天 周杰伦」。"""
    raw_title = r.get("title") or ""
    title = _norm_txt(raw_title)
    artist = _norm_txt(r.get("artist") or "")
    # kw 拆出标题/歌手：**先按空格拆再归一化**（_norm_txt 会吃掉空格，
    # 先归一化会把「晴天 周杰伦」连成一个词导致拆分全废）
    words = [w for w in kw.split() if w]
    want_artist = _norm_txt(words[-1]) if len(words) >= 2 else ""
    want_title = _norm_txt("".join(words[:-1])) if want_artist else _norm_txt(kw)
    score = 0.0
    hot = r.get("hot")
    # ① 热度（netease/eapi=0-100；migu=播放数压到 0-100）
    # ⚠️ 阿杰枫事故：单字 kw（「枫」）无 want_artist，eapi 翻唱 hot=100 拿
    #    400 分，migu 正版 3.4 亿播放归一后只有 60 分——同名时 750 平分
    #    翻唱反居首被下载。修正：eapi/netease 的 hot 是**百分比榜单热度**
    #    不是播放量，满值 100 只说明「是热歌」不说明「是原曲」；migu 播放数
    #    3 亿+是国民级证据。给播放数制源更高的归一上限，并给「极低热度+
    #    标题全等」的候选（无名翻唱特征）降权。
    if hot is not None:
        h = float(hot)
        if h <= 100:
            score += h * 3  # 榜单热度：0-300
        else:
            # 播放数制（migu）：1e5=少量听众，1e7=热歌，1e8+=国民级
            score += min(400.0, 20 + h / 1e7 * 80) if h < 1e7 else \
                min(400.0, 100 + (h / 1e8) * 300)
    # ② 标题精确度：清理括号后缀（如「晴天 (原唱 周杰伦)」→「晴天」）后
    #    与期望标题全等是正版的最强信号。
    #    v2.9.59：**翻译匹配层**——搜中文歌名（一天一天）返回的原文标题
    #    （하루하루/Haru Haru）是搜索引擎自己做的译名匹配（eapi/netease
    #    明明知道这歌对得上才会返回），不应按「不沾边」罚 -300。零字符
    #    重叠但引擎仍返回 = 译名关系，给 250 基础分（低于全等 350、高于
    #    包含 150），否则 BIGBANG 原曲被压到无关中文歌后面（用户点单）。
    #    判据：标题与 kw 无任何公共字符且候选来自多结果源（单源噪声
    #    不给）——用「该 (provider,id) 也出现在其他源」近似引擎匹配可信度
    #    成本太高，直接以零重叠 + 标题非空近似：真噪声（搜七里香返回
    #    宁夏）同样零重叠，但那类行没有热度/VIP 背书，250 基础分压不过
    #    精确命中，可接受。
    title_clean = re.sub(r"（[^）]*）|\([^)]*\)", "", raw_title).strip()
    title_clean_n = _norm_txt(title_clean)
    if want_title and title_clean_n == want_title:
        score += 350
        title_miss = False
    elif want_title and want_title in title:
        score += 150
        title_miss = False
    elif (want_title and title
          and not _shares_any_char(title, want_title)
          and (not want_artist or not _shares_any_char(title, want_artist))
          # 引擎背书门槛：真译名匹配（하루하루）都是引擎为该 kw 主动返回的
          # 高热度/官方源行；纯噪声（搜七里香返回宁夏）没有热度与 VIP 背书。
          and ((r.get("hot") is not None and float(r["hot"]) >= 60)
               or r.get("fee") == 1)):
        score += 250  # 译名/外文标题：引擎级匹配，给中间档
        title_miss = False
    else:
        score -= 300  # 标题完全不沾边（搜七里香返回宁夏这类）——基本是噪声
        title_miss = True
    # ③ 歌手匹配：期望歌手全词出现在 artist 里（cover 通常换人）；
    #    标题全等 + 歌手命中是正版原曲的定式，组合再加成（压过满热度翻唱）。
    #    ⚠️ 仿冒频道坑：歌手「包含」期望名不够——「周杰伦音乐汇」这类仿冒
    #    频道包含「周杰伦」却会拿满分。按分隔符（,/&、）拆段：期望歌手与某段
    #    **全等**才给满加成（真合作曲也拆段命中）；仅整体包含只给零头。
    #    v2.9.58：标题完全对不上（else 分支，-300）时跳过歌手加成与 VIP 加成
    #    ——那是同歌手的**另一首歌**（搜「一天一天 BIGBANG」时 IF YOU/
    #    BANG BANG BANG 靠歌手 250+热度 300+VIP 50 顶到 300 分，压过
    #    标题带注记的原曲 210 分，正版沉底事故）。歌手命中只对「唱了这首歌」
    #    的候选有意义，标题都不沾边就不是这首歌。
    if want_artist and want_artist in artist:
        artist_parts = [p for p in re.split(r"[,/&、]", artist) if p]
        exact_hit = want_artist in artist_parts
        if not title_miss:
            score += 250 if exact_hit else 60
            if want_title and title_clean_n == want_title and exact_hit:
                score += 150
    elif want_artist and artist and want_artist not in artist:
        # 明确的期望歌手但候选歌手对不上（cover 换人）：重罚
        score -= 200
    # ④ 坏标记重罚（标题/歌手/专辑任一命中都算）
    blob = title + artist + _norm_txt(r.get("album") or "")
    for m in _BAD_MARKS:
        if m.strip() and m.strip() in blob:
            score -= 400
            break
    # ⑤ fee=1（netease VIP 真原曲）加一点：能下最好，不能下也比翻唱强（用户可见 VIP 标）。
    #    v2.9.58：仅在标题沾边时给——另一首歌的 VIP 与点单无关。
    if r.get("fee") == 1 and not title_miss:
        score += 50
    return score


# ---- 云账号歌单（网易云 + QQ 音乐）------------------------------------------
# 目的：拉取用户在网易云/QQ 音乐上的歌单和收藏，供 app 浏览、试听、一键加入本地曲库。
# 凭据存电脑侧：网易云 = tools/.env 的 NETEASE_COOKIE；QQ = temp/qq_music_cred.json。

NETEASE_UA = "Mozilla/5.0 (Windows NT 10.0) Chrome/120.0"


def _netease_cookie() -> str:
    # .env 在仓库根（qr_login 写 tools/.env 是旧路径，实际 fill_missed/ingest 都用根 .env）
    for rel in (".env", "tools/.env"):
        try:
            env_f = ROOT / rel
            for line in env_f.read_text(encoding="utf-8").splitlines():
                if line.startswith("NETEASE_COOKIE="):
                    return line.split("=", 1)[1].strip()
        except Exception:
            continue
    return os.environ.get("NETEASE_COOKIE", "")


def _ne_get(url: str) -> dict:
    req = urllib.request.Request(url, headers={
        "User-Agent": NETEASE_UA, "Referer": "https://music.163.com/",
        "Cookie": f"MUSIC_U={_netease_cookie()}"})
    return json.loads(urllib.request.urlopen(req, timeout=20).read())


def _ne_uid() -> int | None:
    try:
        d = _ne_get("https://music.163.com/api/nuser/account/get")
        return (d.get("profile") or {}).get("userId")
    except Exception:
        return None


def ne_playlists() -> list[dict]:
    """网易云用户歌单列表。"""
    uid = _ne_uid()
    if not uid:
        return []
    d = _ne_get(f"https://music.163.com/api/user/playlist/?uid={uid}&limit=50&offset=0")
    out = []
    for p in d.get("playlist", []):
        out.append({"id": str(p["id"]), "name": p.get("name", ""),
                    "count": p.get("trackCount", 0)})
    return out


def ne_playlist_tracks(pid: str) -> list[dict]:
    """网易云歌单曲目（含每首 fee 与试听 URL 可解性）。"""
    d = _ne_get(f"https://music.163.com/api/playlist/detail?id={pid}")
    out = []
    for t in d.get("result", {}).get("tracks", []):
        out.append({
            "id": str(t["id"]), "title": t.get("name", ""),
            "artist": "/".join(a["name"] for a in t.get("artists", [])),
            "album": (t.get("album") or {}).get("name", ""),
            "fee": t.get("fee"),
            "cover": ((t.get("album") or {}).get("picUrl") or ""),
        })
    return out


# QQ 音乐（qqmusic-api-python，异步库套线程 loop 跑）

QQ_CRED_FILE = ROOT / "temp" / "qq_music_cred.json"
_qq_client = None


def _qq_loop():
    global _qq_loop_obj
    try:
        _qq_loop_obj
    except NameError:
        pass
    return None


import asyncio  # noqa: E402

_qq_loop_obj: asyncio.AbstractEventLoop | None = None


def _qq_run(coro):
    """在常驻后台 loop 里跑 QQ API 的协程，阻塞拿结果。"""
    global _qq_loop_obj
    if _qq_loop_obj is None or _qq_loop_obj.is_closed():
        _qq_loop_obj = asyncio.new_event_loop()
        threading.Thread(target=_qq_loop_obj.run_forever, daemon=True).start()
    return asyncio.run_coroutine_threadsafe(coro, _qq_loop_obj).result(timeout=30)


def _qq_credential():
    try:
        import json as _json
        data = _json.loads(QQ_CRED_FILE.read_text(encoding="utf-8"))
        from qqmusic_api import Credential
        return Credential(**data)
    except Exception:
        return None


def _qq_client_new():
    from qqmusic_api import Client
    c = Client()
    cred = _qq_credential()
    if cred is not None:
        c.credential = cred
    return c


# v2.9.76: silent credential refresh - NOT on every client build (each refresh
# burns a login-device slot; "登录设备超限" observed after a few refreshes in
# a day). Only refresh when a call actually fails with CredentialExpiredError,
# then retry the call once with the renewed credential.
_qq_refresh_lock = threading.Lock()


def _qq_with_refresh(call):
    """Run call(client) with the stored credential; on credential-expiry,
    silently refresh once and retry. Raises the original error otherwise."""
    c = _qq_client_new()
    try:
        return _qq_run(call(c))
    except Exception as e:
        if "凭证已过期" not in str(e) and "expired" not in type(e).__name__.lower():
            raise
        with _qq_refresh_lock:
            cred = _qq_credential()
            if cred is None:
                raise
            try:
                from qqmusic_api import Client as _C
                from qqmusic_api.modules.login import LoginApi
                fresh = _qq_run(LoginApi(_C()).refresh_credential(cred))
                _qq_save_credential(fresh)
                log("[qq] credential refreshed silently")
            except Exception as refresh_error:
                log(f"[qq] credential refresh failed: {refresh_error}")
                raise
        c2 = _qq_client_new()
        return _qq_run(call(c2))


def _qq_save_credential(cred) -> None:
    """Persist a refreshed credential back to the cred file (merge fields)."""
    try:
        data = json.loads(QQ_CRED_FILE.read_text(encoding="utf-8"))
    except Exception:
        data = {}
    for k, v in (cred.__dict__ if hasattr(cred, "__dict__") else {}).items():
        if v is not None:
            data[k] = v
    QQ_CRED_FILE.parent.mkdir(parents=True, exist_ok=True)
    QQ_CRED_FILE.write_text(
        json.dumps(data, ensure_ascii=False, indent=1), encoding="utf-8")


def qq_qr_start() -> dict:
    """生成 QQ 登录二维码（PNG bytes base64），开始轮询。"""
    import base64
    from qqmusic_api.models.login import QRLoginType
    c = _qq_client_new()
    qr = _qq_run(c.login.get_qrcode(QRLoginType.QQ))
    _qq_state.update(status="waiting", msg="用 QQ 扫一扫（注意：是 QQ App 的扫码，非 QQ 音乐）",
                     qr_b64=base64.b64encode(qr.data).decode(), client=c, qr=qr)
    return {"ok": True}


def qq_qr_poll() -> dict:
    """轮询扫码状态；done 时保存凭据到 temp/qq_music_cred.json。"""
    c = _qq_state.get("client")
    qr = _qq_state.get("qr")
    if c is None or qr is None:
        return {"status": _qq_state.get("status", "idle"), "msg": _qq_state.get("msg", "")}
    if _qq_state.get("status") == "done":
        return {"status": "done", "msg": _qq_state["msg"]}
    try:
        result = _qq_run(c.login.check_qrcode(qr))
        # QRLoginResult: {event: QRCodeLoginEvents, credential: Credential|None}
        from qqmusic_api.models.login import QRCodeLoginEvents
        ev = getattr(result, "event", None)
        if ev == QRCodeLoginEvents.DONE:
            cred = getattr(result, "credential", None)
            if cred is not None:
                QQ_CRED_FILE.write_text(json.dumps(cred.model_dump(), ensure_ascii=False),
                                        encoding="utf-8")
                _qq_state.update(status="done", msg="登录成功")
                return {"status": "done", "msg": "登录成功"}
            _qq_state.update(status="failed", msg="登录完成但未取到凭据")
            return {"status": "failed", "msg": _qq_state["msg"]}
        if ev == QRCodeLoginEvents.CONF:
            _qq_state["msg"] = "已扫码，请在 QQ 上确认"
            return {"status": "waiting", "msg": _qq_state["msg"]}
        if ev == QRCodeLoginEvents.TIMEOUT:
            # 过期：重新生成二维码
            qq_qr_start()
            _qq_state["msg"] = "二维码已刷新，请重新扫码"
            return {"status": "refreshed", "msg": _qq_state["msg"],
                    "qr_b64": _qq_state.get("qr_b64", "")}
        _qq_state["msg"] = "等待扫码…"
        return {"status": "waiting", "msg": _qq_state["msg"]}
    except Exception as e:
        return {"status": "waiting", "msg": f"轮询中: {str(e)[:60]}"}


_qq_state: dict = {"status": "idle", "msg": ""}


def _qq_uin() -> str:
    cred = _qq_credential()
    if cred is None:
        raise RuntimeError("QQ 音乐未登录")
    return str(cred.musicid or cred.str_musicid or "")


def qq_send_authcode(phone: str) -> dict:
    """发 QQ 音乐手机验证码（用户以「手机号+验证码」登录，等价 QQ 号登录）。

    坑：库按 isinstance(phone, str) 分流——str 会被当成「加密手机号」
    塞进 encryptedPhoneNo → 服务器报 no phoneNo(104400)。必须传 int。"""
    c = _qq_client_new()
    r = _qq_run(c.login.send_authcode(int(phone)))
    ev = getattr(r, "event", None)
    info = getattr(r, "info", None)
    from qqmusic_api.models.login import PhoneLoginEvents
    if ev == PhoneLoginEvents.SEND:
        return {"ok": True, "msg": "验证码已发送"}
    if ev == PhoneLoginEvents.CAPTCHA:
        return {"ok": False, "msg": "需要安全验证，请先用手机 QQ 音乐 App 登录一次再试",
                "captcha_url": info or ""}
    return {"ok": False, "msg": "发送失败（频率限制或号码受限）"}


def qq_phone_login(phone: str, auth_code: str) -> dict:
    """手机号+验证码登录；成功后凭据存 temp/qq_music_cred.json。

    同 send_authcode：phone 必须传 int（str 会被当加密手机号）。"""
    c = _qq_client_new()
    cred = _qq_run(c.login.phone_authorize(int(phone), auth_code))
    QQ_CRED_FILE.write_text(json.dumps(cred.model_dump(), ensure_ascii=False),
                            encoding="utf-8")
    _qq_state.update(status="done", msg="登录成功")
    return {"ok": True, "msg": "登录成功"}


def qq_preview(mid: str) -> dict:
    """QQ 歌曲试听直链（须已登录；128k 免费曲基本都能解）。

    注意：get_song_urls 返回 CgiRequest（非 coroutine），须 client.execute()。
    v2.9.76: credential 过期时静默刷新一次并重试（设备位有限，平时不刷新）。"""
    from qqmusic_api.modules.song import SongFileInfo, SongFileType
    fi = SongFileInfo(mid=mid)

    def _call(c):
        return c.execute(c.song.get_song_urls([fi], SongFileType.MP3_128))
    r = _qq_with_refresh(_call)
    # GetSongUrlsResponse.data: list[UrlinfoItem{mid, purl, vkey, ...}]
    for item in (getattr(r, "data", None) or []):
        purl = getattr(item, "purl", "") or ""
        if purl:
            return {"url": "https://dl.stream.qqmusic.qq.com/" + purl}
    return {"url": None}


def qq_playlists() -> list[dict]:
    """QQ 音乐用户自建歌单 + 收藏歌单。

    真实 API（qqmusic-api 0.9.0 实测确认）：
    - c.user.get_created_songlist(uin)  → resp.playlists (UserCreatedSonglistItem)
    - c.user.get_fav_songlist(euin)     → resp.items   (UserFavSonglistItem)
    """
    c = _qq_client_new()
    uin = _qq_uin()
    out = []
    # 注意：这些 API 返回 CgiRequest（非 coroutine），须 client.execute()
    d = _qq_run(c.execute(c.user.get_created_songlist(uin)))
    for item in (getattr(d, "playlists", None) or []):
        out.append({"id": str(getattr(item, "id", "")),
                    "name": getattr(item, "title", ""),
                    "count": int(getattr(item, "songnum", 0)),
                    "dirid": str(getattr(item, "dirid", 0) or 0)})
    try:
        d2 = _qq_run(c.execute(c.user.get_fav_songlist(uin)))
        for item in (getattr(d2, "items", None) or []):
            out.append({"id": str(getattr(item, "id", "")),
                        "name": "❤ " + str(getattr(item, "title", "")),
                        "count": int(getattr(item, "songnum", 0)),
                        "dirid": str(getattr(item, "dirid", 0) or 0)})
    except Exception:
        pass  # 收藏列表拉不到不阻塞自建列表
    return [p for p in out if p["id"] and p["id"] not in ("0", "")]


def qq_playlist_tracks(pid: str, dirid: str = "0") -> list[dict]:
    """QQ 歌单曲目：c.songlist.get_detail(songlist_id, dirid, num=大值)。

    返回 resp.songs（models.base.Song: mid/name/singer/album/pay/interval）。
    """
    c = _qq_client_new()
    d = _qq_run(c.execute(c.songlist.get_detail(int(pid), int(dirid or 0), num=300)))
    songs = getattr(d, "songs", None) or []
    out = []
    for s in songs:
        singers = getattr(s, "singer", None) or []
        album = getattr(s, "album", None)
        pay = getattr(s, "pay", None)
        fee = None
        if pay is not None:
            pay_track = getattr(pay, "pay_trackprice", 0)
            fee = 1 if (getattr(pay, "pay_play", 0) or pay_track) else 0
        cover = ""
        alb_mid = getattr(album, "mid", "") if album else ""
        if alb_mid:
            cover = f"https://y.gtimg.cn/music/photo_new/T002R300x300M000{alb_mid}.jpg"
        out.append({
            "id": str(getattr(s, "mid", "") or getattr(s, "id", "")),
            "title": getattr(s, "title", "") or getattr(s, "name", ""),
            "artist": "/".join(getattr(x, "name", "") for x in singers),
            "album": getattr(album, "title", "") if album else "",
            "fee": fee,
            "cover": cover,
        })
    return out


def _netease_id_for(title: str, artist: str) -> str:
    """v2.9.74: find the netease song id for a saved track (yrc lookup needs one).
    Searches netease and returns the first identity-matched row's id, else ''.
    """
    try:
        from provider_netease import netease_search
        rows = netease_search(f"{title} {artist}".strip(), 10)
    except Exception:
        return ""
    for row in rows:
        if _same_track({"title": title, "artist": artist}, row):
            return str(row["id"])
    return ""


def _maybe_fetch_yrc(key: str, source: str, candidate: dict, pick: dict) -> None:
    """v2.9.74: after a successful download, try to fetch word-level yrc lyrics
    (netease eapi) and save the sidecar. Best-effort: any failure is silent —
    the app falls back to line-level LRC when no sidecar exists. gdstudio/eapi
    ids ARE netease ids; other sources need an id lookup first.
    """
    try:
        title = candidate.get("title") or pick.get("title") or ""
        artist = candidate.get("artist") or pick.get("artist") or ""
        if source in ("gdstudio", "eapi", "netease"):
            nid = str(candidate.get("id") or "")
        else:
            nid = _netease_id_for(title, artist)
        if not nid:
            return
        # strip version qualifiers from the pick title when the source title
        # differs (sidecar must match the mp3 filename stem)
        stem_title = _sanitize((candidate.get("title") or pick.get("title") or "").strip())
        stem_artist = _sanitize(artist)
        if not stem_title:
            return
        if _fetch_yrc_sidecar(stem_title, stem_artist, nid):
            log(f"[job {key}] yrc saved: {stem_artist} - {stem_title}.yrc")
    except Exception as error:
        log(f"[job {key}] yrc fetch failed: {error}")


def _qq_download_fallback(pick: dict, key: str, progress) -> Path | None:
    """v2.9.75: last-resort download via the logged-in QQ Music account.
    Resolves a direct 128k URL for an exact same-track QQ row (search by
    "title artist"). Covers VIP/unavailable songs when gdstudio is down and
    netease only serves a 30s trial. Returns dest path or None. Best-effort."""
    try:
        from provider_qq import qq_search
        rows = qq_search(f"{pick['title']} {pick['artist']}".strip(), 20)
        matches = [t for t in rows if _same_track(pick, t)]
        if not matches:
            return None
        candidate = max(matches, key=lambda t: _quality_score(
            f"{pick['title']} {pick['artist']}".strip(), t))
        p = qq_preview(str(candidate["id"]))
        url = p.get("url")
        if not url:
            return None
        # qq search titles carry <em> highlight markup from the engine -
        # strip it so the filename and ID3 tags are clean
        strip = lambda s: re.sub(r"</?em>", "", s or "").strip()
        meta = {"title": strip(candidate.get("title")) or pick["title"],
                "artist": strip(candidate.get("artist")) or pick["artist"]}
        title = _sanitize(meta["title"])
        artist = _sanitize(meta["artist"])
        dest = LIB / f"{artist} - {title}.mp3"
        if dest.exists():
            return dest
        size = ingest.http_download(url, dest, on_progress=progress)
        if size:
            # embed clean ID3 tags (download_one does this for other sources;
            # qq titles carry <em> markup so write clean values here)
            try:
                from tagger import write_tags
                write_tags(dest, {"title": meta["title"],
                                  "artist": meta["artist"]})
            except Exception as tag_error:
                log(f"[job {key}] tag embed failed: {tag_error}")
            _maybe_fetch_yrc(key, "qq", candidate, pick)
            log(f"[job {key}] saved via qq-fallback: {dest.name}")
            return dest
    except Exception as error:
        log(f"[job {key}] qq fallback failed: {error}")
    return None


def _download_via(provider: str, pick: dict, key: str):
    """Try the selected track, then use matching recordings from other sources."""
    def progress(done: int, total):
        with _lock:
            if key in _jobs:
                _jobs[key]["dl"] = done
                _jobs[key]["total"] = total
                _job_touch[key] = time.time()

    order = ("gdstudio", "kuwo", "eapi", "migu", "netease")
    jay_matches = [track for track in provider_jay.catalog_tracks(pick["title"])
                   if _same_track(pick, track)]
    if provider not in ("qq", "jay"):
        order = (provider, *(source for source in order if source != provider))
    if provider == "jay" or jay_matches:
        order = ("jay", *order)
    query = f"{pick['title']} {pick['artist']}".strip()
    search_title = _BRACKETED_TEXT.sub(
        lambda match: match[0] if _VERSION_QUALIFIER.search(match[0]) else "",
        pick["title"]).strip()
    search_artist = _BRACKETED_TEXT.sub("", pick["artist"]).strip()
    search_query = f"{search_title} {search_artist}".strip()

    for source in order:
        with _lock:
            _job_touch[key] = time.time()
        try:
            if source == provider:
                candidate = pick
            else:
                matches = jay_matches if source == "jay" else [
                    track for track in ingest.PROVIDERS[source]["search"](search_query, 20)
                    if _same_track(pick, track)
                ]
                if not matches:
                    continue
                candidate = max(matches, key=lambda track: _quality_score(query, track))
            if source == "jay":
                download = (provider_jay.jay_download_single
                            if candidate["id"].startswith("s:")
                            else provider_jay.jay_download_album_track)
                dest = download(candidate, LIB, on_progress=progress)
            else:
                dest = ingest.download_one(
                    candidate, ingest.PROVIDERS[source], LIB, on_progress=progress)
            if dest:
                log(f"[job {key}] saved via {source}: {dest.name}")
                _maybe_fetch_yrc(key, source, candidate, pick)
                return dest
        except Exception as error:
            log(f"[job {key}] {source} failed: {error}")
        if source == "jay":
            with _lock:
                _jobs[key]["error"] = "\u5468\u6770\u4f26\u97f3\u6e90\u5e93\u6682\u65f6\u65e0\u6cd5\u83b7\u53d6\u8fd9\u9996\u6b4c\uff0c\u8bf7\u7a0d\u540e\u91cd\u8bd5"
    # v2.9.75: all sources exhausted — try the logged-in QQ account as a
    # final fallback (resolves 128k direct URLs for rows the aggregator
    # chain cannot serve, e.g. when gdstudio is down and netease is VIP-only).
    dest = _qq_download_fallback(pick, key, progress)
    if dest:
        return dest
    return None


def _run_download(provider: str, pick: dict, key: str):
    dest = None
    error = None
    try:
        dest = _download_via(provider, pick, key)
        if dest:
            # scan is a post-step; a scan failure must never turn a saved
            # file into a failed download (incident 2026-12-24)
            try:
                _trigger_scan()
            except Exception as scan_error:
                log(f"[job {key}] scan failed (download kept): {scan_error}")
    except Exception as exc:
        error = f"{type(exc).__name__}: {exc}"
        log(f"[job {key}] error: {error}\n" + traceback.format_exc())
        dest = None
    finally:
        try:
            # fail-safe: if the file is fully in the library, the download
            # DID succeed no matter what went wrong afterwards
            if not dest:
                try:
                    stem = _sanitize(f"{_jobs[key].get('artist','')} - {_jobs[key].get('title','')}")
                    if (LIB / f"{stem}.mp3").exists():
                        dest = LIB / f"{stem}.mp3"
                        log(f"[job {key}] fail-safe: file already in library, marking done")
                        # ensure the file actually enters the Navidrome catalog
                        # (incident 2026-12-24: scanner 0xc0000142 left files
                        # on disk for 9h, app showed checkmark via installed
                        # flag while the song was unplayable)
                        try:
                            _trigger_scan()
                        except Exception as scan_error:
                            log(f"[job {key}] fail-safe scan failed: {scan_error}")
                except Exception:
                    pass
            with _lock:
                job = _jobs[key]
                job["state"] = "done" if dest else "failed"
                if dest:
                    job.pop("error", None)
                elif not job.get("error"):
                    job["error"] = error or "未找到与所选歌曲匹配的可下载音源"
                job.pop("dl", None)
                job.pop("total", None)
                _job_done_at[key] = time.time()
                _job_touch.pop(key, None)
                _record_history(key, dict(job))
        except Exception:
            log(f"[job {key}] finalize failed:\n" + traceback.format_exc())


def _gc_jobs():
    """终态任务保留 90 秒后清除；僵尸 downloading（5 分钟无进度——下载线程
    已死但 job 槽还挂着）标 failed：否则 App 永远转圈、重提交被 already 挡。"""
    with _lock:
        now = time.time()
        stale = [k for k, v in _jobs.items()
                 if v["state"] in ("done", "failed")
                 and now - _job_done_at.get(k, 0) > 90]
        for k in stale:
            _record_history(k, _jobs.pop(k))
            _job_done_at.pop(k, None)
        # 僵尸 downloading 回收（v2.9.62；v2.9.76 落盘核验）
        for k, v in _jobs.items():
            if v["state"] == "downloading":
                last = _job_touch.get(k)
                if last is None or now - last > 300:
                    # v2.9.76: check whether the file actually landed before
                    # declaring failure (incident 2026-12-24: thread died
                    # after saving, app showed failed)
                    landed = False
                    try:
                        stem = _sanitize(f"{v.get('artist','')} - {v.get('title','')}")
                        landed = (LIB / f"{stem}.mp3").exists()
                    except Exception:
                        pass
                    if landed:
                        v["state"] = "done"
                        v.pop("error", None)
                        log(f"[gc] {k}: timeout but file landed, marked done")
                        try:
                            _trigger_scan()
                        except Exception:
                            pass
                    else:
                        v["state"] = "failed"
                        v["error"] = "下载超时无进度（任务已回收，可重新提交）"
                    v.pop("dl", None)
                    v.pop("total", None)
                    _job_done_at[k] = now


# 下载历史（v2.9.34「最近下载」页数据源）：终态 job 落盘持久化，
# 最近 100 条。/status 只反映进行中的（90s GC），历史在这查。
HISTORY_FILE = ROOT / "temp" / "download_history.json"
_history_lock = threading.Lock()


def _load_history() -> list[dict]:
    try:
        return json.loads(HISTORY_FILE.read_text(encoding="utf-8"))
    except Exception:
        return []


def _record_history(key: str, job: dict) -> None:
    """job 进入终态时调用：追加落盘（done/failed + error + 时间）。"""
    with _history_lock:
        h = _load_history()
        h.insert(0, {
            "key": key,
            "name": job.get("name", ""),
            "state": job.get("state", ""),
            "error": job.get("error", ""),
            "ts": int(time.time()),
        })
        HISTORY_FILE.parent.mkdir(parents=True, exist_ok=True)
        HISTORY_FILE.write_text(
            json.dumps(h[:100], ensure_ascii=False, indent=1), encoding="utf-8")


def _resolve_any(platform: str, sid: str, title: str = "", artist: str = "") -> str | None:
    """播放/缓存取链统一入口，三级兜底：
    ① netease：MUSIC_U cookie 通道（VIP 生效期内能解 fee=1）
    ② eapi：免 cookie 320k（免费曲/部分灰曲能解）
    ③ kuwo：按「标题 歌手」关键词搜同名曲拿直链（最后兜底，几乎必有音源）
    返回直链或 None。"""
    if platform == "netease" and sid:
        for fn in (lambda: netease_url(sid, 320000, _netease_cookie())[0],
                   lambda: __import__("provider_eapi").eapi_url(sid, 320000)):
            try:
                u = fn()
                if u:
                    return u
            except Exception:
                continue
    if platform == "qq" and sid:
        try:
            p = qq_preview(sid)
            if p.get("url"):
                return p["url"]
        except Exception:
            pass
    # ③ kuwo 关键词兜底：任何平台都适用（网易云 VIP 曲/QQ 付费曲 → kuwo 找同名）
    if title:
        try:
            from provider_kuwo import kuwo_search, kuwo_url
            kw = f"{title} {artist}".strip()
            want = _norm_txt(re.sub(r"（[^）]*）|\([^)]*\)", "", title).strip())
            for pick in kuwo_search(kw, 10):
                # 括号剥掉后精确同名才算命中；整体过坏标记检查——
                # 「晴天 (KTV版伴奏)」剥括号后也等于晴天，不放行
                t = _norm_txt(re.sub(r"（[^）]*）|\([^)]*\)",
                                     "", pick.get("title") or "").strip())
                if not want or t != want:
                    continue
                blob = _norm_txt((pick.get("title") or "") + (pick.get("artist") or ""))
                if any(m.strip() and m.strip() in blob for m in _BAD_MARKS):
                    continue
                for br in (("2000kflac", "192kmp3") if pick.get("hasSQ")
                           else ("192kmp3",)):
                    u = kuwo_url(pick["id"], br)
                    if u:
                        return u
        except Exception:
            pass
    # ④ migu 关键词兜底（免费 PQ 曲覆盖广，且 migu listen 直链无防盗链）
    if title:
        try:
            kw = f"{title} {artist}".strip()
            want = _norm_txt(re.sub(r"（[^）]*）|\([^)]*\)", "", title).strip())
            for pick in ingest.migu_search(kw, 10):
                t = _norm_txt(re.sub(r"（[^）]*）|\([^)]*\)",
                                     "", pick.get("title") or "").strip())
                if not want or t != want:
                    continue
                blob = _norm_txt((pick.get("title") or "") + (pick.get("artist") or ""))
                if any(m.strip() and m.strip() in blob for m in _BAD_MARKS):
                    continue
                if want and want not in blob.replace(" ", ""):
                    continue
                u = ingest.migu_listen_url(pick["id"], pick.get("contentId", ""), "PQ")
                if u:
                    return u
        except Exception:
            pass
    return None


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
            # v2.9.39 起不再过滤 hidden 名单（删除=文件进回收目录，
            # Navidrome 扫描后自然不存在；保留 hidden 读取仅为兼容旧客户端）
            order = _load_order()
            songs = _nav_songs()
            idx = {sid: i for i, sid in enumerate(order)}
            # 已排序过的歌按 order 位置；新入库的不在 order 里排最前（组内 created 倒序）
            songs.sort(key=lambda s: (idx[s["id"]],) if s["id"] in idx
                       else (-1, 0))
            self._send(200, {"songs": songs})
        elif u.path == "/song_trash":
            # GET /song_trash -> 服务端回收站列表
            self._send(200, {"items": _load_trash_meta()})
        elif u.path == "/order":
            if self.command == "GET":
                self._send(200, {"order": _load_order()})
            else:
                self._send(405, {"error": "POST only"})
        elif u.path == "/hidden":
            # GET /hidden -> {hidden:[ids]}（App 端列表加载时拉取过滤）
            if self.command == "GET":
                self._send(200, {"hidden": _load_hidden()})
            else:
                self._send(405, {"error": "POST only"})
        elif u.path == "/stats":
            # GET /stats?dev=<设备ID>  -> {merged: 合并视图, devices: [其他设备]}
            play_count_epoch = (q.get("play_count_epoch") or [""])[0]
            dev = (q.get("dev") or [""])[0].strip()
            if not dev:
                self._send(400, {"error": "dev required"})
                return
            mine = _load_stats(dev)
            others = []
            for f in STATS_DIR.glob("*.json"):
                if f.stem == _stats_path(dev).stem:
                    continue
                try:
                    snap = _sanitize_snapshot(json.loads(
                        f.read_text(encoding="utf-8")))
                    snap["_dev"] = f.stem
                    others.append(snap)
                except Exception:
                    pass
            self._send(200, {"merged": _merge_stats(mine, others, play_count_epoch),
                             "devices": [o["_dev"] for o in others]})
        elif u.path == "/delete":
            # DELETE /delete?id=<navidrome song id>
            sid = (q.get("id") or [""])[0]
            ok, msg = _delete_song(sid)
            self._send(200 if ok else 400, {"ok": ok, "msg": msg})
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
        elif u.path == "/qq_qr_start":
            try:
                qq_qr_start()
                self._send(200, {"ok": True})
            except Exception as e:
                self._send(500, {"error": f"qr start failed: {e}"})
        elif u.path == "/qq_qr_state":
            st = qq_qr_poll()
            if _qq_state.get("qr_b64"):
                st["qr_b64"] = _qq_state["qr_b64"]
            self._send(200, st)
        elif u.path == "/cloud_status":
            # GET /cloud_status -> {netease: bool, qq: bool}（绑定状态，app 弹窗提示防重复登录）
            netease_ok = bool(_netease_cookie())
            qq_ok = False
            try:
                qq_ok = _qq_credential() is not None
            except Exception:
                pass
            self._send(200, {"netease": netease_ok, "qq": qq_ok})
        elif u.path == "/cloud_playlists":
            # GET /cloud_playlists?platform=netease|qq
            platform = (q.get("platform") or [""])[0]
            try:
                pls = ne_playlists() if platform == "netease" else qq_playlists()
                self._send(200, {"playlists": pls})
            except Exception as e:
                self._send(500, {"error": f"{platform} playlists failed: {e}"})
        elif u.path == "/cloud_tracks":
            # GET /cloud_tracks?platform=netease|qq&pid=<歌单id>&dirid=<QQ目录id>
            platform = (q.get("platform") or [""])[0]
            pid = (q.get("pid") or [""])[0]
            dirid = (q.get("dirid") or ["0"])[0]
            try:
                tracks = (ne_playlist_tracks(pid) if platform == "netease"
                          else qq_playlist_tracks(pid, dirid))
                self._send(200, {"tracks": tracks})
            except Exception as e:
                self._send(500, {"error": f"{platform} tracks failed: {e}"})
        elif u.path == "/cloud_preview":
            # GET /cloud_preview?platform=netease|qq&sid=<songId>&title=&artist=
            # 三级兜底：MUSIC_U -> eapi -> kuwo 同名曲（播放与缓存共用）
            platform = (q.get("platform") or [""])[0]
            sid = (q.get("sid") or [""])[0]
            title = (q.get("title") or [""])[0]
            artist = (q.get("artist") or [""])[0]
            try:
                url = _resolve_any(platform, sid, title, artist)
                self._send(200, {"url": url})
            except Exception as e:
                self._send(500, {"error": f"preview failed: {e}"})
        elif u.path == "/qq_send_authcode":
            # GET /qq_send_authcode?phone=手机号 → 发验证码
            phone = (q.get("phone") or [""])[0].strip()
            try:
                self._send(200, qq_send_authcode(phone))
            except Exception as e:
                self._send(200, {"ok": False, "msg": str(e)[:120]})
        elif u.path == "/qq_phone_login":
            # GET /qq_phone_login?phone=&code= → 验证码登录
            phone = (q.get("phone") or [""])[0].strip()
            code = (q.get("code") or [""])[0].strip()
            try:
                self._send(200, qq_phone_login(phone, code))
            except Exception as e:
                self._send(200, {"ok": False, "msg": str(e)[:120]})
        elif u.path == "/qq_qr.png":
            # QQ 型二维码 PNG（从 state 的 qr_b64 还原）
            if _qq_state.get("qr_b64"):
                try:
                    import base64 as _b64
                    body = _b64.b64decode(_qq_state["qr_b64"])
                    self.send_response(200)
                    self.send_header("Content-Type", "image/png")
                    self.send_header("Cache-Control", "no-store")
                    self.send_header("Content-Length", str(len(body)))
                    self.end_headers()
                    self.wfile.write(body)
                    return
                except Exception:
                    pass
            self._send(404, {"error": "no qq qr session"})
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
        elif u.path == "/search":
            kw = (q.get("kw") or [""])[0].strip()
            if not kw:
                self._send(400, {"error": "kw required"})
                return
            out = []

            def _search_source(source: str, keyword: str) -> list:
                try:
                    if source == "jay":
                        results = provider_jay.jay_search(keyword, 8)
                        # 目录索引匹配的是纯歌名；kw 带歌手名时去噪再试一次
                        if not results and "周杰伦" in keyword:
                            results = provider_jay.jay_search(
                                keyword.replace("周杰伦", "").strip(), 8)
                    elif source == "qq":
                        # v2.9.55: QQ Music sign-free search as metadata layer
                        # (covers via albummid are the most reliable of all
                        # sources). provider_qq is search-only; downloads for
                        # qq rows route through gdstudio in /download.
                        # v2.9.60：QQ 的引擎排序就是用户想要的目标排序
                        # （正版第一个）——记下引擎原生 rank，最终排序时
                        # qq 行按原生顺序优先展示。
                        from provider_qq import qq_search
                        results = qq_search(keyword, 8)
                        for _i, _r in enumerate(results):
                            _r["_qq_rank"] = _i
                    else:
                        results = ingest.PROVIDERS[source]["search"](keyword, 8)
                    return results
                except Exception as e:
                    log(f"[search {source}] {e}")
                    return []

            # v2.9.76: search sources in parallel (incident 2026-12-24:
            # serial gd 521 retry ladder ~15s + migu ~3s blew the app's
            # 20s search timeout -> "搜索失败" on every query). Wall time
            # now equals the slowest source instead of the sum.
            from concurrent.futures import ThreadPoolExecutor
            sources = ("jay", "kuwo", "eapi", "migu", "netease", "gdstudio", "qq")
            with ThreadPoolExecutor(max_workers=len(sources)) as pool:
                futures = {pool.submit(_search_source, s, kw): s for s in sources}
                for future in futures:
                    source = futures[future]
                    for r in future.result():
                        r["dl"] = _job_key(source, str(r["id"])) in {
                            k for k, v in _jobs.items() if v["state"] != "failed"}
                        r["_score"] = _quality_score(kw, r)
                        out.append(r)
            # v2.9.55: gdstudio rows ship pic_id only (per-row pic API is
            # ~0.6s). Response uses the sync cache immediately; a daemon
            # thread resolves the first 4 missing ids into the cache so the
            # NEXT search shows real covers. (Filling the row dicts directly
            # is pointless — they are serialized before the thread lands.)
            _gd_ids = [(r, r.get("pic_id")) for r in out
                       if r.get("provider") == "gdstudio" and not r.get("pic")
                       and r.get("pic_id")]
            if _gd_ids:
                for r, pid in _gd_ids:
                    if pid in _gd_pic_cache:
                        r["pic"] = _gd_pic_cache[pid]
                _todo = [pid for r, pid in _gd_ids
                         if pid not in _gd_pic_cache][:4]
                if _todo:
                    def _resolve_gd_pics(ids):
                        from provider_gd import _gd_pic
                        for pid in ids:
                            try:
                                u = _gd_pic(pid)
                                if u:
                                    _gd_pic_cache[pid] = u
                            except Exception:
                                pass
                    threading.Thread(target=_resolve_gd_pics, args=(_todo,),
                                     daemon=True).start()
            # 正版优先排序：评分高的在前（盗版/翻唱/伴奏沉底）。
            # v2.9.57：score 随响应透出（key=score），App 端不再按 hot 重排
            # ——hot 语义跨源不可比（migu 播放数百万级 vs netease 0-100），
            # App 重排会把正版原曲压到聚合源翻唱后面（用户点单）。
            # v2.9.60：**QQ 引擎排序优先**（用户点单「按 QQ 音乐的搜索引擎」
            # ——QQ 自己把正版排第一）。qq 行按引擎原生 rank 先展示，
            # 其余源按 score 排在 qq 结果之后。
            out.sort(key=lambda r: (
                0 if r.get("_qq_rank") is not None else 1,
                r.get("_qq_rank") if r.get("_qq_rank") is not None else 0,
                -r["_score"],
            ))
            for r in out:
                r["score"] = round(r.pop("_score"), 1)
                r.pop("_qq_rank", None)  # 内部排序键，不外露
            try:
                have = {_track_identity(song) for song in _nav_search("", 1000)}
                for row in out:
                    title, artists = _track_identity(row)
                    row["installed"] = bool(title and artists and (title, artists) in have)
            except Exception as error:
                log(f"[search installed-mark] {error}")
            self._send(200, {"results": out})
        elif u.path == "/status":
            _gc_jobs()
            with _lock:
                self._send(200, {"jobs": [
                    {"key": k, "name": v["name"], "state": v["state"],
                     "title": v.get("title"), "artist": v.get("artist"),
                     **({"dl": v["dl"], "total": v["total"]}
                        if "dl" in v and v.get("total") else {}),
                     **({"error": v["error"]} if v.get("error") else {})}
                    for k, v in _jobs.items()
                ][-50:]})
        elif u.path == "/history":
            # v2.9.34「最近下载」页：终态下载记录（done/failed + error）
            self._send(200, {"history": _load_history()[:50]})
        elif u.path == "/yrc":
            # v2.9.74 逐字歌词：按歌名+歌手查 library/.yrc/ 下同名 sidecar。
            # /yrc?title=..&artist=.. -> {yrc: "<raw yrc>"} 或 {yrc: ""}（回退 LRC）。
            # yrc 在下载时随 mp3 一起落盘（download_one / jay 除外——周氏目录无 yrc）。
            title = _sanitize((q.get("title") or [""])[0])
            artist = _sanitize((q.get("artist") or [""])[0])
            text = ""
            if title and artist:
                p = YRC_DIR / f"{artist} - {title}.yrc"
                try:
                    if p.exists():
                        text = p.read_text(encoding="utf-8", errors="replace")
                except Exception:
                    text = ""
            self._send(200, {"yrc": text})
        elif u.path == "/yrc_batch":
            # v2.9.74 补拉工具用：POST {items:[{title,artist,id?}]} -> 逐条查
            # 网易 yrc（eapi）并落盘 sidecar。返回每条结果。也支持 GET 单条
            # ?fetch=1&title=&artist=&netease_id= 直接补拉。
            fetch = (q.get("fetch") or [""])[0]
            if fetch:
                title = _sanitize((q.get("title") or [""])[0])
                artist = _sanitize((q.get("artist") or [""])[0])
                nid = (q.get("netease_id") or [""])[0]
                ok = bool(title and artist and nid and _fetch_yrc_sidecar(title, artist, nid))
                self._send(200, {"ok": ok})
                return
            try:
                length = int(self.headers.get("Content-Length") or 0)
                body = json.loads(self.rfile.read(length) or b"{}")
            except Exception:
                body = {}
            items = body.get("items") or []
            results = []
            for it in items[:50]:
                t, a = sanitize(it.get("title") or ""), sanitize(it.get("artist") or "")
                nid = str(it.get("netease_id") or "")
                if not (t and a and nid):
                    results.append({"title": t, "ok": False, "reason": "bad params"})
                    continue
                p = YRC_DIR / f"{a} - {t}.yrc"
                if p.exists():
                    results.append({"title": t, "ok": True, "reason": "exists"})
                    continue
                ok = _fetch_yrc_sidecar(t, a, nid)
                results.append({"title": t, "ok": ok,
                                "reason": "" if ok else "no yrc / fetch failed"})
            self._send(200, {"results": results})
        elif u.path == "/suggestions":
            # 搜索联想（v2.9.34）：网易云 suggest 接口，歌名/歌手/专辑混合。
            # 周杰 -> 周杰伦（artists）/ 布拉格广场（songs, 含参与歌手）。
            kw = (q.get("kw") or [""])[0].strip()
            if not kw:
                self._send(200, {"suggestions": []})
                return
            try:
                cookie = _netease_cookie()
                req = urllib.request.Request(
                    "https://music.163.com/api/search/suggest/web?"
                    + urllib.parse.urlencode({"s": kw, "limit": 8}),
                    headers={"User-Agent": NETEASE_UA,
                             "Referer": "https://music.163.com/",
                             "Cookie": f"MUSIC_U={cookie}"})
                opener = urllib.request.build_opener(
                    urllib.request.ProxyHandler({}))
                d = json.loads(opener.open(req, timeout=6).read())
                r = d.get("result", {})
                sugg = []
                for a in r.get("artists", []):
                    sugg.append({"text": a.get("name", ""), "type": "artist"})
                for s in r.get("songs", []):
                    names = "/".join(ar.get("name", "") for ar in s.get("artists", []))
                    sugg.append({"text": " ".join(x for x in [s.get("name", ""), names] if x),
                                 "type": "song"})
                for al in r.get("albums", []):
                    sugg.append({"text": al.get("name", ""), "type": "album"})
                # 去重 + 封顶 10 条（artists 优先：输入「周杰」想到「周杰伦」）
                seen_text = set()
                sugg = [x for x in sugg
                        if not (x["text"] in seen_text or seen_text.add(x["text"]))][:10]
                self._send(200, {"suggestions": sugg})
            except Exception as e:
                log(f"[suggestions] {e}")
                self._send(200, {"suggestions": []})
        elif u.path == "/pic":
            # v2.9.60 封面代理：手机直连网易/QQ CDN 图片常失败（灰圆圈），
            # 统一改走 PC 侧转发。u 必须是 http(s) 图片链接，30s 超时，
            # 结果在内存缓存 1 小时，避免同一封面反复回源。
            raw = (q.get("u") or [""])[0]
            if not raw.startswith(("http://", "https://")):
                self._send(400, {"error": "bad url"})
                return
            key = raw
            now = time.time()
            with _pic_cache_lock:
                hit = _pic_cache.get(key)
                if hit and now - hit[0] < 3600:
                    data, ctype = hit[1], hit[2]
                else:
                    hit = None
            if hit is None:
                try:
                    req = urllib.request.Request(
                        raw, headers={"User-Agent": NETEASE_UA})
                    opener = urllib.request.build_opener(
                        urllib.request.ProxyHandler({}))
                    with opener.open(req, timeout=30) as resp:
                        data = resp.read()
                        ctype = resp.headers.get(
                            "Content-Type", "image/jpeg")
                    with _pic_cache_lock:
                        if len(_pic_cache) > 200:
                            _pic_cache.clear()
                        _pic_cache[key] = (now, data, ctype)
                except Exception as e:
                    log(f"[pic] {e}")
                    self._send(502, {"error": "fetch failed"})
                    return
            self.send_response(200)
            self.send_header("Content-Type", ctype)
            self.send_header("Content-Length", str(len(data)))
            self.send_header("Cache-Control", "max-age=3600")
            self.end_headers()
            self.wfile.write(data)
        else:
            self._send(404, {"error": "not found"})

    def do_DELETE(self):
        u = urllib.parse.urlparse(self.path)
        q = urllib.parse.parse_qs(u.query)
        if u.path == "/delete":
            sid = (q.get("id") or [""])[0]
            ok, msg = _delete_song(sid)
            self._send(200 if ok else 400, {"ok": ok, "msg": msg})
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
        if self.path == "/hidden":
            # v2.9.39 兼容保留：旧客户端还会推，直接空转（不再生效）。
            # 删除语义已改为服务端回收站（/song_trash 系列）。
            self._send(200, {"ok": True})
            return
        if self.path == "/hidden/unhide":
            self._send(200, {"ok": True})
            return
        if self.path == "/song_trash":
            # POST /song_trash {id} — 删除（移入回收目录）
            try:
                body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
                ok, msg = _song_trash(str(body.get("id", "")))
                self._send(200 if ok else 400, {"ok": ok, "msg": msg})
            except Exception as e:
                self._send(400, {"error": f"bad trash: {e}"})
            return
        if self.path == "/song_trash/restore":
            # POST /song_trash/restore {id} — 回收站恢复
            try:
                body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
                ok, msg = _song_restore(str(body.get("id", "")))
                self._send(200 if ok else 400, {"ok": ok, "msg": msg})
            except Exception as e:
                self._send(400, {"error": f"bad restore: {e}"})
            return
        if self.path == "/song_trash/purge":
            # POST /song_trash/purge {id} — 彻底删除（不可恢复）
            try:
                body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
                ok, msg = _song_purge(str(body.get("id", "")))
                self._send(200 if ok else 400, {"ok": ok, "msg": msg})
            except Exception as e:
                self._send(400, {"error": f"bad purge: {e}"})
            return
        if self.path == "/stats":
            # POST /stats {dev, snapshot} -> 覆盖保存该设备快照（幂等）
            try:
                body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
                dev = str(body.get("dev", "")).strip()
                snap = body.get("snapshot")
                if not dev or not isinstance(snap, dict):
                    self._send(400, {"error": "dev/snapshot required"})
                    return
                # v2.9.64：入库前净化（封顶截断）——旧加法口径产生的污染快照
                # （单歌上万次）不能再借推送回灌扩散
                _sanitize_snapshot(snap)
                snap["updated"] = int(time.time() * 1000)
                _save_stats(dev, snap)
                self._send(200, {"ok": True})
            except Exception as e:
                self._send(400, {"error": f"bad stats: {e}"})
            return
        if self.path.startswith("/upload_audio"):
            # 自定义音频上传：body=原始音频字节，元数据走 query
            # （multipart 在 http.server 上繁琐，App 端直接 PUT body 更简单）
            try:
                u = urllib.parse.urlparse(self.path)
                q = urllib.parse.parse_qs(u.query)
                length = int(self.headers.get("Content-Length", 0))
                if length > AUDIO_UPLOAD_MAX:
                    self._send(400, {"error": "file too large"})
                    return
                body = self.rfile.read(length) if length > 0 else b""
                code, resp = _handle_upload_audio(q, body)
                self._send(code, resp)
            except Exception as e:
                self._send(500, {"error": str(e)})
            return
        if self.path == "/trim_audio":
            # 曲库现有歌裁剪片段：{id, start, end, title?, artist?}
            try:
                body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
                code, resp = _handle_trim_audio(body)
                self._send(code, resp)
            except Exception as e:
                self._send(500, {"error": str(e)})
            return
        if self.path not in ("/download", "/download/selected"):
            self._send(404, {"error": "not found"})
            return
        try:
            body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
        except Exception:
            self._send(400, {"error": "bad json"})
            return
        provider, song_id = body.get("provider"), str(body.get("id", "")).strip()
        if (not isinstance(provider, str) or not song_id
                or provider not in ("qq", "jay", *ingest.PROVIDERS)):
            self._send(400, {"error": "provider/id required"})
            return
        requested = {field: str(body.get(field) or "").strip()
                     for field in ("title", "artist")}
        if self.path == "/download/selected" and not all(requested.values()):
            self._send(400, {"error": "title and artist required"})
            return
        keyword = str(body.get("kw") or "").strip()
        try:
            if provider == "qq" and all(requested.values()):
                pick = {"provider": provider, "id": song_id, **requested}
            elif provider == "jay":
                pick = provider_jay.catalog_track(song_id)
            else:
                if provider == "qq":
                    from provider_qq import qq_search
                    search = qq_search
                else:
                    search = ingest.PROVIDERS[provider]["search"]
                query = " ".join(filter(None, requested.values()))
                pick = None
                for search_keyword in dict.fromkeys(filter(None, (keyword, query))):
                    pick = next((row for row in search(search_keyword, 20)
                                 if str(row["id"]) == song_id), None)
                    if pick is not None:
                        break
                if pick is None and provider == "netease":
                    meta = ingest.netease_meta(song_id)
                    if meta.get("title"):
                        pick = {"provider": provider, "id": song_id,
                                "contentId": "", "songId": song_id, **meta}
        except Exception as error:
            log(f"[download lookup {provider}:{song_id}] {error}")
            self._send(502, {"error": "暂时无法核对所选歌曲，请重试"})
            return
        if pick is None or (all(requested.values()) and not _same_track(requested, pick)):
            self._send(404, {"error": "找不到所选歌曲，请重新搜索后下载"})
            return
        key = _job_key(provider, song_id)
        display = requested if all(requested.values()) else pick
        with _lock:
            existing = _jobs.get(key)
            already = existing is not None and existing["state"] == "downloading"
            if not already:
                _jobs[key] = {"name": f"{display['title']} - {display['artist']}",
                              "title": display["title"], "artist": display["artist"],
                              "state": "downloading"}
                _job_touch[key] = time.time()
                _job_done_at.pop(key, None)
        if not already:
            threading.Thread(target=_run_download, args=(provider, pick, key),
                             daemon=True).start()
        self._send(200, {"ok": True, "already": already})


# =====================================================================
# Web 管理页（/admin）：曲库排序（拖动）+ 搜索下载 + 网易云扫码登录。
# 纯静态 JS，fetch 本服务端点；手机/电脑浏览器直接开。
# =====================================================================
ADMIN_PAGE = """<!doctype html>
<html lang="zh"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1">
<title>曲库管理</title>
<style>
:root{--pri:#6750ff;--pri-soft:#eceaff;--bg:#f6f6fb;--card:#fff;--line:#e8e8f0;--txt:#1c1c28;--sub:#8a8a99}
*{box-sizing:border-box;-webkit-tap-highlight-color:transparent}
body{font-family:system-ui,-apple-system,'PingFang SC','Microsoft YaHei',sans-serif;margin:0;background:var(--bg);color:var(--txt)}
header{position:sticky;top:0;z-index:5;background:linear-gradient(135deg,#6750ff,#8e7bff);color:#fff;padding:14px 18px 16px}
header h1{margin:0;font-size:18px;font-weight:600;letter-spacing:.5px}
header .sub{font-size:12px;opacity:.85;margin-top:3px}
.wrap{max-width:680px;margin:0 auto;padding:12px 14px 90px}
.card{background:var(--card);border-radius:14px;padding:4px 6px;box-shadow:0 1px 4px rgba(40,40,80,.06);margin-bottom:12px}
.row{display:flex;align-items:center;gap:10px;padding:10px 10px;border-radius:10px;transition:background .15s}
.row:active{background:var(--pri-soft)}
.row+.row{border-top:1px solid var(--line)}
.cover{width:44px;height:44px;border-radius:8px;flex:none;background:linear-gradient(135deg,#d8d2ff,#b3a8ff);display:flex;align-items:center;justify-content:center;color:#fff;font-size:18px;overflow:hidden}
.cover img{width:100%;height:100%;object-fit:cover}
.meta{flex:1;min-width:0}
.meta b{display:block;font-size:14.5px;font-weight:600;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.meta span{font-size:12px;color:var(--sub);white-space:nowrap;overflow:hidden;text-overflow:ellipsis;display:block}
.iconbtn{border:0;background:none;color:var(--sub);padding:8px;border-radius:50%;cursor:pointer;font-size:18px;line-height:1}
.iconbtn.del:active{color:#e53935;background:#ffebee}
.iconbtn.drag{cursor:grab;touch-action:none;color:#c2c2d0}
.dragging{opacity:.45;background:var(--pri-soft)!important}
.tools{display:flex;gap:10px;margin-bottom:14px}
.tool{flex:1;background:var(--card);border:1px solid var(--line);border-radius:12px;padding:11px 4px;text-align:center;font-size:12.5px;color:var(--txt);cursor:pointer;box-shadow:0 1px 3px rgba(40,40,80,.05)}
.tool:active{background:var(--pri-soft);border-color:var(--pri)}
.tool .ic{font-size:20px;display:block;margin-bottom:3px}
.searchbar{display:flex;gap:8px;margin-bottom:10px}
.searchbar input{flex:1;border:1px solid var(--line);border-radius:10px;padding:10px 14px;font-size:14px;background:var(--card);outline:none}
.searchbar input:focus{border-color:var(--pri)}
.btn{border:0;border-radius:10px;padding:10px 18px;font-size:14px;background:var(--pri);color:#fff;cursor:pointer;font-weight:500}
.btn:disabled{background:#c5c0e8}
.badge{font-size:10px;padding:1px 6px;border-radius:8px;background:#fff3e0;color:#e65100;margin-left:5px;vertical-align:1px}
.stat{font-size:12px;color:var(--sub);padding:2px 10px 10px}
#toast{position:fixed;bottom:24px;left:50%;transform:translateX(-50%) translateY(20px);background:#2b2b38;color:#fff;padding:10px 20px;border-radius:24px;font-size:13px;opacity:0;transition:.25s;pointer-events:none;max-width:86%;z-index:20}
#toast.show{opacity:.96;transform:translateX(-50%) translateY(0)}
.sheet{position:fixed;inset:0;background:rgba(20,20,35,.45);z-index:15;display:none;align-items:center;justify-content:center;padding:20px}
.sheet.on{display:flex}
.sheet .panel{background:var(--card);width:100%;max-width:560px;border-radius:16px;padding:18px 18px 20px;max-height:82vh;overflow:auto;box-shadow:0 8px 32px rgba(20,20,50,.25)}
.sheet h3{margin:0 0 12px;font-size:16px}
.sheet .close{float:right;border:0;background:none;font-size:20px;color:var(--sub);cursor:pointer;padding:2px 6px}
#qrbox{text-align:center;padding:8px 0}
#qrbox img{background:#fff;padding:8px;border-radius:10px;border:1px solid var(--line)}
.hint{font-size:12.5px;color:var(--sub);line-height:1.6;margin:0 0 12px}
.empty{text-align:center;color:var(--sub);font-size:13px;padding:36px 0}
.resrow{display:flex;align-items:center;gap:10px;padding:9px 10px;border-radius:10px}
.resrow+.resrow{border-top:1px solid var(--line)}
.dlbtn{border:0;border-radius:8px;padding:7px 12px;font-size:12.5px;background:var(--pri);color:#fff;cursor:pointer;flex:none;min-width:52px}
.dlbtn:disabled{background:#c5c0e8}
.dlbtn.done{background:#e8f5e9;color:#2e7d32}
.dlbtn.vip{background:#fff3e0;color:#e65100}
</style>
</head><body>
<header>
 <h1>🎵 曲库管理</h1>
 <div class="sub" id="statsub">加载中…</div>
</header>
<div class="wrap">

 <div class="tools">
  <button class="tool" onclick="openDl()"><span class="ic">⬇️</span>搜索下载</button>
  <button class="tool" onclick="qrStart()"><span class="ic">🔑</span>网易云登录</button>
  <button class="tool" onclick="loadLib(true)"><span class="ic">🔄</span>刷新曲库</button>
 </div>

 <div id="lib"></div>
 <div class="stat" id="libstat"></div>
</div>

<!-- 搜索下载底部弹层 -->
<div class="sheet" id="dlSheet">
 <div class="panel">
  <button class="close" onclick="closeDl()">✕</button>
  <h3>搜索下载</h3>
  <div class="hint">酷狗咪咕网易云聚合，五源搜索正版优先；点「下载」提交给电脑后台（源失效自动换源），完成后回曲库刷新可见。</div>
  <div class="searchbar">
   <input id="q" placeholder="歌名 / 歌手（五源聚合）">
   <button class="btn" id="goBtn" onclick="doSearch()">搜索</button>
  </div>
  <div id="results"></div>
 </div>
</div>

<!-- 网易云登录底部弹层 -->
<div class="sheet" id="loginSheet">
 <div class="panel">
  <button class="close" onclick="document.getElementById('loginSheet').classList.remove('on')">✕</button>
  <h3>网易云登录</h3>
  <div class="hint">每月 VIP 生效期间扫一次码，VIP 歌即可直接下载入库（已入库的永久保留）。用<b>手机网易云 App</b> 扫下面的码。</div>
  <div id="qrbox"><button class="btn" onclick="qrStart()">生成登录二维码</button><div id="qrarea" style="margin-top:12px"></div><div id="qrmsg" class="stat" style="text-align:center"></div></div>
 </div>
</div>

<div id="toast"></div>
<script>
function toast(m){const t=document.getElementById('toast');t.textContent=m;t.classList.add('show');clearTimeout(t._h);t._h=setTimeout(()=>t.classList.remove('show'),2200)}
function esc(s){return (s||'').replace(/&/g,'&').replace(/</g,'<').replace(/>/g,'>').replace(/"/g,'"')}

// ================= 曲库：列表 + 拖动排序 + 删除 =================
let songs=[];
async function loadLib(showTip){
 try{
  const r=await fetch('/library');const j=await r.json();songs=j.songs;
  document.getElementById('statsub').textContent='共 '+songs.length+' 首 · 拖 ☰ 排序 · 删除后全端同步';
  renderLib();
  if(showTip)toast('已刷新');
 }catch(e){document.getElementById('statsub').textContent='加载失败：'+e}
}
function renderLib(){
 const box=document.getElementById('lib');box.innerHTML='';
 if(!songs.length){box.innerHTML='<div class="card"><div class="empty">曲库是空的</div></div>';return}
 const card=document.createElement('div');card.className='card';
 songs.forEach((s,i)=>{
  const d=document.createElement('div');d.className='row librow';d.dataset.i=i;
  d.innerHTML='<span class="iconbtn drag" title="拖动排序">☰</span>'
   +'<div class="cover"><img src="http://'+location.host.split(':')[0]+':4533/rest/getCoverArt.view?u=admin&p=admin123&v=1.16.1&c=web&id='+encodeURIComponent(s.id)+'&size=80" onerror="this.parentNode.textContent=\\u266a"></div>'
   +'<div class="meta"><b>'+esc(s.title)+'</b><span>'+esc(s.artist)+'</span></div>'
   +'<button class="iconbtn del" title="删除">🗑</button>';
  const grip=d.querySelector('.drag');
  grip.addEventListener('pointerdown',e=>startDrag(e,d));
  d.querySelector('.del').onclick=()=>delSong(s);
  card.appendChild(d);
 });
 box.appendChild(card);
 document.getElementById('libstat').textContent='拖 ☰ 调整顺序，手机 App 下拉刷新即生效';
}
// 删除：二次确认（3 秒内再点一次即执行）
let _pendingDel=null;
function delSong(s){
 if(_pendingDel===s.id){
  doDelete(s);_pendingDel=null;return;
 }
 _pendingDel=s.id;
 toast('再点一次 🗑 确认删除「'+s.title+'」');
 setTimeout(()=>{if(_pendingDel===s.id)_pendingDel=null},3000);
}
async function doDelete(s){
 try{
  const r=await fetch('/delete?id='+encodeURIComponent(s.id),{method:'DELETE'});
  const j=await r.json();
  if(j.ok){songs=songs.filter(x=>x.id!==s.id);renderLib();document.getElementById('statsub').textContent='共 '+songs.length+' 首 · 已删除「'+s.title+'」';}
  else toast('删除失败：'+j.msg);
 }catch(e){toast('删除失败：'+e)}
}
// 拖动排序（pointer 事件，手机/鼠标通用）
let dragEl=null;
function startDrag(e,el){
 e.preventDefault();
 dragEl=el;el.classList.add('dragging');
 const startY=e.clientY;
 let curIdx=+el.dataset.i;
 const rowH=el.offsetHeight+1;
 el.setPointerCapture(e.pointerId);
 const onMove=ev=>{
  if(!dragEl)return;
  const dy=ev.clientY-startY;
  let target=Math.round(curIdx+dy/rowH);
  target=Math.max(0,Math.min(songs.length-1,target));
  if(target===curIdx)return;
  const item=songs.splice(curIdx,1)[0];songs.splice(target,0,item);
  curIdx=target;
  dragEl=null;
  renderLib();
  const el2=document.querySelector('.librow[data-i="'+curIdx+'"]');
  if(el2){el2.classList.add('dragging');dragEl=el2}
 };
 const onUp=()=>{
  const el2=dragEl;
  dragEl=null;
  if(el2)el2.classList.remove('dragging');
  saveOrder();
  window.removeEventListener('pointermove',onMove);
  window.removeEventListener('pointerup',onUp);
 };
 window.addEventListener('pointermove',onMove);
 window.addEventListener('pointerup',onUp);
}
let _saveT=null;
function saveOrder(){
 clearTimeout(_saveT);
 _saveT=setTimeout(()=>fetch('/order',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({order:songs.map(s=>s.id)})}).then(()=>toast('顺序已保存')),400);
}

// ================= 搜索下载弹层 =================
function openDl(){document.getElementById('dlSheet').classList.add('on');document.getElementById('q').focus()}
function closeDl(){document.getElementById('dlSheet').classList.remove('on')}
document.getElementById('dlSheet').addEventListener('click',e=>{if(e.target.id==='dlSheet')closeDl()});
document.getElementById('q').addEventListener('keydown',e=>{if(e.key==='Enter')doSearch()});
async function doSearch(){
 const kw=document.getElementById('q').value.trim();if(!kw)return;
 const go=document.getElementById('goBtn');go.disabled=true;go.textContent='搜索中';
 document.getElementById('results').innerHTML='<div class="empty">搜索中…</div>';
 try{
  const r=await fetch('/search?kw='+encodeURIComponent(kw));const j=await r.json();
  const box=document.getElementById('results');box.innerHTML='';
  (j.results||[]).forEach(x=>{
   const d=document.createElement('div');d.className='resrow';
   d.innerHTML='<div class="meta"><b>'+esc(x.title)+(x.fee==1||x.fee==8?'<span class="badge">VIP</span>':'')+'</b><span>'+esc(x.artist)+' · '+esc(x.album)+' · '+esc(x.provider)+'</span></div>';
   const b=document.createElement('button');b.className='dlbtn';b.textContent='下载';
   if(x.fee==1||x.fee==8)b.classList.add('vip');
   b.onclick=()=>{
    if(b.disabled)return;
    b.disabled=true;b.textContent='提交中';
    fetch('/download',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({provider:x.provider,id:x.id,kw:kw,title:x.title,artist:x.artist})})
    .then(async response=>{
     if(!response.ok){const error=await response.json();throw new Error(error.error||'提交失败');}
     b.textContent='下载中';toast('已提交：'+x.title);
    })
    .catch(error=>{b.disabled=false;b.textContent='下载';toast(error.message)});
   };
   d.appendChild(b);box.appendChild(d);
  });
  if(!(j.results||[]).length)box.innerHTML='<div class="empty">无结果</div>';
 }catch(e){document.getElementById('results').innerHTML='<div class="empty">搜索失败：'+e+'</div>'}
 finally{go.disabled=false;go.textContent='搜索'}
}

// ================= 网易云扫码 =================
let _qrPoll=null;
function qrStart(){
 document.getElementById('loginSheet').classList.add('on');
 document.getElementById('qrarea').innerHTML='';
 fetch('/qr_start');
 clearInterval(_qrPoll);
 _qrPoll=setInterval(async()=>{
  try{
   const j=await (await fetch('/qr_state')).json();
   document.getElementById('qrmsg').textContent=j.msg||'';
   if(j.status==='waiting'&&!document.getElementById('qrimg')){
    document.getElementById('qrarea').innerHTML='<img id="qrimg" src="/qr.png?'+Date.now()+'" width="220">';
   }else if(j.msg&&j.msg.includes('刷新')&&document.getElementById('qrimg')){
    document.getElementById('qrimg').src='/qr.png?'+Date.now();
   }
   if(j.status==='done'||j.status==='failed'){
    clearInterval(_qrPoll);
    if(j.status==='done'){document.getElementById('qrarea').innerHTML='<p style="color:green;font-size:15px">✅ 登录成功，可以关闭本页</p>';document.getElementById('qrmsg').textContent=''}
   }
  }catch(e){}
 },2000);
}

loadLib();
</script></body></html>"""
if __name__ == "__main__":
    _redirect_stdio()
    if hasattr(sys.stdout, "reconfigure"):
        try:
            sys.stdout.reconfigure(encoding="utf-8", errors="replace")
        except Exception:
            pass
    # 双实例互斥（2026-11-19 下载幻觉 2.0 事故）：Windows 默认 SO_REUSEADDR
    # 允许两个进程同时 LISTEN 同一端口，请求被随机分给新旧实例——旧实例没有
    # 扫描钩子/历史接口，出现「下载成功但曲库没有、最近下载查不到」的锁死。
    # 绑定失败即说明已有实例在跑，本进程直接退出。
    try:
        srv = ThreadingHTTPServer(("0.0.0.0", 45332), Handler)
    except OSError as e:
        log(f"port 45332 already in use ({e}); another instance is running, exiting.")
        sys.exit(0)
    log(f"download server on 0.0.0.0:45332, library={LIB}")
    srv.serve_forever()
