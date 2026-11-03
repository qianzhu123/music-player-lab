import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'audio_handler.dart';
import 'player_bar.dart';
import 'subsonic.dart';

/// 首页：全部歌曲列表，点击立即播放。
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

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final s = await widget.client.allSongs();
    if (mounted) setState(() => songs = s);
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
                  child: ListView.builder(
                    itemCount: list.length,
                    itemBuilder: (context, i) => SongTile(
                      song: list[i],
                      client: widget.client,
                      onTap: () {
                        widget.handler.playNow(list, i);
                        Navigator.of(context).push(
                          MaterialPageRoute(builder: (_) => const PlayerBarHolder()),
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
