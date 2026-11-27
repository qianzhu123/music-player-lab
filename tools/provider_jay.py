#!/usr/bin/env python3
"""Jay provider: Jay Chou catalog from sxcool1024/Jay (GitHub Pages + ctfile).

Protocol chain (verified e2e 2026-11):
  1. GET  api.ctfile.com/url/captcha/altcha?captcha_action=share_passcode
     -> {parameters:{algorithm PBKDF2/SHA-256, cost, keyLength, keyPrefix, nonce, salt}, signature}
  2. PoW: password = nonce_bytes + 4-byte big-endian counter, salt = salt_bytes,
     PBKDF2-HMAC-SHA256(iterations=cost, dklen=keyLength); find counter whose
     derivedKey hex starts with keyPrefix (~3s).
  3. token = base64(JSON {"challenge":{parameters,signature},
                          "solution":{counter,derivedKey,time:elapsed_seconds}})
     (full format only; compact tokens rejected with captcha_invalid; fresh
     challenge per request or captcha_expired)
  4. GET /url/resource?kind=file&id=<uid-fid-chk>&folder_id=0&fk=&passcode=1024
     &type_id=0&altcha_token=... -> file meta (verifycode, file_chk, start_time,
     wait_seconds) + access_pass
  5. POST /url/download {context:{id:"<uid-fid-chk>" (string), kind:"file",
     passcode:"1024", folder_id:"0", fk:"", type_id:"0", access_pass}, app:"web",
     verifycode, original_file:{file_id,userid,file_chk,start_time,wait_seconds}}
     -> downurl (Range-capable, guest speed 30KB/s)

Index source: tools/jay_catalog.json (30 dirs, 351 tracks). Per-song links only
exist for 其它单曲 (10 songs); album tracks resolve to the album ZIP.
ZIP path: download album zip into jay_cache/, extract the requested track with
ffmpeg, convert to 320k mp3. Guest speed means an album zip takes hours the
first time; all later tracks of that album come from cache instantly.
"""
from __future__ import annotations

import base64
import hashlib
import json
import os
import re
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
from tagger import write_tags  # noqa: E402


def sanitize(name: str) -> str:
    """Windows filename-safe name (same rule as ingest.sanitize)."""
    return re.sub(r'[<>:"/\\|?*]', "_", name).strip()

ROOT = Path(__file__).resolve().parent.parent
CATALOG = ROOT / "tools" / "jay_catalog.json"
CACHE = ROOT / "jay_cache"

_CTFILE_API = "https://api.ctfile.com/url"
_UA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36"
_PASSCODE = "1024"
_FFMPEG = "ffmpeg"

# Album art for search rows (v2.9.34): Jay covers come from local library's
# already-ingested copies (Navidrome), keyed by folder "artist - album" naming.
_jay_cover_cache: dict[str, str] = {}


def _jay_cover(title: str, album: str = "") -> str:
    """Find an existing library file of the same song/album and return its
    Navidrome cover URL. Empty when nothing ingested yet (app shows icon)."""
    key = f"{title}|{album}"
    if key in _jay_cover_cache:
        return _jay_cover_cache[key]
    url = ""
    try:
        import download_server as _ds  # reuse nav query (avoids dup code)
        base = _ds._nav_songs_base()
        for kw in ([f"周杰伦 {album}"] if album else []) + [f"周杰伦 {title}"]:
            hits = _ds._nav_search(kw, 1)
            if hits and hits[0].get("coverArt"):
                sid = hits[0]["id"]
                url = f"{base}/rest/getCoverArt.view?u=admin&p=admin123&v=1.16.1&c=mini_player&id={sid}&size=300"
                break
    except Exception:
        url = ""
    _jay_cover_cache[key] = url
    return url

# ---------------------------------------------------------------- protocol ----


def _call(url: str, body=None, timeout: int = 30):
    req = urllib.request.Request(url, headers={
        "User-Agent": _UA,
        "Accept": "application/json",
        "Referer": "https://url53.ctfile.com/",
        "Origin": "https://url53.ctfile.com",
        "Content-Type": "application/json",
    }, data=json.dumps(body).encode() if body else None)
    try:
        return json.load(urllib.request.urlopen(req, timeout=timeout))
    except urllib.error.HTTPError as e:
        try:
            return json.load(e)
        except Exception:
            raise


