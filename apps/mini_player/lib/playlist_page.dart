import 'package:flutter/material.dart';

import 'audio_handler.dart';
import 'confirm_dialog.dart';
import 'cover_store.dart';
import 'dialog_theme.dart';
import 'player_bar.dart' show PlayerBarHolder;
import 'player_bottom_bar.dart';
import 'playlist_store.dart';
import 'subsonic.dart';
import 'toast.dart';

class LocalMusicRoute<T> extends MaterialPageRoute<T> {
  LocalMusicRoute({required super.builder});

  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 180);
}

/// 添加到歌单弹层：选已有歌单 / 新建歌单（QQ 音乐式）。
/// 用于歌曲列表行与播放详情页两个入口（按歌曲 id 添加）。
Future<void> showAddToPlaylist(
    BuildContext context, Subsonic client, AudioHandler handler, String songId) {
  return showModalBottomSheet(
    context: context,
    builder: (ctx) => _AddSheet(client: client, handler: handler, songIds: [songId]),
  );
}

/// 新建/输入名称弹窗（v2.9.53 美化：AppDialogShell + 胶囊按钮）。
/// 返回输入文本；取消返回 null。
Future<String?> _askName(
  BuildContext context, {
  required String title,
  required String hint,
  required String confirmText,
  required IconData icon,
}) {
  final ctrl = TextEditingController();
  return showDialog<String>(
    context: context,
    builder: (ctx) => AppDialogShell(
      icon: icon,
      title: title,
      content: TextField(
        controller: ctrl,
        autofocus: true,
        decoration: InputDecoration(hintText: hint),
        onSubmitted: (v) => Navigator.pop(ctx, v),
      ),
      contentPadding: const EdgeInsets.fromLTRB(24, 16, 24, 8),
      actions: dialogActions(
        ctx,
        onCancel: () => Navigator.pop(ctx),
        onConfirm: () => Navigator.pop(ctx, ctrl.text),
        confirmText: confirmText,
      ),
    ),
  );
}

/// 批量添加（歌单详情页从全部歌曲拉取）。
Future<void> showAddSongsToPlaylist(
    BuildContext context, Subsonic client, AudioHandler handler, Playlist pl) {
  return showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => SizedBox(
      height: MediaQuery.of(ctx).size.height * 0.75,
      child: _AddSheet(client: client, handler: handler, target: pl),
    ),
  );
}

class _AddSheet extends StatefulWidget {
  final Subsonic client;
  final AudioHandler handler;
  final List<String>? songIds; // 单曲/多曲直接添加（按 id）
  final Playlist? target; // 已定目标歌单（进入多选模式）
  const _AddSheet({required this.client, required this.handler, this.songIds, this.target});

  @override
  State<_AddSheet> createState() => _AddSheetState();
}

