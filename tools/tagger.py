"""Tag writing: embed artist/album/cover/lyrics into audio files via mutagen.

Embedded tags are what Navidrome and all Subsonic clients read — the single
source of truth for artist info display on every device.
"""
from __future__ import annotations

import urllib.request
from pathlib import Path

from mutagen.id3 import (
    ID3, TIT2, TPE1, TALB, APIC, USLT, ID3NoHeaderError,
)
from mutagen.flac import FLAC, Picture

UA_PC = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/120.0 Safari/537.36"


def _fetch_bytes(url: str) -> bytes:
    req = urllib.request.Request(url, headers={"User-Agent": UA_PC})
    return urllib.request.urlopen(req, timeout=30).read()


def _write_mp3(path: Path, meta: dict, cover: bytes | None) -> None:
    try:
        tags = ID3(path)
    except ID3NoHeaderError:
        tags = ID3()
    tags.delall("TIT2"); tags.delall("TPE1"); tags.delall("TALB")
    tags.delall("APIC"); tags.delall("USLT")
    tags.add(TIT2(encoding=3, text=meta.get("title", "")))
    tags.add(TPE1(encoding=3, text=meta.get("artist", "")))
    tags.add(TALB(encoding=3, text=meta.get("album", "")))
    if cover:
        tags.add(APIC(encoding=3, mime="image/jpeg", type=3, desc="cover", data=cover))
    lrc_path = path.with_suffix(".lrc")
    if lrc_path.exists():
        # USLT: unsynced lyrics (plain text; strip lrc timestamps for a cleaner read)
        raw = lrc_path.read_text(encoding="utf-8", errors="replace")
        import re
        plain = re.sub(r"^\[\d{2}:\d{2}[.:]\d{2,3}\]\s?", "", raw, flags=re.M).strip()
        tags.add(USLT(encoding=3, lang="chi", desc="", text=plain))
    tags.save(path)


def _write_flac(path: Path, meta: dict, cover: bytes | None) -> None:
    f = FLAC(path)
    f["title"] = meta.get("title", "")
    f["artist"] = meta.get("artist", "")
    f["album"] = meta.get("album", "")
    f.clear_pictures()
    if cover:
        pic = Picture()
        pic.type = 3
        pic.mime = "image/jpeg"
        pic.data = cover
        f.add_picture(pic)
    lrc_path = path.with_suffix(".lrc")
    if lrc_path.exists():
        f["lyrics"] = lrc_path.read_text(encoding="utf-8", errors="replace")
    f.save()


def write_tags(path: Path, meta: dict) -> None:
    """Embed metadata into audio file. Cover/lrc URLs are downloaded if present."""
    cover = None
    if meta.get("cover"):
        try:
            cover = _fetch_bytes(meta["cover"])
        except Exception as e:
            print(f"cover fetch failed (skipped): {e}")
    suffix = path.suffix.lower()
    if suffix == ".mp3":
        _write_mp3(path, meta, cover)
    elif suffix == ".flac":
        _write_flac(path, meta, cover)
    else:
        print(f"tagging for {suffix} not implemented, skipped")
        return
    print(f"tags embedded: {path.name}")
