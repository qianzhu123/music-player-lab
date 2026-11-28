import 'dart:async';
import 'dart:convert';
import 'dart:io' show File;

import 'package:audio_service/audio_service.dart' as asvc;
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'audio_handler.dart';
import 'cloud_page.dart';
import 'cover_store.dart';
import 'delete_queue.dart';
import 'offline_store.dart';
import 'confirm_dialog.dart';
import 'list_store.dart';
import 'main.dart' show ThemeChanger;
import 'pinned_store.dart';
import 'playlist_page.dart' show LocalMusicRoute;
import 'player_bar.dart' show PlayerBarHolder;
import 'player_bottom_bar.dart';
import 'progress_hub.dart' show ProgressHub, fmtDlBytes;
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
  bool _openingSearch = false;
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
      // v2.9.39 起没有隐藏名单：服务端列表即全量（删除=真移出曲库）
      if (mounted) setState(() => localCount = s.length);
    } catch (_) {}
  }

  Future<void> _openSearch() async {
    if (_openingSearch) return;
    _openingSearch = true;
    try {
      final ready = await canSearchOnline(widget.client);
      if (!mounted) return;
      if (!ready) {
        await showSearchUnavailable(context);
        return;
      }
      var libraryChanged = false;
      final route = MaterialPageRoute<void>(
        builder: (_) => SearchDownloadPage(
          client: widget.client,
          handler: widget.handler,
          onLibraryChanged: () => libraryChanged = true,
        ),
      );
      await Navigator.of(context).push(route);
      await route.completed;
      if (mounted && libraryChanged) await _count();
    } finally {
      _openingSearch = false;
    }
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
            onPressed: _openSearch,
          ),
        ],
      ),
      body: RefreshIndicator(
        // 首页下拉刷新（v2.9.34）：重拉曲库计数（下载入库后回首页下拉即见）
        onRefresh: _count,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
          children: [
          _EntryCard(
            icon: Icons.library_music,
            color: const Color(0xFF7C4DFF),
            title: '本地曲库',
            subtitle: widget.connected ? '$localCount 首已入库' : '离线也可播放',
            onTap: () async {
              await Navigator.of(context).push(LocalMusicRoute(
                  builder: (_) => LibraryPage(
                      client: widget.client,
                      handler: widget.handler,
                      connected: widget.connected,
                      onCountChanged: (count) {
                        if (mounted && localCount != count) {
                          setState(() => localCount = count);
                        }
                      })));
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
  final ValueChanged<int>? onCountChanged;
  const LibraryPage({
    super.key,
    required this.client,
    required this.handler,
    required this.connected,
    this.onCountChanged,
  });

  @override
  State<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends State<LibraryPage> {
  List<Song>? songs;
  Future<void>? _libraryRefresh;
  Animation<double>? _openingAnimation;
  bool _startedOpening = false;
  int _libraryEdits = 0;
  String filter = '';
  Set<String> pinnedIds = {}; // 置顶歌曲 id（v2.9.15，徽标展示用）
  final ScrollController _scroll = ScrollController();
  final TextEditingController _filterCtrl = TextEditingController(); // 搜索框（X 清空用）

  // ---- 下载中的任务（v2.9.41）：不在首页顶部挂横幅了，直接在曲库里
  // 以「完成后长相」的歌曲行占位展示，右侧显示下载进度，点击提示下载中 ----
  List<Map<String, dynamic>> dlJobs = [];

  /// 下载占位行解析出的歌曲形（key 前缀 dl: 与真曲库永不冲突）。
  static Song? _dlJobToSong(Map<String, dynamic> job) {
    final name = (job['name'] as String?) ?? '';
    final sep = name.lastIndexOf(' - ');
    if (sep <= 0) return null;
    final title = name.substring(0, sep).trim();
    final artist = name.substring(sep + 3).trim();
    if (title.isEmpty || artist.isEmpty) return null;
    return Song(
      id: 'dl:${job['key']}',
      title: title,
      artist: artist,
      album: '下载中',
      streamUrl: '',
    );
  }

  /// 重读置顶集合（徽标 + 排序都依赖；播放详情页置顶后回列表需刷新）。
  Future<void> _refreshPinned() async {
    final ids = await PinnedStore.all();
    final next = ids.toSet();
    if (mounted && !setEquals(pinnedIds, next)) {
      setState(() => pinnedIds = next);
    }
  }

  /// 从播放详情页返回后刷新：徽标 + 把置顶重新排到最上
  /// （在播放页置顶/取消后回来立即生效，不用再进出一次）。
  Future<void> _reapplyPinnedAfterPlayer() async {
    final pinned = await PinnedStore.all();
    final s = songs;
    if (s == null || !mounted) return;
    final sorted = PinnedStore.applyOrder(s, (song) => song.id, pinned);
    setState(() {
      songs = sorted;
      pinnedIds = pinned.toSet();
    });
  }

  @override
  void dispose() {
    _openingAnimation?.removeStatusListener(_onOpeningStatus);
    ProgressHub.instance.removeListener(_onDlJobsChanged);
    unawaited(_mediaSubscription.cancel());
    _scroll.dispose();
    _filterCtrl.dispose();
    super.dispose();
  }
  late final StreamSubscription<asvc.MediaItem?> _mediaSubscription;
  // 当前正在闪烁高亮的歌曲 id（边框闪两下）
  String? _flashingId;
  // 正在播放的歌是否在可视区外（右下角按钮的显示条件）
  bool _playingOffscreen = false;
  String? _playingId;

  @override
  void initState() {
    super.initState();
    // 监听正在播放的歌 + 滚动，纯数值判定可见性（不依赖渲染树，稳定无白屏）
    _mediaSubscription = widget.handler.mediaItem.listen(_onNowPlayingChanged);
    _scroll.addListener(_updateOffscreen);
    // 从离线变为已连接（点了连接按钮）后自动重载列表，拿到服务端顺序
    _wasConnected = widget.connected;
    // 下载任务轮询（ProgressHub 每 3s 打 45332 /status）：变化即重拼占位行
    ProgressHub.instance.addListener(_onDlJobsChanged);
    _onDlJobsChanged();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_startedOpening) return;
    _startedOpening = true;
    unawaited(_openLibrary(ModalRoute.of(context)));
  }

  void _onDlJobsChanged() {
    if (!mounted) return;
    final jobs = ProgressHub.instance.dlJobs;
    if (jobs.length == dlJobs.length &&
        List.generate(jobs.length, (i) => '${jobs[i]['key']}:${jobs[i]['dl']}')
            .join() ==
            List.generate(dlJobs.length, (i) => '${dlJobs[i]['key']}:${dlJobs[i]['dl']}')
                .join()) {
      return;
    }
    setState(() => dlJobs = List.of(jobs));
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
    final filtered = _filteredSongs;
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
    final filtered = _filteredSongs;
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

  Future<void> _openLibrary(ModalRoute<dynamic>? route) async {
    final edits = _libraryEdits;
    try {
      final cached = await widget.client.cachedSongs();
      await _showSongs(cached, unlessEditedSince: edits);
    } catch (_) {
      // A new installation may only have the server copy.
    }
    if (!mounted || route?.isCurrent == false) return;
    unawaited(ListStore.clearLegacyHidden());
    if (songs == null) {
      await _load();
    } else if (widget.client.online) {
      final animation = route?.animation;
      if (animation != null && !animation.isCompleted) {
        _openingAnimation = animation;
        animation.addStatusListener(_onOpeningStatus);
      } else {
        _refreshAfterFrame();
      }
    }
  }

  void _onOpeningStatus(AnimationStatus status) {
    if (status == AnimationStatus.forward) return;
    _openingAnimation?.removeStatusListener(_onOpeningStatus);
    _openingAnimation = null;
    if (status == AnimationStatus.completed) _refreshAfterFrame();
  }

  void _refreshAfterFrame() {
    final binding = WidgetsBinding.instance;
    binding.addPostFrameCallback((_) {
      if (mounted &&
          ModalRoute.of(context)?.isCurrent != false &&
          widget.client.online) {
        unawaited(_load());
      }
    });
    binding.ensureVisualUpdate();
  }

  Future<void> _load() {
    return _libraryRefresh ??= _refreshLibrary().whenComplete(() {
      _libraryRefresh = null;
    });
  }

  Future<void> _refreshLibrary() async {
    final edits = _libraryEdits;
    try {
      final fresh = await widget.client.allSongs();
      await _showSongs(fresh, unlessEditedSince: edits);
    } catch (_) {
      if (!mounted || songs != null || ModalRoute.of(context)?.isActive == false) {
        return;
      }
      setState(() => songs = []);
      showAppToast(context, '本地无歌曲缓存：请先点右上角连接按钮连接一次服务器');
    }
  }

  Future<void> _showSongs(
    List<Song> available, {
    required int unlessEditedSince,
  }) async {
    if (!mounted || ModalRoute.of(context)?.isActive == false) return;
    final pinned = await PinnedStore.all();
    if (!mounted ||
        ModalRoute.of(context)?.isActive == false ||
        unlessEditedSince != _libraryEdits) {
      return;
    }
    final sorted = PinnedStore.applyOrder(available, (song) => song.id, pinned);
    setState(() {
      songs = sorted;
      pinnedIds = pinned.toSet();
    });
    widget.onCountChanged?.call(sorted.length);
    WidgetsBinding.instance.addPostFrameCallback((_) => _updateOffscreen());
  }

  bool _matchesFilter(Song song, String query) =>
      song.title.toLowerCase().contains(query) ||
      song.artist.toLowerCase().contains(query);

  List<Song> get _filteredSongs {
    final list = songs ?? const <Song>[];
    final query = filter.toLowerCase();
    if (query.isEmpty) return list;
    return list.where((song) => _matchesFilter(song, query)).toList();
  }

  void _reorder(List<Song> rows, int oldI, int newI) {
    final list = (songs ?? []).toList();
    final moving = rows[oldI];
    final oldIndex = list.indexWhere((song) => song.id == moving.id);
    final movingDown = newI > oldI;
    final target = rows[movingDown ? newI - 1 : newI];
    final targetIndex = list.indexWhere((song) => song.id == target.id);
    if (oldIndex < 0 || targetIndex < 0 || oldIndex == targetIndex) return;
    _libraryEdits++;
    list.removeAt(oldIndex);
    final insertAt = targetIndex + (movingDown ? 1 : 0) -
        (oldIndex < targetIndex ? 1 : 0);
    list.insert(insertAt, moving);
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

  /// 电脑下载服务基址（与顺序推送同一台）。
  String get _serverBase {
    final u = Uri.parse(widget.client.server);
    return '${u.scheme}://${u.host}:45332';
  }

  /// 按歌曲对象删除（不用下标：列表变动后下标会错位，弹窗会报错歌名）。
  /// v2.9.39 真删除语义：调服务端 /song_trash 把音频文件移出曲库目录
  /// （进 library_trash，Navidrome 扫描不到），全端刷新后自然消失——
  /// 不再有任何隐藏名单，杜绝「显示已删/实际还在」或反过来「找不到」。
  Future<void> _deleteSong(Song song) async {
    final list = (songs ?? []).toList();
    final i = list.indexWhere((s) => s.id == song.id);
    if (i == -1) return;
    _libraryEdits++;
    list.removeAt(i);
    setState(() => songs = list);
    widget.onCountChanged?.call(list.length);
    // v2.9.47：本地离线音频一并删掉（服务器真删后缓存也该消失，
    // 否则回收站恢复前离线还能播到已删歌）
    try {
      await OfflineStore.removeFile(song.id,
          title: song.title, artist: song.artist);
    } catch (_) {}
    var serverOk = false;
    if (widget.client.online) {
      try {
        final r = await http
            .post(Uri.parse('$_serverBase/song_trash'),
                headers: {'Content-Type': 'application/json'},
                body: jsonEncode({'id': song.id}))
            .timeout(const Duration(seconds: 10));
        serverOk = r.statusCode == 200;
      } catch (_) {}
    }
    if (!serverOk) {
      // v2.9.47：服务器不可达不再回滚（用户点单「删除不能连接时同步吗」）
      // ——记进待同步队列，UI 立即生效，下次连上自动补发
      await DeleteQueue.enqueue(song.id, song.title);
      if (mounted) {
        showAppToast(context, '已删除「${song.title}」，联网后自动同步到服务器');
      }
      return;
    }
    // v2.9.41：深色胶囊 toast（带撤销按钮，5s 内可点）
    showAppToast(
      context,
      '已删除「${song.title}」，可在「我的-回收站」恢复',
      actionLabel: '撤销',
      onAction: () async {
        try {
          await http.post(Uri.parse('$_serverBase/song_trash/restore'),
              headers: {'Content-Type': 'application/json'},
              body: jsonEncode({'id': song.id}));
        } catch (_) {}
        if (mounted) _load();
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    // 下载中的歌拼成占位行排在最上面（v2.9.41：按下载完成后的样子展示，
    // 右侧是下载进度，点击提示下载中；下载完成 Navidrome 扫库后自然变真行）
    final query = filter.toLowerCase();
    final dlSongs = dlJobs
        .map(_dlJobToSong)
        .whereType<Song>()
        .where((song) => query.isEmpty || _matchesFilter(song, query))
        .toList();
    final filtered = _filteredSongs;
    final list = dlSongs.isEmpty ? filtered : [...dlSongs, ...filtered];
    return Scaffold(
      appBar: AppBar(
        title: Text('本地曲库${songs != null ? ' · ${(songs!.length + dlSongs.length)} 首' : ''}',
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
                      filled: false, // 透明背景主题下不垫实心色（v2.9.37）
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
                    // 下载占位行不可拖（buildDefaultDragHandles=false：拖动手柄
                    // 由 SongTile trailing 自带 ReorderableDragStartListener 提供，
                    // 占位行没给手柄，天然拖不动；长按拖拽也用 proxyDecorator 路径
                    // 但 _reorder 里 dl: 行找不到对应歌曲时 no-op 保护）
                    buildDefaultDragHandles: false,
                    onReorder: (oldIndex, newIndex) =>
                        _reorder(list, oldIndex, newIndex),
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
                      final isFlashing = _flashingId == song.id;
                      // ---- 下载占位行（v2.9.41）：不可滑删、不可拖、点按提示下载中；
                      // 右侧显示下载进度（有总长=进度环+百分比，没有=转圈）----
                      if (song.id.startsWith('dl:')) {
                        final jobKey = song.id.substring(3);
                        final job = dlJobs
                            .where((j) => '${j['key']}' == jobKey)
                            .firstOrNull;
                        final dl = (job?['dl'] as int?) ?? 0;
                        final total = job?['total'] as int?;
                        final pct =
                            (total != null && total > 0) ? (dl / total) : null;
                        final trailing = SizedBox(
                          width: 64,
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.end,
                            children: [
                              SizedBox(
                                width: 20,
                                height: 20,
                                child: pct != null
                                    ? Stack(
                                        alignment: Alignment.center,
                                        children: [
                                          CircularProgressIndicator(
                                            value: pct,
                                            strokeWidth: 2.4,
                                            backgroundColor:
                                                Colors.grey.withValues(alpha: 0.25),
                                          ),
                                          Text('${(pct * 100).round()}',
                                              style: const TextStyle(
                                                  fontSize: 8,
                                                  fontWeight: FontWeight.bold)),
                                        ],
                                      )
                                    : const CircularProgressIndicator(
                                        strokeWidth: 2.4),
                              ),
                              const SizedBox(width: 6),
                              Text(
                                pct != null
                                    ? '${fmtDlBytes(dl)}'
                                    : '准备中',
                                style: TextStyle(
                                    fontSize: 11,
                                    color: Colors.grey.shade500),
                              ),
                            ],
                          ),
                        );
                        return Container(
                          key: ValueKey('dlrow-$jobKey'),
                          height: 76,
                          child: SongTile(
                            song: song,
                            client: widget.client,
                            subtitleOverride: '下载中 ${pct != null ? '${(pct * 100).toStringAsFixed(0)}%' : ''}',
                            trailing: trailing,
                            onTap: () {
                              showAppToast(context, '「${song.title}」正在下载，完成后自动入库');
                            },
                          ),
                        );
                      }
                      // 闪烁 = 静态紫色边框（出现/消失由 _jumpToPlaying 的
                      // setState 控制，不换组件树，避免 Dismissible 复用错位白屏）
                      // 行高锁死 76：_updateOffscreen/_jumpToPlaying 的数值
                      // 计算依赖 idx*76 的精确性，行高浮动会让判定失真
                      final row = Container(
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
                          // v2.9.26 收藏退役：行尾心形换成拖动手柄（ReorderableListView
                          // 自带长按拖动，手柄只是可见提示——按手柄或长按行都能拖）
                          trailing: ReorderableDragStartListener(
                            index: i,
                            child: const Padding(
                              padding: EdgeInsets.symmetric(horizontal: 8),
                              child: Icon(Icons.drag_handle,
                                  size: 22, color: Colors.grey),
                            ),
                          ),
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
                          // 统一确认弹窗（v2.9.29）：遮罩可点关闭
                          final song = list[i];
                          return showConfirmDialog(
                            context,
                            title: '删除这首歌？',
                            content: '「${song.title}」将移入回收站，30 天内可在「我的」中恢复。',
                            confirmText: '删除',
                            danger: true,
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

  /// 覆盖默认右侧区域（收藏心）；首页不用，最近播放用来放次数徽标。
  final Widget? trailing;

  /// 云歌单（v2.9.12）：外链封面 URL（song.coverId 为空时用它）；
  /// 副标题右侧追加的徽标（已在本地/VIP）。
  final String? coverUrlOverride;

  /// 覆盖默认副标题（v2.9.41 下载占位行用「下载中 42%」）。
  final String? subtitleOverride;
  final List<Widget> badges;

  const SongTile(
      {super.key,
      required this.song,
      required this.client,
      required this.onTap,
      this.onLongPress,
      this.trailing,
      this.coverUrlOverride,
      this.subtitleOverride,
      this.badges = const []});

  @override
  Widget build(BuildContext context) {
    return ListTile(
      key: ValueKey('tile_${song.id}'),
      // v2.9.46：封面本地优先（CoverStore files 目录）——离线也有封面，
      // 本地没有才走网络并顺带落盘（连接成功后会后台预取全库）
      leading: _TileCover(
          client: client, coverId: song.coverId, overrideUrl: coverUrlOverride),
      title: Text(song.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Row(children: [
        Flexible(
          child: Text(
            subtitleOverride ?? '${song.artist} · ${_fmtDur(song.duration)}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: Colors.grey.shade500, fontSize: 12),
          ),
        ),
        ...badges,
      ]),
      trailing: trailing, // v2.9.26：收藏心退役，trailing 完全由调用方决定
      onTap: onTap,
      onLongPress: onLongPress,
    );
  }
}

/// 曲库行封面（v2.9.46 离线完整体验）：本地有 CoverStore 缓存文件直接
/// FileImage（离线可用）；没有则走 CachedNetworkImage（在线顺带由预取
/// 任务落盘）。下载占位行等无 coverId 的一律音符占位图标。
class _TileCover extends StatefulWidget {
  final Subsonic client;
  final String? coverId;
  final String? overrideUrl;
  const _TileCover(
      {required this.client, this.coverId, this.overrideUrl});

  @override
  State<_TileCover> createState() => _TileCoverState();
}

class _TileCoverState extends State<_TileCover> {
  File? _local;
  bool _checkingLocal = false;

  @override
  void initState() {
    super.initState();
    // Let the route transition paint its first frame before checking disk.
    // A library can contain hundreds of rows, and starting every file lookup
    // during navigation makes the first frame compete with row creation.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _load();
    });
  }

  @override
  void didUpdateWidget(covariant _TileCover old) {
    super.didUpdateWidget(old);
    if (old.coverId != widget.coverId ||
        old.overrideUrl != widget.overrideUrl) {
      _local = null;
      _load();
    }
  }

  Future<void> _load() async {
    final cid = widget.coverId;
    _checkingLocal = cid != null;
    if (cid == null) return;
    final f = await CoverStore.fileOf(cid, 120);
    if (!mounted || cid != widget.coverId) return;
    if (identical(_local, f) && !_checkingLocal) return;
    setState(() {
      _local = f;
      _checkingLocal = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    Widget img;
    final pixels = (48 * MediaQuery.devicePixelRatioOf(context)).ceil();
    const placeholder = SizedBox.square(
      dimension: 48, child: Icon(Icons.music_note, size: 36),
    );
    if (_local != null) {
      img = Image.file(
        _local!, width: 48, height: 48, fit: BoxFit.cover,
        cacheWidth: pixels, errorBuilder: (_, _, _) => placeholder,
      );
    } else if (widget.overrideUrl != null) {
      img = CachedNetworkImage(
        imageUrl: widget.overrideUrl!,
        width: 48,
        height: 48,
        fit: BoxFit.cover,
        errorWidget: (_, __, ___) => const Icon(Icons.music_note, size: 36),
      );
    } else if (widget.coverId != null && !_checkingLocal && widget.client.online) {
      img = CachedNetworkImage(
        imageUrl: widget.client.coverUrl(widget.coverId!, size: 120),
        memCacheWidth: pixels,
        width: 48,
        height: 48,
        fit: BoxFit.cover,
        errorWidget: (_, __, ___) => const Icon(Icons.music_note, size: 36),
      );
    } else {
      img = placeholder;
    }
    return ClipRRect(borderRadius: BorderRadius.circular(6), child: img);
  }
}
