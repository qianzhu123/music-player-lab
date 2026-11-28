import 'dart:async';
import 'dart:io';
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show DeviceOrientation, SystemChrome;
import 'package:path_provider/path_provider.dart';
import 'package:just_audio/just_audio.dart';
import 'audio_handler.dart';
import 'cover_store.dart';
import 'delete_queue.dart';
import 'offline_store.dart';
import 'background_store.dart';
import 'play_stats.dart';
import 'player_bar.dart'
    show MiniBar, PlayerBarHolder, PlayerProgressBar, setHandlerRef;
import 'progress_hub.dart' show ProgressHub;
import 'home_page.dart';
import 'mine_page.dart';
import 'subsonic.dart';
import 'theme_store.dart';
import 'toast.dart';
import 'updater.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // v2.9.48：崩溃日志落盘（files/crash_log.txt，追加最近 20KB）——
  // 「首次点击闪退」用户机上无 adb，拿这份文件即可定位。
  FlutterError.onError = (details) async {
    FlutterError.presentError(details);
    try {
      final dir = await getApplicationDocumentsDirectory();
      final f = File('${dir.path}/crash_log.txt');
      final old = await f.exists() ? await f.length() : 0;
      final buf = StringBuffer(
        '\n[${DateTime.now().toIso8601String()}] '
        'FlutterError\n${details.exceptionAsString()}\n'
        '${details.stack ?? ''}\n',
      );
      if (old > 20 * 1024) await f.writeAsString('', mode: FileMode.write);
      await f.writeAsString(buf.toString(), mode: FileMode.append);
    } catch (_) {}
  };
  PlatformDispatcher.instance.onError = (e, st) {
    try {
      // 同步上下文里只能 fire-and-forget 写文件
      unawaited(() async {
        try {
          final dir = await getApplicationDocumentsDirectory();
          final f = File('${dir.path}/crash_log.txt');
          final old = await f.exists() ? await f.length() : 0;
          final buf = StringBuffer(
            '\n[${DateTime.now().toIso8601String()}] '
            'Uncaught\n$e\n$st\n',
          );
          if (old > 20 * 1024) await f.writeAsString('', mode: FileMode.write);
          await f.writeAsString(buf.toString(), mode: FileMode.append);
        } catch (_) {}
      }());
    } catch (_) {}
    return true;
  };
  // v2.9.41：锁定竖屏（用户点单禁用屏幕旋转）——全 App 只允许竖向
  await SystemChrome.setPreferredOrientations([
    DeviceOrientation.portraitUp,
    DeviceOrientation.portraitDown,
  ]);
  final player = AudioPlayer();
  final handler = await AudioHandler.init(player);
  setHandlerRef(handler);
  runApp(MiniPlayerApp(handler: handler));
}

class MiniPlayerApp extends StatefulWidget {
  final AudioHandler handler;
  const MiniPlayerApp({super.key, required this.handler});

  @override
  State<MiniPlayerApp> createState() => _MiniPlayerAppState();
}

class _MiniPlayerAppState extends State<MiniPlayerApp> {
  /// 全局主题模式（v2.9.22）：首页顶栏按钮一键循环切换，SP 持久化。
  /// ThemeChanger 通过 InheritedWidget 下发，任何页面可改。
  ThemeMode _themeMode = ThemeMode.system;

  @override
  void initState() {
    super.initState();
    ThemeStore.load().then((m) {
      if (mounted) setState(() => _themeMode = m);
    });
  }

  void _setThemeMode(ThemeMode m) {
    setState(() => _themeMode = m);
    ThemeStore.save(m);
  }

