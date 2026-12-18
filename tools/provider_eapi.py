# -*- coding: utf-8 -*-
"""Netease eapi provider — 逆向自音悦 App（re-lab/yinyue-apk，AGENTS.md §3）。

eapi = 网易设备端 API（区别于 web API + MUSIC_U）：
  明文 = path -36cd479b6b5- json -36cd479b6b5- md5('nobody'+path+'use'+json+'md5forencrypt')
  body = params=<AES-128-ECB(key='e82ckenh8dichen8') 后的 HEX 大写>
免 cookie 拿 320k 直链（与 provider_netease 的 MUSIC_U 通道互补）。
算法出处：re-lab/yinyue-apk/yinyue_dl.py（e2e 已验证）。
"""
from __future__ import annotations

import hashlib
import json
import urllib.request

EAPI_KEY = b"e82ckenh8dichen8"
_opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
UA_ANDROID = ("Mozilla/5.0 (Linux; Android 12) AppleWebKit/537.36 "
              "Chrome/91 Mobile Safari/537.36")


def _post(path: str, payload: dict, url: str) -> dict:
    from Crypto.Cipher import AES  # pycryptodome
    text = json.dumps(payload, separators=(",", ":"))
    digest = hashlib.md5(
        ("nobody" + path + "use" + text + "md5forencrypt").encode()).hexdigest()
    msg = (path + "-36cd479b6b5-" + text + "-36cd479b6b5-" + digest).encode()
    pad = 16 - len(msg) % 16
    msg += bytes([pad]) * pad
    hexed = AES.new(EAPI_KEY, AES.MODE_ECB).encrypt(msg).hex().upper()
    req = urllib.request.Request(
        url, data=("params=" + hexed).encode(), method="POST",
        headers={"User-Agent": UA_ANDROID,
                 "Content-Type": "application/x-www-form-urlencoded"})
    with _opener.open(req, timeout=10) as r:
        return json.loads(r.read().decode("utf-8", "replace"))


def eapi_search(kw: str, limit: int = 10) -> list[dict]:
    d = _post("/api/cloudsearch/pc",
              {"s": kw, "type": 1, "limit": limit, "total": True, "offset": 0},
              "http://interface.music.163.com/eapi/batch")
    out = []
    for s in ((d.get("result") or {}).get("songs")) or []:
        out.append({
            "provider": "eapi",
            "id": str(s.get("id")),
            "title": s.get("name") or "",
            "artist": ",".join(a.get("name", "") for a in (s.get("ar") or [])),
            "album": (s.get("al") or {}).get("name") or "",
            # album art for search rows (v2.9.34): al.picUrl comes free in
            # cloudsearch payload — no extra request needed
            "pic": (s.get("al") or {}).get("picUrl") or "",
            "fee": s.get("fee", 0),
            # pop 0-100 热度（正版原曲通常 100，翻唱/翻制 60-80）：
            # /search 排序与「正版原曲」徽标的数据源
            "hot": int(float(s.get("pop") or 0)),
            "duration": (int(s["dt"]) // 1000) if s.get("dt") else None,  # ms->s
        })
    return out


def eapi_url(song_id: str, br: int = 320000) -> str | None:
    try:
        d = _post("/api/song/enhance/player/url",
                  {"ids": f"[{song_id}]", "br": br},
                  "http://interface.music.163.com/eapi/song/enhance/player/url")
        data = d.get("data") or []
        if not data:
            return None
        info = data[0]
        if not info.get("url"):
            return None
        # ⚠️ 免 cookie 通道对 VIP 曲给的是 30s 试听片段（freeTrialInfo 标注），
        # 不是完整曲——按 None 处理，让上层换源兜底找真音源
        if info.get("freeTrialInfo"):
            return None
        return info["url"]
    except Exception:
        return None


def _listen(sid, _content_id, _tone):
    return eapi_url(sid, 320000)


def eapi_yrc(song_id: str | int) -> str:
    """Word-level lyrics (yrc) via eapi lyric v1. Returns raw yrc payload or ''.

    Format: one line per sentence, header meta lines are JSON objects,
    timed lines look like "[24880,6780](24880,570,0)泪(25450,840,0)水..."
    — line start ms + duration, then per-word (startMs,durMs,0) + char.
    Coverage is spotty (label-dependent: JJ Lin has it, Jay Chou doesn't);
    callers must fall back to line-level LRC when empty.
    """
    try:
        d = _post("/api/song/lyric/v1",
                  {"id": str(song_id), "cp": False, "lv": 0, "kv": 0,
                   "tv": -1, "rv": -1, "yv": 1, "ytv": 0, "yrv": 0},
                  "http://interface.music.163.com/eapi/song/lyric/v1")
        y = d.get("yrc") or {}
        return (y.get("lyric") if isinstance(y, dict) else y) or ""
    except Exception:
        return ""


def _meta(pick: dict) -> dict:
    # 标题/歌手/专辑来自搜索结果；歌词复用 provider_netease 的 web 歌词接口
    meta = {
        "title": pick.get("title") or "",
        "artist": pick.get("artist") or "",
        "album": pick.get("album") or "",
    }
    try:
        from provider_netease import netease_lyric
        lrc = netease_lyric(pick["id"])
        if lrc:
            meta["_lrc_text"] = lrc
    except Exception:
        pass
    return meta
