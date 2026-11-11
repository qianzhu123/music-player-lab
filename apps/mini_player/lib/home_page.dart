import 'dart:convert';

import 'package:audio_service/audio_service.dart' as asvc;
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'audio_handler.dart';
import 'cloud_page.dart';
import 'list_store.dart';
import 'main.dart' show ThemeChanger;
import 'pinned_store.dart';
import 'player_bar.dart' show PlayerBarHolder;
import 'player_bottom_bar.dart';
import 'playlist_page.dart';
import 'search_download.dart';
import 'subsonic.dart';
import 'toast.dart';

/// 首页（v2.9.8）：不再平铺全部歌曲，改为三个入口卡片——
/// 网易云歌单 / QQ 音乐歌单 / 本地曲库。连接/下载/刷新仍在 AppBar。
class HomePage extends StatefulWidget {
  final Subsonic client;
  final AudioHandler handler;
  /// 连接状态由 RootPage 持有（连接动作也在那里），这里只做展示与触发。
  final bool connected;
  final bool connecting;
  final VoidCallback onConnect;
  /// 已连接时按连接按钮 = 断开（v2.9.18：一键切换在线/离线）
  final VoidCallback? onDisconnect;
  const HomePage({
    super.key,
    required this.client,
    required this.handler,
    required this.connected,
    required this.connecting,
    required this.onConnect,
    this.onDisconnect,
  });

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  int localCount = 0;
  /// 主题切换后的重绘信号（ThemeChanger 是 InheritedWidget，AppBar 在
  /// MaterialApp 之下 context 能依赖到，但保险起见切换时强刷一次）
  final ValueNotifier<bool> _themeTick = ValueNotifier(false);

  @override
  void initState() {
    super.initState();
    _count();
  }

  @override
  void didUpdateWidget(covariant HomePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!oldWidget.connected && widget.connected) _count();
  }

  Future<void> _count() async {
    try {
      final s = await widget.client.allSongs();
      if (mounted) setState(() => localCount = s.length);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        // 标题右侧的「离线」小标识：只在未连接时出现
        title: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('我的音乐'),
            if (!widget.connected) ...[
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.secondaryContainer,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  '离线',
                  style: TextStyle(
                    fontSize: 11,
                    color: Theme.of(context).colorScheme.onSecondaryContainer,
                  ),
                ),
              ),
            ],
          ],
        ),
        actions: [
          // 主题一键切换（v2.9.22）：跟随系统→浅色→深色循环，SP 持久化
          ValueListenableBuilder<bool>(
            valueListenable: _themeTick,
            builder: (context, _, __) {
              final tc = ThemeChanger.of(context);
              final m = tc?.mode ?? ThemeMode.system;
              final icon = switch (m) {
                ThemeMode.system => Icons.brightness_auto_outlined,
                ThemeMode.light => Icons.light_mode_outlined,
                ThemeMode.dark => Icons.dark_mode_outlined,
              };
              final label = switch (m) {
                ThemeMode.system => '跟随系统',
                ThemeMode.light => '浅色',
                ThemeMode.dark => '深色',
              };
              return IconButton(
                tooltip: '主题：$label（点按切换）',
                icon: Icon(icon),
                onPressed: () {
                  const order = [ThemeMode.system, ThemeMode.light, ThemeMode.dark];
                  final next = order[(order.indexOf(m) + 1) % order.length];
                  tc?.onChange(next);
                  _themeTick.value = !_themeTick.value;
                },
              );
            },
          ),
          // 连接/断开一体按钮（v2.9.18）：离线=连接电脑曲库；在线=断开走纯本地
          IconButton(
            icon: widget.connecting
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2))
                : Icon(widget.connected
                    ? Icons.cloud_done_outlined
                    : Icons.cloud_off),
            tooltip: widget.connecting
                ? '连接中…'
                : (widget.connected ? '断开连接（用本地缓存）' : '连接电脑曲库'),
            onPressed: widget.connecting
                ? null
                : (widget.connected
                    ? (widget.onDisconnect ?? () {})
                    : widget.onConnect),
          ),
          IconButton(
            icon: const Icon(Icons.cloud_download_outlined),
            tooltip: '搜索下载新歌',
            onPressed: () async {
              await Navigator.of(context).push(MaterialPageRoute(
                  builder: (_) => SearchDownloadPage(
                      client: widget.client, handler: widget.handler)));
              if (mounted) _count();
            },
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
        children: [
          _EntryCard(
            icon: Icons.library_music,
            color: const Color(0xFF7C4DFF),
            title: '本地曲库',
            subtitle: widget.connected ? '$localCount 首已入库' : '离线也可播放',
            onTap: () async {
              await Navigator.of(context).push(MaterialPageRoute(
                  builder: (_) => LibraryPage(
                      client: widget.client,
                      handler: widget.handler,
                      connected: widget.connected,
                      onBackRefresh: _count)));
            },
          ),
          const SizedBox(height: 12),
          _EntryCard(
            icon: Icons.cloud_outlined,
            color: const Color(0xFFE53935),
            title: '网易云歌单',
            subtitle: '我的·收藏歌单，试听后加入本地',
            onTap: () {
              Navigator.of(context).push(MaterialPageRoute(
                  builder: (_) => CloudPlaylistsPage(
                      client: widget.client,
                      handler: widget.handler,
                      platform: 'netease')));
            },
          ),
          const SizedBox(height: 12),
          _EntryCard(
            icon: Icons.cloud_queue_outlined,
            color: const Color(0xFF26A69A),
            title: 'QQ 音乐歌单',
            subtitle: '我的·收藏歌单，试听后加入本地',
            onTap: () {
              Navigator.of(context).push(MaterialPageRoute(
                  builder: (_) => CloudPlaylistsPage(
                      client: widget.client,
                      handler: widget.handler,
                      platform: 'qq')));
            },
          ),
        ],
      ),
    );
  }
}

