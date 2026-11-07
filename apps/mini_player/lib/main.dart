import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';
import 'package:open_filex/open_filex.dart';
import 'audio_handler.dart';
import 'player_bar.dart' show MiniBar, PlayerBarHolder, PlayerProgressBar, setHandlerRef;
import 'home_page.dart';
import 'mine_page.dart';
import 'subsonic.dart';
import 'toast.dart';
import 'updater.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final player = AudioPlayer();
  final handler = await AudioHandler.init(player);
  setHandlerRef(handler);
  runApp(MiniPlayerApp(handler: handler));
}

class MiniPlayerApp extends StatelessWidget {
  final AudioHandler handler;
  const MiniPlayerApp({super.key, required this.handler});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Mini Player',
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF6750FF)),
        useMaterial3: true,
        // 提示弹窗统一悬浮在屏幕中间（不挡底部迷你播放条/标签栏）
        snackBarTheme: const SnackBarThemeData(
          behavior: SnackBarBehavior.floating,
          elevation: 4,
        ),
      ),
      darkTheme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
            seedColor: const Color(0xFF6750FF), brightness: Brightness.dark),
        useMaterial3: true,
        snackBarTheme: const SnackBarThemeData(
          behavior: SnackBarBehavior.floating,
        ),
      ),
      home: RootPage(handler: handler),
    );
  }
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

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _loadSaved(); // 只读已存连接信息，不 ping
    widget.handler.playError.addListener(_showPlayError);
  }

  void _showPlayError() {
    final msg = widget.handler.playError.value;
    if (msg == null || !mounted) return;
    showAppToast(context, msg);
    widget.handler.playError.value = null;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.handler.playError.removeListener(_showPlayError);
    super.dispose();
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
      _checkUpdateIfDue(c.server);
      showAppToast(context, '已连接服务器');
    } else {
      showAppToast(context, '连不上 ${c.server}，检查电脑服务是否在跑 / 是否同一 WiFi');
    }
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
  Widget build(BuildContext context) {
    if (client == null) {
      return LoginPage(onOk: (c) => setState(() {
        widget.handler.client = c;
        client = c;
      }));
    }
    final connected = client!.online;
    return Scaffold(
      body: Column(
        children: [
          // 未连接提示条：点击即连接（连接是显式动作，不自动骚扰）
          if (!connected)
            Material(
              color: const Color(0xFF6750FF),
              child: InkWell(
                onTap: connecting ? null : _connect,
                child: SizedBox(
                  width: double.infinity,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        if (connecting)
                          const SizedBox(
                              width: 12, height: 12,
                              child: CircularProgressIndicator(
                                  strokeWidth: 2, color: Colors.white))
                        else
                          const Icon(Icons.cloud_off, size: 14, color: Colors.white),
                        const SizedBox(width: 6),
                        Text(
                          connecting ? '连接中…' : '离线播放中 · 点此连接电脑曲库',
                          style: const TextStyle(color: Colors.white, fontSize: 12),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          Expanded(
            child: tab == 0
                ? HomePage(client: client!, handler: widget.handler)
                : MinePage(client: client!, handler: widget.handler),
          ),
        ],
      ),
      bottomNavigationBar: Column(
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

/// 「发现新版本」弹窗：下载（带进度）→ 拉起系统安装器。
class UpdateDialog extends StatefulWidget {
  final UpdateInfo info;
  const UpdateDialog({super.key, required this.info});

  @override
  State<UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<UpdateDialog> {
  double? progress; // null = not started
  String? err;

  Future<void> _install() async {
    setState(() {
      progress = 0;
      err = null;
    });
    try {
      final path = await downloadApk(widget.info.apkUrl, (got, total) {
        if (total > 0 && mounted) setState(() => progress = got / total);
      });
      if (!mounted) return;
      setState(() => progress = 1);
      await OpenFilex.open(path, type: 'application/vnd.android.package-archive');
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      if (mounted) setState(() {
        err = '下载失败：$e';
        progress = null;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('发现新版本 ${widget.info.versionName}'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (widget.info.notes.isNotEmpty) Text(widget.info.notes),
          if (progress != null) ...[
            const SizedBox(height: 12),
            LinearProgressIndicator(value: progress),
            const SizedBox(height: 4),
            Text(progress! < 1 ? '下载中 ${(progress! * 100).toStringAsFixed(0)}%' : '下载完成，请确认安装',
                style: const TextStyle(fontSize: 12, color: Colors.grey)),
          ],
          if (err != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(err!, style: const TextStyle(color: Colors.red, fontSize: 12)),
            ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('下次再说'),
        ),
        FilledButton(
          onPressed: progress == null ? _install : null,
          child: const Text('立即更新'),
        ),
      ],
    );
  }
}
