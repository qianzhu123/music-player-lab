import 'dart:convert';
import 'dart:typed_data';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'dart:io' show File, FileMode;
import 'audio_handler.dart';
import 'background_page.dart';
import 'confirm_dialog.dart';
import 'custom_audio_page.dart';
import 'dialog_theme.dart';
import 'home_page.dart' show SongTile;
import 'list_store.dart';
import 'play_stats.dart';
import 'player_bar.dart' show PlayerBarHolder;
import 'player_bottom_bar.dart';
import 'playlist_page.dart';
import 'subsonic.dart' show Song, Subsonic, serverBase;
import 'toast.dart';
import 'updater.dart' show kAppVersionName, manualCheckUpdate;

String _fmtDuration(int secs) {
  if (secs < 60) return '$secs秒';
  final h = secs ~/ 3600;
  final m = (secs % 3600) ~/ 60;
  return h > 0 ? '$h小时$m分' : '$m分钟';
}

/// 统计卡片单元格。
class _StatCell extends StatelessWidget {
  final String label;
  final String value;
  const _StatCell({required this.label, required this.value});
  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(value,
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
        const SizedBox(height: 2),
        Text(label,
            style: TextStyle(fontSize: 11, color: Colors.grey.shade600)),
      ],
    );
  }
}

/// 我的：统计 + 歌单 + 最近播放（v2.9.26 收藏退役，仅留歌单）。
class MinePage extends StatefulWidget {
  final Subsonic client;
  final AudioHandler handler;
  /// 背景设置改完回调 RootPage 刷新（v2.9.27）
  final VoidCallback? onOpenBackgroundSettings;
  const MinePage({super.key, required this.client, required this.handler,
      this.onOpenBackgroundSettings});

  @override
  State<MinePage> createState() => _MinePageState();
}