/// 首页入口卡片。
class _EntryCard extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String title;
  final String subtitle;
  final VoidCallback onTap;
  const _EntryCard({
    required this.icon,
    required this.color,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: EdgeInsets.zero,
      child: ListTile(
        leading: CircleAvatar(
          backgroundColor: color.withValues(alpha: 0.15),
          child: Icon(icon, color: color),
        ),
        title: Text(title,
            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15)),
        subtitle: Text(subtitle,
            style: TextStyle(fontSize: 12, color: Colors.grey.shade500)),
        trailing: const Icon(Icons.chevron_right),
        onTap: onTap,
      ),
    );
  }
}

/// 本地曲库：全部歌曲列表，点击立即播放；长按拖动排序；左滑删除（进回收站）。
class LibraryPage extends StatefulWidget {
  final Subsonic client;
  final AudioHandler handler;
  final bool connected;
  final VoidCallback? onBackRefresh;
  const LibraryPage({
    super.key,
    required this.client,
    required this.handler,
    required this.connected,
    this.onBackRefresh,
  });

  @override
  State<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends State<LibraryPage> {
  List<Song>? songs;
  String filter = '';
  Set<String> starredIds = {};
  Set<String> pinnedIds = {}; // 置顶歌曲 id（v2.9.15，徽标展示用）
  final ScrollController _scroll = ScrollController();
  final TextEditingController _filterCtrl = TextEditingController(); // 搜索框（X 清空用）

  /// 重读置顶集合（徽标 + 排序都依赖；播放详情页置顶后回列表需刷新）。
  Future<void> _refreshPinned() async {
    final ids = await PinnedStore.all();
    if (mounted) setState(() => pinnedIds = ids.toSet());
  }

  /// 从播放详情页返回后刷新：徽标 + 把置顶重新排到最上
  /// （在播放页置顶/取消后回来立即生效，不用再进出一次）。
  Future<void> _reapplyPinnedAfterPlayer() async {
    await _refreshPinned();
    final s = songs;
    if (s == null || !mounted) return;
    final sorted = await PinnedStore.apply(s, (x) => x.id);
    if (mounted) setState(() => songs = sorted);
  }

  @override
  void dispose() {
    _scroll.dispose();
    _filterCtrl.dispose();
    super.dispose();
  }
  // 每行 key → 上下文，用于滚动定位
  final Map<String, GlobalKey> _rowKeys = {};
  // 当前正在闪烁高亮的歌曲 id（边框闪两下）
  String? _flashingId;
  // 正在播放的歌是否在可视区外（右下角按钮的显示条件）
  bool _playingOffscreen = false;
  String? _playingId;

  @override
  void initState() {
    super.initState();
    _load();
    _refreshPinned();
    // 监听正在播放的歌 + 滚动，纯数值判定可见性（不依赖渲染树，稳定无白屏）
    widget.handler.mediaItem.listen(_onNowPlayingChanged);
    _scroll.addListener(_updateOffscreen);
    // 从离线变为已连接（点了连接按钮）后自动重载列表，拿到服务端顺序
    _wasConnected = widget.connected;
  }

  bool _wasConnected = true;

  @override
  void didUpdateWidget(covariant LibraryPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_wasConnected != widget.connected) {
      // 连接↔断开切换都重载：上线拿服务端顺序；断开走纯本地缓存秒开
      _wasConnected = widget.connected;
      _load();
    }
  }

