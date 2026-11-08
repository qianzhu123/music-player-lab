import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'audio_handler.dart';
import 'cache_page.dart';
import 'home_page.dart' show SongTile;
import 'list_store.dart';
import 'play_stats.dart';
import 'playlist_page.dart';
import 'subsonic.dart';
import 'toast.dart';
import 'updater.dart' show kAppVersionName;

String _fmtDuration(int secs) {
  if (secs < 60) return '$secs秒';
  final h = secs ~/ 3600;
  final m = (secs % 3600) ~/ 60;
  return h > 0 ? '$h小时$m分' : '$m分钟';
}

/// 统计卡片单元格。
class _StatCell extends StatelessWidget {
  final String label;
  final String value;
  const _StatCell({required this.label, required this.value});
  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(value,
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
        const SizedBox(height: 2),
        Text(label,
            style: TextStyle(fontSize: 11, color: Colors.grey.shade600)),
      ],
    );
  }
}

/// 我的：收藏 + 最近播放。
class MinePage extends StatefulWidget {
  final Subsonic client;
  final AudioHandler handler;
  const MinePage({super.key, required this.client, required this.handler});

  @override
  State<MinePage> createState() => _MinePageState();
}

class _MinePageState extends State<MinePage> {
  Set<String>? starred;
  List<Song>? recent;
  Map<String, int> playCounts = {};
  int totalPlayCount = 0;
  int listenSeconds = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    await ListStore.purgeExpired();
    // 服务器数据（收藏）未连接时直接跳过：本地统计照常显示，
    // 绝不等网络超时（离线秒开）。
    Set<String> st = {};
    if (widget.client.online) {
      try {
        st = await widget.client.starredIds();
      } catch (_) {}
    }
    // 最近播放：本地流水（PlayStats，含其他设备合并进来的），离线也可见；
    // 歌曲详情（封面/时长）从曲库缓存匹配，匹配不到的（已删歌）跳过
    final recentRaw = await PlayStats.recent();
    List<Song> rc = [];
    try {
      final all = await widget.client.allSongs();
      final byId = {for (final s in all) s.id: s};
      rc = [
        for (final e in recentRaw)
          if (byId['${e['id']}'] != null) byId['${e['id']}']!
      ];
    } catch (_) {}
    final pc = await AudioHandler.allPlayCounts();
    final tc = await AudioHandler.totalPlayCount();
    final ls = await AudioHandler.listenSeconds();
    if (mounted) {
      setState(() {
        starred = st;
        recent = rc;
        playCounts = pc;
        totalPlayCount = tc;
        listenSeconds = ls;
      });
    }
  }

  Future<void> _openTrash() async {
    await Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => TrashPage(client: widget.client, handler: widget.handler)));
    if (mounted) _load(); // refreshed counts after restore/purge
  }

  @override
  Widget build(BuildContext context) {
    if (starred == null) {
      return const Center(child: CircularProgressIndicator());
    }
    return FutureBuilder<List<TrashItem>>(
      future: ListStore.trash(),
      builder: (context, snap) {
        final trashCount = snap.data?.length ?? 0;
        return Scaffold(
          appBar: AppBar(title: const Text('我的')),
          body: ListView(
            children: [
              // 版本号 + 连接状态行（v2.9.7）
              ListTile(
                dense: true,
                leading: const Icon(Icons.info_outline, color: Colors.grey),
                title: const Text('Mini Player',
                    style: TextStyle(fontWeight: FontWeight.bold)),
                subtitle: Text('v$kAppVersionName',
                    style: const TextStyle(fontSize: 12)),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      widget.client.online ? Icons.cloud_done : Icons.cloud_off,
                      size: 16,
                      color: widget.client.online
                          ? const Color(0xFF26A69A)
                          : Colors.grey,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      widget.client.online ? '已连接' : '离线',
                      style: TextStyle(
                        fontSize: 12,
                        color: widget.client.online
                            ? const Color(0xFF26A69A)
                            : Colors.grey,
                      ),
                    ),
                  ],
                ),
              ),
              // 收听统计卡片
              Card(
                margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      ValueListenableBuilder<int>(
                        valueListenable: widget.handler.statsVersion,
                        builder: (context, v, _) => FutureBuilder<int>(
                          future: AudioHandler.listenSeconds(),
                          builder: (context, s) => _StatCell(
                            label: '累计听歌',
                            value: _fmtDuration(s.data ?? listenSeconds),
                          ),
                        ),
                      ),
                      ValueListenableBuilder<int>(
                        valueListenable: widget.handler.statsVersion,
                        builder: (context, v, _) => FutureBuilder<int>(
                          future: AudioHandler.totalPlayCount(),
                          builder: (context, s) => _StatCell(
                            label: '播放次数',
                            value: '${s.data ?? totalPlayCount}',
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              ListTile(
                leading: const Icon(Icons.favorite, color: Colors.redAccent),
                title: Text('收藏 (${starred!.length})'),
                onTap: () => Navigator.of(context).push(MaterialPageRoute(
                    builder: (_) => StarredListPage(
                        client: widget.client, handler: widget.handler))),
              ),
              ListTile(
                leading: const Icon(Icons.queue_music, color: Color(0xFF7C4DFF)),
                title: const Text('歌单'),
                subtitle: const Text('创建歌单，从曲库添加歌曲',
                    style: TextStyle(fontSize: 12)),
                onTap: () => Navigator.of(context).push(MaterialPageRoute(
                    builder: (_) => PlaylistListPage(
                        client: widget.client, handler: widget.handler))),
              ),
              ListTile(
                leading: Icon(Icons.delete_outline,
                    color: trashCount > 0 ? Colors.orange : Colors.grey),
                title: Text('回收站${trashCount > 0 ? ' ($trashCount)' : ''}'),
                subtitle: const Text('删除的歌保留 30 天，可恢复',
                    style: TextStyle(fontSize: 12)),
                onTap: _openTrash,
              ),
              ListTile(
                leading: const Icon(Icons.download_for_offline,
                    color: Color(0xFF26A69A)),
                title: const Text('离线缓存管理'),
                subtitle: const Text('缓存全部歌曲到手机，离线必播',
                    style: TextStyle(fontSize: 12)),
                onTap: () async {
                  // 全量曲库：在线拉，离线回退本地缓存列表
                  List<Song> songs;
                  try {
                    songs = await widget.client.allSongs();
                  } catch (_) {
                    songs = [];
                  }
                  if (!mounted) return;
                  await Navigator.of(context).push(MaterialPageRoute(
                      builder: (_) => CachePage(
                          client: widget.client, songs: songs)));
                },
              ),
              const Divider(),
              const Padding(
            padding: EdgeInsets.all(12),
            child: Text('最近播放', style: TextStyle(fontWeight: FontWeight.bold)),
          ),
          if (recent == null)
            const Center(child: Padding(
              padding: EdgeInsets.all(12),
              child: CircularProgressIndicator()))
          else if (recent!.isEmpty)
            const Padding(
              padding: EdgeInsets.all(12),
              child: Text('还没有播放记录', style: TextStyle(color: Colors.grey)),
            )
          else
            ...recent!.take(20).map((s) {
              final cnt = playCounts[s.id] ?? 0;
              return SongTile(
                song: s,
                client: widget.client,
                // 播放次数只在这里展示（首页不展示）
                trailing: cnt > 0
                    ? Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 2),
                        decoration: BoxDecoration(
                          color: Colors.grey.shade200,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text('$cnt次',
                            style: TextStyle(
                                fontSize: 11, color: Colors.grey.shade600)),
                      )
                    : null,
                onTap: () => widget.handler.playNow(recent!, recent!.indexOf(s)),
              );
            }),
        ],
          ),
        );
      },
    );
  }
}

