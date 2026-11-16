import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'offline_store.dart';
import 'player_bar.dart' show PlayerBarHolder;
import 'progress_hub.dart';
import 'player_bottom_bar.dart';
import 'subsonic.dart';
import 'toast.dart';

/// 缓存管理页（v2.9.17 重构）：
/// - 聚合列表 = 本地曲库 + 网易云/QQ 音乐全部歌单曲目（**只缓存，绝不入曲库**）
/// - 已缓存的不再展示；列表只列未缓存的
/// - 支持单个缓存与「缓存全部未缓存」批量
/// - 曲库/云歌单绑定状态通过平台歌单接口拿；未绑定的平台跳过
class CachePage extends StatefulWidget {
  final Subsonic client;
  final List<Song> songs; // 本地曲库全量（下载用）
  const CachePage({super.key, required this.client, required this.songs});

  @override
  State<CachePage> createState() => _CachePageState();
}

class _PendingSong {
  final String id; // 缓存用 id（Navidrome id 或 cloud_<platform>_<sid>）
  final String title;
  final String artist;
  final String platform; // local | netease | qq
  final bool inLibrary; // 本地曲库已有（用 Navidrome 流缓存）
  _PendingSong(
      {required this.id,
      required this.title,
      required this.artist,
      required this.platform,
      required this.inLibrary});
}

class _CachePageState extends State<CachePage> {
  bool loading = true;
  List<_PendingSong> pending = []; // 未缓存的
  int cachedCount = 0; // 已缓存数（展示用，不再列出）
  Set<String> busy = {}; // 正在下载
  bool busyAll = false;
  int done = 0, total = 0;
  String curTitle = '';

  String get _base => serverBase(widget.client.server);

  @override
  void initState() {
    super.initState();
    _aggregate();
  }

  /// 聚合：本地曲库（已缓存的跳过）+ 两平台全部歌单曲目（已缓存跳过）。
  Future<void> _aggregate() async {
    setState(() => loading = true);
    final cached = await OfflineStore.cachedIds();
    final out = <_PendingSong>[];
    int cachedN = 0;

    // ① 本地曲库
    for (final s in widget.songs) {
      if (cached.contains(s.id)) {
        cachedN++;
      } else {
        out.add(_PendingSong(
            id: s.id,
            title: s.title,
            artist: s.artist,
            platform: 'local',
            inLibrary: true));
      }
    }

    // ② 云平台歌单（未绑定/失败静默跳过；有页面缓存则用缓存）
    final sp = await SharedPreferences.getInstance();
    for (final platform in ['netease', 'qq']) {
      List<dynamic>? pls;
      try {
        final r = await http
            .get(Uri.parse('$_base/cloud_playlists?platform=$platform'))
            .timeout(const Duration(seconds: 10));
        final j = jsonDecode(r.body) as Map<String, dynamic>;
        pls = (j['playlists'] ?? []).cast<Map<String, dynamic>>();
        await sp.setString('cloud_playlists_cache_$platform', jsonEncode(pls));
      } catch (_) {
        final raw = sp.getString('cloud_playlists_cache_$platform');
        if (raw != null) {
          try {
            pls = (jsonDecode(raw) as List).cast<Map<String, dynamic>>();
          } catch (_) {}
        }
      }
      for (final p in pls ?? []) {
        final pid = '${p['id']}';
        final dirid = '${p['dirid'] ?? '0'}';
        List<dynamic>? tracks;
        try {
          final r = await http.get(Uri.parse('$_base/cloud_tracks'
                  '?platform=$platform&pid=${Uri.encodeComponent(pid)}&dirid=${Uri.encodeComponent(dirid)}'))
              .timeout(const Duration(seconds: 15));
          final j = jsonDecode(r.body) as Map<String, dynamic>;
          tracks = (j['tracks'] ?? []).cast<Map<String, dynamic>>();
          await sp.setString(
              'cloud_tracks_cache_${platform}_${pid}_$dirid', jsonEncode(tracks));
        } catch (_) {
          final raw = sp.getString('cloud_tracks_cache_${platform}_${pid}_$dirid');
          if (raw != null) {
            try {
              tracks =
                  (jsonDecode(raw) as List).cast<Map<String, dynamic>>();
            } catch (_) {}
          }
        }
        for (final t in tracks ?? []) {
          final cid = 'cloud_${platform}_${t['id']}';
          // 本地曲库已有的云曲走 Navidrome id（在 ① 里已处理），这里只补未入库的
          if (cached.contains(cid)) {
            cachedN++;
          } else {
            out.add(_PendingSong(
                id: cid,
                title: '${t['title']}',
                artist: '${t['artist']}',
                platform: platform,
                inLibrary: false));
          }
        }
      }
    }

    if (!mounted) return;
    setState(() {
      pending = out;
      cachedCount = cachedN;
      loading = false;
    });
  }