def _altcha_token() -> str:
    """Fresh challenge + PoW + full-format token, one connection window."""
    chal = _call(f"{_CTFILE_API}/captcha/altcha"
                 "?captcha_action=share_passcode")
    p = chal["parameters"]
    nonce = bytes.fromhex(p["nonce"])
    salt = bytes.fromhex(p["salt"])
    prefix = p["keyPrefix"].lower()
    cost = p["cost"]
    kl = p.get("keyLength", 32)
    t0 = time.time()
    n = 0
    while True:
        dk = hashlib.pbkdf2_hmac("sha256", nonce + n.to_bytes(4, "big"),
                                 salt, cost, dklen=kl)
        if dk.hex().startswith(prefix):
            break
        n += 1
    payload = {"challenge": {"parameters": p, "signature": chal["signature"]},
               "solution": {"counter": n, "derivedKey": dk.hex(),
                            "time": round(time.time() - t0, 1)}}
    return base64.b64encode(json.dumps(payload).encode()).decode()


def ctfile_downurl(file_link: str) -> dict | None:
    """file_link like https://url53.ctfile.com/f/25713053-438068742-0b24c4?p=1024
    -> {"downurl":..., "file_name":..., "size_bytes":...} or None."""
    m = re.search(r"/f/([0-9A-Za-z-]+)", file_link)
    if not m:
        return None
    fid = m.group(1)
    q = ("kind=file&id=" + fid + "&folder_id=0&fk=&passcode=" + _PASSCODE
         + "&type_id=0&altcha_token=" + urllib.parse.quote(_altcha_token()))
    res = _call(f"{_CTFILE_API}/resource?{q}")
    if res.get("code") != 200:
        print(f"[jay] resource failed: {res}")
        return None
    f = res["data"]["file"]
    ap = res["data"].get("access_pass")
    body = {"context": {"id": fid, "kind": "file", "passcode": _PASSCODE,
                        "folder_id": "0", "fk": "", "type_id": "0",
                        "access_pass": ap},
            "app": "web", "verifycode": f["verifycode"],
            "original_file": {"file_id": f["file_id"], "userid": f["userid"],
                              "file_chk": f["file_chk"],
                              "start_time": f["start_time"],
                              "wait_seconds": f["wait_seconds"]}}
    r = _call(f"{_CTFILE_API}/download", body, timeout=20)
    if r.get("code") != 200 or not r.get("data", {}).get("downurl"):
        print(f"[jay] download failed: {r}")
        return None
    return {"downurl": r["data"]["downurl"], "file_name": f.get("file_name", ""),
            "size_bytes": int(f.get("file_size_bytes") or 0)}


def http_download(url: str, dest: Path, on_progress=None, size_hint: int = 0) -> int:
    """Stream to file with progress callback (done, total|None).
    Retries with Range resume — guest downloads are hours-long and the
    connection drops well before that; resume from the byte count on disk."""
    dest.parent.mkdir(parents=True, exist_ok=True)
    done = dest.stat().st_size if dest.exists() else 0
    total = size_hint or None
    if size_hint and done >= size_hint:
        return done
    failures = 0
    while failures < 100:
        try:
            headers = {"User-Agent": _UA}
            end = min(done + 8 * 1024 * 1024, total) - 1 if total else None
            if end is not None or done:
                headers["Range"] = f"bytes={done}-{end if end is not None else ''}"
            req = urllib.request.Request(url, headers=headers)
            with urllib.request.urlopen(req, timeout=30) as resp:
                if resp.status == 206:
                    match = re.fullmatch(r"bytes (\d+)-(\d+)/(\d+)",
                                         resp.headers.get("Content-Range", ""))
                    if not match:
                        raise OSError("Invalid Content-Range")
                    start, response_end, size = map(int, match.groups())
                    if start != done or (total and total != size) or not start <= response_end < size:
                        raise OSError("Unexpected download range")
                    total = size
                elif resp.status == 200:
                    done = 0
                    total = size_hint or int(resp.headers.get("Content-Length") or 0) or None
                    response_end = total - 1 if total else None
                else:
                    raise OSError(f"HTTP {resp.status}")

                with open(dest, "ab" if done else "wb") as fh:
                    while chunk := resp.read(256 * 1024):
                        fh.write(chunk)
                        done += len(chunk)
                        if on_progress:
                            try:
                                on_progress(done, total)
                            except Exception:
                                pass
                if response_end is not None and done != response_end + 1:
                    raise OSError(f"Incomplete response at {done}/{response_end + 1}")
                if resp.status == 206 and done < total:
                    failures = 0
                    continue
            if not total or done >= total:
                return done
            # short read: loop back and resume
            raise OSError(f"Short read at {done}/{total}")
        except Exception as e:
            failures += 1
            print(f"[jay] download attempt {failures} failed at {done}: {e}")
            time.sleep(5)
    raise OSError(f"download kept failing after retries ({done} bytes)")