  @override
  Widget build(BuildContext context) {
    return ThemeChanger(
      mode: _themeMode,
      onChange: _setThemeMode,
      child: MaterialApp(
        title: 'Mini Player',
        theme: _baseTheme(Brightness.light),
        darkTheme: _baseTheme(Brightness.dark),
        themeMode: _themeMode,
        // 自定义背景（v2.9.28 治本）：挂 MaterialApp.builder——
        // 位于 Navigator 之下、所有路由（含推入的曲库/歌单等子页面）
        // 之下。v2.9.27 挂在 RootPage 的 Stack 里，首页/我的各自的
        // 不透明 Scaffold 会把它盖住，推入的子页面更是完全够不到。
        builder: (context, child) {
          if (child == null) return const SizedBox.shrink();
          return ValueListenableBuilder<String?>(
            valueListenable: BackgroundStore.active,
            builder: (context, bgFile, _) {
              if (bgFile == null) return child;
              return Stack(
                fit: StackFit.expand,
                children: [
                  _AppBackground(file: bgFile),
                  // 内容整体透背景：透明 Scaffold + 透明主题组件
                  Theme(
                    data: _transparentTheme(Theme.of(context)),
                    child: child,
                  ),
                ],
              );
            },
          );
        },
        home: RootPage(handler: widget.handler),
      ),
    );
  }
}

/// 主题模式下发（InheritedWidget）：页面读 ThemeChanger.of(context)
/// 拿 mode/onChange，一键切换入口不用层层回调。
class ThemeChanger extends InheritedWidget {
  final ThemeMode mode;
  final ValueChanged<ThemeMode> onChange;
  const ThemeChanger({
    super.key,
    required this.mode,
    required this.onChange,
    required super.child,
  });

  static ThemeChanger? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ThemeChanger>();

  @override
  bool updateShouldNotify(covariant ThemeChanger oldWidget) =>
      oldWidget.mode != mode;
}

/// Fade and lift the incoming page when the app uses its base theme.
class _FadePageTransitionsBuilder extends PageTransitionsBuilder {
  const _FadePageTransitionsBuilder();

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    // 新页面：淡入 + 轻微上移（有层次但不横移）
    final curved = CurvedAnimation(parent: animation, curve: Curves.easeOut);
    return FadeTransition(
      opacity: curved,
      child: SlideTransition(
        position: Tween<Offset>(
          begin: const Offset(0, 0.02),
          end: Offset.zero,
        ).animate(curved),
        child: child,
      ),
    );
  }
}

class _WallpaperPageTransitionsBuilder extends PageTransitionsBuilder {
  const _WallpaperPageTransitionsBuilder();

  @override
  Duration get transitionDuration => const Duration(milliseconds: 220);

  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 180);

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    final curved = CurvedAnimation(
      parent: animation,
      curve: Curves.easeOutCubic,
    );
    return FadeTransition(opacity: curved, child: child);
  }
}

ThemeData _baseTheme(Brightness brightness) {
  final colorScheme = ColorScheme.fromSeed(
    seedColor: const Color(0xFF6750FF),
    brightness: brightness,
  );
  return ThemeData(
    colorScheme: colorScheme,
    useMaterial3: true,
    pageTransitionsTheme: PageTransitionsTheme(
      builders: {
        TargetPlatform.android: _FadePageTransitionsBuilder(),
        TargetPlatform.iOS: _FadePageTransitionsBuilder(),
      },
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: colorScheme.surface,
      elevation: 8,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: colorScheme.inverseSurface,
      contentTextStyle: TextStyle(color: colorScheme.onInverseSurface),
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      // v2.9.54 底部弹层统一美化：顶部拖动柄 + 弹层底色（随明暗主题取
      // surfaceContainer 而非写死色，浅色模式不扎眼）
      showDragHandle: true,
      dragHandleColor: colorScheme.onSurface.withValues(alpha: 0.27),
      dragHandleSize: const Size(36, 4),
      backgroundColor: brightness == Brightness.dark
          ? const Color(0xFF1E1E24)
          : colorScheme.surfaceContainerHighest.withValues(alpha: 0.98),
    ),
  );
}

/// 背景层：全屏图片 + 半透明 scrim 压暗保可读。
class _AppBackground extends StatefulWidget {
  final String file;
  const _AppBackground({required this.file});

  @override
  State<_AppBackground> createState() => _AppBackgroundState();
}

class _AppBackgroundState extends State<_AppBackground> {
  late Future<File?> _file;