class _AddSheetState extends State<_AddSheet> {
  List<Playlist>? pls;
  List<Song>? allSongs;
  Set<String> selected = {};
  bool loadingSongs = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final p = await PlaylistStore.all();
    if (!mounted) return;
    setState(() => pls = p);
    if (widget.target != null && allSongs == null) {
      setState(() => loadingSongs = true);
      final s = await widget.client.allSongs();
      if (mounted) {
        setState(() {
          allSongs = s;
          loadingSongs = false;
        });
      }
    }
  }

  Future<void> _newPlaylist() async {
    final name = await _askName(
      context,
      title: '新建歌单',
      hint: '歌单名称',
      confirmText: '创建',
      icon: Icons.queue_music,
    );
    if (name == null || name.trim().isEmpty) return;
    final pl = await PlaylistStore.create(name);
    if (!mounted) return;
    if (widget.songIds != null) {
      await PlaylistStore.addSongs(pl.id, widget.songIds!);
      if (mounted) {
        Navigator.pop(context);
        showAppToast(context, '已添加到「${pl.name}」');
      }
    } else {
      await _load();
    }
  }

  Future<void> _addTo(Playlist pl) async {
    if (widget.songIds != null) {
      await PlaylistStore.addSongs(pl.id, widget.songIds!);
      if (mounted) {
        Navigator.pop(context);
        showAppToast(context, '已添加到「${pl.name}」');
      }
    } else {
      // 多选模式：切到目标歌单的勾选确认
      if (selected.isEmpty) {
        showAppToast(context, '先勾选要添加的歌曲');
        return;
      }
      await PlaylistStore.addSongs(pl.id, selected.toList());
      if (mounted) {
        Navigator.pop(context);
        showAppToast(context, '已添加 ${selected.length} 首到「${pl.name}」');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.target != null) {
      // 多选模式：从全部歌曲勾选 → 加入 target
      return Scaffold(
        appBar: AppBar(
          title: Text('添加到「${widget.target!.name}」'),
          actions: [
            TextButton(
              onPressed: selected.isEmpty ? null : () => _addTo(widget.target!),
              child: Text('添加(${selected.length})'),
            ),
          ],
        ),
        body: loadingSongs
            ? const Center(child: CircularProgressIndicator())
            : ListView.builder(
                itemCount: allSongs?.length ?? 0,
                itemBuilder: (context, i) {
                  final s = allSongs![i];
                  final sel = selected.contains(s.id);
                  return CheckboxListTile(
                    dense: true,
                    value: sel,
                    secondary: _PlaylistCover(
                      client: widget.client, coverId: s.coverId, size: 40, radius: 4,
                    ),
                    title: Text(s.title,
                        maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 14)),
                    subtitle: Text(s.artist,
                        maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11)),
                    onChanged: (v) => setState(() {
                      v! ? selected.add(s.id) : selected.remove(s.id);
                    }),
                  );
                },
              ),
      );
    }
    // 单曲添加：列歌单 + 新建
    return SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            leading: const Icon(Icons.add_circle_outline),
            title: const Text('新建歌单'),
            onTap: _newPlaylist,
          ),
          const Divider(height: 1),
          if (pls == null)
            const Padding(
                padding: EdgeInsets.all(24),
                child: CircularProgressIndicator())
          else if (pls!.isEmpty)
            const Padding(
                padding: EdgeInsets.all(24),
                child: Text('还没有歌单，先新建一个', style: TextStyle(color: Colors.grey)))
          else
            ...pls!.map((p) => ListTile(
                  leading: const Icon(Icons.queue_music),
                  title: Text(p.name),
                  subtitle: Text('${p.songIds.length} 首',
                      style: const TextStyle(fontSize: 11)),
                  onTap: () => _addTo(p),
                )),
          const SizedBox(height: 8),
        ],
      ),
    );
  }
}

/// 歌单列表页（放「我的」里）：新建 + 列出全部。
class PlaylistListPage extends StatefulWidget {
  final Subsonic client;
  final AudioHandler handler;
  const PlaylistListPage({super.key, required this.client, required this.handler});

  @override
  State<PlaylistListPage> createState() => _PlaylistListPageState();
}

