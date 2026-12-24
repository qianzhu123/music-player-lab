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
import os
import re
import sys
import time
import urllib.parse
import urllib.request
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
from tagger import write_tags
from provider_netease import netease_search, netease_meta, netease_url, netease_lyric
from provider_gd import gd_search, gd_url, gd_lyric
from provider_kuwo import kuwo_search as _kw_search, kuwo_url as _kw_url
from provider_eapi import eapi_search, eapi_url

UA_PC = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/120.0 Safari/537.36"
UA_MOBILE = "Mozilla/5.0 (iPhone; CPU iPhone OS 16_0 like Mac OS X) AppleWebKit/605.1.15 Mobile/15E148 Safari/604.1"


def http_json(url: str, headers: dict, timeout: int = 20) -> dict | list:
    req = urllib.request.Request(url, headers=headers)
    return json.loads(urllib.request.urlopen(req, timeout=timeout).read())


def _looks_like_audio(body: bytes) -> bool:
    """常见音频容器魔数：MP3(ID3/帧同步)、MP4/M4A、FLAC、Ogg、WAV/AIFF。
    命中任一即认可以；否则视为错误页拒绝落盘。"""
    if len(body) < 16:
        return False
    head = body[:16]
    if head[:3] == b"ID3":
        return True
    if head[0] == 0xFF and (head[1] & 0xE0) == 0xE0:  # MPEG frame sync
        return True
    if head[4:8] in (b"ftyp",):  # MP4/M4A (isom/mp42/M4A ...)
        return True
    if head[:4] == b"fLaC":
        return True
    if head[:4] == b"OggS":
        return True
    if head[:4] == b"RIFF":  # WAV (also AIFF via FORM, rare)
        return True
    if head[:4] == b"FORM":
        return True
    return False


def http_download(url: str, dest: Path, on_progress=None) -> int:
    """下载到 dest。on_progress(done_bytes, total_bytes|None) 分块回调（下载
    进度透出到 /status 用）；重试第二遍时从 0 重新计。"""
    # 两次尝试（间隔 3s）：聚合源/免费直链抖动很常见，一次超时就 miss 太亏
    last_err: Exception | None = None
    for attempt in (1, 2):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": UA_PC})
            resp = urllib.request.urlopen(req, timeout=120)
            total = int(resp.headers.get("Content-Length") or 0) or None
            done = 0
            chunks = []
            while True:
                chunk = resp.read(64 * 1024)
                if not chunk:
                    break
                chunks.append(chunk)
                done += len(chunk)
                if on_progress:
                    try:
                        on_progress(done, total)
                    except Exception:
                        pass
            size = done
            if size < 100_000:  # <100KB 多半是错误页而非歌曲
                raise ValueError(f"suspiciously small ({size}B)")
            body = b"".join(chunks)
            # v2.9.65：音频容器嗅探——CDN 挂了/风控页常回 200 + HTML/XML
            # 错误页（体量可达 MB 级，绕过上面的下限），落盘成 .mp3 后
            # Navidrome 扫不出、App 播不了还报「本地文件读取失败」
            # （王艳薇 11-24 实锤：931KB 假 ID3 + 53% 垃圾字节）。
            if not _looks_like_audio(body):
                raise ValueError(
                    f"not audio content (head={body[:16]!r})")
            dest.write_bytes(body)
            return size
        except Exception as e:
            last_err = e
            print(f"  download attempt {attempt} failed: {e}")
            if attempt == 1:
                time.sleep(3)
    raise last_err  # type: ignore[misc]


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
    d = http_json(url, {"User-Agent": UA_MOBILE, "Referer": "https://m.music.migu.cn/"},
                  timeout=8)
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
                # album art (v2.9.34): imgItems sizeType 02 = 300px-ish
                "pic": next((im["img"] for im in (s.get("imgItems") or [])
                             if im.get("imgSizeType") == "02"),
                            (s.get("imgItems") or [{}])[-1].get("img", "")),
                "duration": _mmss_to_secs(s.get("length") or ""),
            }
        )
    # 热度标注（区分同名翻唱/盗版）：搜索接口不带计数，逐条查详情。
    # 失败静默跳过（hot 缺失只影响展示，不挡下载）。
    for r in out:
        try:
            m = migu_meta(r["id"])
            op = m.get("_opNum") or {}
            r["hot"] = int(op.get("playNum") or 0)      # 播放数
            r["likes"] = int(op.get("thumbNum") or 0)   # 点赞数
            r["copyrightType"] = m.get("_copyrightType")
            if not r.get("duration"):
                r["duration"] = _mmss_to_secs(m.get("length") or "")
        except Exception:
            pass
    return out


