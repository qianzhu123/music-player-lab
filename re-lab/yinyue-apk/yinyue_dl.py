# -*- coding: utf-8 -*-
"""yinyue_dl.py — 音悦 App 下载链路复刻：输入歌名 -> 可下载直链列表。

逆向自 com.xuzly.hy.mc.app (RN+Hermes) bundle-decompiled.js，端点与签名算法
详见同目录 NOTES.md。所有算法均为静态恢复，python 独立实现，无 App 依赖。

通道（按可靠性排序，均已实测）：
  kuwo   — 搜索 search.kuwo.cn/r.s + 取链 mobi.kuwo.cn/mobi.s（无签名，结论a）
  kugou  — 搜索 complexsearchretry.kugou.com/v2/search/song（MD5 签名，结论b，
           盐 NVPh5oo715z5DIWAeQlhMDsWXXQV4hwt 首尾各一）+ 详情取链 dataiqs.com
  netease— 搜索 interface.music.163.com/eapi/batch（eapi AES-128-ECB 签名，结论b）

用法:
  python -I yinyue_dl.py <歌名> [歌手过滤]
输出: JSON 列表 {platform, name, artist, url, size/quality(可得时)}
"""
import hashlib
import json
import random
import re
import sys
import time
import urllib.parse
import urllib.request

urllib.request.install_opener(urllib.request.build_opener(urllib.request.ProxyHandler({})))

UA_ANDROID = "Mozilla/5.0 (Linux; Android 12) AppleWebKit/537.36 Chrome/91 Mobile Safari/537.36"


def http_get(url, headers=None, timeout=10):
    req = urllib.request.Request(url, headers={"User-Agent": UA_ANDROID, **(headers or {})})
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return r.read().decode("utf-8", "replace")


def http_post(url, data, headers=None, timeout=10):
    req = urllib.request.Request(url, data=data, method="POST",
                                 headers={"User-Agent": UA_ANDROID, **(headers or {})})
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return r.read().decode("utf-8", "replace")


def head_ok(url):
    """HEAD 验证直链可达（部分源拒 HEAD 时退回 Range GET）"""
    for method, hdrs in (("HEAD", {}), ("GET", {"Range": "bytes=0-1023"})):
        try:
            req = urllib.request.Request(url, method=method,
                                         headers={"User-Agent": UA_ANDROID, **hdrs})
            with urllib.request.urlopen(req, timeout=10) as r:
                if r.status < 400:
                    return True
        except Exception:
            continue
    return False


# ---------------- kuwo（无签名） ----------------

def kuwo_search(kw, page=1, size=10):
    # 实测: r=search/search + ft=music + rformat=json 可用; r=search/list 已 nores
    qs = urllib.parse.urlencode({
        "all": kw, "ft": "music", "rformat": "json", "encoding": "utf8",
        "pn": str(page - 1), "rn": str(size), "r": "search/search",
        "user": "351564826140493", "prod": "kwplayer_ar_9.3.7.5", "corp": "kuwo",
    })
    body = http_get("http://search.kuwo.cn/r.s?" + qs)
    # 返回为单引号 pseudo-json（python dict 风格），先转 json
    m = re.search(r"\{.*\}", body, re.S)
    if not m:
        return []
    raw = m.group(0).replace("&nbsp;", " ")
    try:
        d = json.loads(raw)
    except json.JSONDecodeError:
        import ast
        d = ast.literal_eval(raw)
    out = []
    # 老接口 r.s 顶层就是 abslist（非 data.abslist）
    abslist = d.get("abslist") or (d.get("data") or {}).get("abslist") or []
    for it in abslist:
        out.append({
            "platform": "kuwo",
            "rid": it.get("DC_TARGETID") or it.get("MVPAY") or it.get("rid"),
            "name": it.get("SONGNAME") or it.get("NAME"),
            "artist": it.get("ARTIST"),
            "hasSQ": "bitrate:2000" in (it.get("N_MINFO") or "") or "bitrate:999" in (it.get("N_MINFO") or ""),
        })
    return [x for x in out if x["rid"]]


def kuwo_url(rid, quality="192kmp3"):
    qs = urllib.parse.urlencode({
        "f": "web", "user": "0", "source": "kwplayercar_ar_6.0.0.9_B_jiakong_vh.apk",
        "type": "convert_url_with_sign", "br": quality, "sig": "0", "rid": rid,
    })
    body = http_get("http://mobi.kuwo.cn/mobi.s?" + qs)
    d = json.loads(body)
    if d.get("code") == 200:
        return (d.get("data") or {}).get("url")
    return None


# ---------------- kugou（MD5 签名） ----------------

KG_SALT = "NVPh5oo715z5DIWAeQlhMDsWXXQV4hwt"


def kugou_sign(params: list) -> str:
    return hashlib.md5("".join(params).encode()).hexdigest()


