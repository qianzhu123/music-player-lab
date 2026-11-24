# -*- coding: utf-8 -*-
"""QQ Music search provider — metadata layer only (no download).

Search: c.y.qq.com/soso/fcgi-bin/client_search_cp (classic new_json=0
param set) — sign-free, code 0, rows carry songname/singer/albumname/
albummid/interval. Verified 2026-11-25: new_json=1 / musicu.fcg
DoSearchForQQMusicDesktop (2001) / GetSearchByKey (500003) all FAIL;
only new_json=0 works.

Covers: https://y.gtimg.cn/music/photo_new/T002R300x300M000{albummid}.jpg
(verified 200 with real albummids).

Downloads are NOT served here — download_server routes provider=="qq"
to gdstudio by keyword (existing behaviour), so this provider only
enriches search results with reliable QQ covers + durations.
"""
from __future__ import annotations

import json
import urllib.parse
import urllib.request

_opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
_UA = ("Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
       "Chrome/120 Safari/537.36")


def qq_search(kw: str, limit: int = 8) -> list[dict]:
    qs = urllib.parse.urlencode({
        "w": kw, "format": "json", "p": 1, "n": str(limit),
        "new_json": 0, "cr": 1, "fl": 0,
    })
    req = urllib.request.Request(
        "https://c.y.qq.com/soso/fcgi-bin/client_search_cp?" + qs,
        headers={"Referer": "https://y.qq.com/", "User-Agent": _UA})
    with _opener.open(req, timeout=10) as r:
        d = json.loads(r.read().decode("utf-8", "replace"))
    if d.get("code") != 0:
        return []
    out = []
    for it in (d.get("data") or {}).get("song", {}).get("list") or []:
        albummid = it.get("albummid") or ""
        singer = "/".join(s.get("name", "") for s in it.get("singer") or [])
        out.append({
            "provider": "qq",
            "id": str(it.get("songmid") or it.get("songid") or ""),
            "title": it.get("songname") or "",
            "artist": singer,
            "album": it.get("albumname") or "",
            "pic": ("https://y.gtimg.cn/music/photo_new/"
                    f"T002R300x300M000{albummid}.jpg") if albummid else "",
            "artist_pic": "",
            "fee": 0,
            "hasSQ": False,
            "duration": int(it.get("interval") or 0) or None,  # seconds
        })
    return out
