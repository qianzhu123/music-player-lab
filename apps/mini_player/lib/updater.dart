import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:open_filex/open_filex.dart';
import 'package:path_provider/path_provider.dart';
import 'dialog_theme.dart';
import 'gen/version.g.dart' show kGenVersionCode, kGenVersionName;
import 'toast.dart';

/// Self-hosted update check.
///
/// Server side is a single static file: {updateUrlBase}/version.json
/// {
///   "versionCode": 3,            // int, must exceed the installed one
///   "versionName": "1.1.0",
///   "apk": "mini-player-v1.1.apk", // file name under the same base URL
///   "notes": "修复了..."
/// }
class UpdateInfo {
  final int versionCode;
  final String versionName;
  final String apkUrl;
  final String notes;
  UpdateInfo(this.versionCode, this.versionName, this.apkUrl, this.notes);
}

/// Baked-in versionCode/versionName — GENERATED at build time from
/// pubspec.yaml `version: X.Y.Z+N` by lib/gen/version.g.dart (build runner
/// pre-script; see tool/gen_version.dart). Never edit by hand: this was the
/// v2.9.39 "app shows 2.9.38 while system says 2.9.39" root cause.
const int kAppVersionCode = kGenVersionCode;
const String kAppVersionName = kGenVersionName;

/// Returns [UpdateInfo] when the server hosts a newer version, else null.
/// updateUrlBase is derived from the Navidrome server address: same host,
/// port 45330 (the tiny updater file server).
Future<UpdateInfo?> checkForUpdate(String navidromeServer) async {
  try {
    final u = Uri.parse(navidromeServer);
    final base = '${u.scheme}://${u.host}:45330';
    final r = await http
        .get(Uri.parse('$base/version.json'))
        .timeout(const Duration(seconds: 5));
    print('[updater] http ${r.statusCode}: ${r.body.substring(0, r.body.length.clamp(0, 120))}');
    if (r.statusCode != 200) return null;
    final j = json.decode(r.body);
    final remote = j['versionCode'] as int?;
    if (remote == null) return null;
    final local = kAppVersionCode;
    print('[updater] remote=$remote local=$local');
    if (remote <= local) return null;
    return UpdateInfo(
      remote,
      j['versionName'] as String? ?? '?',
      '$base/${j['apk'] as String}',
      j['notes'] as String? ?? '',
    );
  } catch (_) {
    return null; // updater must never block app usage
  }
}

/// Downloads the APK to a temp dir, returns the file path.
Future<String> downloadApk(String url, void Function(int, int) onProgress) async {
  final dir = await getTemporaryDirectory();
  final dest = File('${dir.path}/${Uri.parse(url).pathSegments.last}');
  final client = http.Client();
  try {
    final req = http.Request('GET', Uri.parse(url));
    final resp = await client.send(req).timeout(const Duration(seconds: 30));
    final total = resp.contentLength ?? 0;
    final sink = dest.openWrite();
    var got = 0;
    await for (final chunk in resp.stream) {
      got += chunk.length;
      sink.add(chunk);
      onProgress(got, total);
    }
    await sink.close();
    return dest.path;
  } finally {
    client.close();
  }
}

/// 手动「检查更新」入口（v2.9.24，「我的」页版本行点击触发）。
/// busy 回调驱动按钮转圈；有新版弹 [UpdateDialog]，已是最新用
/// [onUpToDate] 回调（v2.9.58：由调用方在版本行内联展示，不再弹
/// 底部胶囊——用户点单「已最新版本的胶囊弹窗多余」）。
Future<void> manualCheckUpdate(
  BuildContext context,
  String navidromeServer, {
  void Function(bool)? setBusy,
  void Function(String)? onUpToDate,
}) async {
  setBusy?.call(true);
  final info = await checkForUpdate(navidromeServer);
  setBusy?.call(false);
  if (!context.mounted) return;
  if (info == null) {
    if (onUpToDate != null) {
      onUpToDate('已是最新版本');
    } else {
      showAppToast(context, '已是最新版本');
    }
    return;
  }
  if (!context.mounted) return;
  showDialog(
    context: context,
    barrierDismissible: false,
    builder: (_) => UpdateDialog(info: info),
  );
}

/// 「发现新版本」弹窗：下载（带进度）→ 拉起系统安装器。
/// （v2.9.24 自 main.dart 下沉至此：mine_page 与 main 共用，避免循环 import。）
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
    final cs = Theme.of(context).colorScheme;
    return AppDialogShell(
      icon: Icons.system_update_alt,
      title: '发现新版本 ${widget.info.versionName}',
      actions: dialogActions(
        context,
        cancelText: '下次再说',
        confirmText: '立即更新',
        confirmEnabled: progress == null,
        onCancel: () => Navigator.of(context).pop(),
        onConfirm: _install,
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (widget.info.notes.isNotEmpty)
            Text(widget.info.notes,
                style: TextStyle(fontSize: 14, height: 1.5, color: cs.onSurfaceVariant)),
          if (progress != null) ...[
            const SizedBox(height: 14),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: progress,
                minHeight: 5,
                backgroundColor: cs.primary.withValues(alpha: 0.12),
              ),
            ),
            const SizedBox(height: 6),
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
      contentPadding: const EdgeInsets.fromLTRB(24, 12, 24, 8),
    );
  }
}