def kugou_search(kw, page=1, size=5):
    ms = str(int(time.time() * 1000))
    ordered = [
        "bitrate=0", f"clienttime={ms}", "clientver=2000", "dfid=-", "filter=10",
        "inputtype=0", "iscorrection=1", "isfuzzy=0", f"keyword={kw}", f"mid={ms}",
        f"page={page}", f"pagesize={size}", "platform=WebFilter",
        "privilege_filter=0", "srcappid=2919", "token=", "userid=0", f"uuid={ms}",
    ]
    sig = kugou_sign([KG_SALT] + ordered + [KG_SALT])
    # 签名对原始值计算，但发送时 keyword 等需 URL 编码（App 内 axios 同样行为）
    qs = "&".join(ordered) + f"&signature={sig}"
    qs = re.sub(r"keyword=[^&]*", "keyword=" + urllib.parse.quote(kw), qs)
    body = http_get("https://complexsearchretry.kugou.com/v2/search/song?" + qs)
    d = json.loads(body)
    out = []
    for it in ((d.get("data") or {}).get("lists")) or []:
        h = it.get("SQFileHash") or it.get("hash_flac") or it.get("HQFileHash") \
            or it.get("hash_320") or it.get("FileHash") or it.get("hash") or ""
        singers = ",".join(s.get("name", "") for s in (it.get("Singers") or []) if isinstance(s, dict))
        out.append({
            "platform": "kugou",
            "hash": (h or it.get("FileHash") or "").lower(),
            "name": re.sub(r"<[^>]+>", "", it.get("SongName") or ""),
            "artist": singers,
            "albumpic": it.get("albumpic"),
        })
    return [x for x in out if x["hash"]]


def kugou_url(name):
    """dataiqs 兜底取链（App 内 getKugouVIP2 同源）"""
    try:
        body = http_get("https://dataiqs.com/api/kgmusic/?" + urllib.parse.urlencode(
            {"msg": name, "type": "song", "n": "0"}))
        d = json.loads(body)
        dd = d.get("data") or {}
        u = dd.get("song_url") or dd.get("mv_url")
        return u if (u and "http" in u) else None
    except Exception:
        return None


# ---------------- netease（eapi 签名） ----------------

EAPI_KEY = b"e82ckenh8dichen8"


def eapi_post(path, payload, url="http://interface.music.163.com/eapi/batch"):
    text = json.dumps(payload, separators=(",", ":"))
    digest = hashlib.md5(("nobody" + path + "use" + text + "md5forencrypt").encode()).hexdigest()
    msg = (path + "-36cd479b6b5-" + text + "-36cd479b6b5-" + digest).encode()
    pad = 16 - len(msg) % 16
    msg += bytes([pad]) * pad
    try:
        from Crypto.Cipher import AES
    except ImportError:
        raise SystemExit("需要 pycryptodome: pip install pycryptodome")
    hexed = AES.new(EAPI_KEY, AES.MODE_ECB).encrypt(msg).hex().upper()
    body = http_post(url, ("params=" + hexed).encode(),
                     headers={"Content-Type": "application/x-www-form-urlencoded"})
    return json.loads(body)


def netease_search(kw):
    d = eapi_post("/api/cloudsearch/pc",
                  {"s": kw, "type": 1, "limit": 5, "total": True, "offset": 0})
    out = []
    for s in ((d.get("result") or {}).get("songs")) or []:
        out.append({
            "platform": "netease",
            "id": s.get("id"),
            "name": s.get("name"),
            "artist": ",".join(a.get("name", "") for a in (s.get("ar") or [])),
        })
    return out


def netease_url(song_id):
    try:
        d = eapi_post("/api/song/enhance/player/url",
                      {"ids": f"[{song_id}]", "br": 320000},
                      url="http://interface.music.163.com/eapi/song/enhance/player/url")
        data = d.get("data") or []
        return data[0].get("url") if data else None
    except Exception:
        return None


# ---------------- 主流程 ----------------

def find_song(kw, verify=True):
    """输入歌名，返回可下载直链列表（每条已 HEAD 验证可选）"""
    results = []

    # kuwo：搜索→取链一气呵成，无签名最稳
    try:
        for it in kuwo_search(kw)[:3]:
            q = "2000kflac" if it.get("hasSQ") else "192kmp3"
            url = kuwo_url(it["rid"], q) or kuwo_url(it["rid"], "192kmp3")
            if url:
                results.append({**it, "url": url, "quality": q})
    except Exception as e:
        print(f"[warn] kuwo chain: {e}", file=sys.stderr)

    # kugou：MD5 签名搜索 → dataiqs 兜底取链
    try:
        for it in kugou_search(kw)[:3]:
            url = kugou_url(it["name"])
            if url:
                results.append({**it, "url": url, "quality": "unknown"})
                break
    except Exception as e:
        print(f"[warn] kugou chain: {e}", file=sys.stderr)

    # netease：eapi 搜索 → 取链
    try:
        for it in netease_search(kw)[:2]:
            url = netease_url(it["id"])
            if url:
                results.append({**it, "url": url, "quality": "320kbps?"})
    except SystemExit:
        raise
    except Exception as e:
        print(f"[warn] netease chain: {e}", file=sys.stderr)

    if verify:
        results = [r for r in results if head_ok(r["url"]) or print(
            f"[warn] dead link dropped: {r['platform']} {r['name']}", file=sys.stderr)]
    return results


def main():
    kw = sys.argv[1] if len(sys.argv) > 1 else "晴天"
    no_verify = "-n" in sys.argv
    rs = find_song(kw, verify=not no_verify)
    print(json.dumps(rs, ensure_ascii=False, indent=2))
    print(f"\n# total {len(rs)} downloadable link(s) for '{kw}'", file=sys.stderr)


if __name__ == "__main__":
    main()
