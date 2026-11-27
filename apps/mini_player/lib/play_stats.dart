import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

/// Local playback statistics with per-song maximums when merging snapshots.
class PlayStats {
  // The older counters were inflated by repeated cross-device merges.
  static const _playCountEpoch = '2.9.68';
  static const _playsKey = 'ps_plays_$_playCountEpoch';
  static const _totalPlaysKey = 'ps_total_plays_$_playCountEpoch';

  /// 本机设备 ID（无则生成一个）。
  static Future<String> deviceId() async {
    final sp = await SharedPreferences.getInstance();
    var id = sp.getString('ps_device_id');
    if (id == null || id.isEmpty) {
      final rnd = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
      id = 'dev_$rnd';
      await sp.setString('ps_device_id', id);
    }
    return id;
  }

  static Future<Map<String, int>> _mapOf(String key) async {
    return _decodeMap(await SharedPreferences.getInstance(), key);
  }

  static Map<String, int> _decodeMap(SharedPreferences sp, String key) {
    final raw = sp.getString(key);
    if (raw == null) return {};
    return (jsonDecode(raw) as Map<String, dynamic>).cast<String, int>();
  }

  static Future<int> _int(String key) async {
    final sp = await SharedPreferences.getInstance();
    return sp.getInt(key) ?? 0;
  }

  static Future<void> _setInt(String key, int v) async {
    final sp = await SharedPreferences.getInstance();
    await sp.setInt(key, v);
  }

  static Future<List<Map<String, dynamic>>> _recentList() async {
    final sp = await SharedPreferences.getInstance();
    final raw = sp.getString('ps_recent');
    if (raw == null) return [];
    return (jsonDecode(raw) as List).whereType<Map<String, dynamic>>().toList();
  }

  // ---- 记账入口（AudioHandler 调）------------------------------------------

  /// 听满 80% 计一次播放。
  static Future<void> addPlay(String songId) async {
    final sp = await SharedPreferences.getInstance();
    final plays = _decodeMap(sp, _playsKey);
    plays[songId] = (plays[songId] ?? 0) + 1;
    await Future.wait([
      sp.setString(_playsKey, jsonEncode(plays)),
      sp.setInt(_totalPlaysKey, (sp.getInt(_totalPlaysKey) ?? 0) + 1),
    ]);
  }

  /// 听时长心跳（每秒 +1；AudioHandler 的计时器保证只在播放中调用）。
  static Future<void> addSeconds(String songId, int secs) async {
    final sp = await SharedPreferences.getInstance();
    final m = await _mapOf('ps_seconds');
    m[songId] = (m[songId] ?? 0) + secs;
    await sp.setString('ps_seconds', jsonEncode(m));
    await _setInt('ps_total_seconds', await _int('ps_total_seconds') + secs);
  }

  /// 记录一次「正在播放」到最近播放列表（切歌即记，不等 80%）。
  static Future<void> touchRecent(
    String songId,
    String title,
    String artist,
  ) async {
    final sp = await SharedPreferences.getInstance();
    final list = await _recentList();
    list.removeWhere((e) => e['id'] == songId); // 同一首取最新时间戳
    list.insert(0, {
      'id': songId,
      'title': title,
      'artist': artist,
      'ts': DateTime.now().millisecondsSinceEpoch,
    });
    if (list.length > 50) list.removeRange(50, list.length);
    await sp.setString('ps_recent', jsonEncode(list));
  }

  // ---- 读取（UI 用）--------------------------------------------------------

  static Future<Map<String, int>> allPlays() => _mapOf(_playsKey);
  static Future<int> totalPlays() => _int(_totalPlaysKey);
  static Future<int> totalSeconds() => _int('ps_total_seconds');
  static Future<List<Map<String, dynamic>>> recent() => _recentList();

  // ---- 同步（连接成功后调一次；失败静默，下次连接再试）----------------------