class _PlaylistListPageState extends State<PlaylistListPage> {
  List<Playlist>? pls;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final p = await PlaylistStore.all();
    if (mounted) setState(() => pls = p);
  }

  Future<void> _create() async {
    final name = await _askName(
      context,
      title: '新建歌单',
      hint: '歌单名称',
      confirmText: '创建',
      icon: Icons.queue_music,
    );
    if (name != null && name.trim().isNotEmpty) {
      await PlaylistStore.create(name);
      _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('歌单'),
        actions: [
          IconButton(icon: const Icon(Icons.add), tooltip: '新建歌单', onPressed: _create),
        ],
      ),
      bottomNavigationBar: PlayerBottomBar(
        onOpenPlayer: () => Navigator.of(context).push(
            MaterialPageRoute(builder: (_) => const PlayerBarHolder())),
      ),
      body: pls == null
          ? const Center(child: CircularProgressIndicator())
          : pls!.isEmpty
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Text('还没有歌单', style: TextStyle(color: Colors.grey)),
                      const SizedBox(height: 12),
                      FilledButton.icon(
                          onPressed: _create,
                          icon: const Icon(Icons.add),
                          label: const Text('新建歌单')),
                    ],
                  ),
                )
              : ListView.builder(
                  itemCount: pls!.length,
                  itemBuilder: (context, i) {
                    final p = pls![i];
                    return ListTile(
                      leading: Container(
                        width: 48, height: 48,
                        decoration: BoxDecoration(
                            color: const Color(0xFF7C4DFF).withOpacity(0.15),
                            borderRadius: BorderRadius.circular(6)),
                        child: const Icon(Icons.queue_music, color: Color(0xFF7C4DFF)),
                      ),
                      title: Text(p.name),
                      subtitle: Text('${p.songIds.length} 首',
                          style: const TextStyle(fontSize: 11)),
                      trailing: IconButton(
                        icon: const Icon(Icons.delete_outline, size: 20),
                        tooltip: '删除歌单',
                        onPressed: () async {
                          final ok = await showConfirmDialog(
                            context,
                            title: '删除歌单？',
                            content: '「${p.name}」将被删除（歌曲本身不受影响）',
                            confirmText: '删除',
                            danger: true,
                          );
                          if (ok) {
                            await PlaylistStore.delete(p.id);
                            _load();
                          }
                        },
                      ),
                      onTap: () => Navigator.of(context).push(LocalMusicRoute(
                        builder: (_) => PlaylistDetailPage(
                          client: widget.client,
                          handler: widget.handler,
                          playlist: p,
                          onChanged: (updated) {
                            if (!mounted) return;
                            setState(() => pls = [
                              for (final entry in pls!)
                                if (entry.id == updated.id) updated else entry,
                            ]);
                          },
                        ),
                      )),
                    );
                  },
                ),
    );
  }
}

/// 歌单详情：歌曲列表 + 整单播放 + 从曲库添加 + 删除单首。
class PlaylistDetailPage extends StatefulWidget {
  final Subsonic client;
  final AudioHandler handler;
  final Playlist playlist;
  final ValueChanged<Playlist>? onChanged;
  const PlaylistDetailPage({
    super.key,
    required this.client,
    required this.handler,
    required this.playlist,
    this.onChanged,
  });

  @override
  State<PlaylistDetailPage> createState() => _PlaylistDetailPageState();
}

