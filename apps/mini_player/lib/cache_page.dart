import 'package:flutter/material.dart';
import 'offline_store.dart';
import 'player_bar.dart' show PlayerBarHolder;
import 'player_bottom_bar.dart';
import 'subsonic.dart';
import 'toast.dart';

/// 缓存管理页：本地离线曲库占用、全量下载、清空。
/// 从「我的」页进入。
class CachePage extends StatefulWidget {
  final Subsonic client;
  final List<Song> songs; // 全量曲库（下载用）
  const CachePage({super.key, required this.client, required this.songs});

  @override
  State<CachePage> createState() => _CachePageState();
}

class _CachePageState extends State<CachePage> {
  bool busy = false;
  int done = 0, total = 0, failed = 0;
  String curTitle = '';

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    await OfflineStore.enforceLimit(); // 顺手执行一次上限淘汰
    if (mounted) setState(() {});
  }

  Future<void> _downloadAll() async {
    setState(() {
      busy = true;
      failed = 0;
    });
    // 确认弹窗：全量下载占空间
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('缓存全部歌曲到手机？'),
        content: Text('共 ${widget.songs.length} 首，约占 '
            '${OfflineStore.fmtBytes(widget.songs.length * 8 * 1024 * 1024)}。'
            '下载到应用文件目录，清理系统缓存不影响，卸载 App 才会删除。'),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('取消')),
          FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('开始下载')),
        ],
      ),
    );
    if (ok != true) {
      if (mounted) setState(() => busy = false);
      return;
    }
    failed = await OfflineStore.downloadAll(widget.songs, (d, t, title) {
      if (mounted) {
        setState(() {
          done = d;
          total = t;
          curTitle = title;
        });
      }
    });
    if (mounted) {
      setState(() => busy = false);
      showAppToast(context, failed == 0
          ? '全部歌曲已缓存到手机'
          : '完成，$failed 首下载失败（可稍后重试）');
    }
  }

  Future<void> _clearAll() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('清空本地缓存？'),
        content: const Text('删除手机上已下载的全部歌曲文件，离线播放将不可用（联网可重新缓存）。'),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('取消')),
          FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('清空', style: TextStyle(color: Colors.redAccent))),
        ],
      ),
    );
    if (ok == true) {
      await OfflineStore.clearAll();
      if (mounted) {
        showAppToast(context, '已清空');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('离线缓存管理')),
      bottomNavigationBar: PlayerBottomBar(
        onOpenPlayer: () => Navigator.of(context).push(
            MaterialPageRoute(builder: (_) => const PlayerBarHolder())),
      ),
      body: FutureBuilder<int>(
        future: OfflineStore.totalBytes(),
        builder: (context, snap) {
          final bytes = snap.data ?? 0;
          return ListView(
            children: [
              ListTile(
                leading: const Icon(Icons.download_for_offline,
                    color: Color(0xFF7C4DFF)),
                title: const Text('缓存全部歌曲到手机'),
                subtitle: const Text('整库下载，之后完全离线可播（清系统缓存不影响）',
                    style: TextStyle(fontSize: 12)),
                trailing: busy
                    ? const SizedBox(
                        width: 20, height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.chevron_right),
                onTap: busy ? null : _downloadAll,
              ),
              if (busy)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      LinearProgressIndicator(
                          value: total > 0 ? done / total : null),
                      const SizedBox(height: 6),
                      Text('$done / $total · $curTitle',
                          style: const TextStyle(fontSize: 12, color: Colors.grey)),
                    ],
                  ),
                ),
              const Divider(),
              ListTile(
                leading: const Icon(Icons.storage),
                title: Text('已占用 ${OfflineStore.fmtBytes(bytes)}'),
                subtitle: const Text('超出上限自动按最久未播淘汰',
                    style: TextStyle(fontSize: 12)),
                trailing: TextButton(
                  onPressed: _clearAll,
                  child: const Text('清空',
                      style: TextStyle(color: Colors.redAccent)),
                ),
              ),
              const Padding(
                padding: EdgeInsets.all(16),
                child: Text(
                  '说明：缓存保存在应用文件目录，系统「清理缓存」和手机管家一键清理'
                  '都不会删除；仅卸载 App 会丢失。离线播放优先使用本地文件。',
                  style: TextStyle(fontSize: 12, color: Colors.grey),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