def _mmss_to_secs(text):
    """Parse "00:04:30" / "04:30" into seconds; None on failure."""
    try:
        parts = [int(x) for x in text.split(":") if x != ""]
        secs = 0
        for x in parts:
            secs = secs * 60 + x
        return secs or None
    except Exception:
        return None


def migu_meta(copyright_id: str) -> dict:
    if isinstance(copyright_id, dict):  # batch passes the pick dict
        copyright_id = copyright_id["id"]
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
        "length": r.get("length") or "",            # "00:04:57"（search 时长标注用）
        "_opNum": r.get("opNumItem") or {},         # 播放/点赞等计数（search 热度标注用）
        "_copyrightType": r.get("copyrightType"),   # 版权类型（正版/翻唱区分用）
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


def _netease_listen(song_id, _content_id, _tone, cookie: str = ""):
    url, _ext = netease_url(song_id, 320000, cookie)
    return url


def _netease_download_meta(pick: dict) -> dict:
    meta = netease_meta(pick["id"])
    lrc = netease_lyric(pick["id"])
    if lrc:
        meta["_lrc_text"] = lrc
    return meta


def _load_netease_cookie() -> str:
    """MUSIC_U 登录凭证：env 优先，否则从 temp/full_cookie.txt 提取
    （qr_login / 之前浏览器登录留下的完整 cookie 罐）。
    VIP 歌的解锁只跟随账号实际 VIP 状态：VIP 天数内带此 cookie 即可下 VIP 曲。"""
    env = os.environ.get("NETEASE_COOKIE", "")
    if env:
        return env
    try:
        jar = (Path(__file__).parent.parent / "temp" / "full_cookie.txt").read_text(encoding="utf-8").strip()
        m = re.search(r"MUSIC_U=([^;]+)", jar)
        if m:
            return m.group(1)
    except Exception:
        pass
    return ""


NETEASE_COOKIE = _load_netease_cookie()

PROVIDERS["netease"] = {
    "search": netease_search,
    "meta": _netease_download_meta,
    "listen": lambda sid, cid, tone: _netease_listen(sid, cid, tone, NETEASE_COOKIE),
    "default_tone": "standard",
    "ext_map": {"standard": "mp3"},  # actual ext comes from URL; overridden below
}


def _gd_meta(pick: dict) -> dict:
    """聚合源下载元数据：标题/歌手/专辑来自搜索结果，歌词走聚合 API。
    v2.9.65：补封面——gd 搜索行只有 pic_id（无 URL），下载路径此前
    从不带 cover 字段 → tagger 跳过 APIC → Navidrome 无内嵌画 →
    App 灰唱片（用户点单「搜索有封面下载后没有」）。这里把 pic_id
    解析成网易云 CDN URL 交给 write_tags 下载嵌入；失败留空走兜底。"""
    meta = {
        "title": pick.get("title") or "",
        "artist": pick.get("artist") or "",
        "album": pick.get("album") or "",
    }
    pic_id = pick.get("pic_id")
    if pic_id:
        from provider_gd import _gd_pic
        url = _gd_pic(pic_id)
        if url:
            meta["cover"] = url
    lrc = gd_lyric(pick["id"])
    if lrc:
        meta["_lrc_text"] = lrc
    return meta