# ------------------------------------------------------------------ lyrics ----

def fetch_lrc(title: str, artist: str = "周杰伦") -> str:
    """Fetch timed lyrics for a Jay track.

    Jay's ctfile repo ships audio only — no lyric files. Netease search API
    hides Jay originals (copyright), so go through migu first (carries the
    Jay catalog with lrc_url), netease lyric-by-id only as fallback.
    Returns lrc text or "" (never raises)."""
    # ① migu: search -> resource meta -> lrc_url
    try:
        for r in _migu_search(f"{artist} {title}")[:5]:
            t = re.sub(r"（[^）]*）|\([^)]*\)", "",
                       (r.get("title") or "")).strip()
            if t != title:
                continue
            m = _migu_meta(r["id"])
            url = m.get("lrc_url")
            if not url:
                continue
            req = urllib.request.Request(url, headers={"User-Agent": _UA})
            txt = urllib.request.urlopen(req, timeout=15).read().decode(
                "utf-8", "replace")
            if txt.strip():
                return txt
    except Exception as e:
        print(f"[jay] migu lyric path failed for {title}: {e}")
    # ② netease lyric API (works for non-gated catalogs)
    try:
        def get(url: str) -> bytes:
            req = urllib.request.Request(url, headers={"User-Agent": _UA})
            return urllib.request.urlopen(req, timeout=15).read()
        q = urllib.parse.urlencode({"s": f"{artist} {title}", "type": 1,
                                    "limit": 5})
        d = json.loads(get(f"https://music.163.com/api/search/get?{q}"))
        songs = (d.get("result") or {}).get("songs") or []
        if not songs:
            return ""
        pick = songs[0]
        det = json.loads(get(
            f"https://music.163.com/api/song/lyric?id={pick['id']}&lv=1&tv=-1"))
        return (det.get("lrc") or {}).get("lyric") or ""
    except Exception as e:
        print(f"[jay] lyric fetch failed for {title}: {e}")
        return ""


def _migu_search(kw: str) -> list[dict]:
    """Minimal migu search (title/id only) for the lyric path."""
    import ingest  # reuse its headers/parsing
    url = ("https://pd.musicapp.migu.cn/MIGUM3.0/v1.0/content/search_all.do"
           "?isCopyright=0&isCorrect=0&text=" + urllib.parse.quote(kw)
           + '&pageNo=1&searchSwitch={"song":1}')
    d = ingest.http_json(url, {"User-Agent": ingest.UA_MOBILE,
                               "Referer": "https://m.music.migu.cn/"})
    out = []
    for s in (d.get("songResultData") or {}).get("result", []) or []:
        cid = s.get("copyrightId")
        if cid:
            out.append({"id": str(cid), "title": s.get("name") or ""})
    return out


def _migu_meta(copyright_id: str) -> dict:
    """Minimal migu resource meta (lrc_url only) for the lyric path."""
    import ingest
    url = ("https://app.c.nf.migu.cn/MIGUM2.0/v1.0/content/resourceinfo.do"
           f"?needSimple=00&resourceType=2&copyrightId={copyright_id}")
    d = ingest.http_json(url, {"User-Agent": ingest.UA_MOBILE,
                               "Referer": "https://m.music.migu.cn/"})
    r = (d.get("resource") or [{}])[0]
    return {"lrc_url": r.get("lrcUrl") or ""}


# ------------------------------------------------------------------ index ----

_norm_cache: dict[str, list[dict]] | None = None


