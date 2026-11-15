# AGENTS.md — 音悦 App（com.xuzly.hy.mc.app）逆向复盘（自包含）

> 2026-11-15 完成静态+动态双闭环。工作目录 `re-lab/yinyue-apk/`（music-player-lab 仓内）。
> 下个会话不需要重新解包，一切以本文为准。

## 0. 目标画像

- APK: `base.apk`（64,472,183 B，SHA256 EFE4F8AA...CAC992），包名 `com.xuzly.hy.mc.app`，AGP 7.3.1
- 技术栈: React Native 新架构 + Hermes v90，业务逻辑 100% 在 `assets/index.android.bundle`（7.26MB）
- **无业务 so**：lib/arm64-v8a 全为开源库（RN/ffmpeg/lame/umeng）→ so 层签名路径直接排除

## 1. 产物清单

| 文件 | 说明 |
|---|---|
| `bundle-decompiled.js` (57MB) | hbc-decompiler 全量反编译，分析核心（pip install hermes-dec） |
| `strings-urls.txt` | bundle 字符串区 374 条 URL |
| `apk-listing.txt` | APK 1543 条目清单 |
| `NOTES.md` | 接口面盘点（端点表、签名算法、行号索引） |
| `yinyue_dl.py` | **复刻脚本（交付物）：输入歌名→可下载直链列表，已 e2e 跑通** |
| `verify_endpoints.py` / `verify_wyy.py` | 动态验证脚本（自有后端 / 网易 eapi） |
| `e2e-run5.txt` | 最终 e2e 运行证据（5 条已验证直链） |
| `extract/` | APK 解包产物 |

读 57MB 大文件的标准手法：PowerShell StreamReader 按行号区间（Read 工具无效）。

## 2. 下载链路架构（结论图）

```
搜索层(7路并发/可换源)            取链/详情层                     下载
├─ 自有 soulpan  118.25.186.48:8070 /file/fuzzySearch ─┐
├─ 自有 xiajia   118.25.186.48:5100 /aggregate/search  │
├─ kugou  complexsearchretry.kugou.com [MD5签名]       ├─→ 5000/kugou/song·8070/getDownloadUrl·
├─ kuwo   search.kuwo.cn/r.s [无签名]  ────────────────┤    qqmusic get-link·mobi.kuwo.cn·dataiqs
├─ migu   m.music.migu.cn [无签名]                     │    ·qishui share页解析
├─ qq     u.y.qq.com musicu.fcg [无签名] ──────────────┘         │
└─ netease interface.music.163.com/eapi [AES签名]  ─────────────┴─→ 普通 HTTP 直链(无防盗链)
```

"免费下载"本质：**每日 10 次限额是纯客户端计数**（downloadCount 存本地 Storage，
bundle 441157 行），直链接口无服务端配额门禁。

## 3. 签名结论（定版）

- **(c) so 层签名：排除**（无业务 so）。
- **(a) 无签名通道（已实测裸 HTTP 直通）**：
  - kuwo 全链：`search.kuwo.cn/r.s` 搜索 + `mobi.kuwo.cn/mobi.s?type=convert_url_with_sign` 取链（实测 200 + 直链）
  - qq musicu.fcg、migu scr_search_tag（静态确认无签名；migu 已 301 迁移）
- **(b) JS 层签名（算法全部恢复，python 已复现）**：
  - kugou MD5：盐 `NVPh5oo715z5DIWAeQlhMDsWXXQV4hwt` 首尾各拼一次，中间 18 参数按序 join 后 MD5（实测 200）
  - 网易 eapi：`md5('nobody'+path+'use'+json+'md5forencrypt')` → AES-128-ECB(key=`e82ckenh8dichen8`)，明文 `path-36cd479b6b5-json-36cd479b6b5-digest`，body=`params=<HEX大写>`（**实测 200 + 拿到 mp3 直链**）
- **自有后端 118.25.186.48（:5000/:5100/:8070）**：静态未见任何签名头；动态验证全部失败（见 §5），无法最终确认，但按代码不存在签名。

