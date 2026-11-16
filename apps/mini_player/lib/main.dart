import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';
import 'audio_handler.dart';
import 'background_store.dart';
import 'play_stats.dart';
import 'player_bar.dart' show MiniBar, PlayerBarHolder, PlayerProgressBar, setHandlerRef;
import 'progress_hub.dart';
import 'home_page.dart';
import 'mine_page.dart';
import 'subsonic.dart';
import 'theme_store.dart';
import 'toast.dart';
import 'updater.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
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
        theme: ThemeData(
          colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF6750FF)),
          useMaterial3: true,
        ),
        darkTheme: ThemeData(
          colorScheme: ColorScheme.fromSeed(
              seedColor: const Color(0xFF6750FF), brightness: Brightness.dark),
          useMaterial3: true,
        ),
        themeMode: _themeMode,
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

  // ---- 自定义背景（v2.9.27）----
  BackgroundStore? _bg;
  String? _bgFile; // 本次会话展示的文件名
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
    if (!mounted) return;
    setState(() {
      _bg = b;
      // rotate 模式每次打开推进一张；其他模式按设置取
      b.advanceRotate().then((f) {
        if (mounted) setState(() => _bgFile = f);
      });
    });
    _armBgTimer();
  }

  /// carousel 模式：会话内定时换下一张。
  void _armBgTimer() {
    _bgTimer?.cancel();
    final b = _bg;
    if (b == null || b.mode != 'carousel' || b.files.length < 2) return;
    _bgTimer = Timer.periodic(Duration(minutes: b.intervalMin.clamp(1, 60)), (_) async {
      final f = await b.advanceCarousel();
      if (mounted) setState(() => _bgFile = f);
    });
  }

  /// 背景设置页改完回调：重读设置并刷新。
  Future<void> _reloadBg() async {
    final b = await BackgroundStore.load();
    if (!mounted) return;
    setState(() {
      _bg = b;
      _bgFile = b.pickForSession();
    });
    _armBgTimer();
  }

  void _showPlayError() {
    final msg = widget.handler.playError.value;
    if (msg == null || !mounted) return;
    showAppToast(context, msg);
    widget.handler.playError.value = null;
  }

  /// 回前台：已连接时静默检查更新。未连接不打扰（连接是显式动作）。
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && client != null) {
      _checkUpdateIfDue(client!.server);
    }
  }

  Future<void> _loadSaved() async {
    final c = await Subsonic.load();
    if (c == null) return; // 从未登录过：显示连接按钮页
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
        final u = Uri.parse(c.server);
        PlayStats.syncFromServer('${u.scheme}://${u.host}:45332');
      }
    }
  }

  /// 手动连接：ping 成功才算连上（offline 标志消除），成功后顺带检查更新。
  Future<void> _connect() async {
    final c = client;
    if (c == null || connecting) return;
    setState(() => connecting = true);
    final ok = await c.ping();
    if (!mounted) return;
    setState(() => connecting = false);
    if (ok) {
      // 关键：ping 成功后必须翻转 online 标志，否则连接按钮和
      // 「离线」徽标永远不消失（v2.9.4 漏了这一步）
      setState(() => c.online = true);
      await Subsonic.setWasConnected(true); // 下次启动静默自动回连
      _checkUpdateIfDue(c.server);
      // 播放统计多设备合并：拉其他设备流水加进本地 + 推本机快照
      // （fire-and-forget：失败静默，本地数据不受影响）
      final u = Uri.parse(c.server);
      final statsBase = '${u.scheme}://${u.host}:45332';
      final gained = await PlayStats.syncFromServer(statsBase);
      if (mounted && gained > 0) {
        showAppToast(context, '已同步播放统计（合并 $gained 次来自其他设备）');
      }
      showAppToast(context, '已连接服务器');
    } else {
      showAppToast(context, '连不上 ${c.server}，检查电脑服务是否在跑 / 是否同一 WiFi');
    }
  }

  /// 手动断开（v2.9.18）：连接按钮在线时按一下=断开，离线时按一下=连接。
  /// 断开后所有页面走纯本地缓存（不再发任何网络请求，不再等超时）。
  void _disconnect() {
    final c = client;
    if (c == null) return;
    setState(() => c.online = false);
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
    WidgetsBinding.instance.removeObserver(this);
    widget.handler.playError.removeListener(_showPlayError);
    super.dispose();
  }

  /// 背景层（v2.9.27）：图片垫在内容之下，上面盖半透明 scrim 保可读性。
  Widget _buildBgLayer() {
    final b = _bg;
    final f = _bgFile;
    if (b == null || f == null || b.files.isEmpty) return const SizedBox.shrink();
    return FutureBuilder<File>(
      future: BackgroundStore.fileOf(f),
      builder: (context, snap) {
        final file = snap.data;
        if (file == null || !await_exists(file)) return const SizedBox.shrink();
        return Stack(
          fit: StackFit.expand,
          children: [
            Image.file(file, fit: BoxFit.cover, gaplessPlayback: true),
            // scrim：保证文字/按钮在任何图上都可读
            ColoredBox(color: Colors.black.withValues(alpha: 0.35)),
          ],
        );
      },
    );
  }

  static bool await_exists(File f) => f.existsSync();

  @override
  Widget build(BuildContext context) {
    if (client == null) {
      return LoginPage(onOk: (c) => setState(() {
        widget.handler.client = c;
        client = c;
      }));
    }
    final connected = client!.online;
    // 全局下载/缓存进度轮询（v2.9.26）：连接时开，断开即停
    if (connected) {
      ProgressHub.instance.startPolling(serverBase(client!.server));
    } else {
      ProgressHub.instance.stopPolling();
    }
    final hasBg = _bg != null && _bg!.files.isNotEmpty && _bgFile != null;
    return Stack(
      fit: StackFit.expand,
      children: [
        // 背景垫底（所有按钮/列表之下）
        if (hasBg) _buildBgLayer(),
        // 内容层：有背景时 Scaffold 透明，AppBar/卡片同透明
        Scaffold(
          backgroundColor: hasBg ? Colors.transparent : null,
          body: Column(
            children: [
              // 全局进度横幅（v2.9.26）：下载/缓存进行中显示在屏幕最上方，两个 tab 都可见
              const ProgressBanner(),
              Expanded(
                child: tab == 0
                    ? HomePage(
                        client: client!,
                        handler: widget.handler,
                        connected: connected,
                        connecting: connecting,
                        onConnect: _connect,
                        onDisconnect: _disconnect,
                      )
                    : MinePage(
                        client: client!,
                        handler: widget.handler,
                        onOpenBackgroundSettings: _reloadBg,
                      ),
              ),
            ],
          ),
          bottomNavigationBar: hasBg
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    MiniBar(
                      client: client!,
                      onOpenPlayer: () => Navigator.of(context).push(
                        MaterialPageRoute(builder: (_) => const PlayerBarHolder()),
                      ),
                    ),
                    const PlayerProgressBar(),
                    // 背景模式下导航条透明，透出背景
                    Theme(
                      data: Theme.of(context).copyWith(
                        navigationBarTheme: NavigationBarThemeData(
                          backgroundColor: Colors.transparent,
                        ),
                      ),
                      child: NavigationBar(
                        selectedIndex: tab,
                        onDestinationSelected: (i) => setState(() => tab = i),
                        destinations: const [
                          NavigationDestination(icon: Icon(Icons.music_note_outlined), label: '首页'),
                          NavigationDestination(icon: Icon(Icons.person_outline), label: '我的'),
                        ],
                      ),
                    ),
                  ],
                )
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    MiniBar(
                      client: client!,
                      onOpenPlayer: () => Navigator.of(context).push(
                        MaterialPageRoute(builder: (_) => const PlayerBarHolder()),
                      ),
                    ),
                    const PlayerProgressBar(),
                    NavigationBar(
                      selectedIndex: tab,
                      onDestinationSelected: (i) => setState(() => tab = i),
                      destinations: const [
                        NavigationDestination(icon: Icon(Icons.music_note_outlined), label: '首页'),
                        NavigationDestination(icon: Icon(Icons.person_outline), label: '我的'),
                      ],
                    ),
                  ],
                ),
        ),
      ],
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
            TextField(controller: server, decoration: const InputDecoration(labelText: '服务器地址')),
            const SizedBox(height: 12),
            TextField(controller: user, decoration: const InputDecoration(labelText: '用户名')),
            const SizedBox(height: 12),
            TextField(
                controller: password,
                obscureText: true,
                decoration: const InputDecoration(labelText: '密码'),
                onSubmitted: (_) => _go()),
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
