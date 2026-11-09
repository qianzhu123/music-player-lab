import 'dart:convert';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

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
  // 试听状态
  String? previewSid;
  bool previewLoading = false;

  @override
  void initState() {
    super.initState();
    _load();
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
  /// 服务端自动回退聚合源）。加入成功后 Navidrome 扫描，本地曲库即可见。
  Future<void> _addToLibrary(Map<String, dynamic> t) async {
    final sid = '${t['id']}';
    if (adding.contains(sid) || added.contains(sid)) return;
    setState(() => adding.add(sid));
    try {
      final base = serverBase(widget.client.server);
      final r = await http.post(Uri.parse('$base/download'),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({
            'provider': 'netease',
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

  /// 试听：网易云免费曲服务端解 URL 后直接播（用 AudioPlayer 太重，
  /// 这里起一个独立播放动作交给 AudioHandler 的 preview 通道）。
  Future<void> _preview(Map<String, dynamic> t) async {
    final sid = '${t['id']}';
    setState(() {
      previewSid = sid;
      previewLoading = true;
    });
    try {
      final r = await http.get(Uri.parse(
              '${serverBase(widget.client.server)}/cloud_preview?platform=${widget.platform}&sid=${Uri.encodeComponent(sid)}'))
          .timeout(const Duration(seconds: 15));
      final j = jsonDecode(r.body) as Map<String, dynamic>;
      final url = j['url'] as String?;
      if (!mounted) return;
      setState(() => previewLoading = false);
      if (url == null || url.isEmpty) {
        showAppToast(context, '「${t['title']}」试听不可用（需 VIP）');
        return;
      }
      // 构造一个临时 Song 直接播（streamUrl 用服务端解析出的直链）
      final song = Song(
        id: sid,
        title: '${t['title']}',
        artist: '${t['artist']}',
        album: '${t['album'] ?? ''}',
        streamUrl: url,
      );
      widget.handler.playNow([song], 0);
    } catch (e) {
      if (mounted) {
        setState(() => previewLoading = false);
        showAppToast(context, '试听失败：$e');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final isVip = (Map<String, dynamic> t) =>
        widget.platform == 'netease' && (t['fee'] == 1 || t['fee'] == 8);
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
                      Text('点♪试听 · 点+加入本地曲库',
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
                            if (vip) ...[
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
                          // 试听按钮（VIP 曲禁点）
                          trailing: Row(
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
                                onPressed: vip ? null : () => _preview(t),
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
                          onTap: () => vip ? null : _preview(t),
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