class _MinePageState extends State<MinePage> {
  List<Song>? recent;
  int totalPlayCount = 0;
  int listenSeconds = 0;
  bool _checkingUpdate = false; // 版本行点按查更新时转圈
  // v2.9.58：已是最新时内联展示在版本行副标题（替代底部胶囊 toast）
  String? _upToDateNote;
  DateTime? _upToDateAt; // 4s 后自动清除

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    await ListStore.purgeExpired();
    // 最近播放：本地流水（PlayStats，含其他设备合并进来的），离线也可见；
    // 歌曲详情（封面/时长）从曲库缓存匹配，匹配不到的（已删歌）跳过
    final recentRaw = await PlayStats.recent();
    List<Song> rc = [];
    try {
      final all = await widget.client.allSongs();
      final byId = {for (final s in all) s.id: s};
      rc = [
        for (final e in recentRaw)
          if (byId['${e['id']}'] != null) byId['${e['id']}']!
      ];
    } catch (_) {}
    final pc = await AudioHandler.allPlayCounts();
    final tc = await AudioHandler.totalPlayCount();
    final ls = await AudioHandler.listenSeconds();
    if (mounted) {
      setState(() {
        recent = rc;
        totalPlayCount = tc;
        listenSeconds = ls;
      });
    }
  }

  Future<void> _openTrash() async {
    await Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => TrashPage(client: widget.client, handler: widget.handler)));
    if (mounted) _load(); // refreshed counts after restore/purge
  }

  // ---- 云账号绑定（v2.9.8）------------------------------------------------
  // 网易云：服务端 /qr_start 起 loop，/qr_state 轮询，/qr.png 出图。
  // QQ：/qq_qr_start 生成（qr_b64 内嵌在状态 JSON 里），/qq_qr_state 轮询。

  String get _serverBase => serverBase(widget.client.server);

  void _openBindSheet() {
    showModalBottomSheet(
      context: context,
      builder: (ctx) => _BindSheet(serverBase: _serverBase),
    );
  }

  void _openQrDialog(String platform) {
    showDialog(
      context: context,
      barrierDismissible: true,
      builder: (ctx) => _QrBindDialog(serverBase: _serverBase, platform: platform),
    );
  }

  void _openPhoneLoginDialog() {
    showDialog(
      context: context,
      barrierDismissible: true,
      builder: (ctx) => _QqPhoneLoginDialog(serverBase: _serverBase),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Builder(builder: (context) {
      return Scaffold(
          appBar: AppBar(title: const Text('我的')),
          body: ListView(
            children: [
              // 版本号 + 连接状态行（v2.9.7）；v2.9.24 起点按 = 手动检查更新
              ListTile(
                dense: true,
                onTap: _checkingUpdate
                    ? null
                    : () => manualCheckUpdate(context, widget.client.server,
                        setBusy: (b) {
                          if (mounted) setState(() => _checkingUpdate = b);
                        },
                        onUpToDate: (note) {
                          // v2.9.58：已是最新不再弹胶囊，行内副标题提示 4s
                          if (!mounted) return;
                          setState(() => _upToDateNote = note);
                          _upToDateAt = DateTime.now();
                          Future.delayed(const Duration(seconds: 4), () {
                            if (!mounted) return;
                            if (_upToDateAt != null &&
                                DateTime.now()
                                    .difference(_upToDateAt!) >=
                                    const Duration(seconds: 3)) {
                              setState(() => _upToDateNote = null);
                            }
                          });
                        }),
                leading: _checkingUpdate
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.info_outline, color: Colors.grey),
                title: const Text('Mini Player',
                    style: TextStyle(fontWeight: FontWeight.bold)),
                subtitle: Text(_checkingUpdate
                    ? '正在检查更新…'
                    : _upToDateNote ?? 'v$kAppVersionName（点按检查更新）',
                    style: TextStyle(
                        fontSize: 12,
                        color: _upToDateNote != null
                            ? const Color(0xFF26A69A)
                            : null)),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      widget.client.online ? Icons.cloud_done : Icons.cloud_off,
                      size: 16,
                      color: widget.client.online
                          ? const Color(0xFF26A69A)
                          : Colors.grey,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      widget.client.online ? '已连接' : '离线',
                      style: TextStyle(
                        fontSize: 12,
                        color: widget.client.online
                            ? const Color(0xFF26A69A)
                            : Colors.grey,
                      ),
                    ),
                  ],
                ),
              ),
              // 收听统计卡片
              Card(
                margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      ValueListenableBuilder<int>(
                        valueListenable: widget.handler.statsVersion,
                        builder: (context, v, _) => FutureBuilder<int>(
                          future: AudioHandler.listenSeconds(),
                          builder: (context, s) => _StatCell(
                            label: '累计听歌',
                            value: _fmtDuration(s.data ?? listenSeconds),
                          ),
                        ),
                      ),
                      ValueListenableBuilder<int>(
                        valueListenable: widget.handler.statsVersion,
                        builder: (context, v, _) => FutureBuilder<int>(
                          future: AudioHandler.totalPlayCount(),
                          builder: (context, s) => _StatCell(
                            label: '播放次数',
                            value: '${s.data ?? totalPlayCount}',
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              // 自定义音频（v2.9.26 从搜索下载页挪入）：上传 + 裁剪片段
              ListTile(
                leading: const Icon(Icons.library_music, color: Color(0xFF26A69A)),
                title: const Text('自定义音频'),
                subtitle: const Text('上传本地音频文件入库 / 裁剪歌曲片段',
                    style: TextStyle(fontSize: 12)),
                onTap: () async {
                  await Navigator.of(context).push(MaterialPageRoute(
                      builder: (_) => CustomAudioPage(
                          client: widget.client, handler: widget.handler)));
                  if (mounted) _load();
                },
              ),
              ListTile(
                leading: const Icon(Icons.queue_music, color: Color(0xFF7C4DFF)),
                title: const Text('歌单'),
                subtitle: const Text('创建歌单，从曲库添加歌曲',
                    style: TextStyle(fontSize: 12)),
                onTap: () => Navigator.of(context).push(MaterialPageRoute(
                    builder: (_) => PlaylistListPage(
                        client: widget.client, handler: widget.handler))),
              ),
              // 最近下载（v2.9.34）：下载状态 + 失败原因，电脑 45332 /history
              ListTile(
                leading: const Icon(Icons.download_rounded, color: Color(0xFF7C4DFF)),
                title: const Text('最近下载'),
                subtitle: const Text('查看下载进度与失败原因',
                    style: TextStyle(fontSize: 12)),
                onTap: () => Navigator.of(context).push(MaterialPageRoute(
                    builder: (_) => RecentDownloadsPage(serverBase: _serverBase))),
              ),
              ListTile(
                leading: const Icon(Icons.delete_outline, color: Colors.grey),
                title: const Text('回收站'),
                subtitle: const Text('已删除的歌曲，可恢复或彻底删除',
                    style: TextStyle(fontSize: 12)),
                onTap: _openTrash,
              ),
              ListTile(
                leading: const Icon(Icons.account_circle, color: Color(0xFFE53935)),
                title: const Text('云账号绑定'),
                subtitle: const Text('绑定网易云 / QQ 音乐，拉取我的歌单',
                    style: TextStyle(fontSize: 12)),
                onTap: _openBindSheet,
              ),
              // 自定义背景（v2.9.27）
              ListTile(
                leading: const Icon(Icons.wallpaper, color: Color(0xFF7C4DFF)),
                title: const Text('自定义背景'),
                subtitle: const Text('选图裁剪作主界面背景，支持多张轮换/轮播',
                    style: TextStyle(fontSize: 12)),
                onTap: () async {
                  await Navigator.of(context).push(MaterialPageRoute(
                      builder: (_) => BackgroundPage(
                          onChanged: () => widget.onOpenBackgroundSettings?.call())));
                  if (mounted) widget.onOpenBackgroundSettings?.call();
                },
              ),
              // v2.9.50：一键离线下载入口已删（用户 11-23 点单「不是让你
              // 删除一键离线下载了吗」）——整库下载本来就是连接后自动做
              // 的（_autoDownloadLibrary），不需要手动页。
              // 崩溃日志（v2.9.50）：界面上直接看，不用翻手机文件
              ListTile(
                leading: const Icon(Icons.bug_report, color: Colors.orange),
                title: const Text('崩溃日志'),
                subtitle: const Text('App 闪退时自动记录，点开可直接查看/清空',
                    style: TextStyle(fontSize: 12)),
                onTap: () async {
                  await Navigator.of(context).push(MaterialPageRoute(
                      builder: (_) => const CrashLogPage()));
                },
              ),
              const Divider(),
              // 最近播放（v2.9.26 收起为一行，点进单独页看全部记录）
              ListTile(
                leading: const Icon(Icons.history, color: Colors.grey),
                title: const Text('最近播放'),
                subtitle: const Text('查看完整播放记录', style: TextStyle(fontSize: 12)),
                trailing: const Icon(Icons.chevron_right),
                onTap: () async {
                  await Navigator.of(context).push(MaterialPageRoute(
                      builder: (_) => RecentPlayPage(
                          client: widget.client, handler: widget.handler)));
                  if (mounted) _load();
                },
              ),
        ],
          ),
        );
    });
  }
}