## 4. 端点速查表（详见 NOTES.md）

关键行号（bundle-decompiled.js）：后端配置 607490；searchSong 811180；网易加密模块 812330；
getQQSongListenSoul 814212；getKuwoVIP 633197；getKugouVIP2 815196；soulpan 直链 1418100；
kugou 详情 1179100；换源 searchSongCandidates 650848；下载限额 441157。

## 5. 动态验证结果与失败路径（防重走）

| 端点 | 结果 |
|---|---|
| kugou 签名搜索 | ✅ 200，5 条结果，MD5 算法复刻正确 |
| 网易 eapi 搜索+取链 | ✅ 200，端到端拿到 mp3 直链（python+pycryptodome） |
| kuwo r.s 搜索 | ✅ 200（**注意**：老 `r=search/list` 已 nores，须 `r=search/search&ft=music&rformat=json`；返回是单引号 pseudo-json，须 ast.literal_eval） |
| kuwo mobi.s 取链 | ✅ 200，直链含 flac/192kmp3 |
| **118.25.186.48 :5100/:8070/:5000** | ❌ TCP 通但 HTTP 层恰 5.0s 断连（curl exit 52）；**不是本机代理问题**（同 IP 备份端口正常）→ 服务半死或按 UA/源风控。HTTPS 同样失败 |
| ***.tencent.listensoul.top** | ❌ DNS 全 NXDOMAIN（DoH 复核），裸域 listensoul.top 还在 → App 主线路已死，App 现在只能靠备份 IP 组 |
| 101.34.65.200:4001 | ✅ 200，是 NeteaseCloudMusicApi 开源服务（但 /aggregate/search 404，路径不符） |
| 101.34.65.200:3500 | ✅ 200，jsososo QQMusicApi（/api/qqmusic/get-link 404） |
| 101.34.65.200:6400/:5244、47.94.135.96:8010 | ❌ 同 5s 断连模式 |
| **dataiqs.com（kugou 兜底取链）** | ❌ **域名已易主**：现在返回百度统计+UA 跳转广告页 → App 的 getKugouVIP2 兜底已死 |
| m.music.migu.cn | 301 迁移 |

**本机环境坑**：Clash TUN 会劫持 DNS（连 223.5.5.5 都返回 fake-IP 198.18.x.x）且代理把
部分国内直连掐成 502 —— 验证脚本一律 `ProxyHandler({})` 禁代理 + `--noproxy "*"`。

## 6. 复刻脚本用法

```powershell
python -I yinyue_dl.py 晴天        # 输出 JSON：[{platform,name,artist,url,quality}...]，均 HEAD 验证
```
通道：kuwo（无签名，最稳）+ netease（eapi）+ kugou（搜索可用、取链已死）。
依赖：pycryptodome（仅网易链）。晴天实测返回 5 条（含 flac 无损 1 条）。

## 7. 接入 music-player-lab 聚合源评估

- **推荐接 kuwo + netease 两链**：kuwo 零签名最稳、netease eapi 算法封闭可控（python 一函数）。
- kugou 只可当搜索候选源（签名简单），取链靠 5000/kugou/song（自有后端当前半死，接入前先探活）。
- 音悦自有后端（8070 网盘直链）设计上是最佳源（file_id→url 一步），但服务健康度差，不建议依赖。
- 注意 listensoul.top 主域已 NXDOMAIN：若将来想借 App 的 get-link 系，只能用备份 IP 组且随时会失效。
- 直链无防盗链参数（kuwo/网易均裸 curl 可下载），music-player-lab 侧无需 UA 特殊处理（kuwo car 源除外，URL 内嵌 source 参数即可）。

## 8. 铁律遵守记录

- 产物全部落在 `re-lab/yinyue-apk/` 内；Downloads\base.apk.1 原文件未动。
- 未触碰任何真机环境（全程静态 + PC 网络验证）。
- 失败路径已全部落盘（§5）。
