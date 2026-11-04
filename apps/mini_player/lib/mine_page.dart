import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'audio_handler.dart';
import 'list_store.dart';
import 'subsonic.dart';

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

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    await ListStore.purgeExpired();
    final st = await widget.client.starredIds();
    final rc = await widget.client.recentlyPlayed();
    if (mounted) {
      setState(() {
        starred = st;
        recent = rc;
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
              ListTile(
                leading: const Icon(Icons.favorite, color: Colors.redAccent),
                title: Text('收藏 (${starred!.length})'),
                onTap: () => Navigator.of(context).push(MaterialPageRoute(
                    builder: (_) => StarredListPage(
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
            ...recent!.take(20).map((s) => SongTile(
                  song: s,
                  client: widget.client,
                  onTap: () => widget.handler.playNow(recent!, recent!.indexOf(s)),
                )),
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
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('「${t.title}」已恢复到首页列表')));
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
                                ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(content: Text('再点一次「彻底删除」确认移除「${t.title}」')));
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
                onTap: () => widget.handler.playNow(songs!, i),
              ),
            ),
    );
  }
}

class SongTile extends StatelessWidget {
  final Song song;
  final Subsonic client;
  final VoidCallback onTap;
  const SongTile(
      {super.key, required this.song, required this.client, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return ListTile(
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
      onTap: onTap,
    );
  }
}