/// 回收站（v2.9.39 起改为服务端回收站）：列出服务端 library_trash 里的歌，
/// 恢复=移回曲库目录并触发扫描，彻底删除=物理删除文件。
class TrashPage extends StatefulWidget {
  final Subsonic client;
  final AudioHandler handler;
  const TrashPage({super.key, required this.client, required this.handler});

  @override
  State<TrashPage> createState() => _TrashPageState();
}

class _ServerTrashItem {
  final String id, title, artist, album, file;
  final int ts;
  _ServerTrashItem.fromJson(Map<String, dynamic> j)
      : id = (j['id'] ?? '') as String,
        title = (j['title'] ?? '') as String,
        artist = (j['artist'] ?? '') as String,
        album = (j['album'] ?? '') as String,
        file = (j['file'] ?? '') as String,
        ts = (j['ts'] ?? 0) as int;

  String get agoLabel {
    final d = DateTime.now().millisecondsSinceEpoch - ts;
    final days = d ~/ 86400000;
    if (days <= 0) return '今天删除';
    return '$days 天前删除';
  }
}

class _TrashPageState extends State<TrashPage> {
  List<_ServerTrashItem>? items;
  bool failed = false;
  String? _pendingPurge;

  String get _base => serverBase(widget.client.server);

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await http
          .get(Uri.parse('$_base/song_trash'))
          .timeout(const Duration(seconds: 8));
      final j = jsonDecode(r.body) as Map<String, dynamic>;
      final list = ((j['items'] as List? ?? []))
          .map((e) => _ServerTrashItem.fromJson(e as Map<String, dynamic>))
          .toList();
      list.sort((a, b) => b.ts.compareTo(a.ts));
      if (mounted) setState(() {
        items = list;
        failed = false;
      });
    } catch (_) {
      if (mounted) setState(() { items = []; failed = true; });
    }
  }

  Future<void> _restore(_ServerTrashItem t) async {
    try {
      await http.post(Uri.parse('$_base/song_trash/restore'),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({'id': t.id}))
          .timeout(const Duration(seconds: 15));
      if (mounted) showAppToast(context, '「${t.title}」已恢复到曲库');
    } catch (_) {
      if (mounted) showAppToast(context, '恢复失败：无法连接下载服务');
    }
    await _load();
  }

  void _purge(_ServerTrashItem t) async {
    try {
      await http.post(Uri.parse('$_base/song_trash/purge'),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({'id': t.id}))
          .timeout(const Duration(seconds: 15));
      if (mounted) showAppToast(context, '「${t.title}」已彻底删除');
    } catch (_) {
      if (mounted) showAppToast(context, '删除失败：无法连接下载服务');
    }
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('回收站')),
      bottomNavigationBar: PlayerBottomBar(
        onOpenPlayer: () => Navigator.of(context).push(
            MaterialPageRoute(builder: (_) => const PlayerBarHolder())),
      ),
      body: items == null
          ? const Center(child: CircularProgressIndicator())
          : items!.isEmpty
              ? Center(
                  child: Text(
                      failed ? '无法连接下载服务' : '回收站是空的',
                      style: const TextStyle(color: Colors.grey)))
              : ListView.builder(
                  itemCount: items!.length,
                  itemBuilder: (context, i) {
                    final t = items![i];
                    return ListTile(
                      leading: const Icon(Icons.music_off, size: 36),
                      title: Text(t.title,
                          maxLines: 1, overflow: TextOverflow.ellipsis),
                      subtitle: Text('${t.artist} · ${t.agoLabel}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: Colors.grey.shade500, fontSize: 12)),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            icon: const Icon(Icons.restore),
                            tooltip: '恢复',
                            onPressed: () => _restore(t),
                          ),
                          IconButton(
                            icon: const Icon(Icons.delete_forever,
                                color: Colors.redAccent),
                            tooltip: '彻底删除',
                            onPressed: () {
                              // 二次点击确认
                              if (_pendingPurge == t.id) {
                                _purge(t);
                              } else {
                                setState(() => _pendingPurge = t.id);
                                showAppToast(context,
                                    '再点一次「彻底删除」确认移除「${t.title}」');
                              }
                            },
                          ),
                        ],
                      ),
                    );
                  },
                ),
    );
  }
}