PROVIDERS["gdstudio"] = {
    "search": gd_search,
    "meta": _gd_meta,
    "listen": lambda sid, cid, tone: gd_url(sid, 320),
    "default_tone": "gd320",
    "ext_map": {"gd320": "mp3"},
}


# ---- kuwo（音悦逆向：零签名链，2000kflac 无损直链，re-lab/yinyue-apk）----

def _kw_listen(rid, _cid, _tone, has_sq: bool = False):
    """优先无损（搜索结果带 hasSQ 标记），失败降级 192kmp3。"""
    if has_sq:
        u = _kw_url(rid, "2000kflac")
        if u:
            return u
    return _kw_url(rid, "192kmp3")


def _kw_meta(pick: dict) -> dict:
    return {
        "title": pick.get("title") or "",
        "artist": pick.get("artist") or "",
        "album": pick.get("album") or "",
    }


PROVIDERS["kuwo"] = {
    "search": _kw_search,
    "meta": _kw_meta,
    "listen": lambda sid, cid, tone, has_sq=False: _kw_listen(sid, cid, tone, has_sq),
    "default_tone": "2000kflac",
    "ext_map": {"2000kflac": "flac", "192kmp3": "mp3"},
}


# ---- netease eapi（音悦逆向：免 cookie 320k，与 MUSIC_U 通道互补）----

def _eapi_meta(pick: dict) -> dict:
    meta = {
        "title": pick.get("title") or "",
        "artist": pick.get("artist") or "",
        "album": pick.get("album") or "",
    }
    try:
        lrc = netease_lyric(pick["id"])
        if lrc:
            meta["_lrc_text"] = lrc
    except Exception:
        pass
    return meta


PROVIDERS["eapi"] = {
    "search": eapi_search,
    "meta": _eapi_meta,
    "listen": lambda sid, cid, tone: eapi_url(sid, 320000),
    "default_tone": "eapi320",
    "ext_map": {"eapi320": "mp3"},  # actual ext from URL
}


def download_one(pick: dict, prov: dict, out_dir: Path, cookie: str = "",
                 on_progress=None) -> Path | None:
    """Download a single picked song with tags. Returns dest path or None."""
    tone = prov["default_tone"]
    try:
        # listen 可声明 has_sq 形参（kuwo 无损优先需要搜索结果的标记）
        url = prov["listen"](pick["id"], pick.get("contentId", ""), tone,
                             has_sq=pick.get("hasSQ", False))
    except TypeError:
        url = prov["listen"](pick["id"], pick.get("contentId", ""), tone)
    if not url:
        print(f"  no stream url (id={pick['id']})")
        return None
    meta = prov["meta"](pick)
    title = sanitize(meta.get("title") or pick["title"])
    artist = sanitize(meta.get("artist") or pick["artist"])
    ext = url.rsplit(".", 1)[-1].split("?")[0]
    if len(ext) > 5 or not ext.isalnum():
        ext = "mp3"
    out_dir.mkdir(parents=True, exist_ok=True)
    dest = out_dir / f"{artist} - {title}.{ext}"
    if dest.exists():
        print(f"  skip (exists): {dest.name}")
        return dest
    size = http_download(url, dest, on_progress=on_progress)
    # lyrics: lrc text (netease) or lrc url (migu)
    lrc_text = meta.pop("_lrc_text", "")
    if not lrc_text and meta.get("lrc_url"):
        try:
            req = urllib.request.Request(meta["lrc_url"], headers={"User-Agent": UA_MOBILE})
            lrc_text = urllib.request.urlopen(req, timeout=20).read().decode("utf-8", "replace")
        except Exception as e:
            print(f"  lyric fetch failed: {e}")
    if lrc_text:
        # v2.9.57: only write TIMED lrc. Some sources (migu "@migu music@"
        # payload, certain netease rows) return plain text with no
        # [mm:ss.xx] lines — Navidrome then serves it as unsynced lyrics
        # (synced=false) and the app shows every line at 00:00 (all
        # timestamps collapse to 0).
        if re.search(r"^\[\d{1,2}:\d{2}", lrc_text, re.M):
            dest.with_suffix(".lrc").write_text(lrc_text, encoding="utf-8")
        else:
            print("  lyric skipped (no timestamps, plain text)")
    try:
        write_tags(dest, meta)
    except Exception as e:
        print(f"  tag embedding failed: {e}")
    print(f"  saved: {dest.name} ({size} bytes)")
    return dest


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
    dest = download_one(pick, prov, Path(args.out))
    if not dest:
        print(f"no stream for tone {prov['default_tone']} (login required for higher quality)")


