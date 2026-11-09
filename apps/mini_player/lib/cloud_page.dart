import 'dart:convert';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:just_audio/just_audio.dart' show AudioPlayer;

import 'audio_handler.dart' show AudioHandler;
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
    _load();
    _matchLocal();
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

  /// 试听：**本地曲库已有的歌直接播本地那首**（走离线缓存/Navidrome 流，
  /// 不碰云直链——网易云喜欢的音乐大多是 fee=1，云源解不出但本地早就有了）。
  /// 本地没有才走云端直链（fee=8 免费曲可解；fee=1 提示 VIP）。
  /// 播放失败也要给 toast——云页看不到主页的 playError 条。
  Future<void> _preview(Map<String, dynamic> t) async {
    final sid = '${t['id']}';
    setState(() {
      previewSid = sid;
      previewLoading = true;
    });
    // ① 本地命中：直接播本地 Song（含其 Navidrome 封面/时长/统计 id）
    final local = _localSong(t);
    if (local != null) {
      await widget.handler.playNow([local], 0);
      if (!mounted) return;
      setState(() => previewLoading = false);
      await Future.delayed(const Duration(milliseconds: 2500));
      if (!mounted) return;
      if (!widget.handler.player.playing) {
        showAppToast(context, '「${t['title']}」本地播放失败（缓存可能被系统清理，稍后重试或重新缓存）');
      }
      return;
    }
    // ② 本地没有：走云直链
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
      // 构造一个临时 Song 直接播（streamUrl 用服务端解析出的直链）
      final song = Song(
        id: 'cloud_${widget.platform}_$sid',
        title: '${t['title']}',
        artist: '${t['artist']}',
        album: '${t['album'] ?? ''}',
        streamUrl: url,
      );
      await widget.handler.playNow([song], 0);
      // 播放是否真的起来：短暂等待后看底层播放器状态，失败弹提示
      await Future.delayed(const Duration(milliseconds: 2500));
      if (!mounted) return;
      if (!widget.handler.player.playing) {
        showAppToast(context, '「${t['title']}」播放失败：直链可能已失效，点 + 入库改走下载');
      }
    } catch (e) {
      if (mounted) {
        setState(() => previewLoading = false);
        showAppToast(context, '试听失败：$e');
      }
    }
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
                        return ListTile(
                          dense: true,
                          leading: (t['cover'] ?? '').isNotEmpty
                              ? ClipRRect(
                                  borderRadius: BorderRadius.circular(6),
                                  child: CachedNetworkImage(
                                    imageUrl: t['cover'],
                                    width: 44, height: 44, fit: BoxFit.cover,
                                    errorWidget: (_, __, ___) =>
                                        const Icon(Icons.music_note, size: 30),
                                  ),
                                )
                              : const Icon(Icons.music_note, size: 30),
                          title: Text('${t['title']}',
                              maxLines: 1, overflow: TextOverflow.ellipsis),
                          subtitle: Row(children: [
                            Flexible(
                              child: Text('${t['artist']}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                      fontSize: 12,
                                      color: Colors.grey.shade500)),
                            ),
                            if (owned) ...[
                              const SizedBox(width: 6),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 5, vertical: 1),
                                decoration: BoxDecoration(
                                  color: const Color(0xFF26A69A)
                                      .withValues(alpha: 0.15),
                                  borderRadius: BorderRadius.circular(4),
                                ),
                                child: const Text('已在本地',
                                    style: TextStyle(
                                        fontSize: 9,
                                        color: Color(0xFF26A69A),
                                        fontWeight: FontWeight.bold)),
                              ),
                            ] else if (vip) ...[
                              const SizedBox(width: 6),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 5, vertical: 1),
                                decoration: BoxDecoration(
                                  color: const Color(0xFFFFD54F),
                                  borderRadius: BorderRadius.circular(4),
                                ),
                                child: const Text('VIP',
                                    style: TextStyle(
                                        fontSize: 9,
                                        color: Colors.brown,
                                        fontWeight: FontWeight.bold)),
                              ),
                            ],
                          ]),
                          // 已在本地：右侧只有一个绿勾（播本地，无 + 需求）；
                          // 未在本地：试听按钮 + 入库按钮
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