  Future<File?> _resolveFile(String name) async {
    final file = await BackgroundStore.fileOf(name);
    return await file.exists() ? file : null;
  }

  @override
  void initState() {
    super.initState();
    _file = _resolveFile(widget.file);
  }

  @override
  void didUpdateWidget(covariant _AppBackground oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.file != widget.file) {
      _file = _resolveFile(widget.file);
    }
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<File?>(
      future: _file,
      builder: (context, snap) {
        final f = snap.data;
        if (f == null) return const SizedBox.shrink();
        return RepaintBoundary(
          child: Stack(
            fit: StackFit.expand,
            children: [
              Image.file(f, fit: BoxFit.cover, gaplessPlayback: true),
              ColoredBox(color: Colors.black.withValues(alpha: 0.35)),
            ],
          ),
        );
      },
    );
  }
}

/// 背景激活时的透明主题：Scaffold/AppBar/导航条/卡片一律透出背景。
/// 卡片保留 85% surface 底色（列表文字仍可读，透出背景轮廓）。
ThemeData _transparentTheme(ThemeData base) {
  return base.copyWith(
    // Transparent routes share the wallpaper while keeping the transition smooth.
    pageTransitionsTheme: PageTransitionsTheme(
      builders: {
        for (final platform in TargetPlatform.values)
          platform: const _WallpaperPageTransitionsBuilder(),
      },
    ),
    scaffoldBackgroundColor: Colors.transparent,
    appBarTheme: const AppBarTheme(backgroundColor: Colors.transparent),
    navigationBarTheme: base.navigationBarTheme.copyWith(
      backgroundColor: Colors.transparent,
    ),
    cardTheme: base.cardTheme.copyWith(
      color: base.colorScheme.surface.withValues(alpha: 0.85),
    ),
    canvasColor: Colors.transparent,
  );
}

class RootPage extends StatefulWidget {
  final AudioHandler handler;
  const RootPage({super.key, required this.handler});

  @override
  State<RootPage> createState() => _RootPageState();
}

class _RootPageState extends State<RootPage> with WidgetsBindingObserver {
  Subsonic? client;

  /// 连接状态：app 启动绝不自动连服务器——本地缓存直接进主界面，
  /// 「连接」按钮手动触发；连接后搜索下载/收藏/更新检查才可用。
  bool connecting = false;
  DateTime _lastUpdateCheck = DateTime.fromMillisecondsSinceEpoch(0);