def _load_index() -> dict[str, list[dict]]:
    """Normalized title -> [pick]. pick id formats:
      s:<fid>          per-song file (其它单曲)
      a:<dir>|<title>  album zip + track title

    ⚠️ 性能铁律（2026-11-20 枫搜索 23s 事故）：本函数在每次搜索冷启动都会
    跑一遍，构建索引时**绝不发网络请求**——此前每首曲目调 _jay_cover 回查
    Navidrome（300+ 首串行 HTTP），搜任何词都要等 20s+。封面改为惰性：
    jay_search 返回后由调用方（download_server）批量异步补。"""
    """Normalized title -> [pick]. pick id formats:
      s:<fid>          per-song file (其它单曲)
      a:<dir>|<title>  album zip + track title
    """
    global _norm_cache
    if _norm_cache is not None:
        return _norm_cache
    idx: dict[str, list[dict]] = {}
    cat = json.load(open(CATALOG, encoding="utf-8"))
    for dirname, v in cat.items():
        if dirname == "其它单曲":
            for label, link in v.get("single_links", []):
                title = label[:-2] if label.endswith("下载") else label
                m = re.search(r"/f/([0-9A-Za-z-]+)", link)
                if not m:
                    continue
                idx.setdefault(_norm(title), []).append({
                    "provider": "jay", "id": f"s:{m.group(1)}",
                    "title": title, "artist": "周杰伦", "album": "单曲",
                    "link": link, "pic": ""})
            continue
        album_link = v.get("album_link")
        if isinstance(album_link, list):
            album_link = album_link[0] if album_link else None
        if not album_link:
            continue
        album = re.sub(r"^\d{4}-", "", dirname).replace("[台湾]", "").strip()
        for t in v.get("track_titles", []):
            t = _clean_title(t)
            if not t:
                continue
            idx.setdefault(_norm(t), []).append({
                "provider": "jay", "id": f"a:{dirname}|{t}",
                "title": t, "artist": "周杰伦", "album": album,
                "link": album_link, "pic": ""})
    _norm_cache = idx
    return idx


def _clean_title(t: str) -> str:
    """Catalog titles carry README junk: trailing 词/曲 columns, 歌手 - [OST #n]
    prefixes. Cut both; return "" when nothing musical remains."""
    t = t.strip()
    t = re.sub(r"\s*[-—]\s*\[[^\]]*\]\s*", " ", t)   # "- [不能说的秘密 #12]"
    t = re.sub(r"^\s*\[[^\]]*\]\s*", "", t)
    t = re.split(r"\s+词[：:]", t)[0]                 # trailing credits
    t = re.sub(r"^周杰伦\s*", "", t).strip(" -—")     # OST entries prefixed 歌手
    return t if t and not t.startswith("曲目") else ""


def _norm(s: str) -> str:
    """Loose normalization: strip punctuation/spaces/parens content, lower,
    fullwidth -> halfwidth. Matches search against catalog titles."""
    s = s.lower()
    s = re.sub(r"（[^）]*）|\([^)]*\)", "", s)
    table = str.maketrans("０１２３４５６７８９ＡＢＣＤＥＦＧＨＩＪＫＬＭＮＯＰＱＲＳＴＵＶＷＸＹＺａｂｃｄｅｆｇｈｉｊｋｌｍｎｏｐｑｒｓｔｕｖｗｘｙｚ",
                          "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz")
    s = s.translate(table)
    return re.sub(r"[\s'’·・、。，,.\-—~！!？?：:*＊&＆]+", "", s)


def catalog_track(song_id: str) -> dict | None:
    """Resolve a Jay search result by its stable catalog ID."""
    return next((row for rows in _load_index().values() for row in rows
                 if row["id"] == song_id), None)


def catalog_tracks(title: str) -> list[dict]:
    """Look up a title without fetching artwork or consulting remote search."""
    return _load_index().get(_norm(title), [])


def jay_search(keyword: str, limit: int = 10) -> list[dict]:
    """Search catalog by keyword: token containment against titles.

    Index build is network-free (see _load_index); covers are backfilled
    here for the ≤limit returned rows only — one Navidrome search3 query
    per distinct album, not per catalog title."""
    kw = _norm(keyword)
    if not kw:
        return []
    idx = _load_index()
    scored = []
    for key, picks in idx.items():
        for p in picks:
            t = _norm(p["title"])
            if kw == t:
                sc = 100
            elif kw in t or t in kw:
                sc = 80 - abs(len(t) - len(kw))
            else:
                continue
            # per-song links are instant; album zips take hours -> rank singles first
            scored.append((sc + (5 if p["id"].startswith("s:") else 0), p))
    scored.sort(key=lambda x: -x[0])
    out, seen = [], set()
    for _, p in scored[:limit]:
        k = p["id"]
        if k in seen:
            continue
        seen.add(k)
        out.append(p)
    _fill_covers(out)
    return out


