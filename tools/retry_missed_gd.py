#!/usr/bin/env python3
"""Re-attempt the missed songs list via the gdstudio aggregator (free, no VIP).

Reads library/_missed.json ("title artist" lines), searches the aggregator,
picks the best match (title/artist fuzzy), downloads via ingest.download_one.
Appends still-missed entries back to _missed.json (dedup) so nothing is lost.

Usage: python tools/retry_missed_gd.py [--dry]
"""
from __future__ import annotations

import json
import re
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
import ingest
from provider_gd import gd_search, gd_url

ROOT = Path(__file__).parent.parent
MISSED = ROOT / "library" / "_missed.json"


def norm(s: str) -> str:
    """Fuzzy key: lowercase, strip spaces/punct/feat-tags."""
    s = (s or "").lower()
    s = re.sub(r"[（(].*?[)）]", " ", s)  # 去括号段（feat/live 版本差异大，匹配主标题）
    s = re.sub(r"[\s'’\.\,\!\?\-_/~]+", "", s)
    return s


def pick_best(results: list[dict], title: str, artist: str) -> dict | None:
    t, a = norm(title), norm(artist)
    scored = []
    for r in results:
        rt, ra = norm(r.get("title")), norm(r.get("artist"))
        score = 0
        if t and (t in rt or rt in t):
            score += 2
        if a and (a in ra or ra in a):
            score += 2
        if score:
            scored.append((score, r))
    if not scored:
        return None
    scored.sort(key=lambda x: -x[0])
    return scored[0][1]


def main(dry: bool = False):
    missed = json.loads(MISSED.read_text(encoding="utf-8"))
    print(f"missed list: {len(missed)}")
    still: list[str] = []
    ok = 0
    for i, entry in enumerate(missed, 1):
        parts = entry.rsplit(" ", 1)
        title, artist = (parts[0], parts[1]) if len(parts) == 2 else (entry, "")
        print(f"[{i}/{len(missed)}] {title} - {artist}")
        try:
            results = gd_search(f"{title} {artist}", 8)
        except Exception as e:
            print(f"  search err: {e}")
            still.append(entry)
            continue
        pick = pick_best(results, title, artist)
        if not pick:
            print("  no match in aggregator")
            still.append(entry)
            continue
        if dry:
            print(f"  would download: {pick['title']} - {pick['artist']}")
            still.append(entry)  # dry-run 不动清单：原样保留
            continue
        try:
            dest = ingest.download_one(
                {"id": pick["id"], "contentId": "", "title": pick["title"],
                 "artist": pick["artist"]},
                ingest.PROVIDERS["gdstudio"], ROOT / "library")
        except Exception as e:
            print(f"  download err: {e}")
            dest = None
        if dest:
            ok += 1
        else:
            still.append(entry)
        time.sleep(2)  # 温和节奏，别把聚合源打疼
    print(f"\ndone: {ok}/{len(missed)} recovered, {len(still)} still missed")
    if dry:
        print("dry run: _missed.json NOT modified")
        return
    # 去重写回（保留仍失败的，供下轮/yt-dlp 兜底）
    seen = set()
    dedup = [x for x in still if not (x in seen or seen.add(x))]
    MISSED.write_text(json.dumps(dedup, ensure_ascii=False, indent=1),
                      encoding="utf-8")
    print(f"_missed.json updated: {len(dedup)} entries remain")


if __name__ == "__main__":
    main("--dry" in sys.argv)
