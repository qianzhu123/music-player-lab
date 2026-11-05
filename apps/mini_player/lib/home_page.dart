import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'audio_handler.dart';
import 'list_store.dart';
import 'player_bar.dart';
import 'subsonic.dart';

/// 首页：全部歌曲列表，点击立即播放；长按拖动排序；左滑删除（进回收站）。
class HomePage extends StatefulWidget {
  final Subsonic client;
  final AudioHandler handler;
  const HomePage({super.key, required this.client, required this.handler});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  List<Song>? songs;
  String filter = '';
  Set<String> starredIds = {};
  Map<String, int> playCounts = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    await ListStore.purgeExpired();
    final s = await widget.client.allSongs();
    final hidden = await ListStore.hiddenIds();
    final order = await ListStore.customOrder();
    starredIds = await widget.client.starredIds();
    playCounts = await AudioHandler.allPlayCounts();
    // hide trashed, then apply saved custom order
    final visible = s.where((x) => !hidden.contains(x.id)).toList();
    visible.sort((a, b) {
      final ia = order.indexOf(a.id), ib = order.indexOf(b.id);
      if (ia == -1 && ib == -1) return 0;
      if (ia == -1) return 1; // unknown ids sink to the end
      if (ib == -1) return -1;
      return ia.compareTo(ib);
    });
    if (mounted) setState(() => songs = visible);
  }

  void _reorder(int oldI, int newI) {
    final list = (songs ?? []).toList();
    // ReorderableListView adjusts newI when dragging down; normalize:
    if (newI > oldI) newI -= 1;
    final song = list.removeAt(oldI);
    list.insert(newI, song);
    setState(() => songs = list);
    ListStore.saveOrder(list.map((s) => s.id).toList());
  }

  Future<void> _toggleStar(Song song) async {
    final isStar = starredIds.contains(song.id);
    setState(() {
      isStar ? starredIds.remove(song.id) : starredIds.add(song.id);
    });
    try {
      isStar ? await widget.client.unstar(song.id) : await widget.client.star(song.id);
    } catch (_) {
      if (mounted) {
        setState(() {
          isStar ? starredIds.add(song.id) : starredIds.remove(song.id);
        });
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('收藏失败，请检查网络')));
      }
    }
  }
  /// 按歌曲对象删除（不用下标：列表变动后下标会错位，弹窗会报错歌名）。
  void _deleteSong(Song song) {
    final list = (songs ?? []).toList();
    final i = list.indexWhere((s) => s.id == song.id);
    if (i == -1) return;
    final idsInOrder = list.map((s) => s.id).toList();
    setState(() => list.removeAt(i));
    setState(() => songs = list);
    ListStore.moveToTrash([
      TrashItem(
        id: song.id,
        title: song.title,
        artist: song.artist,
        album: song.album,
        coverId: song.coverId,
        duration: song.duration,
        deletedAtMs: DateTime.now().millisecondsSinceEpoch,
        order: i,
      )
    ], idsInOrder);
    // 先关掉上一个 SnackBar，避免队列堆积显得“永不消失”
    ScaffoldMessenger.of(context).clearSnackBars();
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text('已删除「${song.title}」，30 天内可在「我的」中恢复'),
      action: SnackBarAction(
        label: '撤销',
        onPressed: () async {
          await ListStore.restoreFromTrash(song.id);
          if (mounted) _load();
        },
      ),
    ));
    if (mounted) _load(); // 撤销后也刷新列表
  }

  @override
  Widget build(BuildContext context) {
    final list = (songs ?? [])
        .where((s) =>
            filter.isEmpty ||
            s.title.toLowerCase().contains(filter.toLowerCase()) ||
            s.artist.toLowerCase().contains(filter.toLowerCase()))
        .toList();
    return Scaffold(
      appBar: AppBar(
        title: const Text('我的音乐'),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: () async {
              await _load();
            },
          ),
        ],
      ),
      body: songs == null
          ? const Center(child: CircularProgressIndicator())
          : Column(
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  child: TextField(
                    onChanged: (v) => setState(() => filter = v),
                    decoration: const InputDecoration(
                      prefixIcon: Icon(Icons.search),
                      hintText: '搜歌名 / 歌手',
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                  ),
                ),
                Expanded(
                  child: ReorderableListView.builder(
                    itemCount: list.length,
                    onReorder: _reorder,
                    proxyDecorator: (child, index, anim) => ScaleTransition(
                      scale: Tween(begin: 1.0, end: 1.05).animate(anim),
                      child: Material(
                        elevation: 3,
                        borderRadius: BorderRadius.circular(8),
                        child: child,
                      ),
                    ),
                    itemBuilder: (context, i) {
                      final key = ValueKey(list[i].id);
                      return Dismissible(
                        key: key,
                        direction: DismissDirection.endToStart,
                        background: Container(
                          alignment: Alignment.centerRight,
                          padding: const EdgeInsets.only(right: 24),
                          color: Colors.redAccent,
                          child:
                              const Icon(Icons.delete, color: Colors.white),
                        ),
                        confirmDismiss: (_) async {
                          // 正中心确认框：删除前必须确认
                          final song = list[i];
                          return await showDialog<bool>(
                            context: context,
                            barrierDismissible: false,
                            builder: (ctx) => AlertDialog(
                              title: const Text('删除这首歌？'),
                              content: Text('「${song.title}」将移入回收站，30 天内可在「我的」中恢复。'),
                              actions: [
                                TextButton(
                                  onPressed: () => Navigator.of(ctx).pop(false),
                                  child: const Text('取消'),
                                ),
                                TextButton(
                                  onPressed: () => Navigator.of(ctx).pop(true),
                                  child: const Text('删除',
                                      style: TextStyle(color: Colors.redAccent)),
                                ),
                              ],
                            ),
                          );
                        },
                        onDismissed: (_) => _deleteSong(list[i]),
                        child: SongTile(
                          song: list[i],
                          client: widget.client,
                          starred: starredIds.contains(list[i].id),
                          playCount: playCounts[list[i].id] ?? 0,
                          onStar: () => _toggleStar(list[i]),
                          onTap: () {
                            // 直接播放，不跳详情页（详情走底部迷你条）
                            widget.handler.playNow(list, i);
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

class SongTile extends StatelessWidget {
  final Song song;
  final Subsonic client;
  final VoidCallback onTap;
  final bool starred;
  final int playCount;
  final VoidCallback? onStar;
  const SongTile(
      {super.key,
      required this.song,
      required this.client,
      required this.onTap,
      this.starred = false,
      this.playCount = 0,
      this.onStar});

  @override
  Widget build(BuildContext context) {
    return ListTile(
      key: ValueKey('tile_${song.id}'),
      leading: song.coverId != null
          ? ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: CachedNetworkImage(
                imageUrl: client.coverUrl(song.coverId!, size: 120),
                width: 48,
                height: 48,
                fit: BoxFit.cover,
                errorWidget: (_, __, ___) => const Icon(Icons.music_note, size: 36),
              ),
            )
          : const Icon(Icons.music_note, size: 36),
      title: Text(song.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(song.artist,
          maxLines: 1, overflow: TextOverflow.ellipsis,
          style: TextStyle(color: Colors.grey.shade500, fontSize: 12)),
      // 播放次数徽标（QQ 音乐式：每次开始播放计 1）
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (playCount > 0)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: Colors.grey.shade200,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text('$playCount次',
                  style: TextStyle(fontSize: 10, color: Colors.grey.shade600)),
            ),
          if (onStar != null)
            IconButton(
              icon: Icon(
                starred ? Icons.favorite : Icons.favorite_border,
                color: starred ? Colors.redAccent : Colors.grey,
                size: 20,
              ),
              tooltip: starred ? '取消收藏' : '收藏',
              onPressed: onStar,
            ),
          const Icon(Icons.drag_handle, size: 18, color: Colors.grey),
        ],
      ),
      onTap: onTap,
    );
  }
}