_cover_url_cache: dict[str, str] = {}
_jay_album_pics: dict[str, str] | None = None


def _jay_album_map() -> dict[str, str]:
    """Normalized official-album name -> cover URL, from Jay's netease
    artist page (id 6452). One HTTP call, cached process-wide. Official
    names use half-width digits (11月的萧邦) while the catalog uses
    full-width (十一月的萧邦) — normalization maps both onto the digit."""
    global _jay_album_pics
    if _jay_album_pics is not None:
        return _jay_album_pics
    m: dict[str, str] = {}
    try:
        req = urllib.request.Request(
            "https://music.163.com/api/artist/albums/6452?limit=60&offset=0",
            headers={"User-Agent": _UA, "Referer": "https://music.163.com/"})
        d = json.loads(urllib.request.urlopen(req, timeout=20).read())

        def _n(s: str) -> str:
            s = (s or "").lower()
            s = re.sub(r"[^\w一-鿿]", "", s)
            # full-width digits -> half-width (十X handled below by alias)
            tbl = str.maketrans("０１２３４５６７８９", "0123456789")
            return s.translate(tbl)

        for a in d.get("hotAlbums", []):
            pic = a.get("picUrl") or ""
            if not pic:
                continue
            m[_n(a.get("name") or "")] = pic
        # Catalog/filename spelling variants of 十一月的萧邦 (full-width 十,
        # 萧/肖) all normalize differently from the official 11月的萧邦 —
        # alias them explicitly (the containment fallback would also catch
        # these, but the exact hit avoids false containment matches)
        if "11月的萧邦" in m:
            for variant in ("十一月的萧邦", "十一月的肖邦", "11月的肖邦"):
                m[variant] = m["11月的萧邦"]
    except Exception as e:
        print(f"[jay] album map fetch failed: {e}")
    _jay_album_pics = m
    return m


def _album_cover_url(title: str, album: str = "") -> str:
    """Album cover image URL for embedding into the mp3 (v2.9.40).

    The catalog has no cover art. Match the album against Jay's official
    netease album list (see _jay_album_map). Songs without an album
    (per-song singles) get no cover — the tagger just skips it. Cached
    by title|album; empty on failure (tags still get written)."""
    key = f"{title}|{album}"
    if key in _cover_url_cache:
        return _cover_url_cache[key]
    url = ""
    if album:
        m = _jay_album_map()

        def _n(s: str) -> str:
            s = (s or "").lower()
            s = re.sub(r"[^\w一-鿿]", "", s)
            return s.translate(str.maketrans("０１２３４５６７８９",
                                             "0123456789"))

        url = m.get(_n(album)) or ""
        if not url:
            # loose containment: catalog album name inside an official name
            na = _n(album)
            for k, v in m.items():
                if na and (na in k or k in na):
                    url = v
                    break
    _cover_url_cache[key] = url
    return url


_cover_backfill_cache: dict[str, str] = {}


def _fill_covers(rows: list[dict]) -> None:
    """Batch cover backfill for returned rows only. One nav search per row
    title (hits ≤ limit, ~0.3s each on LAN); cache by title|album."""
    try:
        import download_server as _ds
    except Exception:
        return
    for p in rows:
        if p.get("pic"):
            continue
        key = f"{p['title']}|{p.get('album', '')}"
        if key in _cover_backfill_cache:
            p["pic"] = _cover_backfill_cache[key]
            continue
        url = ""
        try:
            hits = _ds._nav_search(f"周杰伦 {p.get('album') or p['title']}", 1)
            if hits and hits[0].get("coverArt"):
                sid = hits[0]["id"]
                base = _ds._nav_songs_base()
                url = (f"{base}/rest/getCoverArt.view?u=admin&p=admin123"
                       f"&v=1.16.1&c=mini_player&id={sid}&size=300")
        except Exception:
            url = ""
        _cover_backfill_cache[key] = url
        p["pic"] = url