  /// 解析云曲直链（本地曲直接用 Navidrome streamUrl）。
  Future<String?> _resolveUrl(_PendingSong s) async {
    if (s.inLibrary) {
      final hit = widget.songs.where((x) => x.id == s.id).firstOrNull;
      return hit?.streamUrl;
    }
    final parts = s.id.split('_');
    if (parts.length < 3) return null;
    final platform = parts[1];
    final sid = parts.sublist(2).join('_');
    try {
      final r = await http.get(Uri.parse(
              '$_base/cloud_preview?platform=$platform&sid=${Uri.encodeComponent(sid)}'))
          .timeout(const Duration(seconds: 15));
      final j = jsonDecode(r.body) as Map<String, dynamic>;
      final url = j['url'] as String?;
      return (url != null && url.isNotEmpty) ? url : null;
    } catch (_) {
      return null;
    }
  }

  /// 缓存单曲。返回是否成功。
  Future<bool> _cacheOne(_PendingSong s) async {
    if (busy.contains(s.id)) return false;
    setState(() => busy.add(s.id));
    // 全局横幅上报（v2.9.26）：单个缓存也可见
    ProgressHub.instance.setCache(done: 0, total: 1, title: s.title);
    try {
      final url = await _resolveUrl(s);
      if (url == null || url.isEmpty) {
        if (mounted) setState(() => busy.remove(s.id));
        ProgressHub.instance.endCache();
        return false;
      }
      final song = Song(
          id: s.id, title: s.title, artist: s.artist, album: '', streamUrl: url);
      final failed = await OfflineStore.downloadAll([song], (_, __, ___) {});
      if (!mounted) return false;
      setState(() {
        busy.remove(s.id);
        if (failed == 0) {
          pending.remove(s);
          cachedCount++;
        }
      });
      return failed == 0;
    } catch (_) {
      if (mounted) setState(() => busy.remove(s.id));
      return false;
    } finally {
      ProgressHub.instance.endCache();
    }
  }

  /// 批量缓存全部未缓存（串行，VIP 解不出的计入失败）。
  Future<void> _cacheAll() async {
    if (busyAll || pending.isEmpty) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('缓存全部未缓存歌曲？'),
        content: Text('共 ${pending.length} 首未缓存（含网易云/QQ 歌单），'
            '只缓存到手机，不会加入本地曲库。VIP 解不出音源的会跳过。'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('开始缓存')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() {
      busyAll = true;
      done = 0;
      total = pending.length;
    });
    int failed = 0;
    final queue = [...pending];
    for (final s in queue) {
      if (!mounted) return;
      // 全局横幅上报（v2.9.26）：批量缓存进度屏幕最上方可见
      ProgressHub.instance
          .setCache(done: done + 1, total: total, title: s.title);
      final success = await _cacheOneQuiet(s);
      if (!success) failed++;
      if (mounted) {
        setState(() {
          done++;
          curTitle = s.title;
        });
      }
    }
    if (!mounted) return;
    setState(() => busyAll = false);
    ProgressHub.instance.endCache();
    showAppToast(context, failed == 0 ? '全部缓存完成' : '完成，$failed 首未能缓存（VIP/网络）');
  }

