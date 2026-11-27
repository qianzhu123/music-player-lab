import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'audio_handler.dart' show AudioHandler;
import 'confirm_dialog.dart';
import 'home_page.dart' show SongTile;
import 'offline_store.dart';
import 'player_bar.dart' show PlayerBarHolder;
import 'player_bottom_bar.dart';
import 'search_download.dart' show selectedDownloadPath;
import 'subsonic.dart' show Song, Subsonic, serverBase;
import 'toast.dart';

/// 云账号歌单浏览（v2.9.8）：拉取网易云/QQ 音乐的歌单和曲目，
/// 目的只有一个——把喜欢的歌「加入本地曲库」（搜索下载入库）。
/// 免费曲服务端能解出试听 URL，app 内直接点播试听；VIP 曲标记「需 VIP」。

/// 安全解码 SP 缓存列表：形状不对静默丢弃（坏缓存不能挂住页面）。
/// 顶层函数：歌单页/曲目页两个 State 共用。
List<Map<String, dynamic>>? _decodeList(String? raw) {
  if (raw == null) return null;
  try {
    final arr = jsonDecode(raw) as List;
    return arr.whereType<Map<String, dynamic>>().toList();
  } catch (_) {
    return null;
  }
}

class CloudPlaylistsPage extends StatefulWidget {
  final Subsonic client;
  final AudioHandler handler; // 传给曲目页做试听
  final String platform; // netease | qq
  const CloudPlaylistsPage(
      {super.key,
      required this.client,
      required this.handler,
      required this.platform});

  @override
  State<CloudPlaylistsPage> createState() => _CloudPlaylistsPageState();
}

class _CloudPlaylistsPageState extends State<CloudPlaylistsPage> {
  List<dynamic>? playlists;