def cmd_batch(args):
    """Batch download: read a JSON list of {title, artist} (playlist dump) and
    try each provider until one succeeds. Skips existing files."""
    items = json.loads(Path(args.file).read_text(encoding="utf-8"))
    out_dir = Path(args.out)
    out_dir.mkdir(parents=True, exist_ok=True)
    ok, miss = 0, []
    for i, item in enumerate(items, 1):
        title = item.get("title", "")
        artist = item.get("artist", "").split("/")[0]
        kw = f"{title} {artist}".strip()
        print(f"[{i}/{len(items)}] {kw}")
        done = False
        for source in args.sources.split(","):
            prov = PROVIDERS.get(source.strip())
            if not prov:
                continue
            try:
                results = prov["search"](kw, args.top)
            except Exception as e:
                print(f"  {source} search error: {e}")
                time.sleep(2)
                continue
            # prefer exact title match; require artist overlap so covers are rejected
            want_artist = re.sub(r"\s+", "", artist.lower())
            for pick in results[: args.top]:
                pt = re.sub(r"\s+", "", pick["title"].lower())
                tt = re.sub(r"\s+", "", title.lower())
                if not (pt == tt or tt in pt):
                    continue
                pa = re.sub(r"\s+", "", pick.get("artist", "").lower()).replace(",", "/")
                want_variants = [want_artist] + want_artist.split("/")
                got_variants = [x for x in pa.split("/") if x]
                if not any(w in pa or g in want_artist for w in want_variants for g in got_variants):
                    continue
                try:
                    dest = download_one(pick, prov, out_dir)
                    if dest:
                        done = True
                        break
                except Exception as e:
                    print(f"  {source} download error: {e}")
            if done:
                break
            time.sleep(1)
        if done:
            ok += 1
        else:
            miss.append(kw)
        time.sleep(args.delay)
    print(f"\ndone: {ok}/{len(items)} downloaded")
    if miss:
        print("missed:")
        for m in miss:
            print("  -", m)
        Path(args.out, "_missed.json").write_text(
            json.dumps(miss, ensure_ascii=False, indent=1), encoding="utf-8"
        )


def _pick_interactive(results):
    for i, r in enumerate(results, 1):
        print(f"{i:3}. {r['title']} — {r['artist']}")
    n = int(input("pick #: ").strip() or 1)
    return results[n - 1]


def main():
    # Windows console is GBK by default; force UTF-8 so CJK/emoji titles never crash
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    p1 = sub.add_parser("search")
    p1.add_argument("keyword"); p1.add_argument("--source", default="migu"); p1.add_argument("--limit", type=int, default=10)
    p1.set_defaults(fn=cmd_search)
    p2 = sub.add_parser("download")
    p2.add_argument("keyword"); p2.add_argument("--source", default="migu")
    p2.add_argument("--out", default="./library"); p2.add_argument("--index", type=int, default=0)
    p2.set_defaults(fn=cmd_download)
    p3 = sub.add_parser("batch")
    p3.add_argument("file", help="JSON file with [{title, artist}, ...]")
    p3.add_argument("--out", default="D:/Music")
    p3.add_argument("--sources", default="netease,migu", help="comma-separated provider order")
    p3.add_argument("--top", type=int, default=3, help="top-N search candidates to try")
    p3.add_argument("--delay", type=float, default=1.5, help="seconds between songs")
    p3.set_defaults(fn=cmd_batch)
    args = ap.parse_args()
    args.fn(args)


if __name__ == "__main__":
    main()
