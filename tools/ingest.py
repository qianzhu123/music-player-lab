#!/usr/bin/env python3
"""Music ingest tool: search & download songs into the local library.

Providers are pluggable. Currently implemented: migu (free PQ tier, no login).

Usage:
  python tools/ingest.py search "周深 大鱼" [--source migu] [--limit 10]
  python tools/ingest.py download "周深 大鱼" [--source migu] [--out D:/Music] [--index 1]
"""
from __future__ import annotations

import argparse
import json
import re
import sys
import urllib.parse
import urllib.request
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
from tagger import write_tags

UA_PC = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/120.0 Safari/537.36"
UA_MOBILE = "Mozilla/5.0 (iPhone; CPU iPhone OS 16_0 like Mac OS X) AppleWebKit/605.1.15 Mobile/15E148 Safari/604.1"


def http_json(url: str, headers: dict) -> dict | list:
    req = urllib.request.Request(url, headers=headers)
    return json.loads(urllib.request.urlopen(req, timeout=20).read())


def http_download(url: str, dest: Path) -> int:
    req = urllib.request.Request(url, headers={"User-Agent": UA_PC})
    data = urllib.request.urlopen(req, timeout=120).read()
    dest.write_bytes(data)
    return len(data)


# ---------------------------------------------------------------- migu ----

MIGU_LISTEN_HEADERS = {
    "User-Agent": UA_PC,
    "Referer": "https://music.migu.cn/",
    "channel": "0146951",
    "uid": "1234",
}


def migu_search(keyword: str, limit: int = 10) -> list[dict]:
    q = urllib.parse.quote(keyword)
    url = (
        "https://pd.musicapp.migu.cn/MIGUM3.0/v1.0/content/search_all.do"
        f"?&isCopyright=0&isCorrect=0&text={q}&pageNo=1"
        '&searchSwitch={"song":1}'
    )
    d = http_json(url, {"User-Agent": UA_MOBILE, "Referer": "https://m.music.migu.cn/"})
    out = []
    for s in d.get("songResultData", {}).get("result", [])[:limit]:
        out.append(
            {
                "provider": "migu",
                "id": s.get("copyrightId"),
                "contentId": s.get("contentId"),
                "songId": s.get("id"),
                "title": s.get("name"),
                "artist": ",".join(x.get("name", "") for x in s.get("singers", [])),
                "album": ((s.get("albums") or [{}])[0].get("name") if s.get("albums") else ""),
            }
        )
    return out


def migu_meta(copyright_id: str) -> dict:
    url = (
        "https://app.c.nf.migu.cn/MIGUM2.0/v1.0/content/resourceinfo.do"
        f"?needSimple=00&resourceType=2&copyrightId={copyright_id}"
    )
    d = http_json(url, {"User-Agent": UA_MOBILE, "Referer": "https://m.music.migu.cn/"})
    r = (d.get("resource") or [{}])[0]
    return {
        "title": r.get("songName"),
        "artist": r.get("singer") or "",
        "album": r.get("album") or "",
        "cover": ((r.get("albumImgs") or [{}])[0].get("img") if r.get("albumImgs") else ""),
        "lrc_url": r.get("lrcUrl") or "",
        "formats": [
            {"type": f.get("formatType"), "fileType": f.get("fileType"), "size": int(f.get("size") or 0)}
            for f in r.get("rateFormats", [])
        ],
    }


def migu_listen_url(copyright_id: str, content_id: str, tone: str = "PQ") -> str | None:
    url = (
        "https://app.c.nf.migu.cn/MIGUM3.0/strategy/pc/listen/v1.0"
        f"?scene=&netType=01&resourceType=2&copyrightId={copyright_id}"
        f"&contentId={content_id}&toneFlag={tone}"
    )
    d = http_json(url, MIGU_LISTEN_HEADERS)
    return ((d.get("data") or {}).get("url") or None)


def sanitize(name: str) -> str:
    return re.sub(r'[\\/:*?"<>|]', "_", name).strip()


# ------------------------------------------------------------- registry ----

PROVIDERS = {
    "migu": {
        "search": migu_search,
        "meta": migu_meta,
        "listen": migu_listen_url,
        "default_tone": "PQ",
        "ext_map": {"PQ": "mp3"},
    },
}


def cmd_search(args):
    prov = PROVIDERS[args.source]
    results = prov["search"](args.keyword, args.limit)
    for i, r in enumerate(results, 1):
        print(f"{i:3}. {r['title']}  —  {r['artist']}  [{r['album']}]  ({r['provider']}:{r['id']})")
    if not results:
        print("no results")


def cmd_download(args):
    prov = PROVIDERS[args.source]
    results = prov["search"](args.keyword, 10)
    if not results:
        print("no results"); return
    pick = results[args.index - 1] if args.index else _pick_interactive(results)
    meta = prov["meta"](pick["id"])
    tone = prov["default_tone"]
    url = prov["listen"](pick["id"], pick["contentId"], tone)
    if not url:
        print(f"no stream for tone {tone} (login required for higher quality)"); return
    title = sanitize(meta.get("title") or pick["title"])
    artist = sanitize(meta.get("artist") or pick["artist"])
    ext = prov["ext_map"].get(tone, "mp3")
    out = Path(args.out); out.mkdir(parents=True, exist_ok=True)
    dest = out / f"{artist} - {title}.{ext}"
    size = http_download(url, dest)
    # sidecar metadata
    (out / f"{artist} - {title}.json").write_text(
        json.dumps({**pick, **meta, "tone": tone, "bytes": size}, ensure_ascii=False, indent=2),
        encoding="utf-8",
    )
    # lyrics
    if meta.get("lrc_url"):
        try:
            req = urllib.request.Request(meta["lrc_url"], headers={"User-Agent": UA_MOBILE})
            lrc = urllib.request.urlopen(req, timeout=20).read()
            dest.with_suffix(".lrc").write_bytes(lrc)
        except Exception as e:
            print(f"lyric fetch failed: {e}")
    # embed tags into the audio file (artist/album/cover/lyrics)
    try:
        write_tags(dest, meta)
    except Exception as e:
        print(f"tag embedding failed: {e}")
    print(f"saved: {dest} ({size} bytes)")


def _pick_interactive(results):
    for i, r in enumerate(results, 1):
        print(f"{i:3}. {r['title']} — {r['artist']}")
    n = int(input("pick #: ").strip() or 1)
    return results[n - 1]


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    p1 = sub.add_parser("search")
    p1.add_argument("keyword"); p1.add_argument("--source", default="migu"); p1.add_argument("--limit", type=int, default=10)
    p1.set_defaults(fn=cmd_search)
    p2 = sub.add_parser("download")
    p2.add_argument("keyword"); p2.add_argument("--source", default="migu")
    p2.add_argument("--out", default="./library"); p2.add_argument("--index", type=int, default=0)
    p2.set_defaults(fn=cmd_download)
    args = ap.parse_args()
    args.fn(args)


if __name__ == "__main__":
    main()