# --------------------------------------------------------------- download ----

def _ffmpeg_convert(src: Path, dest: Path) -> tuple[bool, str]:
    try:
        r = subprocess.run(
            [_FFMPEG, "-y", "-i", str(src), "-codec:a", "libmp3lame",
             "-b:a", "320k", "-vn", str(dest)],
            capture_output=True, text=True, timeout=600,
            creationflags=subprocess.CREATE_NO_WINDOW if os.name == "nt" else 0)
        if r.returncode != 0 or not dest.exists():
            return False, (r.stderr or "")[-500:]
        return True, ""
    except Exception as e:
        return False, str(e)


_ZIP_LOCK = __import__("threading").Lock()


def _get_album_zip(link: str, dirname: str, on_progress=None) -> Path | None:
    """Download album zip into cache (skip if already there)."""
    CACHE.mkdir(parents=True, exist_ok=True)
    dest = CACHE / f"{sanitize(dirname)}.zip"
    if dest.exists() and dest.stat().st_size > 1_000_000:
        return dest
    info = ctfile_downurl(link)
    if not info:
        return None
    with _ZIP_LOCK:
        if dest.exists() and dest.stat().st_size > 1_000_000:
            return dest
        tmp = dest.with_suffix(".part")
        # note: downurl token may expire during a multi-hour download; on
        # failure re-solve and resume (Range) until the zip is complete
        total = info["size_bytes"]
        while True:
            try:
                http_download(info["downurl"], tmp, on_progress=on_progress,
                              size_hint=total)
                break
            except Exception as e:
                print(f"[jay] zip download retry: {e}")
                time.sleep(10)
                fresh = ctfile_downurl(link)
                if not fresh:
                    continue
                info, total = fresh, fresh["size_bytes"]
        tmp.rename(dest)
    return dest


def _zip_track_index(zf) -> dict[str, str]:
    """Track-number -> title map from the zip's list.txt (encrypted, pwd 1024).
    Filenames are often generic ("歌手 - [专辑](年)[格式] [N].wav"); the real
    titles live in list.txt as "01 以父之名" lines."""
    mapping: dict[str, str] = {}
    list_name = next((n for n in zf.namelist()
                      if n.rsplit("/", 1)[-1].lower() in ("list.txt", "曲目.txt")),
                     None)
    if not list_name:
        return mapping
    try:
        raw = zf.read(list_name, pwd=_PASSCODE.encode())
    except Exception:
        try:
            raw = zf.read(list_name)
        except Exception:
            return mapping
    for enc in ("utf-8", "gb18030", "utf-16"):
        try:
            txt = raw.decode(enc)
            break
        except Exception:
            txt = raw.decode("utf-8", "replace")
    for line in txt.splitlines():
        m = re.match(r"^\s*(?:music)?(\d{1,3})\s*[\.、\s]\s*(.+?)\s*$", line)
        if m:
            t = _clean_title(m.group(2))
            if t:
                mapping[m.group(1)] = t
    return mapping


def _zip_cue_index(zf) -> dict[str, tuple[float, float]]:
    """Track-number -> (start_sec, end_sec) from the zip's .cue sheet.

    Single-WAV albums (whole disc image + cue) carry per-track INDEX times:
      TRACK 06 AUDIO / TITLE "枫" / INDEX 01 21:55:27
    INDEX format MM:SS:FF where FF is 75ths of a second; end = next track's
    INDEX 01 (or INDEX 00 gap start), last track runs to disc end."""
    cues = {}
    cue_name = next((n for n in zf.namelist() if n.rsplit("/", 1)[-1].lower()
                     .endswith(".cue")), None)
    if not cue_name:
        return cues
    try:
        raw = zf.read(cue_name, pwd=_PASSCODE.encode())
    except Exception:
        try:
            raw = zf.read(cue_name)
        except Exception:
            return cues
    for enc in ("gb18030", "utf-8", "utf-16"):
        try:
            txt = raw.decode(enc)
            break
        except Exception:
            txt = raw.decode("utf-8", "replace")
    tracks: list[tuple[int, str | None, float]] = []  # (no, title, start_sec)
    cur_no, cur_title = 0, None
    for line in txt.splitlines():
        m = re.match(r'\s*TRACK\s+(\d+)\s+AUDIO', line)
        if m:
            cur_no, cur_title = int(m.group(1)), None
            continue
        m = re.match(r'\s*TITLE\s+"([^"]*)"', line)
        if m and cur_no:
            cur_title = m.group(1)
            continue
        m = re.match(r'\s*INDEX\s+01\s+(\d+):(\d+):(\d+)', line)
        if m and cur_no:
            sec = int(m.group(1)) * 60 + int(m.group(2)) + int(m.group(3)) / 75.0
            tracks.append((cur_no, cur_title, sec))
            cur_no = 0
    tracks.sort(key=lambda t: t[2])
    for i, (no, title, start) in enumerate(tracks):
        end = tracks[i + 1][2] if i + 1 < len(tracks) else 0.0  # 0 = to disc end
        cues[str(no)] = (start, end)
    return cues


