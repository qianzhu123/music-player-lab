#!/usr/bin/env python3
"""Jay provider: Jay Chou catalog from sxcool1024/Jay (GitHub Pages + ctfile).

Protocol chain (verified e2e 2026-11):
  1. GET  urlapi.ctfile.com/api/v2/captcha/altcha?captcha_action=share_passcode
     -> {parameters:{algorithm PBKDF2/SHA-256, cost, keyLength, keyPrefix, nonce, salt}, signature}
  2. PoW: password = nonce_bytes + 4-byte big-endian counter, salt = salt_bytes,
     PBKDF2-HMAC-SHA256(iterations=cost, dklen=keyLength); find counter whose
     derivedKey hex starts with keyPrefix (~3s).
  3. token = base64(JSON {"challenge":{parameters,signature},
                          "solution":{counter,derivedKey,time:elapsed_seconds}})
     (full format only; compact tokens rejected with captcha_invalid; fresh
     challenge per request or captcha_expired)
  4. GET /api/v2/resource?kind=file&id=<uid-fid-chk>&folder_id=0&fk=&passcode=1024
     &type_id=0&altcha_token=... -> file meta (verifycode, file_chk, start_time,
     wait_seconds) + access_pass
  5. POST /api/v2/download {context:{id:"<uid-fid-chk>" (string), kind:"file",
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

_UA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36"
_PASSCODE = "1024"
_FFMPEG = "ffmpeg"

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
    chal = _call("https://urlapi.ctfile.com/api/v2/captcha/altcha"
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
    res = _call("https://urlapi.ctfile.com/api/v2/resource?" + q)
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
    r = _call("https://urlapi.ctfile.com/api/v2/download", body, timeout=20)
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
    for attempt in range(100):
        try:
            headers = {"User-Agent": _UA}
            if done:
                headers["Range"] = f"bytes={done}-"
            req = urllib.request.Request(url, headers=headers)
            resp = urllib.request.urlopen(req, timeout=120)
            if resp.status not in (200, 206):
                raise OSError(f"HTTP {resp.status}")
            if not total:
                cl = int(resp.headers.get("Content-Length") or 0)
                if cl:
                    total = cl + done if resp.status == 206 else cl
            with open(dest, "ab" if (done and resp.status == 206) else "wb") as fh:
                while True:
                    chunk = resp.read(256 * 1024)
                    if not chunk:
                        break
                    fh.write(chunk)
                    done += len(chunk)
                    if on_progress:
                        try:
                            on_progress(done, total)
                        except Exception:
                            pass
            if not total or done >= total:
                return done
            # short read: loop back and resume
            print(f"[jay] short read at {done}/{total}, retrying")
        except Exception as e:
            print(f"[jay] download attempt {attempt} failed at {done}: {e}")
            time.sleep(5)
    raise OSError(f"download kept failing after retries ({done} bytes)")


# ------------------------------------------------------------------ index ----

_norm_cache: dict[str, list[dict]] | None = None


def _load_index() -> dict[str, list[dict]]:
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
                    "link": link})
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
                "link": album_link})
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


def jay_search(keyword: str, limit: int = 10) -> list[dict]:
    """Search catalog by keyword: token containment against titles."""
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
    return out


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


def _extract_track(zip_path: Path, dirname: str, title: str, out_dir: Path,
                   meta: dict) -> Path | None:
    """Extract matching track from zip, convert to 320k mp3, tag, return dest."""
    out_dir.mkdir(parents=True, exist_ok=True)
    want = _norm(title)
    dest = out_dir / f"周杰伦 - {sanitize(title)}.mp3"
    if dest.exists():
        return dest
    import zipfile
    try:
        zf = zipfile.ZipFile(zip_path)
    except Exception as e:
        print(f"[jay] zip open failed: {e}")
        return None
    member = None
    for name in zf.namelist():
        base = name.rsplit("/", 1)[-1]
        stem = re.sub(r"\.[a-z0-9]+$", "", base, flags=re.I)
        if _norm(stem) == want:
            member = name
            break
    if member is None:
        # loose match: title contained in stem
        for name in zf.namelist():
            base = name.rsplit("/", 1)[-1]
            if want and want in _norm(base.rsplit("/", 1)[-1]):
                member = name
                break
    if member is None:
        # generic numbered filenames: map via list.txt (track order == catalog order)
        num_map = _zip_track_index(zf)
        rev = {_norm(t): int(n) for n, t in num_map.items()}
        audio = [n for n in zf.namelist()
                 if re.search(r"\.(wav|ape|flac|mp3|ogg|m4a)$", n, re.I)]
        if want in rev:
            no = rev[want]
            member = next((n for n in audio
                           if re.search(rf"\[{no}\]\.[a-z0-9]+$", n, re.I)
                           or re.search(rf"\[{no:02d}\]\.[a-z0-9]+$", n, re.I)),
                          None)
        if member is None:
            # fallback: numbered audio files, match number (zero-pad agnostic)
            for n in audio:
                stem = n.rsplit("/", 1)[-1]
                m = re.search(r"\[(\d+)\]", stem) or re.search(r"(\d+)\.", stem)
                if m:
                    t = num_map.get(m.group(1)) or num_map.get(
                        m.group(1).zfill(2))
                    if t and _norm(t) == want:
                        member = n
                        break
    if member is None:
        print(f"[jay] track not found in zip: {title}")
        return None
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


def jay_download_album_track(pick: dict, out_dir: Path, on_progress=None) -> Path | None:
    """Full album-track pipeline: zip cache -> extract -> convert -> tag."""
    _, dirname, title = pick["id"].split("|", 1)[0].split(":", 1)[1], "", ""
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
            "album": entry.get("album", "")}
    return _extract_track(zip_path, dirname, title, out_dir, meta)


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
    meta = {"title": title, "artist": "周杰伦", "album": pick.get("album", "")}
    try:
        write_tags(dest, meta)
    except Exception as e:
        print(f"[jay] tag embedding failed: {e}")
    return dest


if __name__ == "__main__":
    if len(sys.argv) >= 2 and sys.argv[1] == "search":
        for i, p in enumerate(jay_search(sys.argv[2], 10), 1):
            print(f"{i:3}. {p['title']}  [{p['album']}]  {p['id']}")
    elif len(sys.argv) >= 4 and sys.argv[1] == "downurl":
        print(json.dumps(ctfile_downurl(sys.argv[2]), ensure_ascii=False)[:300])
    else:
        print("usage: provider_jay.py search <kw> | downurl <ctfile-link>")
