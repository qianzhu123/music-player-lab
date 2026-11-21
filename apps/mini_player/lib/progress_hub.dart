import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

/// 全局进度中心（v2.9.26）：下载（45332 /status）+ 缓存（cache_page 上报）
/// 统一在一个单例里轮询。v2.9.41 起顶部横幅退役，下载任务由本地曲库页
/// 读 [dlJobs] 直接以歌曲行的形式展示（右侧下载状态，点击提示下载中）。
class ProgressHub extends ChangeNotifier {
  ProgressHub._();
  static final ProgressHub instance = ProgressHub._();

  // ---- 下载任务（服务端 /status 轮询）----
  int dlDone = 0;
  int? dlTotal; // 字节（null=服务端没给总长，转圈）
  String dlTitle = '';
  bool dlActive = false;

  /// 全部下载中任务（v2.9.41）：本地曲库拼占位行用。
  /// 每项 {key, name, dl, total?}；name = "标题 - 歌手"。
  List<Map<String, dynamic>> dlJobs = [];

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
      dlJobs = [];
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
      // v2.9.41：全部 downloading 任务都留着（曲库页拼占位行），
      // dlTitle/dlDone/dlTotal 仍取第一个（兼容旧展示路径）
      final downloading = list
          .where((item) => '${item['state']}' == 'downloading')
          .map((item) => {
                'key': '${item['key'] ?? ''}',
                'name': '${item['name'] ?? item['key'] ?? ''}',
                'dl': (item['dl'] as num?)?.toInt() ?? 0,
                if (item['total'] != null) 'total': (item['total'] as num).toInt(),
              })
          .toList();
      String title = '';
      int done = 0;
      int? total;
      var active = false;
      if (downloading.isNotEmpty) {
        active = true;
        title = downloading.first['name'] as String;
        done = downloading.first['dl'] as int;
        total = downloading.first['total'] as int?;
      }
      final jobsChanged = _jobsSig(downloading) != _jobsSig(dlJobs);
      if (active != dlActive ||
          done != dlDone ||
          total != dlTotal ||
          title != dlTitle ||
          jobsChanged) {
        dlActive = active;
        dlDone = done;
        dlTotal = total;
        dlTitle = title;
        dlJobs = downloading;
        notifyListeners();
      }
    } catch (_) {}
  }

  static String _jobsSig(List<Map<String, dynamic>> jobs) =>
      jobs.map((j) => '${j['key']}:${j['dl']}:${j['total']}').join('|');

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

/// 下载中字节数展示（曲库占位行副标题用）。
String fmtDlBytes(int b) => _fmtBytes(b);
