# -*- coding: utf-8 -*-
"""网易云 eapi 签名复刻验证（结论 b 样本：算法已恢复，python 可独立复现）。

eapi: md5('nobody' + path + 'use' + text + 'md5forencrypt') ->
      AES-128-ECB(key='e82ckenh8dichen8', message=path + '-36cd479b6b5-' + text + '-36cd479b6b5-' + digest)
      POST body = params=<hex(大写)>
"""
import hashlib
import json
import urllib.parse
import urllib.request

# 关键：绕过系统代理
urllib.request.install_opener(urllib.request.build_opener(urllib.request.ProxyHandler({})))

KEY = b"e82ckenh8dichen8"

def eapi(path, payload: dict) -> bytes:
    text = json.dumps(payload)
    digest = hashlib.md5(("nobody" + path + "use" + text + "md5forencrypt").encode()).hexdigest()
    msg = (path + "-36cd479b6b5-" + text + "-36cd479b6b5-" + digest).encode()
    # AES-128-ECB, PKCS7, 零依赖实现
    pad = 16 - len(msg) % 16
    msg = msg + bytes([pad]) * pad
    from Crypto.Cipher import AES  # pycryptodome
    enc = AES.new(KEY, AES.MODE_ECB).encrypt(msg)
    return ("params=" + enc.hex().upper()).encode()

def main():
    kw = "晴天"
    path = "/api/cloudsearch/pc"
    payload = {"s": kw, "type": 1, "limit": 5, "total": True, "offset": 0}
    body = eapi(path, payload)
    req = urllib.request.Request(
        "http://interface.music.163.com/eapi/batch",
        data=body, method="POST",
        headers={
            "User-Agent": "Mozilla/5.0 (Linux; Android 12) AppleWebKit/537.36 Chrome/91 Mobile",
            "Content-Type": "application/x-www-form-urlencoded",
            "Banner": "https://d1 — none",  # 占位，实际未用
        })
    # 去掉占位头
    req.headers.pop("Banner", None)
    with urllib.request.urlopen(req, timeout=10) as r:
        st = r.status
        data = json.loads(r.read().decode("utf-8", "replace"))
    print("HTTP", st)
    songs = ((data.get("result") or {}).get("songs")) or []
    print("songs:", len(songs))
    if songs:
        s0 = songs[0]
        print("first:", s0.get("name"), "-", (s0.get("ar") or [{}])[0].get("name"), "id=", s0.get("id"))

if __name__ == "__main__":
    main()
