import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

/// 离线删除待同步队列（v2.9.47）：曲库页删除时若服务器不可达，不再回滚
/// （用户点单「删除不能直接删除连接的时候同步吗」）——记进 SP 队列，UI
/// 立即生效；下次连上服务器（RootPage 任何 ping 成功点）自动补发
/// /song_trash。补发成功即清队列；补发失败保留等下次。
///
/// SP 结构：delete_queue_json = [{'id':..., 'title':...}, ...]
class DeleteQueue {
  static const _key = 'delete_queue_json';

  static Future<List<Map<String, String>>> _read() async {
    try {
      final sp = await SharedPreferences.getInstance();
      final raw = sp.getString(_key);
      if (raw == null) return [];
      final arr = jsonDecode(raw) as List;
      return arr
          .whereType<Map<String, dynamic>>()
          .map((e) => {
                'id': '${e['id'] ?? ''}',
                'title': '${e['title'] ?? ''}',
              })
          .where((e) => e['id']!.isNotEmpty)
          .toList();
    } catch (_) {
      return [];
    }
  }

  static Future<void> _write(List<Map<String, String>> q) async {
    final sp = await SharedPreferences.getInstance();
    if (q.isEmpty) {
      await sp.remove(_key);
    } else {
      await sp.setString(_key, jsonEncode(q));
    }
  }

  /// 队列是否非空（「我的」页小红点提示用）。
  static Future<bool> get hasPending async => (await _read()).isNotEmpty;

  /// 暂存一次离线删除。
  static Future<void> enqueue(String id, String title) async {
    final q = await _read();
    if (!q.any((e) => e['id'] == id)) q.add({'id': id, 'title': title});
    await _write(q);
  }

  /// 服务器可达后补发全部待删（逐首 /song_trash，成功的出队）。
  /// 返回补发成功数；失败保留在队列里等下次连接。
  static Future<int> flush(String serverBase) async {
    final q = await _read();
    if (q.isEmpty) return 0;
    int ok = 0;
    for (final item in List.of(q)) {
      try {
        final r = await http
            .post(Uri.parse('$serverBase/song_trash'),
                headers: {'Content-Type': 'application/json'},
                body: jsonEncode({'id': item['id']}))
            .timeout(const Duration(seconds: 10));
        if (r.statusCode == 200) {
          q.remove(item);
          ok++;
        }
      } catch (_) {
        break; // 网络又断了：剩余下次再补
      }
    }
    await _write(q);
    return ok;
  }
}
