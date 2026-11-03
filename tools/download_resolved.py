#!/usr/bin/env python3
"""Download songs from a resolved-URL JSON dump (temp/resolved_batch*.json).

Each entry: {q, id, name, artist, url, type, br} — url already resolved with
login cookie from the browser session (python direct search is 405-gated).
Fetches metadata + lyrics per id, downloads, writes tags.
"""
from __future__ import annotations

import json
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
from ingest import download_one, PROVIDERS, NETEASE_COOKIE
from provider_netease import netease_meta, netease_lyric


def main(dump_file: str, out_dir: str = "library"):
    items = json.loads(Path(dump_file).read_text(encoding="utf-8"))
    prov = PROVIDERS["netease"]
    ok, miss = 0, []
    for i, x in enumerate(items, 1):
        if not x.get("url"):
            continue
        title = x.get("name") or x["q"]
        artist = x.get("artist", "")
        print(f"[{i}/{len(items)}] {title} - {artist}")
        meta = prov["meta"](x)  # _netease_download_meta accepts dict with id
        meta["title"] = title
        meta["artist"] = artist
        pick = {"id": x["id"], "contentId": "", "title": title, "artist": artist}
        dest = download_one(pick, prov, Path(out_dir))
        if dest:
            ok += 1
        else:
            miss.append(x["q"])
        time.sleep(1.0)
    print(f"\ndone: {ok}/{len(items)}")
    if miss:
        print("missed:", miss)


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2] if len(sys.argv) > 2 else "library")