  /// 跳全屏播放页（共享底部迷你条入口）。
  void _openPlayer() {
    Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => const PlayerBarHolder()));
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  /// 歌单列表本地缓存 key（离线秒开，v2.9.17）。
  String get _cacheKey => 'cloud_playlists_cache_${widget.platform}';

  /// 先读缓存立即显示（离线也能进），在线则刷新覆盖。
  /// 离线（client.online=false）绝不发网络请求——连接挂死会拖 20 秒超时。
  Future<void> _load() async {
    // ① 缓存优先：有就先显示（下拉刷新/在线拉取成功后再覆盖）
    if (playlists == null) {
      final sp = await SharedPreferences.getInstance();
      final cached = _decodeList(sp.getString(_cacheKey));
      if (cached != null && mounted) setState(() => playlists = cached);
    }
    // ② 离线：到此为止（缓存有就显示，没有就空列表提示）
    if (!widget.client.online) {
      if (mounted && playlists == null) {
        setState(() => playlists = []);
        showAppToast(context, '离线且无缓存，连接后刷新');
      }
      return;
    }
    // ③ 在线拉取（失败时保留缓存内容）
    try {
      final r = await http.get(Uri.parse(
              '${serverBase(widget.client.server)}/cloud_playlists?platform=${widget.platform}'))
          .timeout(const Duration(seconds: 8));
      final j = jsonDecode(r.body) as Map<String, dynamic>;
      final list = (j['playlists'] ?? []).cast<Map<String, dynamic>>();
      if (mounted) setState(() => playlists = list);
      final sp = await SharedPreferences.getInstance();
      await sp.setString(_cacheKey, jsonEncode(list));
      // ④ 后台预热：把每个歌单的曲目也拉一遍写进缓存，
      //    否则离线时只有在线打开过的歌单有缓存可读
      _warmTrackCaches(sp, list);
    } catch (e) {
      if (mounted && playlists == null) {
        setState(() => playlists = []);
        showAppToast(context, '拉取歌单失败：$e');
      }
    }
  }

  /// 后台逐个预热歌单曲目缓存（fire-and-forget，不阻塞 UI、不弹错误）。
  Future<void> _warmTrackCaches(
      SharedPreferences sp, List<Map<String, dynamic>> list) async {
    final base = serverBase(widget.client.server);
    for (final p in list) {
      final pid = '${p['id'] ?? ''}';
      final dirid = '${p['dirid'] ?? '0'}';
      if (pid.isEmpty) continue;
      final key = 'cloud_tracks_cache_${widget.platform}_${pid}_$dirid';
      if (sp.getString(key) != null) continue; // 已有缓存，跳过
      try {
        final r = await http.get(Uri.parse('$base/cloud_tracks'
                '?platform=${widget.platform}'
                '&pid=${Uri.encodeComponent(pid)}'
                '&dirid=${Uri.encodeComponent(dirid)}'))
            .timeout(const Duration(seconds: 8));
        final j = jsonDecode(r.body) as Map<String, dynamic>;
        final tracks = (j['tracks'] ?? []).cast<Map<String, dynamic>>();
        await sp.setString(key, jsonEncode(tracks));
      } catch (_) {
        // 预热失败不致命：下次在线打开歌单页会再试
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final name = widget.platform == 'netease' ? '网易云音乐' : 'QQ 音乐';
    return Scaffold(
      appBar: AppBar(title: Text('$name · 我的歌单')),
      bottomNavigationBar: PlayerBottomBar(onOpenPlayer: _openPlayer),
      body: playlists == null
          ? const Center(child: CircularProgressIndicator())
          : playlists!.isEmpty
              ? Center(
                  child: Text(widget.platform == 'qq'
                      ? '未绑定 QQ 音乐账号\n到「我的」页先扫码绑定'
                      : '网易云未登录或无歌单\n到「我的」页先扫码绑定',
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.grey)))
              : RefreshIndicator(
                  onRefresh: _load,
                  child: ListView.builder(
                    itemCount: playlists!.length,
                    itemBuilder: (context, i) {
                      final p = playlists![i] as Map<String, dynamic>;
                      return ListTile(
                        leading: CircleAvatar(
                          backgroundColor:
                              Theme.of(context).colorScheme.primaryContainer,
                          child: Text('${p['count'] ?? 0}',
                              style: const TextStyle(fontSize: 12)),
                        ),
                        title: Text('${p['name']}',
                            maxLines: 1, overflow: TextOverflow.ellipsis),
                        subtitle: Text('${p['count']} 首',
                            style: const TextStyle(fontSize: 12)),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () => Navigator.of(context).push(MaterialPageRoute(
                            builder: (_) => CloudTracksPage(
                                client: widget.client,
                                handler: widget.handler,
                                platform: widget.platform,
                                pid: '${p['id']}',
                                dirid: '${p['dirid'] ?? '0'}',
                                pname: '${p['name']}'))),
                      );
                    },
                  ),
                ),
    );
  }
}

class CloudTracksPage extends StatefulWidget {
  final Subsonic client;
  final AudioHandler handler; // 试听走 handler.playNow（复用迷你条/播放统计）
  final String platform;
  final String pid;
  final String dirid; // QQ 歌单目录 id（网易云忽略）
  final String pname;
  const CloudTracksPage({
    super.key,
    required this.client,
    required this.handler,
    required this.platform,
    required this.pid,
    this.dirid = '0',
    required this.pname,
  });

  @override
  State<CloudTracksPage> createState() => _CloudTracksPageState();
}

class _CloudTracksPageState extends State<CloudTracksPage> {
  List<dynamic>? tracks;
  Set<String> adding = {}; // 正在入库的曲目 id
  Set<String> added = {}; // 已成功入库（本次会话内）
  Map<String, Song> localBySongKey = {}; // 「标题|歌手」小写 -> 本地 Song
  Set<String> cachedIds = {}; // 已缓存到手机的云曲 id（v2.9.15）
  // 整单离线（v2.9.31）：批量把整张歌单缓存到手机 + 预取歌词
  bool offlining = false;
  int offDone = 0, offTotal = 0, offFailed = 0;
  String offCur = '';

