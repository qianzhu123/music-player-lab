#!/usr/bin/env python3
"""GDStudio aggregator API client: free, no login needed.
Search returns multi-source results (netease/joox); url gives a direct mp3 link.
VIP-only originals may return an empty url — caller must fall back.
"""
from __future__ import annotations

import re
import time
import urllib.parse
import urllib.request

import json as _json

API = "https://music-api.gdstudio.xyz/api.php"

UA = ("Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
      "(KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36")


def _get(params: dict, timeout: int = 25, tries: int = 4):
    """聚合 API 偶发 SSL EOF（实测 ~30% 请求被掐断，GFW/链路抖动）——
    统一在此重试，间隔递增；4 次全挂才抛给上层。"""
    url = API + "?" + urllib.parse.urlencode(params)
    last: Exception | None = None
    for i in range(tries):
        req = urllib.request.Request(url, headers={"User-Agent": UA})
        try:
            with urllib.request.urlopen(req, timeout=timeout) as r:
                return _json.loads(r.read().decode("utf-8", "replace"))
        except Exception as e:  # noqa: BLE001 - retry any transient net error
            last = e
            if i < tries - 1:
                time.sleep(0.6 * (i + 1))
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
