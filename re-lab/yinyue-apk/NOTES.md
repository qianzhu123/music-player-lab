# 音悦 App（com.xuzly.hy.mc.app）逆向笔记 — 接口面盘点

> 工作目录 `re-lab/yinyue-apk/`。核心产物 `bundle-decompiled.js`（hbc-decompiler 输出，57MB）。
> 行号均指该文件。基线信息见任务画像（包名 com.xuzly.hy.mc.app，RN 新架构 + Hermes v90）。

## 一、后端家族（bundle-decompiled.js:607490-607585）

| 线路 | 域名/地址 |
|---|---|
| tencent 主线 | `*.tencent.listensoul.top`（socket/verilege/qqmusic/netease/kugou/migu/quan/ali/alist 各子域） |
| 备份 IP 组 | 1.95.79.205:3001/8989/5201/3400/8090、101.34.65.200:6400/4001/3500/5244 |
| 自有后端 | 118.25.186.48（:5000 kugou详情 / :5100 聚合搜索 / :8070 网盘文件） |
| alist | 101.34.65.200:5244，token `alist-e3145829-...`（bundle 内明文） |
| 汽水音乐 | https://api.vsaa.cn/api（qishuiURL） |

## 二、五类端点清单

### 搜索
- **soulpan**（自有网盘）: `GET http://118.25.186.48:8070/file/fuzzySearch?key=<kw>&pid=63ba390a22a3b2a9ec48448cbc3732ffb9d0ae2b&category=audio`（timeout 5000）→ data.items[]，name 去扩展名
- **xiajia**（自有聚合）: `GET http://118.25.186.48:5100/aggregate/search?key=<kw>&offset=<page>` → data.response[] {title, artist→name/ar}
- **kugou**: `GET https://complexsearchretry.kugou.com/v2/search/song` + MD5 签名（盐 `NVPh5oo715z5DIWAeQlhMDsWXXQV4hwt` 首尾各一，参数序 bitrate=0,clienttime,clientver=2000,dfid=-,filter=10,inputtype=0,iscorrection=1,isfuzzy=0,keyword,mid,page,pagesize=20,platform=WebFilter,privilege_filter=0,srcappid=2919,token=,userid=0,uuid）→ data.data.lists[]
- **kuwo**: `GET http://search.kuwo.cn/r.s?user=351564826140493&android_id=fa8c43e5884bf6d6&prod=kwplayer_ar_9.3.7.5&corp=kuwo&all=<kw>&pn=<page-1>&rn=30` → data.abslist[]，DC_TARGETID=rid
- **migu**: `GET http://m.music.migu.cn/migu/remoting/scr_search_tag`{rows:20,type:'2',keyword,pgc} → data.musics[]
- **qq**: `POST https://u.y.qq.com/cgi-bin/musicu.fcg` DoSearchForQQMusicDesktop（无签名，UA=MSIE9）→ data.req.data.body.song.list[]
- **wangyiyun**: `POST http://interface.music.163.com/eapi/batch`，body=eapi('/api/cloudsearch/pc',{s,type:1,limit:30,offset})（模块 1471，行 812330-812613）→ data.result.songs[]

### 详情/取链
- kugou 详情: `GET http://118.25.186.48:5000/kugou/song?hash=<hash>` → data.data（img→picUrl）；hash 回退链 SQFileHash→hash_flac→HQFileHash→hash_320→FileHash→hash→HASH（行 1179100）
- soulpan 直链: `GET http://118.25.186.48:8070/file/getDownloadUrl?fid=<file_id>` → **data.url 即下载直链**（行 1418100-1418300）
- QQ 取链: `POST https://qqmusic.tencent.listensoul.top/api/qqmusic/get-link` {songmid, quality:'标准'} timeout 5000 → data.data.url（行 814212-814400）
- kuwo 取链: `GET http://mobi.kuwo.cn/mobi.s?f=web&user=0&source=kwplayercar_ar_6.0.0.9_B_jiakong_vh.apk&type=convert_url_with_sign&br=<q>&sig=0&rid=<rid>`；quality 映射 HiRes/无损→2000kflac、高品→320kmp3、默认 192kmp3（行 633197）
- kugou 兜底: `GET https://dataiqs.com/api/kgmusic/?msg=<name>&type=song&n=0` → data.data.mv_url/song_url（行 815196）
- 汽水: `GET https://music.douyin.com/qishui/share/track?track_id=<id>` UA Chrome/91，正则取 _ROUTER_DATA → loaderData.track_page.audioWithLyricsOption.url（行 1186090）
- 酷狗分享码: `POST http://t.kugou.com/command/` 固定 appid=1001/clientver=9020/mid/clienttime/key（行 1185600），validPass 门槛

### 歌词（行 818223-819007、799558，待细读）
- getKugoulyric / getKuwolyric / getMigulyric / getQishuiLyrics

### 封面
- kugou: albumpic / 详情接口 img 字段；qq: search 结果自带；wangyiyun: songs[].al.picUrl

## 三、换源机制（searchSongCandidates，行 650848）

`buildSearchKeywords(song)` 生成 6 个关键词变体（原名+歌手 / 规范化标题+歌手 / 仅标题等），
逐个调适配器 `.searchSong(kw, 1, platform)`，命中 title+artist 双一致即换源。无新端点。

## 四、"免费下载"本质（行 441157）

每日限额 free=10 / validPass=250 / soul+validPass=100，**纯客户端计数**（downloadCount 存本地
Storage），直链接口本身无配额门禁 → 复刻侧无需模拟配额。

## 五、签名结论（初判，待动态验证钉死）

- (c) so 层签名：**排除**。lib/arm64-v8a 全为开源 RN/ffmpeg/lame/umeng，无业务 so。
- 自有后端（118.25.186.48 三端口、listensoul.top、mobi.kuwo.cn、dataiqs、qishui 解析）：
  反编译输出中**未见任何签名头**，初判 (a) 无签名。
- 上游平台直连（kugou MD5、网易 eapi/weapi/linuxapi）：属 (b)，但算法已全部恢复（见上）。
- 疑点待清：searchSong 入口的 AES(Date, minutes+'QWEASDZXC') 未见附加到自有后端请求，
  动态验证若裸 curl 全通即确认未使用。
