import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'audio_handler.dart';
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
    final st = await widget.client.starredIds();
    final rc = await widget.client.recentlyPlayed();
    if (mounted) {
      setState(() {
        starred = st;
        recent = rc;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (starred == null) {
      return const Center(child: CircularProgressIndicator());
    }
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
  }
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