_TRACK_NUMBER = re.compile(r"\[(\d+)\]$|^(?:music)?(\d+)(?=[.、 _-]|$)", re.I)
_AUDIO_SUFFIXES = {".wav", ".ape", ".flac", ".mp3", ".ogg", ".m4a"}


def _find_album_track(zf, title: str):
    """Choose an audio member and an optional cue span using the album track list."""
    want = _norm(title)
    audio = [name for name in zf.namelist()
             if Path(name).suffix.lower() in _AUDIO_SUFFIXES]
    numbers = {int(no) for no, name in _zip_track_index(zf).items()
               if _norm(name) == want}
    for name in audio:
        match = _TRACK_NUMBER.search(Path(name).stem)
        if match and int(match.group(1) or match.group(2)) in numbers:
            return name, None

    cues = _zip_cue_index(zf) if len(audio) == 1 else {}
    if cues and len(cues) > 1:
        if len(numbers) == 1 and (span := cues.get(str(next(iter(numbers))))):
            return audio[0], span
        return None, None

    for name in audio:
        stem = Path(name).stem
        if _norm(stem) == want or _norm(_clean_title(stem)) == want:
            return name, None
    return None, None


def _extract_track(zip_path: Path, title: str, out_dir: Path, meta: dict) -> Path | None:
    """Extract a track from a local album zip."""
    import zipfile

    try:
        with zipfile.ZipFile(zip_path) as zf:
            return _extract_album_member(zf, title, out_dir, meta)
    except (OSError, zipfile.BadZipFile) as error:
        print(f"[jay] zip extraction failed: {error}")
        return None


def _extract_album_member(zf, title: str, out_dir: Path, meta: dict) -> Path | None:
    out_dir.mkdir(parents=True, exist_ok=True)
    dest = out_dir / f"\u5468\u6770\u4f26 - {sanitize(title)}.mp3"
    if dest.exists():
        return dest
    member, span = _find_album_track(zf, title)
    if member is None:
        print(f"[jay] track not found in zip: {title}")
        return None
    if span is not None:
        return _extract_cue_span(zf, member, span, title, out_dir, meta, dest)
    print(f"[jay] zip member: {member}")
    tmp = out_dir / f"_jay_tmp_{os.getpid()}_{sanitize(title)}{Path(member).suffix}"
    with zf.open(member, pwd=_PASSCODE.encode()) as src, open(tmp, "wb") as dst:
        while True:
            chunk = src.read(1024 * 1024)
            if not chunk:
                break
            dst.write(chunk)
    ok, err = _ffmpeg_convert(tmp, dest)
    try:
        tmp.unlink()
    except Exception:
        pass
    if not ok:
        print(f"[jay] convert failed: {err}")
        try:
            dest.unlink()
        except Exception:
            pass
        return None
    try:
        write_tags(dest, meta)
    except Exception as e:
        print(f"[jay] tag embedding failed: {e}")
    return dest