  void _onNowPlayingChanged(asvc.MediaItem? item) {
    if (!mounted) return;
    _refreshPinned(); // 切歌=可能刚在播放详情页动过置顶，顺带刷新徽标
    if (_playingId != item?.id) {
      setState(() {
        _playingId = item?.id;
        _playingOffscreen = false; // 切歌先隐藏，等数值判定
      });
      WidgetsBinding.instance.addPostFrameCallback((_) => _updateOffscreen());
    } else {
      // 同一首（页面重建后重放 BehaviorSubject）：直接补判定
      WidgetsBinding.instance.addPostFrameCallback((_) => _updateOffscreen());
    }
  }

  /// 行高：ListTile(leading 48 封面 + 上下 padding) 实测 ≈76。
  static const double _rowH = 76.0;

  /// 纯数值判定：正在播放的行是否落在当前滚动窗口内。
  void _updateOffscreen() {
    if (!mounted) return;
    final list = songs;
    if (_playingId == null || list == null || !_scroll.hasClients) {
      if (mounted && _playingOffscreen) setState(() => _playingOffscreen = false);
      return;
    }
    // 经过搜索过滤后的实际行 index
    final filtered = list
        .where((s) =>
            filter.isEmpty ||
            s.title.toLowerCase().contains(filter.toLowerCase()) ||
            s.artist.toLowerCase().contains(filter.toLowerCase()))
        .toList();
    final idx = filtered.indexWhere((s) => s.id == _playingId);
    if (idx == -1) {
      if (!_playingOffscreen) setState(() => _playingOffscreen = true);
      return;
    }
    final top = idx * _rowH;
    final bottom = top + _rowH;
    final viewTop = _scroll.offset;
    final viewBottom = _scroll.offset + _scroll.position.viewportDimension;
    final visible = top >= viewTop - 4 && bottom <= viewBottom + 4;
    if (visible == !_playingOffscreen) return;
    setState(() => _playingOffscreen = !visible);
  }

  /// 回跳：按精确行高滚到目标行（顶部对齐，末尾 clamp）。
  void _jumpToPlaying() {
    final id = _playingId;
    if (id == null) return;
    final list = songs;
    if (list == null) return;
    final filtered = list
        .where((s) =>
            filter.isEmpty ||
            s.title.toLowerCase().contains(filter.toLowerCase()) ||
            s.artist.toLowerCase().contains(filter.toLowerCase()))
        .toList();
    final idx = filtered.indexWhere((s) => s.id == id);
    if (idx == -1 || !_scroll.hasClients) return;
    final target = (idx * _rowH)
        .clamp(0.0, _scroll.position.maxScrollExtent);
    _scroll.animateTo(target,
        duration: const Duration(milliseconds: 350), curve: Curves.easeOut);
    setState(() => _flashingId = id);
    Future.delayed(const Duration(milliseconds: 1700), () {
      if (mounted && _flashingId == id) setState(() => _flashingId = null);
    });
  }

