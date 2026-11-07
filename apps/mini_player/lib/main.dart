import 'dart:io';

import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';
import 'package:open_filex/open_filex.dart';
import 'audio_handler.dart';
import 'player_bar.dart' show MiniBar, PlayerBarHolder, PlayerProgressBar, setHandlerRef;
import 'home_page.dart';
import 'mine_page.dart';
import 'subsonic.dart';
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
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF7C4DFF)),
        useMaterial3: true,
      ),
      darkTheme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
            seedColor: const Color(0xFF7C4DFF), brightness: Brightness.dark),
        useMaterial3: true,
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
  bool ready = false;
  bool offline = false; // 有保存连接但 ping 不通：离线模式，仍可播缓存
  int tab = 0;
  DateTime _lastUpdateCheck = DateTime.fromMillisecondsSinceEpoch(0);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
    // 单曲播放失败提示（不跳片，让用户自己决定）
    widget.handler.playError.addListener(_showPlayError);
  }

  void _showPlayError() {
    final msg = widget.handler.playError.value;
    if (msg == null || !mounted) return;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(msg)));
    widget.handler.playError.value = null;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.handler.playError.removeListener(_showPlayError);
    super.dispose();
  }

  /// 回到前台时也检查更新（上次检查 ≥ 1 小时前才查，别烦人）。
  /// 之前只在冷启动查，app 挂在后台被切回来永远不弹更新框。
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && ready && client != null) {
      _checkUpdateIfDue(client!.server);
      // 回前台时若处于离线，静默重试连接（网络恢复自动回到在线模式）
      if (offline) _retryConnect();
    }
  }

  Future<void> _load() async {
    final c = await Subsonic.load();
    if (c == null) {
      // 从未登录过：必须先登录（唯一的强制登录场景）
      if (mounted) setState(() {}); // show login form
      return;
    }
    // 有保存的连接：直接进主界面，ping 只用来标离线，不再拦住入口
    widget.handler.client = c; // scrobble + 封面需要 client
    if (mounted) {
      setState(() {
        client = c;
        ready = true;
        offline = false;
      });
      _checkUpdateIfDue(c.server); // after UI is usable; never blocks
    }
    final ok = await c.ping();
    if (!ok && mounted) setState(() => offline = true);
  }

  Future<void> _retryConnect() async {
    final c = client;
    if (c == null) return;
    if (await c.ping()) {
      if (mounted) setState(() => offline = false);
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
    if (!ready) {
      return LoginPage(onOk: (c) => setState(() {
        widget.handler.client = c;
        client = c;
        ready = true;
        offline = false;
      }));
    }
    return Scaffold(
      body: Column(
        children: [
          // 离线模式提示条：不拦操作，只说明当前状态
          if (offline)
            Material(
              color: Colors.orange.shade700,
              child: const SizedBox(
                width: double.infinity,
                child: Padding(
                  padding: EdgeInsets.symmetric(vertical: 6),
                  child: Text('离线模式：可播放已缓存歌曲，联网后自动恢复',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Colors.white, fontSize: 12)),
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
      appBar: AppBar(title: const Text('Mini Player 登录')),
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