/// 回收站：30 天内可恢复，可手动彻底删除。
class TrashPage extends StatefulWidget {
  final Subsonic client;
  final AudioHandler handler;
  const TrashPage({super.key, required this.client, required this.handler});

  @override
  State<TrashPage> createState() => _TrashPageState();
}

class _TrashPageState extends State<TrashPage> {
  List<TrashItem>? items;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    await ListStore.purgeExpired();
    final t = await ListStore.trash();
    t.sort((a, b) => b.deletedAtMs.compareTo(a.deletedAtMs));
    if (mounted) setState(() => items = t);
  }

  void _restore(TrashItem t) async {
    await ListStore.restoreFromTrash(t.id);
    await _load();
    if (mounted) {
      showAppToast(context, '「${t.title}」已恢复到首页列表');
    }
  }

  void _purge(TrashItem t) async {
    await ListStore.purgeForever(t.id);
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('回收站')),
      body: items == null
          ? const Center(child: CircularProgressIndicator())
          : items!.isEmpty
              ? const Center(child: Text('回收站是空的', style: TextStyle(color: Colors.grey)))
              : ListView.builder(
                  itemCount: items!.length,
                  itemBuilder: (context, i) {
                    final t = items![i];
                    final days = ListStore.daysLeft(t);
                    return ListTile(
                      leading: t.coverId != null
                          ? ClipRRect(
                              borderRadius: BorderRadius.circular(6),
                              child: CachedNetworkImage(
                                imageUrl: widget.client.coverUrl(t.coverId!, size: 120),
                                width: 48,
                                height: 48,
                                fit: BoxFit.cover,
                                errorWidget: (_, __, ___) =>
                                    const Icon(Icons.music_off, size: 36),
                              ),
                            )
                          : const Icon(Icons.music_off, size: 36),
                      title: Text(t.title,
                          maxLines: 1, overflow: TextOverflow.ellipsis),
                      subtitle: Text('${t.artist} · $days 天后自动清除',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: Colors.grey.shade500, fontSize: 12)),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            icon: const Icon(Icons.restore),
                            tooltip: '恢复',
                            onPressed: () => _restore(t),
                          ),
                          IconButton(
                            icon: const Icon(Icons.delete_forever,
                                color: Colors.redAccent),
                            tooltip: '彻底删除',
                            onPressed: () {
                              // 二次点击确认
                              if (_pendingPurge == t.id) {
                                _purge(t);
                              } else {
                                setState(() => _pendingPurge = t.id);
                                showAppToast(context,
                                    '再点一次「彻底删除」确认移除「${t.title}」');
                              }
                            },
                          ),
                        ],
                      ),
                    );
                  },
                ),
    );
  }

  String? _pendingPurge;
}

class StarredListPage extends StatefulWidget {
  final Subsonic client;
  final AudioHandler handler;
  const StarredListPage({super.key, required this.client, required this.handler});

  @override
  State<StarredListPage> createState() => _StarredListPageState();
}

class _StarredListPageState extends State<StarredListPage> {
  List<Song>? songs;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final ids = await widget.client.starredIds();
    final all = await widget.client.allSongs();
    if (mounted) {
      setState(() => songs = all.where((s) => ids.contains(s.id)).toList());
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('收藏')),
      body: songs == null
          ? const Center(child: CircularProgressIndicator())
          : ListView.builder(
              itemCount: songs!.length,
              itemBuilder: (context, i) => SongTile(
                song: songs![i],
                client: widget.client,
                starred: true,
                onStar: () async {
                  await widget.client.unstar(songs![i].id);
                  if (mounted) _load();
                },
                onTap: () => widget.handler.playNow(songs!, i),
              ),
            ),
    );
  }
}