  // ---- 自定义背景（v2.9.27 起，v2.9.28 移交全局 builder 层）----
  BackgroundStore? _bg;
  Timer? _bgTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _loadSaved(); // 只读已存连接信息，不 ping
    widget.handler.playError.addListener(_showPlayError);
    _initBg();
  }

  Future<void> _initBg() async {
    final b = await BackgroundStore.load();
    _bg = b;
    // rotate 模式每次打开推进一张；其他模式按设置取
    final f = await b.advanceRotate();
    BackgroundStore.active.value = f;
    _armBgTimer();
  }

  /// carousel 模式：会话内定时换下一张。
  void _armBgTimer() {
    _bgTimer?.cancel();
    final b = _bg;
    if (b == null || b.mode != 'carousel' || b.files.length < 2) return;
    _bgTimer = Timer.periodic(Duration(minutes: b.intervalMin.clamp(1, 60)), (
      _,
    ) async {
      final f = await b.advanceCarousel();
      BackgroundStore.active.value = f;
    });
  }

  /// 背景设置页改完回调：重读设置并刷新。
  Future<void> _reloadBg() async {
    final b = await BackgroundStore.load();
    _bg = b;
    final f = b.pickForSession();
    BackgroundStore.active.value = f;
    _armBgTimer();
  }

  void _showPlayError() {
    final msg = widget.handler.playError.value;
    if (msg == null || !mounted) return;
    // v2.9.53：播放失败 toast 带「重试」按钮（5s 窗口内可一键重试当前曲，
    // 不用回列表重新点）。「Source error」多为拉流瞬断，重试即恢复。
    showAppToast(
      context,
      msg,
      actionLabel: '重试',
      onAction: () => widget.handler.retryCurrent(),
    );
    widget.handler.playError.value = null;
  }

  /// 回前台：已连接时静默 ping 复核 + 检查更新。
  /// 实测坑：锁屏/WiFi 切换回来后 online 标志还是 true 但链路已死，
  /// 请求全挂超时；这里静默复核，死了就自动回连（不弹转圈）。
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final c = client;
    if (state == AppLifecycleState.resumed && c != null) {
      unawaited(_checkUpdateIfDue(c.server));
      unawaited(_refreshOfflineLibrary(c));
    }
  }

  bool _refreshingLibrary = false;

  Future<void> _refreshOfflineLibrary(Subsonic c) async {
    if (_refreshingLibrary || connecting) return;
    _refreshingLibrary = true;
    try {
      if (!c.online) {
        if (!await Subsonic.wasConnected() || !await c.ping()) return;
        if (!mounted || client != c || !await Subsonic.wasConnected()) return;
        if (!mounted || client != c) return;
        setState(() => c.online = true);
      }
      await c.allSongs();
    } catch (error) {
      debugPrint('Offline library refresh failed: ${error.runtimeType}');
    } finally {
      if (mounted && client == c) setState(() {});
      _refreshingLibrary = false;
    }
  }

  Future<void> _loadSaved() async {
    final c = await Subsonic.load();
    if (c == null) return; // 从未登录过：显示连接按钮页
    if (!mounted) return;
    _configureLibrarySync(c);
    widget.handler.client = c;
    if (mounted) setState(() => client = c);
    // 恢复上次播放状态（v2.9.24）：首页播放条重现退出时的歌与进度（暂停态）。
    // 放在 client 赋值后——恢复需要 client 拼 stream URL/封面地址。
    widget.handler.restoreLast();
    // 冷启动也检查更新：查更新只走 45330 更新端口，与「是否连接」无关，
    // 离线状态下（未点连接）也要能收到新版本提示
    _checkUpdateIfDue(c.server);
    // 上次连接成功过：静默自动回连一次（v2.9.7「只要不断就一直连」的重启等价实现：
    // 后台 ping 不弹转圈，成功恢复已连接态，失败保持离线横幅可手点）
    if (await Subsonic.wasConnected()) {
      final ok = await c.ping();
      if (ok && mounted) {
        setState(() => c.online = true);
        // 顺带做统计合并（静默，失败不影响）
        unawaited(_syncPlayStats(serverBase(c.server)));
        // v2.9.47：冷启动回连成功同样补发离线删除（静默）
        // ignore: discarded_futures
        DeleteQueue.flush(serverBase(c.server)).then((_) {}, onError: (_) {});
        unawaited(c.allSongs().then<void>((_) {}, onError: (_) {}));
      }
    }
  }

  List<Song>? _pendingLibrary;
  bool _librarySyncRunning = false;
  Timer? _libraryRefresh;

  void _configureLibrarySync(Subsonic c) {
    c.onLibraryLoaded = (songs) {
      _pendingLibrary = songs;
      if (!_librarySyncRunning) unawaited(_syncOfflineLibrary(c));
    };
    _libraryRefresh?.cancel();
    _libraryRefresh = Timer.periodic(const Duration(minutes: 2), (_) {
      if (mounted) unawaited(_refreshOfflineLibrary(c));
    });
  }

  Future<void> _syncOfflineLibrary(Subsonic c) async {
    _librarySyncRunning = true;
    try {
      while (mounted && c.online && _pendingLibrary != null) {
        final songs = _pendingLibrary!;
        _pendingLibrary = null;
        await OfflineStore.protectLibrary(songs);
        await Future.wait([
          _downloadLibraryAudio(c, songs),
          CoverStore.prefetchAll(songs, c),
          _prefetchLibraryLyrics(c, songs),
        ]);
      }
    } catch (error) {
      debugPrint('Offline library sync failed: ${error.runtimeType}');
    } finally {
      _librarySyncRunning = false;
    }
  }

  Future<void> _prefetchLibraryLyrics(Subsonic c, List<Song> songs) async {
    for (var i = 0; i < songs.length && c.online; i += 4) {
      await Future.wait(songs.skip(i).take(4).map((song) => c.lyrics(song.id)));
    }
  }

  Future<void> _downloadLibraryAudio(Subsonic c, List<Song> songs) async {
    final missing = <Song>[];
    for (final song in songs) {
      if (!c.online) return;
      if (!await OfflineStore.exists(song.id)) {
        missing.add(song);
      }
    }
    if (missing.isEmpty) return;
    try {
      final failed = await OfflineStore.downloadAll(
        missing,
        (done, total, title) => ProgressHub.instance.setCache(
          done: done,
          total: total,
          title: title,
        ),
        shouldContinue: () => mounted && c.online,
      );
      if (failed > 0) {
        debugPrint('Offline library audio: $failed/${missing.length} failed');
      }
    } finally {
      ProgressHub.instance.endCache();
    }
  }

  /// 手动连接：ping 成功才算连上（offline 标志消除），成功后顺带检查更新。
  /// ping 失败自动重试一次：手机 WiFi 刚恢复时路由表/ARP 还在重新协商，
  /// 第一发常超时，立即重试就能过（用户实测"退出重进就连上了"即此因）。
  Future<void> _connect() async {
    final c = client;
    if (c == null || connecting) return;
    setState(() => connecting = true);
    bool ok = await c.ping();
    if (!ok) ok = await c.ping(); // 一次重试，覆盖 WiFi 重协商窗口
    if (!mounted) return;
    setState(() => connecting = false);
    if (ok) {
      // 关键：ping 成功后必须翻转 online 标志，否则连接按钮和
      // 「离线」徽标永远不消失（v2.9.4 漏了这一步）
      setState(() => c.online = true);
      await Subsonic.setWasConnected(true); // 下次启动静默自动回连
      _checkUpdateIfDue(c.server);
      // v2.9.47：补发离线期间暂存的删除（v2.9.59 成功改静默，失败留队列）
      // ignore: discarded_futures
      DeleteQueue.flush(serverBase(c.server)).then((n) {
        if (n > 0 && mounted) {
          // v2.9.60：恢复提示（用户点单：不能静默），样式由新 toast 承载
          showAppToast(context, '已同步 $n 首离线期间的删除', kind: AppToastKind.success);
          // ignore: discarded_futures
          c.allSongs().then((_) {}, onError: (_) {}); // 刷新曲库缓存
        }
      }, onError: (_) {});
      unawaited(c.allSongs().then<void>((_) {}, onError: (_) {}));
      // 播放统计多设备合并：合并各设备快照并推送本机快照
      // （fire-and-forget：失败静默，本地数据不受影响）
      final gained = await _syncPlayStats(serverBase(c.server));
      // v2.9.60：恢复连接成功提示（用户点单：连接成功不该静默），
      // 同步了几条也一并说清；样式走新 toast。
      if (mounted && c.online) {
        showAppToast(
          context,
          gained > 0 ? '已连接服务器，合并 $gained 条播放记录' : '已连接服务器',
          kind: AppToastKind.success,
        );
      }
    } else {
      showAppToast(context, '连不上 ${c.server}，检查电脑服务是否在跑 / 是否同一 WiFi');
    }
  }

  Future<int> _syncPlayStats(String base) async {
    final gained = await PlayStats.syncFromServer(base);
    if (mounted && gained > 0) widget.handler.statsVersion.value++;
    return gained;
  }

  /// 手动断开（v2.9.18）：连接按钮在线时按一下=断开，离线时按一下=连接。
  /// 断开后所有页面走纯本地缓存（不再发任何网络请求，不再等超时）。
  void _disconnect() {
    final c = client;
    if (c == null) return;
    setState(() => c.online = false);
    _pendingLibrary = null;
    unawaited(Subsonic.setWasConnected(false));
    showAppToast(context, '已断开，使用本地缓存');
  }

  Future<void> _checkUpdateIfDue(String server) async {
    final now = DateTime.now();
    if (now.difference(_lastUpdateCheck) < const Duration(hours: 1)) return;
    _lastUpdateCheck = now;
    await _checkUpdate(server);
  }

  Future<void> _checkUpdate(String server) async {
    final info = await checkForUpdate(server);
    if (info == null || !mounted) return;
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => UpdateDialog(info: info),
    );
  }

  @override
  void dispose() {
    _bgTimer?.cancel();
    _libraryRefresh?.cancel();
    client?.onLibraryLoaded = null;
    WidgetsBinding.instance.removeObserver(this);
    widget.handler.playError.removeListener(_showPlayError);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (client == null) {
      return LoginPage(
        onOk: (c) {
          _configureLibrarySync(c);
          setState(() {
            widget.handler.client = c;
            client = c;
          });
          unawaited(c.allSongs().then<void>((_) {}, onError: (_) {}));
        },
      );
    }
    final connected = client!.online;
    // 全局下载/缓存进度轮询（v2.9.26）：连接时开，断开即停
    if (connected) {
      ProgressHub.instance.startPolling(serverBase(client!.server));
    } else {
      ProgressHub.instance.stopPolling();
    }
    // 背景层已上移 MaterialApp.builder（v2.9.28）：这里只负责普通内容。
    // v2.9.41：顶部下载横幅退役——下载中的歌直接以歌曲行形式出现在本地曲库。
    return Scaffold(
      body: IndexedStack(
        index: tab,
        children: [
          HomePage(
            client: client!,
            handler: widget.handler,
            connected: connected,
            connecting: connecting,
            onConnect: _connect,
            onDisconnect: _disconnect,
          ),
          MinePage(
            client: client!,
            handler: widget.handler,
            onOpenBackgroundSettings: _reloadBg,
          ),
        ],
      ),
      bottomNavigationBar: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          MiniBar(
            client: client!,
            onOpenPlayer: () => Navigator.of(
              context,
            ).push(MaterialPageRoute(builder: (_) => const PlayerBarHolder())),
          ),
          const PlayerProgressBar(),
          NavigationBar(
            selectedIndex: tab,
            onDestinationSelected: (i) => setState(() => tab = i),
            destinations: const [
              NavigationDestination(
                icon: Icon(Icons.music_note_outlined),
                label: '首页',
              ),
              NavigationDestination(
                icon: Icon(Icons.person_outline),
                label: '我的',
              ),
            ],
          ),
        ],
      ),
    );
  }

  int tab = 0;
}

