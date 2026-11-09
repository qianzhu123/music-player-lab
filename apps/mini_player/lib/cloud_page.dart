import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:just_audio/just_audio.dart' show AudioPlayer;

import 'audio_handler.dart' show AudioHandler;
import 'home_page.dart' show SongTile;
import 'subsonic.dart' show Song, Subsonic, serverBase;
import 'toast.dart';

/// 云账号歌单浏览（v2.9.8）：拉取网易云/QQ 音乐的歌单和曲目，
/// 目的只有一个——把喜欢的歌「加入本地曲库」（搜索下载入库）。
/// 免费曲服务端能解出试听 URL，app 内直接点播试听；VIP 曲标记「需 VIP」。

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

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await http.get(Uri.parse(
              '${serverBase(widget.client.server)}/cloud_playlists?platform=${widget.platform}'))
          .timeout(const Duration(seconds: 15));
      final j = jsonDecode(r.body) as Map<String, dynamic>;
      if (mounted) setState(() => playlists = j['playlists'] ?? []);
    } catch (e) {
      if (mounted) {
        setState(() => playlists = []);
        showAppToast(context, '拉取歌单失败：$e');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final name = widget.platform == 'netease' ? '网易云音乐' : 'QQ 音乐';
    return Scaffold(
      appBar: AppBar(title: Text('$name · 我的歌单')),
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
  Set<String> inLibrary = {}; // 本地曲库已有的曲目（按 标题|歌手 匹配）
  Map<String, Song> localBySongKey = {}; // 「标题|歌手」小写 -> 本地 Song
  // 试听状态
  String? previewSid;
  bool previewLoading = false;

  @override
  void initState() {
    super.initState();
    // 云歌单懒解析钩子（v2.9.12）：自动连播到未入库的云曲时，
    // handler 找服务端要直链（VIP 解不出→空→跳下一首）。
    widget.handler.urlResolver = _resolveUrl;
    _load();
    _matchLocal();
  }

  /// 从占位 Song 的 id（cloud_<platform>_<sid>）解直链。
  Future<String?> _resolveUrl(Song song) async {
    final parts = song.id.split('_');
    if (parts.length < 3) return null;
    final platform = parts[1];
    final sid = parts.sublist(2).join('_');
    try {
      final r = await http.get(Uri.parse(
              '${serverBase(widget.client.server)}/cloud_preview?platform=$platform&sid=${Uri.encodeComponent(sid)}'))
          .timeout(const Duration(seconds: 15));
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
    try {
      final r = await http.get(Uri.parse(
              '${serverBase(widget.client.server)}/cloud_tracks?platform=${widget.platform}&pid=${Uri.encodeComponent(widget.pid)}&dirid=${Uri.encodeComponent(widget.dirid)}'))
          .timeout(const Duration(seconds: 20));
      final j = jsonDecode(r.body) as Map<String, dynamic>;
      if (mounted) setState(() => tracks = j['tracks'] ?? []);
    } catch (e) {
      if (mounted) {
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
      final r = await http.post(Uri.parse('$base/download'),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({
            'provider': widget.platform,
            'id': t['id'],
            'kw': '${t['title']} ${t['artist']}',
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
  }

  /// 试听/播放：**整张歌单构建成完整队列**（与本地曲库播放形式一致，
  /// 上一首/下一首/自动连播全可用），点第 i 首播第 i 首。
  /// 队列里：本地已有的映射到本地 Song（走离线缓存/Navidrome，统计封面全对）；
  /// 未入库的用云直链占位（fee=8 免费曲可解；fee=1 VIP 解不出则提示）。
  Future<void> _preview(Map<String, dynamic> t) async {
    final sid = '${t['id']}';
    final list = tracks ?? [];
    final idx = list.indexWhere((e) => '${e['id']}' == sid);
    setState(() {
      previewSid = sid;
      previewLoading = true;
    });

    // ① 目标曲本地命中：直接从完整队列播（后续自动连播会跨本地/云混合）；
    // 播放失败由 handler 统一 toast（本地曲失败不跳片）。
    final local = _localSong(t);
    if (local != null) {
      final queue = await _buildQueue();
      final qIdx = queue.indexWhere((s) => s.id == local.id);
      await widget.handler.playNow(queue, qIdx >= 0 ? qIdx : 0);
      if (!mounted) return;
      setState(() => previewLoading = false);
      return;
    }

    // ② 本地没有：解云直链（解不出=VIP，提示走入库下载）；
    // 播放中失败由 handler 统一处理（toast + 自动跳下一首）。
    try {
      final r = await http.get(Uri.parse(
              '${serverBase(widget.client.server)}/cloud_preview?platform=${widget.platform}&sid=${Uri.encodeComponent(sid)}'))
          .timeout(const Duration(seconds: 15));
      final j = jsonDecode(r.body) as Map<String, dynamic>;
      final url = j['url'] as String?;
      if (!mounted) return;
      setState(() => previewLoading = false);
      if (url == null || url.isEmpty) {
        showAppToast(context, '「${t['title']}」试听不可用（VIP 版权曲，免费源解不出；点 + 走聚合源下载）');
        return;
      }
      final queue = await _buildQueue(overrideUrl: sid, url: url);
      final qIdx = queue.indexWhere((s) => s.id == 'cloud_${widget.platform}_$sid');
      await widget.handler.playNow(queue, qIdx >= 0 ? qIdx : 0);
    } catch (e) {
      if (mounted) {
        setState(() => previewLoading = false);
        showAppToast(context, '试听失败：$e');
      }
    }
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
    // VIP 禁点只针对网易云 fee=1（实测 fee=8 服务端也能解 320k URL）
    final isVip = (Map<String, dynamic> t) =>
        widget.platform == 'netease' && t['fee'] == 1;
    return Scaffold(
      appBar: AppBar(title: Text(widget.pname, overflow: TextOverflow.ellipsis)),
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
                      Text('点行试听 · 点+加入本地曲库',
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
                        final isAdded = added.contains(sid);
                        final isBusy = adding.contains(sid);
                        final vip = isVip(t);
                        final owned = _isInLibrary(t);
                        // 已在本地：永远可点（播本地）；未在本地才受 VIP 限制
                        final disabled = !owned && vip;
                        // 本地命中→本地 Song（封面/时长来自 Navidrome）；
                        // 未入库→占位 Song（外链封面，时长未知）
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
                        Widget badge(String text, Color bg, Color fg) => Container(
                              margin: const EdgeInsets.only(left: 6),
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 5, vertical: 1),
                              decoration: BoxDecoration(
                                color: bg,
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: Text(text,
                                  style: TextStyle(
                                      fontSize: 9,
                                      color: fg,
                                      fontWeight: FontWeight.bold)),
                            );
                        return SongTile(
                          song: songForTile,
                          client: widget.client,
                          coverUrlOverride: local == null &&
                                  (t['cover'] ?? '').isNotEmpty
                              ? t['cover'] as String
                              : null,
                          badges: [
                            if (owned)
                              badge('已在本地', const Color(0xFF26A69A)
                                  .withValues(alpha: 0.15), const Color(0xFF26A69A))
                            else if (vip)
                              badge('VIP', const Color(0xFFFFD54F), Colors.brown),
                          ],
                          // 已在本地：绿播按钮（播本地）；未在本地：试听+入库
                          trailing: owned
                              ? IconButton(
                                  icon: previewLoading && previewSid == sid
                                      ? const SizedBox(
                                          width: 16, height: 16,
                                          child: CircularProgressIndicator(
                                              strokeWidth: 2))
                                      : Icon(
                                          previewSid == sid
                                              ? Icons.graphic_eq
                                              : Icons.play_circle_outline,
                                          size: 22,
                                          color: previewSid == sid
                                              ? const Color(0xFF7C4DFF)
                                              : const Color(0xFF26A69A),
                                        ),
                                  tooltip: '播放本地缓存',
                                  onPressed: () => _preview(t),
                                )
                              : Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    IconButton(
                                      icon: previewLoading && previewSid == sid
                                          ? const SizedBox(
                                              width: 16, height: 16,
                                              child: CircularProgressIndicator(
                                                  strokeWidth: 2))
                                          : Icon(
                                              previewSid == sid
                                                  ? Icons.graphic_eq
                                                  : Icons.play_circle_outline,
                                              size: 22,
                                              color: previewSid == sid
                                                  ? const Color(0xFF7C4DFF)
                                                  : null,
                                            ),
                                      tooltip: vip ? '需 VIP，无法试听' : '试听',
                                      onPressed: disabled ? null : () => _preview(t),
                                    ),
                                    // 入库按钮
                                    isAdded
                                        ? const Icon(Icons.check,
                                            size: 20, color: Color(0xFF26A69A))
                                        : isBusy
                                            ? const SizedBox(
                                                width: 16, height: 16,
                                                child: CircularProgressIndicator(
                                                    strokeWidth: 2))
                                            : IconButton(
                                                icon: const Icon(Icons.add,
                                                    size: 22),
                                                tooltip: '加入本地曲库',
                                                onPressed: () => _addToLibrary(t),
                                              ),
                                  ],
                                ),
                          onTap: disabled ? null : () => _preview(t),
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