  /// 拉其他设备快照合并进本地，再推本机快照。返回合并进的播放次数总数（0=无增量）。
  static Future<int> syncFromServer(String serverBase) async {
    final dev = await deviceId();
    final base = serverBase.replaceAll(RegExp(r'/+$'), '');
    try {
      final r1 = await http
          .get(
            Uri.parse('$base/stats').replace(
              queryParameters: {
                'dev': dev,
                'play_count_epoch': _playCountEpoch,
              },
            ),
          )
          .timeout(const Duration(seconds: 6));
      if (r1.statusCode != 200) return 0;
      final merged =
          (jsonDecode(r1.body) as Map<String, dynamic>)['merged'] as Map?;
      if (merged == null) return 0;

      final sp = await SharedPreferences.getInstance();
      final myPlays = _decodeMap(sp, _playsKey);
      final mySecs = _decodeMap(sp, 'ps_seconds');
      int gained = 0;
      if (merged['play_count_epoch'] == _playCountEpoch) {
        for (final e in ((merged['plays'] as Map?) ?? {}).entries) {
          final v = int.tryParse('${e.value}') ?? 0;
          final sid = '${e.key}';
          final cur = myPlays[sid] ?? 0;
          if (v > cur) {
            gained += v - cur;
            myPlays[sid] = v;
          }
        }
      }
      if (gained > 0) {
        await Future.wait([
          sp.setString(_playsKey, jsonEncode(myPlays)),
          sp.setInt(_totalPlaysKey, (sp.getInt(_totalPlaysKey) ?? 0) + gained),
        ]);
      }
      int gainedSecs = 0;
      for (final e in ((merged['seconds'] as Map?) ?? {}).entries) {
        final v = int.tryParse('${e.value}') ?? 0;
        if (v <= 0) continue;
        final sid = '${e.key}';
        final cur = mySecs[sid] ?? 0;
        if (v > cur) {
          gainedSecs += v - cur;
          mySecs[sid] = v;
        }
      }
      if (gainedSecs > 0) {
        await sp.setString('ps_seconds', jsonEncode(mySecs));
        await _setInt(
          'ps_total_seconds',
          await _int('ps_total_seconds') + gainedSecs,
        );
      }
      // 最近播放：按 ts 新→旧并集（本机条目优先保留自己的 ts）
      final myRecent = await _recentList();
      final byId = {for (final e in myRecent) '${e['id']}': e};
      for (final e
          in ((merged['recent'] as List?) ?? [])
              .whereType<Map<String, dynamic>>()) {
        final old = byId['${e['id']}'];
        if (old == null ||
            (int.tryParse('${e['ts']}') ?? 0) >
                (int.tryParse('${old['ts']}') ?? 0)) {
          byId['${e['id']}'] = e;
        }
      }
      final recent = byId.values.toList()
        ..sort(
          (a, b) => (int.tryParse('${b['ts']}') ?? 0).compareTo(
            int.tryParse('${a['ts']}') ?? 0,
          ),
        );
      if (recent.length > 50) recent.removeRange(50, recent.length);
      await sp.setString('ps_recent', jsonEncode(recent));

      // 3. 推本机快照（覆盖，幂等）
      await http
          .post(
            Uri.parse('$base/stats'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'dev': dev,
              'snapshot': {
                'play_count_epoch': _playCountEpoch,
                'plays': _decodeMap(sp, _playsKey),
                'seconds': mySecs,
                'total_plays': sp.getInt(_totalPlaysKey) ?? 0,
                'total_seconds': await _int('ps_total_seconds'),
                'recent': recent,
              },
            }),
          )
          .timeout(const Duration(seconds: 6));
      await sp.setInt('ps_synced_at', DateTime.now().millisecondsSinceEpoch);
      return gained;
    } catch (_) {
      return 0; // 同步失败不打扰：本地数据照常，下次连接再合
    }
  }
}