  /// 静默版单曲缓存（批量用：不逐首弹提示）。
  Future<bool> _cacheOneQuiet(_PendingSong s) async {
    try {
      final url = await _resolveUrl(s);
      if (url == null || url.isEmpty) return false;
      final song = Song(
          id: s.id, title: s.title, artist: s.artist, album: '', streamUrl: url);
      final failed = await OfflineStore.downloadAll([song], (_, __, ___) {});
      if (failed == 0 && mounted) {
        setState(() {
          pending.remove(s);
          cachedCount++;
        });
      }
      return failed == 0;
    } catch (_) {
      return false;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('离线缓存管理')),
      bottomNavigationBar: PlayerBottomBar(
        onOpenPlayer: () => Navigator.of(context).push(
            MaterialPageRoute(builder: (_) => const PlayerBarHolder())),
      ),
      body: loading
          ? const Center(child: CircularProgressIndicator())
          : Column(
              children: [
                // 汇总 + 缓存全部
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
                  child: Row(
                    children: [
                      Text('未缓存 ${pending.length} 首 · 已缓存 $cachedCount 首',
                          style:
                              const TextStyle(fontSize: 12, color: Colors.grey)),
                      const Spacer(),
                      Text('只缓存到手机，不入曲库',
                          style: TextStyle(
                              fontSize: 11, color: Colors.grey.shade500)),
                    ],
                  ),
                ),
                ListTile(
                  leading: const Icon(Icons.download_for_offline,
                      color: Color(0xFF7C4DFF)),
                  title: Text(busyAll
                      ? '缓存中 $done/$total · $curTitle'
                      : '缓存全部未缓存（本地曲库+网易云+QQ）'),
                  subtitle: const Text('串行下载，VIP 解不出的自动跳过',
                      style: TextStyle(fontSize: 12)),
                  trailing: busyAll
                      ? const SizedBox(
                          width: 20, height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.chevron_right),
                  onTap: busyAll ? null : _cacheAll,
                ),
                if (busyAll)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: LinearProgressIndicator(
                        value: total > 0 ? done / total : null),
                  ),
                const Divider(height: 1),
                // 未缓存列表
                Expanded(
                  child: pending.isEmpty
                      ? Center(
                          child: Text('全部已缓存（$cachedCount 首）',
                              style: const TextStyle(color: Colors.grey)))
                      : ListView.builder(
                          itemCount: pending.length,
                          itemBuilder: (context, i) {
                            final s = pending[i];
                            final platformLabel = switch (s.platform) {
                              'netease' => '网易云',
                              'qq' => 'QQ',
                              _ => '曲库',
                            };
                            return ListTile(
                              dense: true,
                              leading: const Icon(Icons.music_note, size: 30),
                              title: Text(s.title,
                                  maxLines: 1, overflow: TextOverflow.ellipsis),
                              subtitle: Text('$platformLabel · ${s.artist}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                      fontSize: 12,
                                      color: Colors.grey.shade500)),
                              trailing: busy.contains(s.id)
                                  ? const SizedBox(
                                      width: 18, height: 18,
                                      child: CircularProgressIndicator(
                                          strokeWidth: 2))
                                  : IconButton(
                                      icon: const Icon(Icons.download,
                                          size: 22),
                                      tooltip: '缓存到手机',
                                      onPressed: () async {
                                        final ok = await _cacheOne(s);
                                        if (mounted && !ok) {
                                          showAppToast(
                                              context, '「${s.title}」缓存失败（VIP 解不出音源）');
                                        }
                                      },
                                    ),
                            );
                          },
                        ),
                ),
              ],
            ),
    );
  }
}
