# -*- coding: utf-8 -*-
"""音悦 App 端点无签名直通性验证。

目的：钉死签名结论 (a)/(b)——自有后端(118.25.186.48)各端点是否裸 HTTP 即通。
验证顺序 = App 真实链路：搜索 -> 详情/取链 -> 直链可达性。
"""
import json
import sys
import urllib.parse
import urllib.request

UA = "Mozilla/5.0 (Linux; Android 12) AppleWebKit/537.36 Chrome/91 Mobile Safari/537.36"

# 关键：绕过系统代理（Clash TUN 会把 118.25.186.48 掐成 502）
_opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
urllib.request.install_opener(_opener)

def get(url, timeout=10, headers=None):
    req = urllib.request.Request(url, headers={"User-Agent": UA, **(headers or {})})
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return r.status, r.read().decode("utf-8", "replace")

def post_json(url, obj, timeout=10):
    data = json.dumps(obj).encode()
    req = urllib.request.Request(url, data=data, method="POST",
                                 headers={"User-Agent": UA,
                                          "Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return r.status, r.read().decode("utf-8", "replace")

def short(s, n=400):
    s = s if isinstance(s, str) else json.dumps(s, ensure_ascii=False)
    return s[:n].replace("\n", " ")

def main():
    kw = sys.argv[1] if len(sys.argv) > 1 else "晴天"
    q = urllib.parse.quote(kw)
    print(f"=== keyword: {kw} ===")
    results = {}

    # 1. 自有聚合搜索 xiajia (5100)
    try:
        st, body = get(f"http://118.25.186.48:5100/aggregate/search?key={q}&offset=1")
        d = json.loads(body)
        items = (d.get("data") or {}).get("response") or []
        results["xiajia"] = items
        print(f"[1] 5100/aggregate/search HTTP {st}, items={len(items)}")
        if items:
            print("    first:", short(items[0], 300))
    except Exception as e:
        print(f"[1] 5100/aggregate/search FAIL: {e}")

    # 2. 自有网盘搜索 soulpan (8070)
    fid = None
    try:
        st, body = get(f"http://118.25.186.48:8070/file/fuzzySearch?key={q}&pid=63ba390a22a3b2a9ec48448cbc3732ffb9d0ae2b&category=audio")
        d = json.loads(body)
        items = ((d.get("data") or {}).get("items")) or []
        print(f"[2] 8070/fuzzySearch HTTP {st}, items={len(items)}")
        if items:
            it = items[0]
            print("    keys:", short(list(it.keys()), 300))
            fid = it.get("file_id") or it.get("id") or it.get("fid")
            results["soulpan_first"] = it
    except Exception as e:
        print(f"[2] 8070/fuzzySearch FAIL: {e}")

    # 3. soulpan 取直链 getDownloadUrl
    if fid:
        try:
            st, body = get(f"http://118.25.186.48:8070/file/getDownloadUrl?fid={fid}")
            d = json.loads(body)
            url = (d.get("data") or {}).get("url")
            print(f"[3] 8070/getDownloadUrl fid={fid} HTTP {st} url={short(url, 150)}")
            if url:
                req = urllib.request.Request(url, method="HEAD", headers={"User-Agent": UA})
                with urllib.request.urlopen(req, timeout=10) as r:
                    print(f"    direct-link HEAD {r.status} type={r.headers.get('Content-Type')} len={r.headers.get('Content-Length')}")
        except Exception as e:
            print(f"[3] getDownloadUrl FAIL: {e}")
    else:
        print("[3] skip: no file_id from step 2")

    # 4. kugou 搜索(带 MD5 签名, 结论b样本) -> 5000/kugou/song 详情
    try:
        import hashlib, time, uuid
        ms = str(int(time.time() * 1000))
        params = [
            "NVPh5oo715z5DIWAeQlhMDsWXXQV4hwt", "bitrate=0", f"clienttime={ms}",
            "clientver=2000", "dfid=-", "filter=10", "inputtype=0", "iscorrection=1",
            "isfuzzy=0", f"keyword={kw}", f"mid={ms}", "page=1", "pagesize=5",
            "platform=WebFilter", "privilege_filter=0", "srcappid=2919", "token=",
            "userid=0", f"uuid={ms}", "NVPh5oo715z5DIWAeQlhMDsWXXQV4hwt",
        ]
        sig = hashlib.md5("".join(params).encode()).hexdigest()
        qs = urllib.parse.urlencode({
            "bitrate": "0", "clienttime": ms, "clientver": "2000", "dfid": "-",
            "filter": "10", "inputtype": "0", "iscorrection": "1", "isfuzzy": "0",
            "keyword": kw, "mid": ms, "page": "1", "pagesize": "5",
            "platform": "WebFilter", "privilege_filter": "0", "srcappid": "2919",
            "token": "", "userid": "0", "uuid": ms, "signature": sig,
        })
        st, body = get(f"https://complexsearchretry.kugou.com/v2/search/song?{qs}")
        d = json.loads(body)
        lists_ = ((d.get("data") or {}).get("lists")) or []
        print(f"[4] kugou MD5-signed search HTTP {st}, items={len(lists_)}")
        if lists_:
            h = lists_[0].get("SQFileHash") or lists_[0].get("HQFileHash") or lists_[0].get("FileHash")
            print("    first:", short({k: lists_[0].get(k) for k in ("SongName", "FileHash")}, 200))
            st, body = get(f"http://118.25.186.48:5000/kugou/song?hash={h}")
            d2 = json.loads(body)
            dd = d2.get("data") or {}
            print(f"[5] 5000/kugou/song hash={h[:16]}... HTTP {st} keys={short(list(dd.keys())[:15], 300)}")
    except Exception as e:
        print(f"[4/5] kugou chain FAIL: {e}")

if __name__ == "__main__":
    main()