  Future<void> _load() async {
    await ListStore.purgeExpired();
    List<Song> s;
    try {
      // online=false 时内部直接回退本地缓存（毫秒级），绝不傻等网络
      s = await widget.client.allSongs();
    } catch (_) {
      if (mounted) {
        setState(() => songs = []);
        showAppToast(context, '本地无歌曲缓存：请先点右上角连接按钮连接一次服务器');
      }
      return;
    }
    // 隐藏回收站里的歌。排序不再本地覆盖：allSongs 已按服务端顺序
    // （电脑管理页拖动的顺序）排好，本地顺序表彻底退役，两端一致。
    final hidden = await ListStore.hiddenIds();
    var visible = s.where((x) => !hidden.contains(x.id)).toList();
    // 置顶（v2.9.15）：置顶的固定在最上方（按置顶先后），其余保服务端顺序
    visible = await PinnedStore.apply(visible, (s) => s.id);
    if (mounted) setState(() => songs = visible);
    // starred 离线拿不到：**先显示列表再补收藏状态**（v2.9.18：
    // 之前在 setState 之前 await，离线时它挂 6 秒超时拖住整个列表）
    try {
      starredIds = await widget.client.starredIds();
      if (mounted) setState(() {});
    } catch (_) {
      starredIds = {};
    }
    // 列表加载完成后补一次可见性判定（否则按钮状态停在切歌时的旧值）
    WidgetsBinding.instance.addPostFrameCallback((_) => _updateOffscreen());
  }

  void _reorder(int oldI, int newI) {
    final list = (songs ?? []).toList();
    // ReorderableListView adjusts newI when dragging down; normalize:
    if (newI > oldI) newI -= 1;
    final song = list.removeAt(oldI);
    list.insert(newI, song);
    setState(() => songs = list);
    // 本地 + 服务端双写：电脑管理页和手机保持同一份顺序
    ListStore.saveOrder(list.map((s) => s.id).toList());
    if (widget.client.online) _pushOrderToServer(list);
  }

  /// 把手机上的顺序推给电脑下载服务（fire-and-forget，失败不打扰）。
  Future<void> _pushOrderToServer(List<Song> list) async {
    try {
      final u = Uri.parse(widget.client.server);
      final base = '${u.scheme}://${u.host}:45332';
      await http.post(Uri.parse('$base/order'),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({'order': list.map((s) => s.id).toList()}))
          .timeout(const Duration(seconds: 5));
    } catch (_) {}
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
        showAppToast(context, '收藏失败，请检查网络');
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
    // showAppToast 内部先 clearSnackBars，不会队列堆积
    showAppToast(
      context,
      '已删除「${song.title}」，30 天内可在「我的」中恢复',
      action: SnackBarAction(
        label: '撤销',
        onPressed: () async {
          await ListStore.restoreFromTrash(song.id);
          if (mounted) _load();
        },
      ),
    );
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
    return PopScope(
      canPop: true,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) widget.onBackRefresh?.call();
      },
      child: Scaffold(
      appBar: AppBar(
        title: Text('本地曲库${songs != null ? ' · ${songs!.length} 首' : ''}',
            style: const TextStyle(fontSize: 17)),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: _load,
          ),
        ],
      ),
      bottomNavigationBar: PlayerBottomBar(
        // await：从播放详情页返回后重读置顶（徽标+排序立即生效）
        onOpenPlayer: () async {
          await Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const PlayerBarHolder()));
          if (mounted) _reapplyPinnedAfterPlayer();
        },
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
                    controller: _filterCtrl,
                    decoration: InputDecoration(
                      prefixIcon: const Icon(Icons.search),
                      hintText: '搜歌名 / 歌手',
                      isDense: true,
                      border: const OutlineInputBorder(),
                      // 有内容才显示 X：点击清空并恢复完整列表
                      suffixIcon: filter.isEmpty
                          ? null
                          : IconButton(
                              icon: const Icon(Icons.close, size: 20),
                              tooltip: '清空',
                              onPressed: () {
                                _filterCtrl.clear();
                                setState(() => filter = '');
                              },
                            ),
                    ),
                  ),
                ),
                Expanded(
                  child: RefreshIndicator(
                    // 下拉刷新：重拉列表（在线=服务端顺序+新歌；离线=本地缓存）
                    onRefresh: _load,
                    child: ReorderableListView.builder(
                    itemCount: list.length,
                    onReorder: _reorder,
                    scrollController: _scroll, // 绑定滚动监听（缺失导致回跳判定失灵）
                    physics: const AlwaysScrollableScrollPhysics(),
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
                      // 闪烁 = 静态紫色边框（出现/消失由 _jumpToPlaying 的
                      // setState 控制，不换组件树，避免 Dismissible 复用错位白屏）
                      // 行高锁死 76：_updateOffscreen/_jumpToPlaying 的数值
                      // 计算依赖 idx*76 的精确性，行高浮动会让判定失真
                      final row = Container(
                        key: _rowKeys[song.id],
                        height: 76,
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
                          badges: [
                            if (pinnedIds.contains(song.id))
                              Container(
                                margin: const EdgeInsets.only(left: 6),
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 5, vertical: 1),
                                decoration: BoxDecoration(
                                  color: const Color(0xFF7C4DFF)
                                      .withValues(alpha: 0.12),
                                  borderRadius: BorderRadius.circular(4),
                                ),
                                child: const Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(Icons.push_pin,
                                        size: 9, color: Color(0xFF7C4DFF)),
                                    SizedBox(width: 2),
                                    Text('置顶',
                                        style: TextStyle(
                                            fontSize: 9,
                                            color: Color(0xFF7C4DFF),
                                            fontWeight: FontWeight.bold)),
                                  ],
                                ),
                              ),
                          ],
                          onTap: () {
                            // 直接播放，不跳详情页（详情走底部迷你条）
                            widget.handler.playNow(list, i);
                          },
                          onLongPress: () {
                            // 长按行 → 加入歌单（QQ 音乐式弹层）
                            showAddToPlaylist(context, widget.client,
                                widget.handler, song.id);
                          },
                        ),
                      );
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
                ),
              ],
            ),
                // 右下角回跳按钮：正在播放的歌滑出视野时出现
                if (_playingOffscreen && _playingId != null)
                  Positioned(
                    right: 16,
                    bottom: 16,
                    child: FloatingActionButton.small(
                      heroTag: 'jump_to_playing',
                      backgroundColor: const Color(0xFF7C4DFF),
                      foregroundColor: Colors.white,
                      onPressed: _jumpToPlaying,
                      tooltip: '回到正在播放的歌',
                      child: const Icon(Icons.music_note),
                    ),
                  ),
              ],
            ),
      ),
    );
  }
}