def _extract_cue_span(zf, member: str, span: tuple[float, float],
                      title: str, out_dir: Path, meta: dict, dest: Path) -> Path | None:
    """Extract one track from a single-WAV disc image via cue times.
    Streams the (huge, encrypted) wav member out, then ffmpeg cuts the span."""
    start, end = span
    tmp = out_dir / f"_jay_tmp_{os.getpid()}_{sanitize(title)}{Path(member).suffix}"
    try:
        with zf.open(member, pwd=_PASSCODE.encode()) as src, open(tmp, "wb") as dst:
            while True:
                chunk = src.read(4 * 1024 * 1024)
                if not chunk:
                    break
                dst.write(chunk)
        cmd = [_FFMPEG, "-y"]
        if start > 0:
            cmd += ["-ss", f"{start:.3f}"]
        cmd += ["-i", str(tmp)]
        if end > start:
            cmd += ["-to", f"{end - start:.3f}"]
        cmd += ["-codec:a", "libmp3lame", "-b:a", "320k", str(dest)]
        r = subprocess.run(cmd, capture_output=True, text=True, timeout=1800,
                           creationflags=subprocess.CREATE_NO_WINDOW if os.name == "nt" else 0)
        if r.returncode != 0 or not dest.exists():
            print(f"[jay] cue split ffmpeg failed: {(r.stderr or '')[-300:]}")
            return None
    finally:
        try:
            tmp.unlink()
        except Exception:
            pass
    try:
        write_tags(dest, meta)
    except Exception as e:
        print(f"[jay] tag embedding failed: {e}")
    return dest


def jay_download_album_track(pick: dict, out_dir: Path, on_progress=None) -> Path | None:
    """Full album-track pipeline: zip cache -> extract -> convert -> tag."""
    # parse id "a:<dirname>|<title>"
    body = pick["id"][2:]
    dirname, title = body.split("|", 1)
    idx = _load_index()
    entry = None
    for p in idx.get(_norm(title), []):
        if p["id"] == pick["id"]:
            entry = p
            break
    if entry is None:
        return None
    dest = out_dir / f"周杰伦 - {sanitize(title)}.mp3"
    if dest.exists():
        return dest
    zip_path = _get_album_zip(entry["link"], dirname, on_progress=on_progress)
    if zip_path is None:
        return None
    meta = {"title": title, "artist": "周杰伦",
            "album": entry.get("album", ""),
            "cover": _album_cover_url(title, entry.get("album", ""))}
    dest2 = _extract_track(zip_path, title, out_dir, meta)
    if dest2:
        _save_lrc(dest2, title)
    return dest2


def jay_download_single(pick: dict, out_dir: Path, on_progress=None) -> Path | None:
    """Per-song direct download + convert + tag."""
    fid = pick["id"][2:]
    info = ctfile_downurl(f"https://url53.ctfile.com/f/{fid}?p={_PASSCODE}")
    if not info:
        return None
    out_dir.mkdir(parents=True, exist_ok=True)
    title = pick["title"]
    dest = out_dir / f"周杰伦 - {sanitize(title)}.mp3"
    if dest.exists():
        return dest
    tmp = out_dir / f"_jay_tmp_{os.getpid()}_{sanitize(title)}{Path(info['file_name']).suffix or '.flac'}"
    http_download(info["downurl"], tmp, on_progress=on_progress)
    ok, err = _ffmpeg_convert(tmp, dest)
    try:
        tmp.unlink()
    except Exception:
        pass
    if not ok:
        print(f"[jay] convert failed: {err}")
        return None
    meta = {"title": title, "artist": "周杰伦", "album": pick.get("album", ""),
            "cover": _album_cover_url(title, pick.get("album", ""))}
    try:
        write_tags(dest, meta)
    except Exception as e:
        print(f"[jay] tag embedding failed: {e}")
    _save_lrc(dest, title)
    return dest


def _save_lrc(dest: Path, title: str) -> None:
    """Sidecar .lrc for the library (tagger reads it into USLT on retag;
    Navidrome serves it for in-app scrolling lyrics)."""
    lrc_path = dest.with_suffix(".lrc")
    if lrc_path.exists():
        return
    txt = fetch_lrc(title)
    if txt:
        lrc_path.write_text(txt, encoding="utf-8")
        print(f"[jay] lrc saved: {lrc_path.name}")


if __name__ == "__main__":
    if len(sys.argv) >= 2 and sys.argv[1] == "search":
        for i, p in enumerate(jay_search(sys.argv[2], 10), 1):
            print(f"{i:3}. {p['title']}  [{p['album']}]  {p['id']}")
    elif len(sys.argv) >= 4 and sys.argv[1] == "downurl":
        print(json.dumps(ctfile_downurl(sys.argv[2]), ensure_ascii=False)[:300])
    else:
        print("usage: provider_jay.py search <kw> | downurl <ctfile-link>")
