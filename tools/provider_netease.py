"""NetEase (网易云音乐) provider: search, metadata, stream URL.

Free tier (no login): resolves fee=0 tracks at 128k. Songs with fee=1/8
require a logged-in cookie (MUSIC_U). Pass it via --cookie or the
NETEASE_COOKIE env var to unlock them.
"""
from __future__ import annotations

import json
import urllib.error
import urllib.parse
import urllib.request

UA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/120.0 Safari/537.36"
HEADERS = {"User-Agent": UA, "Referer": "https://music.163.com/"}


def _post_json(url: str, data: dict) -> dict:
    body = urllib.parse.urlencode(data).encode()
    req = urllib.request.Request(url, data=body, headers=HEADERS)
    return json.loads(urllib.request.urlopen(req, timeout=20).read())


def _get_json(url: str) -> dict:
    req = urllib.request.Request(url, headers=HEADERS)
    return json.loads(urllib.request.urlopen(req, timeout=20).read())


def netease_search(keyword: str, limit: int = 10) -> list[dict]:
    q = urllib.parse.quote(keyword)
    d = _get_json_retry(f"https://music.163.com/api/search/get/web?s={q}&type=1&limit={limit}")
    out = []
    for s in d.get("result", {}).get("songs", [])[:limit]:
        out.append(
            {
                "provider": "netease",
                "id": s["id"],
                "contentId": "",
                "songId": s["id"],
                "title": s["name"],
                "artist": "/".join(a["name"] for a in s.get("artists", [])),
                "album": s.get("album", {}).get("name", ""),
                "pic": s.get("album", {}).get("picUrl", ""),  # v2.9.34: row art
                "fee": s.get("fee"),
                "duration": (s["duration"] // 1000) if s.get("duration") else None,  # ms->s
            }
        )
    # 热度标注（区分同名翻唱/非正版）：song/detail 批量拿 popularity(0-100)，
    # 正版原曲通常 100，翻唱/翻制 60-80。失败静默（缺 hot 只影响展示）。
    # v2.9.34：web 搜索接口不带 picUrl，同一响应顺带补封面。
    try:
        ids = urllib.parse.quote(json.dumps([r["id"] for r in out], separators=(",", ":")))
        d2 = _get_json(f"https://music.163.com/api/song/detail?ids={ids}")
        detail = {t["id"]: t for t in d2.get("songs", []) if "id" in t}
        for r in out:
            t = detail.get(r["id"])
            if not t:
                continue
            if t.get("popularity") is not None:
                r["hot"] = int(t["popularity"])  # 0-100
            pic = ((t.get("album") or {}).get("picUrl")) or ""
            if pic:
                r["pic"] = pic
    except Exception:
        pass
    return out


def netease_meta(song_id: int | str) -> dict:
    d = _get_json(f"https://music.163.com/api/song/detail?ids=%5B{song_id}%5D")
    t = (d.get("songs") or [{}])[0]
    return {
        "title": t.get("name"),
        "artist": "/".join(a["name"] for a in t.get("artists", [])),
        "album": t.get("album", {}).get("name", ""),
        "cover": t.get("album", {}).get("picUrl", ""),
        "lrc_url": "",
        "fee": t.get("fee"),
    }


def netease_url(song_id: int | str, br: int = 320000, cookie: str = "") -> tuple[str | None, str]:
    """Resolve stream URL. Returns (url, ext). cookie = bare MUSIC_U value."""
    headers = dict(HEADERS)
    if cookie:
        headers["Cookie"] = cookie if cookie.startswith("MUSIC_U=") else f"MUSIC_U={cookie}"
    body = urllib.parse.urlencode({"ids": f"[{song_id}]", "br": str(br)}).encode()
    req = urllib.request.Request(
        "https://music.163.com/api/song/enhance/player/url", data=body, headers=headers
    )
    d = json.loads(urllib.request.urlopen(req, timeout=20).read())
    info = (d.get("data") or [{}])[0]
    url = info.get("url")
    if not url:
        return None, ""
    # 免登录/VIP 过期账号有时拿到 30s 试听片段（freeTrialInfo 标注）——当 None
    if info.get("freeTrialInfo"):
        return None, ""
    ext = info.get("type") or url.rsplit(".", 1)[-1].split("?")[0] or "mp3"
    return url, ext


def netease_lyric(song_id: int | str) -> str:
    try:
        d = _get_json(f"https://music.163.com/api/song/lyric?id={song_id}&lv=1&kv=1&tv=-1")
        return d.get("lrc", {}).get("lyric", "")
    except Exception:
        return ""


def _get_json_retry(url: str, tries: int = 3, base_delay: float = 4.0) -> dict:
    """GET with retry on netease 405 rate-limit."""
    import time
    for i in range(tries):
        try:
            return _get_json(url)
        except urllib.error.HTTPError as e:
            if e.code == 405 and i < tries - 1:
                time.sleep(base_delay * (i + 1))
                continue
            raise
    return {}
