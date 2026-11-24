# -*- coding: utf-8 -*-
"""Kuwo provider — 逆向自音悦 App（re-lab/yinyue-apk，AGENTS.md §3/§4）。

零签名链（结论 a）：
  搜索 search.kuwo.cn/r.s  — 须 r=search/search&ft=music&rformat=json（老
    r=search/list 已 nores）；返回单引号 pseudo-json，ast 解析兜底。
  取链 mobi.kuwo.cn/mobi.s — type=convert_url_with_sign，br=2000kflac 可拿
    无损直链（无防盗链，裸 HTTP 可下载）。
算法出处：re-lab/yinyue-apk/yinyue_dl.py（e2e 已验证）。
"""
from __future__ import annotations

import ast
import json
import re
import urllib.parse
import urllib.request

# 本机 Clash TUN 会劫持 DNS/代理，国内直连必须绕开系统代理
_opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
UA_ANDROID = ("Mozilla/5.0 (Linux; Android 12) AppleWebKit/537.36 "
              "Chrome/91 Mobile Safari/537.36")


def _get(url: str, timeout: int = 10) -> str:
    req = urllib.request.Request(url, headers={"User-Agent": UA_ANDROID})
    with _opener.open(req, timeout=timeout) as r:
        return r.read().decode("utf-8", "replace")


def kuwo_search(kw: str, limit: int = 10) -> list[dict]:
    qs = urllib.parse.urlencode({
        "all": kw, "ft": "music", "rformat": "json", "encoding": "utf8",
        "pn": "0", "rn": str(limit), "r": "search/search",
        "user": "351564826140493", "prod": "kwplayer_ar_9.3.7.5", "corp": "kuwo",
    })
    body = _get("http://search.kuwo.cn/r.s?" + qs)
    m = re.search(r"\{.*\}", body, re.S)
    if not m:
        return []
    raw = m.group(0).replace("&nbsp;", " ")
    try:
        d = json.loads(raw)
    except json.JSONDecodeError:
        d = ast.literal_eval(raw)
    abslist = d.get("abslist") or (d.get("data") or {}).get("abslist") or []
    out = []
    for it in abslist:
        rid = it.get("DC_TARGETID") or it.get("MVPAY") or it.get("rid")
        if not rid:
            continue
        minfo = it.get("N_MINFO") or ""
        # album art (v2.9.34): r.s gives a CDN-relative path; empty on many
        # rows -> app falls back to artist pic, then icon.
        # v2.9.55 fix: web_albumpic_short already includes a size segment
        # ("120/s4s16/..."), so prefixing "/300/" doubled it -> CDN 404.
        # Strip the leading size segment and build the URL ourselves;
        # https img2 is app-safe (cleartext-free, verified 200).
        _ap = it.get("web_albumpic_short") or ""
        _appic = ("https://img2.kuwo.cn/star/albumcover/300/"
                  + re.sub(r"^\d+/", "", _ap)) if _ap else ""
        _hp = it.get("web_artistpic_short") or ""
        _hppic = ("https://img2.kuwo.cn/star/starheads/120/"
                  + re.sub(r"^\d+/", "", _hp)) if _hp else ""
        out.append({
            "provider": "kuwo",
            "id": str(rid),
            "title": re.sub(r"<[^>]+>", "", it.get("SONGNAME") or it.get("NAME") or ""),
            "artist": re.sub(r"<[^>]+>", "", it.get("ARTIST") or ""),
            "album": re.sub(r"<[^>]+>", "", it.get("ALBUMNAME") or it.get("ALBUM") or ""),
            "pic": _appic,
            "artist_pic": _hppic,
            "fee": 0,
            "hasSQ": "bitrate:2000" in minfo or "bitrate:999" in minfo,
            "duration": int(it.get("DURATION") or 0) or None,  # seconds
        })
    return out


def kuwo_url(rid: str, quality: str = "2000kflac") -> str | None:
    """取直链。2000kflac 失败时调用方自行降级 192kmp3。"""
    qs = urllib.parse.urlencode({
        "f": "web", "user": "0", "source": "kwplayercar_ar_6.0.0.9_B_jiakong_vh.apk",
        "type": "convert_url_with_sign", "br": quality, "sig": "0", "rid": str(rid),
    })
    try:
        body = _get("http://mobi.kuwo.cn/mobi.s?" + qs)
        d = json.loads(body)
        if d.get("code") == 200:
            return (d.get("data") or {}).get("url")
    except Exception:
        return None
    return None


def _listen(rid, _content_id, tone, has_sq: bool = False):
    """ingest listen 契约：优先无损（搜索时带 hasSQ 标记），失败降级 mp3。"""
    if has_sq:
        u = kuwo_url(rid, "2000kflac")
        if u:
            return u
    return kuwo_url(rid, "192kmp3")


def _meta(pick: dict) -> dict:
    return {
        "title": pick.get("title") or "",
        "artist": pick.get("artist") or "",
        "album": pick.get("album") or "",
    }