  /// 跳全屏播放页（共享底部迷你条入口）。
  void _openPlayer() {
    Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => const PlayerBarHolder()));
  }

  @override
  void initState() {
    super.initState();
    // 云歌单懒解析钩子（v2.9.12）：自动连播到未入库的云曲时，
    // handler 找服务端要直链（VIP 解不出→空→跳下一首）。
    widget.handler.urlResolver = _resolveUrl;
    _load();
    _matchLocal();
    _loadCachedIds();
  }

  /// 已缓存到手机的云曲 id（「已在本地」徽标数据源之一，v2.9.15）。
  Future<void> _loadCachedIds() async {
    try {
      final ids = await OfflineStore.cachedIds();
      if (mounted) setState(() => cachedIds = ids);
    } catch (_) {}
  }

  /// 该云曲是否"已在本地"：本地曲库匹配 或 已缓存到手机（可离线播）。
  bool _isLocallyAvailable(Map<String, dynamic> t) {
    if (_localSong(t) != null) return true;
    return cachedIds.contains('cloud_${widget.platform}_${t['id']}');
  }

  Widget _badge(String text, Color bg, Color fg) => Container(
        margin: const EdgeInsets.only(left: 6),
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(4),
        ),
        child: Text(text,
            style: TextStyle(
                fontSize: 9, color: fg, fontWeight: FontWeight.bold)),
      );

  /// 长按菜单（v2.9.15）：缓存到手机（离线可播，不进曲库）/
  /// 加入本地曲库（下载入 Navidrome）两个动作分开。
  void _showTrackActions(Map<String, dynamic> t) {
    final sid = '${t['id']}';
    final cloudId = 'cloud_${widget.platform}_$sid';
    final cached = cachedIds.contains(cloudId);
    final inLib = _isInLibrary(t);
    showModalBottomSheet(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.all(14),
              child: Text('「${t['title']}」',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.bold)),
            ),
            ListTile(
              leading: Icon(cached ? Icons.check_circle : Icons.download,
                  color: cached ? const Color(0xFF26A69A) : null),
              title: Text(cached ? '已缓存到手机' : '缓存到手机（离线可播，不进曲库）'),
              onTap: () {
                Navigator.pop(ctx);
                if (!cached) _cacheToPhone(t);
              },
            ),
            ListTile(
              leading: Icon(inLib ? Icons.check_circle : Icons.library_add,
                  color: inLib ? const Color(0xFF26A69A) : null),
              title: Text(inLib ? '已在本地曲库' : '加入本地曲库（下载入曲库）'),
              onTap: () {
                Navigator.pop(ctx);
                if (!inLib) _addToLibrary(t);
              },
            ),
          ],
        ),
      ),
    );
  }

  /// 缓存单首云曲到手机：解直链 → OfflineStore 落盘（id=cloud_<platform>_<sid>，
  /// 与播放时 OfflineStore.exists 检查天然衔接——缓存后离线可播）。
  Future<void> _cacheToPhone(Map<String, dynamic> t) async {
    final sid = '${t['id']}';
    final cloudId = 'cloud_${widget.platform}_$sid';
    if (adding.contains(sid)) return;
    setState(() => adding.add(sid));
    try {
      // 本地曲库命中：直接用本地 Song 的 Navidrome 流缓存
      // （本地曲播的是 Navidrome id，缓 Navidrome id 才能被 _playAt 命中）
      final local = _localSong(t);
      final songId = local?.id ?? cloudId;
      final url = local != null
          ? local.streamUrl
          : await _resolveUrl(Song(
              id: cloudId,
              title: '${t['title']}',
              artist: '${t['artist']}',
              album: '${t['album'] ?? ''}',
              streamUrl: ''));
      if (url == null || url.isEmpty) {
        if (mounted) {
          setState(() => adding.remove(sid));
          showAppToast(context, '「${t['title']}」解不出音源（VIP 版权曲），无法缓存');
        }
        return;
      }
      final song = Song(
        id: songId,
        title: '${t['title']}',
        artist: '${t['artist']}',
        album: '${t['album'] ?? ''}',
        streamUrl: url,
      );
      final failed = await OfflineStore.downloadAll([song], (_, __, ___) {});
      if (!mounted) return;
      setState(() {
        adding.remove(sid);
        if (failed == 0) cachedIds.add(songId);
      });
      showAppToast(context, failed == 0
          ? '「${t['title']}」已缓存到手机'
          : '「${t['title']}」缓存失败，稍后重试');
    } catch (e) {
      if (mounted) {
        setState(() => adding.remove(sid));
        showAppToast(context, '缓存失败：$e');
      }
    }
  }

  /// 整单离线（v2.9.31）：批量把整张歌单缓存到手机（OfflineStore）+
  /// 逐首预取歌词写进歌词缓存（subsonic.lyrics 自带 SP 缓存）。
  /// 用户不必每首都点开播放一遍——离线也能播全单、看全部歌词。
  /// 已缓存/已在本地曲库的自动跳过（本地曲库的歌歌词由播放时拉取，
  /// 这里只处理未入库的云曲）。串行执行，进度实时展示。
  Future<void> _offlineWholePlaylist() async {
    if (offlining) return;
    final list = tracks ?? [];
    if (list.isEmpty) return;
    // 待处理 = 未入曲库 且 未缓存到手机 的；已在曲库的只预取歌词
    final pending = [
      for (final t in list)
        if (_localSong(t) == null &&
            !cachedIds.contains('cloud_${widget.platform}_${t['id']}'))
          t
    ];
    final libSongs = [
      for (final t in list)
        if (_localSong(t) != null) _localSong(t)!
    ];
    final ok = await showConfirmDialog(
      context,
      title: '整张歌单离线？',
      content: pending.isEmpty
          ? '全部歌曲都已在本地或已缓存，将只预取歌词（${libSongs.length} 首）。'
          : '未缓存 ${pending.length} 首将下载到手机；已在曲库的 ${libSongs.length} 首'
              '预取歌词。完成后断网也能播放整张歌单、查看歌词。',
      confirmText: '开始离线',
    );
    if (ok != true || !mounted) return;
    setState(() {
      offlining = true;
      offDone = 0;
      offTotal = pending.length + libSongs.length;
      offFailed = 0;
      offCur = '';
    });
    // ① 已在曲库的歌：预取歌词（写进歌词缓存，离线可看；音频已在服务器/手机）
    for (final s in libSongs) {
      if (!mounted) return;
      setState(() {
        offCur = s.title;
        offDone++;
      });
      try {
        await widget.client.lyrics(s.id);
      } catch (_) {}
    }
    // ② 未缓存的云曲：解直链 → 下载到手机
    for (final t in pending) {
      if (!mounted) return;
      final sid = '${t['id']}';
      final title = '${t['title']}';
      setState(() {
        offCur = title;
        offDone++;
      });
      try {
        // ① 解直链（服务端三级兜底）
        final url = await _previewUrl(widget.platform, sid, title, '${t['artist']}');
        if (url == null || url.isEmpty) {
          offFailed++;
          continue;
        }
        // ② 下载到手机（id=cloud_<platform>_<sid>，播放时 exists 检查天然命中）
        final song = Song(
          id: 'cloud_${widget.platform}_$sid',
          title: title,
          artist: '${t['artist']}',
          album: '${t['album'] ?? ''}',
          streamUrl: url,
        );
        final failed = await OfflineStore.downloadAll([song], (_, __, ___) {});
        if (failed != 0) {
          offFailed++;
          continue;
        }
        if (mounted) {
          setState(() => cachedIds.add('cloud_${widget.platform}_$sid'));
        }
      } catch (_) {
        offFailed++;
      }
    }
    if (!mounted) return;
    setState(() => offlining = false);
    showAppToast(context, offFailed == 0
        ? '整单离线完成，断网也可播放与看歌词'
        : '离线完成：$offFailed 首解不出音源（VIP/版权）');
  }

  /// 从占位 Song 的 id（cloud_<platform>_<sid>）解直链。
  /// 带 title/artist：服务端 MUSIC_U/eapi 都解不出时按关键词走 kuwo 同名兜底。
  Future<String?> _resolveUrl(Song song) async {
    final parts = song.id.split('_');
    if (parts.length < 3) return null;
    final platform = parts[1];
    final sid = parts.sublist(2).join('_');
    return _previewUrl(platform, sid, song.title, song.artist);
  }

  /// 调 /cloud_preview（三级兜底：MUSIC_U → eapi → kuwo 同名曲）。
  Future<String?> _previewUrl(String platform, String sid,
      [String title = '', String artist = '']) async {
    try {
      final r = await http.get(Uri.parse(
              '${serverBase(widget.client.server)}/cloud_preview?platform=$platform'
              '&sid=${Uri.encodeComponent(sid)}'
              '&title=${Uri.encodeQueryComponent(title)}'
              '&artist=${Uri.encodeQueryComponent(artist)}'))
          .timeout(const Duration(seconds: 20));
      final j = jsonDecode(r.body) as Map<String, dynamic>;
      final url = j['url'] as String?;
      return (url != null && url.isNotEmpty) ? url : null;
    } catch (_) {
      return null;
    }
  }

  /// 本地已有匹配：按「标题+歌手」归一化比对（云 id 与本地 Navidrome id 无关联）。
  Future<void> _matchLocal() async {
    try {
      final all = await widget.client.allSongs();
      final map = <String, Song>{};
      for (final s in all) {
        map['${_norm(s.title)}|${_norm(s.artist)}'] = s;
      }
      if (mounted) setState(() => localBySongKey = map);
    } catch (_) {}
  }

  static String _norm(String s) {
    // 去空白/括号段/大小写差异：聚合源文件名和云标题风格常不同
    final t = s.toLowerCase().replaceAll(RegExp(r'\s|（[^）]*）|\([^)]*\)'), '');
    return t;
  }

  bool _isInLibrary(Map<String, dynamic> t) => _localSong(t) != null;

  /// 已在本地曲库的对应 Song（按「标题|歌手」归一化匹配）。
  Song? _localSong(Map<String, dynamic> t) {
    final key = '${_norm('${t['title']}')}|${_norm('${t['artist']}')}';
    final hit = localBySongKey[key];
    if (hit != null) return hit;
    // 歌手串可能是「A/B」多歌手：任一匹配也算
    for (final a in '${t['artist']}'.split('/')) {
      final k2 = '${_norm('${t['title']}')}|${_norm(a)}';
      final hit2 = localBySongKey[k2];
      if (hit2 != null) return hit2;
    }
    return null;
  }

  Future<void> _load() async {
    // ① 缓存优先：有就先显示（离线秒开，v2.9.17）
    final cacheKey =
        'cloud_tracks_cache_${widget.platform}_${widget.pid}_${widget.dirid}';
    if (tracks == null) {
      final sp = await SharedPreferences.getInstance();
      final cached = _decodeList(sp.getString(cacheKey));
      if (cached != null && mounted) setState(() => tracks = cached);
    }
    // ② 离线：到此为止（缓存有就显示，没有就空列表提示）
    if (!widget.client.online) {
      if (mounted && tracks == null) {
        setState(() => tracks = []);
        showAppToast(context, '离线且无缓存，连接后重进查看');
      }
      return;
    }
    // ③ 在线拉取（失败时保留缓存内容）
    try {
      final r = await http.get(Uri.parse(
              '${serverBase(widget.client.server)}/cloud_tracks?platform=${widget.platform}&pid=${Uri.encodeComponent(widget.pid)}&dirid=${Uri.encodeComponent(widget.dirid)}'))
          .timeout(const Duration(seconds: 8));
      final j = jsonDecode(r.body) as Map<String, dynamic>;
      final list = (j['tracks'] ?? []).cast<Map<String, dynamic>>();
      if (mounted) setState(() => tracks = list);
      final sp = await SharedPreferences.getInstance();
      await sp.setString(cacheKey, jsonEncode(list));
    } catch (e) {
      if (mounted && tracks == null) {
        setState(() => tracks = []);
        showAppToast(context, '拉取曲目失败：$e');
      }
    }
  }

  /// 加入本地曲库 = 走搜索下载管道：把歌名+歌手丢给 /download（netease 源，
  /// 服务端自动回退聚合源；QQ 源服务端直接转聚合源挑同名曲）。
  /// 加入成功后 Navidrome 扫描，本地曲库即可见。
  Future<void> _addToLibrary(Map<String, dynamic> t) async {
    final sid = '${t['id']}';
    if (adding.contains(sid) || added.contains(sid)) return;
    if (_isInLibrary(t)) {
      showAppToast(context, '「${t['title']}」已在本地曲库');
      return;
    }
    setState(() => adding.add(sid));
    try {
      final base = serverBase(widget.client.server);
      final platform = widget.platform;
      final r = await http.post(Uri.parse('$base${selectedDownloadPath(platform)}'),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({
            'provider': platform,
            'id': t['id'],
            'kw': '${t['title']} ${t['artist']}',
            'title': t['title'],
            'artist': t['artist'],
          })).timeout(const Duration(seconds: 15));
      if (!mounted) return;
      if (r.statusCode == 200) {
        setState(() {
          added.add(sid);
          adding.remove(sid);
        });
        showAppToast(context, '「${t['title']}」已加入下载队列，稍后入本地曲库');
      } else {
        setState(() => adding.remove(sid));
        showAppToast(context, '加入失败：${r.body}');
      }
    } catch (e) {
      if (mounted) {
        setState(() => adding.remove(sid));
        showAppToast(context, '加入失败：$e');
      }
    }
  }  /// 点行播放（与本地曲库同形式）：**整张歌单构建成完整队列**，点第 i 首
  /// 播第 i 首，上一首/下一首/自动连播全可用，反复点任意行都可切歌。
  /// 队列里：本地已有的映射到本地 Song（走离线缓存，统计封面全对）；
  /// 未入库的用占位 Song——播到它时 handler 经 urlResolver 懒解析直链
  /// （当前点播的这首先解析好带上），VIP 解不出则自动跳下一首。
  Future<void> _playFromList(Map<String, dynamic> t) async {
    final sid = '${t['id']}';
    final list = tracks ?? [];
    final idx = list.indexWhere((e) => '${e['id']}' == sid);
    if (idx == -1) return;

    // 未入库曲目：先把当前点播这首的直链解出来（解不出也入队——
    // handler 播到它时自然跳下一首，不阻塞整单）。
    String? url;
    final local = _localSong(t);
    if (local == null) {
      url = await _previewUrl(widget.platform, sid,
              '${t['title']}', '${t['artist']}');
      if (mounted && (url == null || url.isEmpty)) {
        showAppToast(context, '「${t['title']}」暂无免费音源，已从队列跳过（长按可下载入库）');
      }
    }
    if (!mounted) return;

    final queue = await _buildQueue(overrideUrl: local == null ? sid : null, url: url);
    await widget.handler.playNow(queue, idx);
  }

  /// 把整张歌单构建成播放队列：本地命中的用本地 Song；未入库曲目用占位
  /// Song（id=cloud_<platform>_<sid>，streamUrl 留空）——播到它时 handler
  /// 经 urlResolver 懒解析直链，解不出（VIP）自动跳下一首。
  /// overrideUrl/url：当前点播的曲子已解出直链，直接带上免二次解析。
  Future<List<Song>> _buildQueue({String? overrideUrl, String? url}) async {
    final list = tracks ?? [];
    final out = <Song>[];
    for (final t in list) {
      final tid = '${t['id']}';
      final local = _localSong(t);
      if (local != null) {
        out.add(local);
      } else if (overrideUrl != null && tid == overrideUrl) {
        out.add(Song(
          id: 'cloud_${widget.platform}_$tid',
          title: '${t['title']}',
          artist: '${t['artist']}',
          album: '${t['album'] ?? ''}',
          streamUrl: url ?? '',
        ));
      } else {
        // 未入库且非当前点播：占位（无直链，播到即跳过并提示）
        out.add(Song(
          id: 'cloud_${widget.platform}_$tid',
          title: '${t['title']}',
          artist: '${t['artist']}',
          album: '${t['album'] ?? ''}',
          streamUrl: '',
        ));
      }
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.pname, overflow: TextOverflow.ellipsis),
        actions: [
          // 整单离线（v2.9.31）：整张歌单缓存到手机，不必每首播一遍
          IconButton(
            tooltip: '整单离线（缓存到手机+歌词）',
            icon: offlining
                ? const SizedBox(
                    width: 18, height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.download_for_offline_outlined),
            onPressed: offlining ? null : _offlineWholePlaylist,
          ),
        ],
      ),
      bottomNavigationBar: PlayerBottomBar(onOpenPlayer: _openPlayer),
      body: tracks == null
          ? const Center(child: CircularProgressIndicator())
          : Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 2),
                  child: Row(
                    children: [
                      Text('${tracks!.length} 首',
                          style: const TextStyle(
                              fontSize: 12, color: Colors.grey)),
                      const Spacer(),
                      Text('点行播放 · 长按缓存/入库',
                          style: TextStyle(
                              fontSize: 11, color: Colors.grey.shade500)),
                    ],
                  ),
                ),
                // 整单离线进度条（v2.9.31）
                if (offlining)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        LinearProgressIndicator(
                            value: offTotal > 0 ? offDone / offTotal : null),
                        const SizedBox(height: 2),
                        Text('离线中 $offDone/$offTotal · $offCur',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontSize: 11, color: Colors.grey.shade500)),
                      ],
                    ),
                  ),
                Expanded(
                  child: RefreshIndicator(
                    onRefresh: _load,
                    child: ListView.builder(
                      itemCount: tracks!.length,
                      itemBuilder: (context, i) {
                        final t = tracks![i] as Map<String, dynamic>;
                        final sid = '${t['id']}';
                        // 本地命中→本地 Song（封面/时长来自 Navidrome）；
                        // 未入库→云曲 Song（外链封面）
                        final local = _localSong(t);
                        final songForTile = local ??
                            Song(
                              id: 'cloud_${widget.platform}_$sid',
                              title: '${t['title']}',
                              artist: '${t['artist']}',
                              album: '${t['album'] ?? ''}',
                              duration:
                                  t['duration'] != null ? t['duration'] as int : null,
                              streamUrl: '',
                            );
                        return SongTile(
                          song: songForTile,
                          client: widget.client,
                          coverUrlOverride: local == null &&
                                  (t['cover'] ?? '').isNotEmpty
                              ? t['cover'] as String
                              : null,
                          // 「已在本地」=本地曲库匹配 或 已缓存到手机；VIP 仅提示不禁点
                          badges: [
                            if (_isLocallyAvailable(t))
                              _badge('已在本地', const Color(0xFF26A69A)
                                  .withValues(alpha: 0.15), const Color(0xFF26A69A))
                            else if (widget.platform == 'netease' && t['fee'] == 1)
                              _badge('VIP', const Color(0xFFFFD54F), Colors.brown),
                          ],
                          // 点行=整单入队播放（与本地曲库同形式，可反复切歌）；
                          // 长按=弹菜单（缓存到手机 / 加入本地曲库）
                          onTap: () => _playFromList(t),
                          onLongPress: () => _showTrackActions(t),
                        );
                      },
                    ),
                  ),
                ),
              ],
            ),
    );
  }
}
