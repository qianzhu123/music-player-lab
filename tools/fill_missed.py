#!/usr/bin/env python3
"""Resolve + download remaining missed songs using the full browser cookie jar.

Search with full cookie jar bypasses the 405 rate-limit that hits bare
requests. URLs resolved this way download fine (browser-bound URL minting).
"""
from __future__ import annotations

import json
import os
import sys
import time
import urllib.parse
import urllib.request
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
import ingest
from provider_netease import netease_meta, netease_lyric

FULL_COOKIE = Path(__file__).parent.parent / "temp" / "full_cookie.txt"
UA = "Mozilla/5.0 (Windows NT 10.0) Chrome/120.0"


def search_full(query: str, limit: int = 5) -> list[dict]:
    q = urllib.parse.quote(query)
    req = urllib.request.Request(
        f"https://music.163.com/api/search/get/web?s={q}&type=1&limit={limit}",
        headers={"User-Agent": UA, "Referer": "https://music.163.com/",
                 "Cookie": FULL_COOKIE.read_text(encoding="utf-8").strip()},
    )
    d = json.loads(urllib.request.urlopen(req, timeout=20).read())
    if d.get("code") != 200:
        return []
    return d.get("result", {}).get("songs", [])


def resolve_url(song_id: int, music_u: str) -> str | None:
    # MUST resolve with the FULL browser cookie jar: MUSIC_U-only resolution
    # mints URLs that 403 on download (session-bound URL minting).
    body = urllib.parse.urlencode({"ids": f"[{song_id}]", "br": "320000"}).encode()
    req = urllib.request.Request(
        "https://music.163.com/api/song/enhance/player/url", data=body,
        headers={"User-Agent": UA, "Referer": "https://music.163.com/",
                 "Cookie": FULL_COOKIE.read_text(encoding="utf-8").strip()},
    )
    d = json.loads(urllib.request.urlopen(req, timeout=20).read())
    return ((d.get("data") or [{}])[0].get("url"))


def norm(s: str) -> str:
    return (s or "").lower().replace(" ", "")


def main(missed_file: str, out_dir: str = "library"):
    missed = json.loads(Path(missed_file).read_text(encoding="utf-8"))
    env = {k.strip(): v for k, v in (l.strip().split("=", 1)
            for l in (Path(__file__).parent.parent / ".env").read_text(encoding="utf-8").splitlines() if "=" in l)}
    music_u = env["NETEASE_COOKIE"]
    ok, miss = 0, []
    for i, m in enumerate(missed, 1):
        sp = m.rsplit(" ", 1)
        title, artist = (sp[0], sp[1]) if len(sp) == 2 else (m, "")
        print(f"[{i}/{len(missed)}] {title} - {artist}")
        try:
            songs = search_full(f"{title} {artist}", 5)
        except Exception as e:
            print(f"  search err: {e}")
            time.sleep(5)
            songs = search_full(f"{title} {artist}", 5)
        pick = None
        for sg in songs:
            if not (norm(sg["name"]) in norm(title) or norm(title) in norm(sg["name"])):
                continue
            arts = [norm(a["name"]) for a in sg.get("artists", [])]
            w = norm(artist)
            if not (any(a in w or w in a for a in arts)):
                continue
            pick = sg
            break
        if not pick:
            print("  no match")
            miss.append(m)
            time.sleep(3)
            continue
        url = resolve_url(pick["id"], music_u)
        if not url:
            print(f"  no url for id={pick['id']}")
            miss.append(m)
            time.sleep(3)
            continue
        meta = netease_meta(pick["id"])
        try:
            lrc = netease_lyric(pick["id"])
        except Exception:
            lrc = ""
        if lrc:
            meta["_lrc_text"] = lrc
        meta["title"] = pick["name"]
        meta["artist"] = "/".join(a["name"] for a in pick.get("artists", []))
        prov = dict(ingest.PROVIDERS["netease"])
        prov["listen"] = lambda sid, cid, tone, _u=url: _u
        from pathlib import Path as P
        dest = ingest.download_one(
            {"id": pick["id"], "contentId": "", "title": pick["name"],
             "artist": meta["artist"]},
            prov, P(out_dir))
        if dest:
            ok += 1
        else:
            miss.append(m)
        time.sleep(3)
    print(f"\ndone: {ok}/{len(missed)}")
    if miss:
        print("still missed:")
        for x in miss:
            print("  -", x)
        Path(out_dir, "_missed_final.json").write_text(
            json.dumps(miss, ensure_ascii=False, indent=1), encoding="utf-8")


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2] if len(sys.argv) > 2 else "library")