/// 最近播放页（v2.9.26）：我的页收起为入口后的完整记录页，
/// 按播放时间倒序展示全部（曲库内）记录 + 次数徽标。
class RecentPlayPage extends StatefulWidget {
  final Subsonic client;
  final AudioHandler handler;
  const RecentPlayPage({super.key, required this.client, required this.handler});

  @override
  State<RecentPlayPage> createState() => _RecentPlayPageState();
}

class _RecentPlayPageState extends State<RecentPlayPage> {
  List<Song>? songs;
  Map<String, int> playCounts = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final recentRaw = await PlayStats.recent();
    List<Song> rc = [];
    try {
      final all = await widget.client.allSongs();
      final byId = {for (final s in all) s.id: s};
      rc = [
        for (final e in recentRaw)
          if (byId['${e['id']}'] != null) byId['${e['id']}']!
      ];
    } catch (_) {}
    final pc = await AudioHandler.allPlayCounts();
    if (mounted) {
      setState(() {
        songs = rc;
        playCounts = pc;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('最近播放')),
      bottomNavigationBar: PlayerBottomBar(
        onOpenPlayer: () => Navigator.of(context).push(
            MaterialPageRoute(builder: (_) => const PlayerBarHolder())),
      ),
      body: songs == null
          ? const Center(child: CircularProgressIndicator())
          : songs!.isEmpty
              ? const Center(
                  child: Text('还没有播放记录', style: TextStyle(color: Colors.grey)))
              : ListView.builder(
                  itemCount: songs!.length,
                  itemBuilder: (context, i) {
                    final s = songs![i];
                    final cnt = playCounts[s.id] ?? 0;
                    return SongTile(
                      song: s,
                      client: widget.client,
                      trailing: cnt > 0
                          ? Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 8, vertical: 2),
                              decoration: BoxDecoration(
                                color: Colors.grey.shade200,
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Text('$cnt次',
                                  style: TextStyle(
                                      fontSize: 11,
                                      color: Colors.grey.shade600)),
                            )
                          : null,
                      onTap: () => widget.handler.playNow(songs!, i),
                    );
                  },
                ),
    );
  }
}