String _fmtDur(int? secs) {
  if (secs == null || secs <= 0) return '';
  return '${secs ~/ 60}:${(secs % 60).toString().padLeft(2, '0')}';
}

class SongTile extends StatelessWidget {
  final Song song;
  final Subsonic client;
  final VoidCallback? onTap; // 可空：云歌单 VIP 行禁点用
  final VoidCallback? onLongPress;
  final bool starred;
  final VoidCallback? onStar;

  /// 覆盖默认右侧区域（收藏心）；首页不用，最近播放用来放次数徽标。
  final Widget? trailing;

  /// 云歌单（v2.9.12）：外链封面 URL（song.coverId 为空时用它）；
  /// 副标题右侧追加的徽标（已在本地/VIP）。
  final String? coverUrlOverride;
  final List<Widget> badges;

  const SongTile(
      {super.key,
      required this.song,
      required this.client,
      required this.onTap,
      this.onLongPress,
      this.starred = false,
      this.onStar,
      this.trailing,
      this.coverUrlOverride,
      this.badges = const []});

  @override
  Widget build(BuildContext context) {
    return ListTile(
      key: ValueKey('tile_${song.id}'),
      leading: coverUrlOverride != null
          ? ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: CachedNetworkImage(
                imageUrl: coverUrlOverride!,
                width: 48,
                height: 48,
                fit: BoxFit.cover,
                errorWidget: (_, __, ___) => const Icon(Icons.music_note, size: 36),
              ),
            )
          : song.coverId != null
              ? ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: CachedNetworkImage(
                    imageUrl: client.coverUrl(song.coverId!, size: 120),
                    width: 48,
                    height: 48,
                    fit: BoxFit.cover,
                    errorWidget: (_, __, ___) =>
                        const Icon(Icons.music_note, size: 36),
                  ),
                )
              : const Icon(Icons.music_note, size: 36),
      title: Text(song.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Row(children: [
        Flexible(
          child: Text(
            '${song.artist} · ${_fmtDur(song.duration)}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: Colors.grey.shade500, fontSize: 12),
          ),
        ),
        ...badges,
      ]),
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
      onLongPress: onLongPress,
    );
  }
}
