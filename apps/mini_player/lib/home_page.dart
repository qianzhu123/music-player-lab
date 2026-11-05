import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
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
  final ScrollController _scroll = ScrollController();
  // 每行 key → 上下文，用于可见性判断与滚动定位
  final Map<String, GlobalKey> _rowKeys = {};
  // 当前正在闪烁高亮的歌曲 id（边框闪两下）
  String? _flashingId;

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
          : Stack(
              children: [
                Column(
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
                      final song = list[i];
                      _rowKeys[song.id] ??= GlobalKey();
                      final isFlashing = _flashingId == song.id;
                      Widget row = Container(
                        key: _rowKeys[song.id],
                        decoration: isFlashing
                            ? BoxDecoration(
                                border: Border.all(
                                    color: const Color(0xFF7C4DFF), width: 2),
                                borderRadius: BorderRadius.circular(8),
                              )
                            : null,
                        child: SongTile(
                          song: song,
                          client: widget.client,
                          starred: starredIds.contains(song.id),
                          onStar: () => _toggleStar(song),
                          onTap: () {
                            // 直接播放，不跳详情页（详情走底部迷你条）
                            widget.handler.playNow(list, i);
                          },
                        ),
                      );
                      if (isFlashing) {
                        // 边框闪烁两次：透明度 1→0→1→0→1
                        row = _FlashWrapper(child: row);
                      }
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
                        child: row,
                      );
                    },
                  ),
                ),
              ],
            ),
                // 右下角回跳按钮：正在播放的歌滑出视野时出现
                Positioned(
                  right: 16,
                  bottom: 16,
                  child: _PlayingJumpButton(
                    visibleList: list,
                    rowKeys: _rowKeys,
                    scrollController: _scroll,
                    onJump: (songId) {
                      setState(() => _flashingId = songId);
                      Future.delayed(const Duration(milliseconds: 1700), () {
                        if (mounted && _flashingId == songId) {
                          setState(() => _flashingId = null);
                        }
                      });
                    },
                  ),
                ),
              ],
            ),
    );
  }
}

/// 右下角小圆钮：当前播放歌曲在列表中不可见时显示，点击滚动定位并触发闪烁。
class _PlayingJumpButton extends StatefulWidget {
  final List<Song> visibleList;
  final Map<String, GlobalKey> rowKeys;
  final ScrollController scrollController;
  final ValueChanged<String> onJump;
  const _PlayingJumpButton({
    required this.visibleList,
    required this.rowKeys,
    required this.scrollController,
    required this.onJump,
  });

  @override
  State<_PlayingJumpButton> createState() => _PlayingJumpButtonState();
}

class _PlayingJumpButtonState extends State<_PlayingJumpButton> {
  String? _currentId;
  bool _offscreen = false;

  @override
  void initState() {
    super.initState();
    playerHandlerRef!.mediaItem.listen((item) {
      if (mounted && item?.id != _currentId) {
        setState(() {
          _currentId = item?.id;
          _offscreen = false; // 切歌时先隐藏，等下一次滚动/重建再判定
        });
        _checkVisibility();
      }
    });
    widget.scrollController.addListener(_checkVisibility);
  }

  @override
  void didUpdateWidget(covariant _PlayingJumpButton old) {
    super.didUpdateWidget(old);
    _checkVisibility();
  }

  void _checkVisibility() {
    if (!mounted || _currentId == null) return;
    final key = widget.rowKeys[_currentId];
    final ctx = key?.currentContext;
    if (ctx == null) {
      // 行还没构建（被过滤/列表未加载）→ 视为不可见
      if (!_offscreen) setState(() => _offscreen = true);
      return;
    }
    final box = ctx.findRenderObject() as RenderBox?;
    if (box == null || !box.attached) return;
    final viewport = RenderAbstractViewport.of(box);
    final reveal = viewport?.getOffsetToReveal(box, 0.0).offset;
    final visible = reveal != null &&
        widget.scrollController.hasClients &&
        reveal >= widget.scrollController.offset - 10 &&
        reveal <=
            widget.scrollController.offset +
                widget.scrollController.position.viewportDimension -
                box.size.height +
                10;
    if (visible == !_offscreen) return;
    setState(() => _offscreen = !visible);
  }

  void _jump() {
    final id = _currentId;
    if (id == null) return;
    final idx = widget.visibleList.indexWhere((s) => s.id == id);
    if (idx == -1) return;
    if (widget.scrollController.hasClients) {
      widget.scrollController.animateTo(
        (idx * 72.0).clamp(
            0.0,
            widget.scrollController.position.maxScrollExtent),
        duration: const Duration(milliseconds: 350),
        curve: Curves.easeOut,
      );
    }
    widget.onJump(id);
  }

  @override
  Widget build(BuildContext context) {
    if (!_offscreen || _currentId == null) return const SizedBox.shrink();
    return FloatingActionButton.small(
      heroTag: 'jump_to_playing',
      backgroundColor: const Color(0xFF7C4DFF),
      foregroundColor: Colors.white,
      onPressed: _jump,
      tooltip: '回到正在播放的歌',
      child: const Icon(Icons.music_note),
    );
  }
}

/// 边框闪烁两次的包装器：透明度 1→0→1→0→1，总时长约 1.6s。
class _FlashWrapper extends StatefulWidget {
  final Widget child;
  const _FlashWrapper({required this.child});
  @override
  State<_FlashWrapper> createState() => _FlashWrapperState();
}

class _FlashWrapperState extends State<_FlashWrapper>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 1600));
  late final Animation<double> _a = TweenSequence([
    TweenSequenceItem(tween: Tween(begin: 1.0, end: 0.0), weight: 20),
    TweenSequenceItem(tween: Tween(begin: 0.0, end: 1.0), weight: 30),
    TweenSequenceItem(tween: Tween(begin: 1.0, end: 0.0), weight: 20),
    TweenSequenceItem(tween: Tween(begin: 0.0, end: 1.0), weight: 30),
  ]).animate(_c);

  @override
  void initState() {
    super.initState();
    _c.forward();
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(opacity: _a, child: widget.child);
}

String _fmtDur(int? secs) {
  if (secs == null || secs <= 0) return '';
  return '${secs ~/ 60}:${(secs % 60).toString().padLeft(2, '0')}';
}

class SongTile extends StatelessWidget {
  final Song song;
  final Subsonic client;
  final VoidCallback onTap;
  final bool starred;
  final VoidCallback? onStar;

  /// 覆盖默认右侧区域（收藏心）；首页不用，最近播放用来放次数徽标。
  final Widget? trailing;
  const SongTile(
      {super.key,
      required this.song,
      required this.client,
      required this.onTap,
      this.starred = false,
      this.onStar,
      this.trailing});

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
      subtitle: Text(
        '${song.artist} · ${_fmtDur(song.duration)}',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(color: Colors.grey.shade500, fontSize: 12),
      ),
      trailing: trailing ??
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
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
            ],
          ),
      onTap: onTap,
    );
  }
}