/// 云账号扫码绑定弹窗（v2.9.8）：netease 走 /qr_start+/qr_state+/qr.png，
/// QQ 走 /qq_qr_start+/qq_qr_state（qr_b64 内嵌 JSON）。done 后自动关闭。
class _QrBindDialog extends StatefulWidget {
  final String serverBase;
  final String platform; // netease | qq
  const _QrBindDialog({required this.serverBase, required this.platform});

  @override
  State<_QrBindDialog> createState() => _QrBindDialogState();
}

class _QrBindDialogState extends State<_QrBindDialog> {
  String status = 'starting';
  String msg = '生成二维码中…';
  Uint8List? qrPng; // 解码后的二维码图（netease 从 /qr.png 拉的 PNG；qq 从 base64 解）
  bool _started = false;

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    try {
      final ep = widget.platform == 'qq' ? '/qq_qr_start' : '/qr_start';
      await http
          .get(Uri.parse('${widget.serverBase}$ep'))
          .timeout(const Duration(seconds: 10));
    } catch (_) {}
    if (mounted) {
      setState(() => _started = true);
      _poll();
    }
  }

  Future<void> _poll() async {
    while (mounted && (status == 'starting' || status == 'waiting' || status == 'refreshed')) {
      try {
        final ep = widget.platform == 'qq' ? '/qq_qr_state' : '/qr_state';
        final r = await http
            .get(Uri.parse('${widget.serverBase}$ep'))
            .timeout(const Duration(seconds: 10));
        final j = jsonDecode(r.body) as Map<String, dynamic>;
        if (!mounted) return;
        var st = '${j['status'] ?? 'waiting'}';
        var m = '${j['msg'] ?? ''}';
        // 网易云：waiting 状态下从 /qr.png 拉图；refreshed 时清掉旧图强制重拉
        if (widget.platform == 'netease') {
          if (st == 'refreshed') qrPng = null;
          if ((st == 'waiting' || st == 'starting') && qrPng == null) {
            try {
              final img = await http
                  .get(Uri.parse('${widget.serverBase}/qr.png?t=${DateTime.now().millisecondsSinceEpoch}'))
                  .timeout(const Duration(seconds: 8));
              if (img.statusCode == 200 && mounted) qrPng = img.bodyBytes;
            } catch (_) {}
          }
        }
        // QQ：qr_b64 内嵌在状态 JSON（服务端 TIMEOUT 自动换码，图必须跟着换）
        if (widget.platform == 'qq') {
          final b64 = '${j['qr_b64'] ?? ''}';
          if (b64.isNotEmpty && mounted) {
            try {
              final newPng = base64Decode(b64);
              // 与当前图不同才更新（避免每 2s 无谓重建 Image）
              if (qrPng == null || !_bytesEq(qrPng!, newPng)) qrPng = newPng;
            } catch (_) {}
          }
        }
        setState(() {
          status = st;
          msg = m;
        });
        if (st == 'done') {
          await Future.delayed(const Duration(milliseconds: 900));
          if (mounted) Navigator.of(context).pop();
          return;
        }
        if (st == 'failed') return;
      } catch (_) {}
      await Future.delayed(const Duration(seconds: 2));
    }
  }

  static bool _bytesEq(Uint8List a, Uint8List b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  @override
  void dispose() {
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final name = widget.platform == 'netease' ? '网易云音乐' : 'QQ 音乐';
    return AppDialogShell(
      icon: Icons.qr_code_2,
      title: '绑定$name',
      actions: [
        TextButton(
          style: TextButton.styleFrom(
            shape: const StadiumBorder(),
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
          ),
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
      ],
      content: SizedBox(
        width: 260,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (qrPng != null && status != 'done')
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Image.memory(qrPng!, width: 200, height: 200),
              )
            else if (status == 'done')
              const Icon(Icons.check_circle, color: Color(0xFF26A69A), size: 64)
            else if (status == 'failed')
              const Icon(Icons.error_outline, color: Colors.redAccent, size: 64)
            else
              const Padding(
                padding: EdgeInsets.all(32),
                child: CircularProgressIndicator(),
              ),
            const SizedBox(height: 12),
            Text(msg,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13, color: Colors.grey.shade700)),
            if (status == 'waiting')
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  widget.platform == 'netease'
                      ? '打开网易云 App → 扫一扫'
                      : '用 QQ（手机 QQ）右上角扫一扫，不是 QQ 音乐 App',
                  style: TextStyle(fontSize: 11, color: Colors.grey.shade500),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// QQ 音乐手机号+验证码登录弹窗（v2.9.9）：
/// /qq_send_authcode?phone= 发码 → /qq_phone_login?phone=&code= 换凭据。
class _QqPhoneLoginDialog extends StatefulWidget {
  final String serverBase;
  const _QqPhoneLoginDialog({required this.serverBase});

  @override
  State<_QqPhoneLoginDialog> createState() => _QqPhoneLoginDialogState();
}

class _QqPhoneLoginDialogState extends State<_QqPhoneLoginDialog> {
  final phoneCtrl = TextEditingController();
  final codeCtrl = TextEditingController();
  String msg = '输入手机号，点「发验证码」';
  bool sending = false;
  bool loggingIn = false;
  bool codeSent = false;

  @override
  void dispose() {
    phoneCtrl.dispose();
    codeCtrl.dispose();
    super.dispose();
  }

  Future<void> _sendCode() async {
    final phone = phoneCtrl.text.trim();
    if (phone.length < 11) {
      setState(() => msg = '手机号格式不对（11 位）');
      return;
    }
    setState(() {
      sending = true;
      msg = '发送中…';
    });
    try {
      final r = await http.get(Uri.parse(
              '${widget.serverBase}/qq_send_authcode?phone=$phone'))
          .timeout(const Duration(seconds: 15));
      final j = jsonDecode(r.body) as Map<String, dynamic>;
      if (!mounted) return;
      final ok = j['ok'] == true;
      setState(() {
        sending = false;
        codeSent = ok;
        msg = '${j['msg'] ?? ''}${ok ? '，填入验证码后点登录' : ''}';
      });
    } catch (e) {
      if (mounted) setState(() { sending = false; msg = '发送失败：$e'; });
    }
  }

  Future<void> _login() async {
    final phone = phoneCtrl.text.trim();
    final code = codeCtrl.text.trim();
    if (code.isEmpty) {
      setState(() => msg = '先填验证码');
      return;
    }
    setState(() {
      loggingIn = true;
      msg = '登录中…';
    });
    try {
      final r = await http.get(Uri.parse(
              '${widget.serverBase}/qq_phone_login?phone=$phone&code=$code'))
          .timeout(const Duration(seconds: 20));
      final j = jsonDecode(r.body) as Map<String, dynamic>;
      if (!mounted) return;
      if (j['ok'] == true) {
        setState(() { loggingIn = false; msg = '✅ 登录成功'; });
        await Future.delayed(const Duration(milliseconds: 800));
        if (mounted) Navigator.of(context).pop();
      } else {
        setState(() { loggingIn = false; msg = '${j['msg'] ?? '登录失败'}'; });
      }
    } catch (e) {
      if (mounted) setState(() { loggingIn = false; msg = '登录失败：$e'; });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AppDialogShell(
      icon: Icons.phone_iphone,
      title: 'QQ 音乐登录',
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: phoneCtrl,
            keyboardType: TextInputType.phone,
            decoration: const InputDecoration(
              labelText: '手机号',
              prefixText: '+86 ',
              border: OutlineInputBorder(),
              isDense: true,
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: codeCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: '短信验证码',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton(
                style: OutlinedButton.styleFrom(
                  shape: const StadiumBorder(),
                ),
                onPressed: sending ? null : _sendCode,
                child: Text(sending ? '…' : '发验证码'),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(msg,
              style: TextStyle(fontSize: 12, color: Colors.grey.shade600)),
        ],
      ),
      actions: [
        TextButton(
          style: TextButton.styleFrom(
            shape: const StadiumBorder(),
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
          ),
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            shape: const StadiumBorder(),
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
          ),
          onPressed: (loggingIn || !codeSent) ? null : _login,
          child: Text(loggingIn ? '登录中…' : '登录'),
        ),
      ],
    );
  }
}

/// 绑定选择弹层（v2.9.10）：先查 /cloud_status 显示两平台的绑定状态；
/// 已绑定的平台点击时二次确认（防重复登录覆盖）。
class _BindSheet extends StatefulWidget {
  final String serverBase;
  const _BindSheet({required this.serverBase});

  @override
  State<_BindSheet> createState() => _BindSheetState();
}

class _BindSheetState extends State<_BindSheet> {
  Map<String, bool>? status; // {netease: bool, qq: bool}

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await http
          .get(Uri.parse('${widget.serverBase}/cloud_status'))
          .timeout(const Duration(seconds: 8));
      final j = jsonDecode(r.body) as Map<String, dynamic>;
      if (mounted) {
        setState(() => status = {
              'netease': j['netease'] == true,
              'qq': j['qq'] == true,
            });
      }
    } catch (_) {
      if (mounted) setState(() => status = {});
    }
  }

  void _onTap(String platform) {
    final bound = status?[platform] == true;
    if (!bound) {
      Navigator.of(context).pop();
      if (platform == 'netease') {
        showDialog(
            context: context,
            builder: (ctx) =>
                _QrBindDialog(serverBase: widget.serverBase, platform: 'netease'));
      } else {
        showDialog(
            context: context,
            builder: (ctx) => _QqPhoneLoginDialog(serverBase: widget.serverBase));
      }
      return;
    }
    // 已绑定：二次确认，防重复登录覆盖
    final name = platform == 'netease' ? '网易云音乐' : 'QQ 音乐';
    showConfirmDialog(
      context,
      title: '$name已绑定',
      content: '当前账号已登录。重新登录会覆盖绑定（换账号用），要继续吗？',
      confirmText: '重新登录',
    ).then((go) {
      if (go == true && mounted) {
        Navigator.of(context).pop();
        if (platform == 'netease') {
          showDialog(
              context: context,
              builder: (ctx) =>
                  _QrBindDialog(serverBase: widget.serverBase, platform: 'netease'));
        } else {
          showDialog(
              context: context,
              builder: (ctx) =>
                  _QqPhoneLoginDialog(serverBase: widget.serverBase));
        }
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final neteaseBound = status?['netease'] == true;
    final qqBound = status?['qq'] == true;
    return SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Padding(
            padding: EdgeInsets.all(16),
            child: Text('绑定云账号', style: TextStyle(fontWeight: FontWeight.bold)),
          ),
          ListTile(
            leading: const Icon(Icons.cloud_outlined, color: Color(0xFFE53935)),
            title: const Text('网易云音乐'),
            subtitle: Text(
                status == null
                    ? '检查绑定状态…'
                    : neteaseBound
                        ? '✅ 已绑定（点此可换号重登）'
                        : '扫码登录（网易云 App 扫一扫）',
                style: TextStyle(
                    fontSize: 12,
                    color: neteaseBound ? const Color(0xFF26A69A) : null)),
            trailing: const Icon(Icons.chevron_right),
            onTap: status == null ? null : () => _onTap('netease'),
          ),
          ListTile(
            leading:
                const Icon(Icons.cloud_queue_outlined, color: Color(0xFF26A69A)),
            title: const Text('QQ 音乐'),
            subtitle: Text(
                status == null
                    ? '检查绑定状态…'
                    : qqBound
                        ? '✅ 已绑定（点此可换号重登）'
                        : '手机号 + 短信验证码登录',
                style: TextStyle(
                    fontSize: 12,
                    color: qqBound ? const Color(0xFF26A69A) : null)),
            trailing: const Icon(Icons.chevron_right),
            onTap: status == null ? null : () => _onTap('qq'),
          ),
          const SizedBox(height: 8),
        ],
      ),
    );
  }
}

/// 最近下载页（v2.9.34）：电脑 45332 /history 拉终态下载记录，
/// 显示完成/失败 + 失败原因（服务端 _download_via 透出 error）。
/// 与搜索下载页不同：这里看的是「历史」（含 90s GC 后的），跨会话可查。
class RecentDownloadsPage extends StatefulWidget {
  final String serverBase;
  const RecentDownloadsPage({super.key, required this.serverBase});

  @override
  State<RecentDownloadsPage> createState() => _RecentDownloadsPageState();
}

class _RecentDownloadsPageState extends State<RecentDownloadsPage> {
  List<Map<String, dynamic>>? items;
  String? err;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await http
          .get(Uri.parse('${widget.serverBase}/history'))
          .timeout(const Duration(seconds: 6));
      final j = json.decode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>;
      if (mounted) {
        setState(() => items = (j['history'] as List? ?? [])
            .map((e) => e as Map<String, dynamic>)
            .toList());
      }
    } catch (e) {
      if (mounted) setState(() => err = '拉取失败：$e（检查电脑 45332 服务）');
    }
  }

  String _ts(int? t) {
    if (t == null) return '';
    final d = DateTime.fromMillisecondsSinceEpoch(t * 1000);
    final now = DateTime.now();
    final diff = now.difference(d);
    if (diff.inMinutes < 1) return '刚刚';
    if (diff.inHours < 1) return '${diff.inMinutes} 分钟前';
    if (diff.inDays < 1) return '${diff.inHours} 小时前';
    return '${d.month}-${d.day} ${d.hour}:${d.minute.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('最近下载'),
        actions: [
          IconButton(icon: const Icon(Icons.refresh), onPressed: _load),
        ],
      ),
      body: items == null
          ? (err != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(err!,
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: Colors.red, fontSize: 13)),
                  ),
                )
              : const Center(child: CircularProgressIndicator()))
          : items!.isEmpty
              ? const Center(
                  child: Text('还没有下载记录',
                      style: TextStyle(color: Colors.grey)))
              : RefreshIndicator(
                  onRefresh: _load,
                  child: ListView.builder(
                    physics: const AlwaysScrollableScrollPhysics(),
                    itemCount: items!.length,
                    itemBuilder: (context, i) {
                      final it = items![i];
                      final ok = it['state'] == 'done';
                      final failed = it['state'] == 'failed';
                      return ListTile(
                        leading: Icon(
                          ok ? Icons.check_circle : Icons.error_outline,
                          color: ok ? Colors.green : Colors.redAccent,
                        ),
                        title: Text('${it['name'] ?? ''}',
                            maxLines: 1, overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 14)),
                        subtitle: Text(
                          failed
                              ? '失败：${it['error'] ?? '原因未记录'} · ${_ts(it['ts'] as int?)}'
                              : '${ok ? '已入库' : it['state']} · ${_ts(it['ts'] as int?)}',
                          maxLines: 2, overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 11,
                              color: failed
                                  ? Colors.red.shade400
                                  : Colors.grey.shade500),
                        ),
                      );
                    },
                  ),
                ),
    );
  }
}

