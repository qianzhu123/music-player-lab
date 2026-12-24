#!/usr/bin/env python3
"""GDStudio aggregator API client: free, no login needed.
Search returns multi-source results (netease/joox); url gives a direct mp3 link.
VIP-only originals may return an empty url — caller must fall back.
"""
from __future__ import annotations

import re
import threading
import time
import urllib.error
import urllib.parse
import urllib.request

import json as _json

API = "https://music-api.gdstudio.xyz/api.php"

UA = ("Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
      "(KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36")

# v2.9.75 circuit breaker: when the aggregator site is down (HTTP 5xx, like
# the 2026-12-22 521 outage), stop hammering it - every search/download paid
# ~6s of retries. After 2 consecutive hard failures, skip all gd calls for
# 10 minutes and fail fast instead.
_break_until = 0.0
_break_fails = 0
_break_lock = threading.Lock()
_BREAK_THRESHOLD = 2
_BREAK_COOLDOWN = 600.0


def _breaker_open() -> bool:
    with _break_lock:
        return time.time() < _break_until


def _breaker_record(ok: bool) -> None:
    global _break_until, _break_fails
    with _break_lock:
        if ok:
            _break_fails = 0
            return
        _break_fails += 1
        if _break_fails >= _BREAK_THRESHOLD:
            _break_until = time.time() + _BREAK_COOLDOWN
            _break_fails = 0


def _get(params: dict, timeout: int = 25, tries: int = 4):
    """Call the aggregator API with incremental retries (transient SSL EOF /
    connection cuts hit ~30% of requests). 4 failed tries raise to the caller.
    v2.9.75: circuit breaker - on a site-wide outage (5xx) 2 consecutive
    failures open a 10-minute cooldown during which calls fail fast instead
    of stalling every search/download with 4 retry rounds."""
    if _breaker_open():
        raise RuntimeError("gdstudio circuit open (site down recently)")
    url = API + "?" + urllib.parse.urlencode(params)
    last: Exception | None = None
    hard_down = False
    for i in range(tries):
        req = urllib.request.Request(url, headers={"User-Agent": UA})
        try:
            with urllib.request.urlopen(req, timeout=timeout) as r:
                body = _json.loads(r.read().decode("utf-8", "replace"))
                _breaker_record(True)
                return body
        except urllib.error.HTTPError as e:  # noqa: BLE001
            last = e
            if e.code >= 500:  # origin/site down, retrying will not help
                hard_down = True
                # v2.9.76: a 5xx is site-wide - open the breaker immediately
                # (incident 2026-12-24: cold breaker + 4-try ladder stalled
                # every search ~15s and blew the app's 20s search timeout)
                _breaker_record(False)
                break
            if i < tries - 1:
                time.sleep(0.6 * (i + 1))
        except Exception as e:  # noqa: BLE001 - retry any transient net error
            last = e
            if i < tries - 1:
                time.sleep(0.6 * (i + 1))
    if not hard_down:
        _breaker_record(False)
    raise last  # type: ignore[misc]


def _gd_pic(pic_id) -> str:
    """Resolve gd pic_id -> netease CDN URL (v2.9.34). Fails soft."""
    if not pic_id:
        return ""
    try:
        d = _get({"types": "pic", "source": "netease", "id": str(pic_id), "size": 300})
        return (d or {}).get("url") or ""
    except Exception:
        return ""


def gd_search(keyword: str, limit: int = 8) -> list[dict]:
    """Search netease source via aggregator. Normalizes to ingest pick format.

    ⚠️ 性能（2026-11-20）：_gd_pic 每行一次聚合 API 调用（8 行串行 8.8s），
    已移出搜索路径——gd 行 pic 留空走 App 端图标兜底。要封面时用
    resolve_pic 单行解析（详情/下载路径调用）。"""
    d = _get({"types": "search", "source": "netease", "name": keyword,
              "count": limit, "pages": 1})
    out = []
    for r in d if isinstance(d, list) else []:
        artists = r.get("artist") or []
        out.append({
            "provider": "gdstudio",
            "id": str(r["id"]),
            "title": r.get("name") or "",
            "artist": " / ".join(artists) if artists else "",
            "album": r.get("album") or "",
            "pic": "",  # see docstring: per-row pic API too slow for search
            "pic_id": str(r.get("pic_id") or ""),
            "fee": 0,
            "hot": None,
            # 提示下载端这是聚合源直链下载（listen 走 gd_url）
            "contentId": "",
            "_gd": True,
        })
    return out


def gd_url(song_id: str, br: int = 320) -> str | None:
    """Resolve a direct mp3 link. Returns None when the song has no open link."""
    try:
        d = _get({"types": "url", "source": "netease", "id": song_id, "br": br})
    except Exception:
        return None
    url = (d or {}).get("url") or ""
    return url or None


def gd_lyric(song_id: str) -> str:
    try:
        d = _get({"types": "lyric", "source": "netease", "id": song_id})
    except Exception:
        return ""
    return (d or {}).get("lyric") or ""
