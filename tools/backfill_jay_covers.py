#!/usr/bin/env python3
"""Backfill album covers into existing Jay mp3s in library/.

One-off (v2.9.40): Jay downloads never embedded covers (provider meta had
no cover field). For each library/周杰伦 - *.mp3, resolve the album cover
via provider_jay._album_cover_url (album name parsed from the existing
ID3 TALB tag) and embed it with tagger. Skips files already carrying an
APIC frame. Safe to re-run."""
from __future__ import annotations

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))

from mutagen.id3 import ID3, ID3NoHeaderError
from tagger import _fetch_bytes, _write_mp3
import provider_jay

LIB = Path(__file__).resolve().parent.parent / "library"


def main() -> None:
    files = sorted(LIB.glob("周杰伦 - *.mp3"))
    print(f"{len(files)} jay files in library")
    fixed = skipped = nocover = 0
    for f in files:
        try:
            tags = ID3(f)
        except ID3NoHeaderError:
            tags = ID3()
        if tags.getall("APIC"):
            skipped += 1
            continue
        title = (tags.get("TIT2") or [""])[0] if tags.get("TIT2") else ""
        album = (tags.get("TALB") or [""])[0] if tags.get("TALB") else ""
        if not title:
            # fall back to filename "周杰伦 - <title>.mp3"
            title = f.stem.removeprefix("周杰伦 - ")
        url = provider_jay._album_cover_url(title, album)
        if not url:
            print(f"  no cover resolved: {f.name} (album={album!r})")
            nocover += 1
            continue
        try:
            cover = _fetch_bytes(url)
        except Exception as e:
            print(f"  fetch failed: {f.name}: {e}")
            nocover += 1
            continue
        meta = {"title": title, "artist": "周杰伦", "album": album}
        _write_mp3(f, meta, cover)
        fixed += 1
        print(f"  embedded: {f.name} <- {url}")
    print(f"done: embedded {fixed}, already had cover {skipped}, unresolved {nocover}")


if __name__ == "__main__":
    main()