class _PlaylistDetailPageState extends State<PlaylistDetailPage> {
  late Playlist pl = widget.playlist;
  List<Song>? songs;
  int _loadGeneration = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({bool edited = false}) async {
    final generation = ++_loadGeneration;
    if (edited) {
      final playlists = await PlaylistStore.all();
      if (!mounted || generation != _loadGeneration) return;
      final updated = playlists.where((item) => item.id == pl.id).firstOrNull;
      if (updated == null) return;
      pl = updated;
      widget.onChanged?.call(updated);
    }

    final ids = pl.songIds;
    var resolved = await widget.client.cachedSongsByIds(ids);
    if (!mounted || generation != _loadGeneration) return;
    setState(() => songs = resolved);
    if (resolved.length == ids.length || !widget.client.online) return;

    try {
      final available = await widget.client.allSongs();
      final byId = {for (final song in available) song.id: song};
      resolved = [for (final id in ids) if (byId.containsKey(id)) byId[id]!];
      if (mounted && generation == _loadGeneration) {
        setState(() => songs = resolved);
      }
    } catch (_) {
      // Keep the cached entries available.
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = pl;
    return Scaffold(
      appBar: AppBar(
        title: Text(p.name),
        actions: [
          IconButton(
            icon: const Icon(Icons.playlist_add),
            tooltip: '从曲库添加',
            onPressed: () async {
              await showAddSongsToPlaylist(
                  context, widget.client, widget.handler, p);
              if (mounted) _load(edited: true);
            },
          ),
        ],
      ),
      bottomNavigationBar: PlayerBottomBar(
        onOpenPlayer: () => Navigator.of(context).push(
            MaterialPageRoute(builder: (_) => const PlayerBarHolder())),
      ),
      body: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: Row(
                    children: [
                      FilledButton.icon(
                        onPressed: songs == null || songs!.isEmpty
                            ? null
                            : () => widget.handler.playNow(songs!, 0),
                        icon: const Icon(Icons.play_arrow),
                        label: const Text('播放全部'),
                      ),
                      const SizedBox(width: 8),
                      Text('${songs?.length ?? 0} 首',
                          style: TextStyle(color: Colors.grey.shade600, fontSize: 12)),
                    ],
                  ),
                ),
                Expanded(
                  child: songs == null
                      ? const Center(child: CircularProgressIndicator())
                      : songs!.isEmpty
                          ? const Center(
                              child: Text('歌单是空的，点右上角从曲库添加',
                                  style: TextStyle(color: Colors.grey)))
                          : ReorderableListView.builder(
                              itemCount: songs!.length,
                              onReorder: (o, n) async {
                                if (o == n || o + 1 == n) return;
                                final visible = songs!;
                                final from = p.songIds.indexOf(visible[o].id);
                                final target = n > o ? visible[n - 1] : visible[n];
                                final to = p.songIds.indexOf(target.id) + (n > o ? 1 : 0);
                                await PlaylistStore.reorderWithin(p.id, from, to);
                                if (mounted) _load(edited: true);
                              },
                              itemBuilder: (context, i) {
                                final s = songs![i];
                                return Dismissible(
                                  key: ValueKey('pl_${p.id}_${s.id}'),
                                  direction: DismissDirection.endToStart,
                                  background: Container(
                                    alignment: Alignment.centerRight,
                                    padding: const EdgeInsets.only(right: 24),
                                    color: Colors.redAccent,
                                    child: const Icon(Icons.remove_circle,
                                        color: Colors.white),
                                  ),
                                  onDismissed: (_) async {
                                    await PlaylistStore.removeSong(p.id, s.id);
                                    if (mounted) _load(edited: true);
                                  },
                                  child: ListTile(
                                    key: ValueKey('tile_${s.id}'),
                                    leading: _PlaylistCover(
                                      client: widget.client, coverId: s.coverId, size: 48, radius: 6,
                                    ),
                                    title: Text(s.title,
                                        maxLines: 1, overflow: TextOverflow.ellipsis),
                                    subtitle: Text(s.artist,
                                        maxLines: 1, overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                            color: Colors.grey.shade500, fontSize: 12)),
                                    trailing: const Icon(Icons.drag_handle,
                                        size: 18, color: Colors.grey),
                                    onTap: () => widget.handler.playNow(songs!, i),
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

class _PlaylistCover extends StatelessWidget {
  final Subsonic client;
  final String? coverId;
  final double size;
  final double radius;

  const _PlaylistCover({
    required this.client,
    required this.coverId,
    required this.size,
    required this.radius,
  });

  @override
  Widget build(BuildContext context) {
    const placeholder = Icon(Icons.music_note);
    final id = coverId;
    if (id == null) return placeholder;
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: FutureBuilder(
        key: ValueKey(id),
        future: CoverStore.fileOf(id, 120),
        builder: (context, snapshot) {
          final local = snapshot.data;
          if (local == null && !client.online) return placeholder;
          return PlayerCover(
            uri: local?.uri ?? Uri.parse(client.coverUrl(id, size: 120)),
            placeholder: placeholder,
            fit: BoxFit.cover,
            width: size,
            height: size,
          );
        },
      ),
    );
  }
}