class LoginPage extends StatefulWidget {
  final ValueChanged<Subsonic> onOk;
  const LoginPage({super.key, required this.onOk});

  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  final server = TextEditingController(text: 'http://192.168.43.30:4533');
  final user = TextEditingController(text: 'admin');
  final password = TextEditingController(text: 'admin123');
  String? err;
  bool busy = false;

  Future<void> _go() async {
    setState(() {
      busy = true;
      err = null;
    });
    final c = Subsonic(
      server: server.text.trim(),
      user: user.text.trim(),
      password: password.text,
    );
    try {
      await c.pingChecked();
      c.online = true;
      await Subsonic.saveConn(c.server, c.user, c.password);
      await Subsonic.setWasConnected(true);
      widget.onOk(c);
    } catch (e) {
      setState(() {
        err = e.toString().replaceFirst('Exception: ', '');
        busy = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Mini Player 连接')),
      body: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            TextField(
              controller: server,
              decoration: const InputDecoration(labelText: '服务器地址'),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: user,
              decoration: const InputDecoration(labelText: '用户名'),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: password,
              obscureText: true,
              decoration: const InputDecoration(labelText: '密码'),
              onSubmitted: (_) => _go(),
            ),
            const SizedBox(height: 24),
            if (err != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(err!, style: const TextStyle(color: Colors.red)),
              ),
            FilledButton(
              onPressed: busy ? null : _go,
              child: Text(busy ? '连接中…' : '连接'),
            ),
          ],
        ),
      ),
    );
  }
}