/// 崩溃日志页（v2.9.50）：展示 files/crash_log.txt 内容——用户机无 adb，
/// 闪退堆栈直接在界面上看/复制/清空（用户 11-23 点单「日志你不能保存在
/// 界面上吗」）。
class CrashLogPage extends StatefulWidget {
  const CrashLogPage({super.key});

  @override
  State<CrashLogPage> createState() => _CrashLogPageState();
}

class _CrashLogPageState extends State<CrashLogPage> {
  String? _content;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<File> _logFile() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/crash_log.txt');
  }

  Future<void> _load() async {
    try {
      final f = await _logFile();
      if (await f.exists()) {
        _content = await f.readAsString();
      } else {
        _content = '';
      }
    } catch (_) {
      _content = '';
    }
    if (mounted) setState(() {});
  }

  Future<void> _clear() async {
    try {
      final f = await _logFile();
      if (await f.exists()) await f.writeAsString('', mode: FileMode.write);
    } catch (_) {}
    if (mounted) setState(() => _content = '');
  }

  @override
  Widget build(BuildContext context) {
    final content = _content;
    return Scaffold(
      appBar: AppBar(
        title: const Text('崩溃日志'),
        actions: [
          IconButton(
            icon: const Icon(Icons.delete_outline),
            tooltip: '清空',
            onPressed: content == null || content.isEmpty ? null : _clear,
          ),
        ],
      ),
      body: content == null
          ? const Center(child: CircularProgressIndicator())
          : content.isEmpty
              ? const Center(
                  child: Text('暂无崩溃记录',
                      style: TextStyle(color: Colors.grey)))
              : SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: SelectableText(
                    content,
                    style: const TextStyle(
                        fontSize: 12, fontFamily: 'monospace'),
                  ),
                ),
    );
  }
}
