import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

/// 全局进度中心（v2.9.26）：下载（45332 /status）+ 缓存（cache_page 上报）
/// 统一在一个单例里，RootPage 顶部挂 [ProgressBanner]，任意页面都能看到进度。
class ProgressHub extends ChangeNotifier {
  ProgressHub._();
  static final ProgressHub instance = ProgressHub._();

  // ---- 下载任务（服务端 /status 轮询）----
  int dlDone = 0;
  int? dlTotal; // 字节（null=服务端没给总长，转圈）
  String dlTitle = '';
  bool dlActive = false;

  // ---- 缓存任务（cache_page 上报）----
  int cacheDone = 0;
  int cacheTotal = 0;
  String cacheTitle = '';
  bool cacheActive = false;

  Timer? _poll;
  String? _base;

  /// RootPage 连接成功后调用；断开/未连接不轮询。
  void startPolling(String serverBase) {
    if (_base == serverBase && _poll != null) return;
    _base = serverBase;
    _poll?.cancel();
    _pollStatus();
    _poll = Timer.periodic(const Duration(seconds: 3), (_) => _pollStatus());
  }

  void stopPolling() {
    _poll?.cancel();
    _poll = null;
    _base = null;
    if (dlActive) {
      dlActive = false;
      notifyListeners();
    }
  }

  Future<void> _pollStatus() async {
    final base = _base;
    if (base == null) return;
    try {
      final r = await http
          .get(Uri.parse('$base/status'))
          .timeout(const Duration(seconds: 4));
      final j = json.decode(r.body) as Map<String, dynamic>;
      final list = (j['jobs'] as List? ?? []);
      // 取第一个 downloading 的任务展示（串行下载，同时只有一个）
      String title = '';
      int done = 0;
      int? total;
      var active = false;
      for (final item in list) {
        if ('${item['state']}' == 'downloading') {
          active = true;
          title = '${item['name'] ?? item['key'] ?? ''}';
          done = (item['dl'] as num?)?.toInt() ?? 0;
          total = (item['total'] as num?)?.toInt();
          break;
        }
      }
      if (active != dlActive || done != dlDone || total != dlTotal || title != dlTitle) {
        dlActive = active;
        dlDone = done;
        dlTotal = total;
        dlTitle = title;
        notifyListeners();
      }
    } catch (_) {}
  }

  /// cache_page 批量/单个缓存时上报；结束后调 endCache()。
  void setCache({required int done, required int total, required String title}) {
    cacheActive = true;
    cacheDone = done;
    cacheTotal = total;
    cacheTitle = title;
    notifyListeners();
  }

  void endCache() {
    if (!cacheActive) return;
    cacheActive = false;
    notifyListeners();
  }
}

String _fmtBytes(int b) {
  if (b >= 1024 * 1024) return '${(b / 1024 / 1024).toStringAsFixed(1)}MB';
  if (b >= 1024) return '${(b / 1024).toStringAsFixed(0)}KB';
  return '${b}B';
}

/// 顶部全局进度横幅：下载中/缓存中任一活动就显示，都空闲自动消失。
class ProgressBanner extends StatelessWidget {
  const ProgressBanner({super.key});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: ProgressHub.instance,
      builder: (context, _) {
        final h = ProgressHub.instance;
        if (!h.dlActive && !h.cacheActive) return const SizedBox.shrink();
        final String text;
        final double? value;
        if (h.dlActive) {
          text = '下载中 · ${h.dlTitle}${h.dlTotal != null ? ' ${_fmtBytes(h.dlDone)}/${_fmtBytes(h.dlTotal!)}' : ''}';
          value = (h.dlTotal != null && h.dlTotal! > 0) ? h.dlDone / h.dlTotal! : null;
        } else {
          text = '缓存中 ${h.cacheDone}/${h.cacheTotal} · ${h.cacheTitle}';
          value = h.cacheTotal > 0 ? h.cacheDone / h.cacheTotal : null;
        }
        return Material(
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
          child: SafeArea(
            bottom: false,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 6, 16, 2),
                  child: Row(
                    children: [
                      const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(text,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 12)),
                      ),
                    ],
                  ),
                ),
                LinearProgressIndicator(value: value, minHeight: 2),
              ],
            ),
          ),
        );
      },
    );
  }
}
