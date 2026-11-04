import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';
import 'audio_handler.dart';
import 'player_bar.dart' show setHandlerRef;
import 'home_page.dart';
import 'mine_page.dart';
import 'subsonic.dart';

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

class _RootPageState extends State<RootPage> {
  Subsonic? client;
  bool ready = false;
  int tab = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final c = await Subsonic.load();
    if (c != null && await c.ping()) {
      setState(() {
        client = c;
        ready = true;
      });
    } else {
      setState(() {}); // show login form
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!ready) {
      return LoginPage(onOk: (c) => setState(() {
        client = c;
        ready = true;
      }));
    }
    return Scaffold(
      body: tab == 0
          ? HomePage(client: client!, handler: widget.handler)
          : MinePage(client: client!, handler: widget.handler),
      bottomNavigationBar: NavigationBar(
        selectedIndex: tab,
        onDestinationSelected: (i) => setState(() => tab = i),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.music_note_outlined), label: '首页'),
          NavigationDestination(icon: Icon(Icons.person_outline), label: '我的'),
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
