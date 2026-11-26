import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

/// 播放统计：本地权威 + 连接时多设备合并（v2.9.6）。
///
/// 模型：每台设备本地记「流水」（每首歌次数/秒数、最近播放），换机/重装也不怕——
/// 连接服务器时把「其他设备的快照」合并进本地（纯加法），再把自己的快照推上去。
/// 服务器只存各设备上次推的快照（覆盖=幂等），不做总和账本。
///
/// SharedPreferences 键：
///   ps_device_id      本机设备 ID（首次生成随机串，之后不变）
///   ps_plays          {songId: n}
///   ps_seconds        {songId: n}   每首歌累计收听秒数
///   ps_total_plays    总播放次数
///   ps_total_seconds  总收听秒数
///   ps_recent         [{id,title,artist,ts}] 本地最近播放（新→旧，≤50）
///   ps_synced_at      上次成功同步时间戳
class PlayStats {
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
    final sp = await SharedPreferences.getInstance();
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
    final plays = await _mapOf('ps_plays');
    plays[songId] = (plays[songId] ?? 0) + 1;
    await sp.setString('ps_plays', jsonEncode(plays));
    await _setInt('ps_total_plays', await _int('ps_total_plays') + 1);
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
      String songId, String title, String artist) async {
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

  static Future<Map<String, int>> allPlays() => _mapOf('ps_plays');
  static Future<int> totalPlays() => _int('ps_total_plays');
  static Future<int> totalSeconds() => _int('ps_total_seconds');
  static Future<List<Map<String, dynamic>>> recent() => _recentList();

  // ---- 同步（连接成功后调一次；失败静默，下次连接再试）----------------------

  /// 拉其他设备快照合并进本地，再推本机快照。返回合并进的播放次数总数（0=无增量）。
  static Future<int> syncFromServer(String serverBase) async {
    final dev = await deviceId();
    final base = serverBase.replaceAll(RegExp(r'/+$'), '');
    try {
      // 1. 拉合并视图（不含本机快照）
      final r1 = await http
          .get(Uri.parse('$base/stats?dev=${Uri.encodeComponent(dev)}'))
          .timeout(const Duration(seconds: 6));
      if (r1.statusCode != 200) return 0;
      final merged =
          (jsonDecode(r1.body) as Map<String, dynamic>)['merged'] as Map?;
      if (merged == null) return 0;

      // 2. 合并进本地：对方流水直接加到本机账本
      final sp = await SharedPreferences.getInstance();
      final myPlays = await _mapOf('ps_plays');
      final mySecs = await _mapOf('ps_seconds');
      int gained = 0;
      // v2.9.63 归并口径修复：改用「取全设备最大值」而不是「加增量」。
      // 旧加法口径在多设备下互相回声放大：A 合并 B 的次数推快照，B 又把
      // （已含 B 自己次数的）A 快照并回来——同一首播放被反复累加，
      // 每次重连都弹「合并 N 条」。max 口径下单调收敛，重连不再有增量。
      for (final e in ((merged['plays'] as Map?) ?? {}).entries) {
        final v = int.tryParse('${e.value}') ?? 0;
        if (v <= 0) continue;
        final sid = '${e.key}';
        final cur = myPlays[sid] ?? 0;
        if (v > cur) {
          gained += v - cur;
          myPlays[sid] = v;
        }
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
      if (gained > 0) {
        await sp.setString('ps_plays', jsonEncode(myPlays));
        await _setInt('ps_total_plays', await _int('ps_total_plays') + gained);
      }
      if (gainedSecs > 0) {
        await sp.setString('ps_seconds', jsonEncode(mySecs));
        await _setInt(
            'ps_total_seconds', await _int('ps_total_seconds') + gainedSecs);
      }
      // 最近播放：按 ts 新→旧并集（本机条目优先保留自己的 ts）
      final myRecent = await _recentList();
      final byId = {for (final e in myRecent) '${e['id']}': e};
      for (final e in ((merged['recent'] as List?) ?? [])
          .whereType<Map<String, dynamic>>()) {
        final old = byId['${e['id']}'];
        if (old == null ||
            (int.tryParse('${e['ts']}') ?? 0) >
                (int.tryParse('${old['ts']}') ?? 0)) {
          byId['${e['id']}'] = e;
        }
      }
      final recent = byId.values.toList()
        ..sort((a, b) => (int.tryParse('${b['ts']}') ?? 0)
            .compareTo(int.tryParse('${a['ts']}') ?? 0));
      if (recent.length > 50) recent.removeRange(50, recent.length);
      await sp.setString('ps_recent', jsonEncode(recent));

      // 3. 推本机快照（覆盖，幂等）
      await http
          .post(Uri.parse('$base/stats'),
              headers: {'Content-Type': 'application/json'},
              body: jsonEncode({
                'dev': dev,
                'snapshot': {
                  'plays': myPlays,
                  'seconds': mySecs,
                  'total_plays': await _int('ps_total_plays'),
                  'total_seconds': await _int('ps_total_seconds'),
                  'recent': recent,
                },
              }))
          .timeout(const Duration(seconds: 6));
      await sp.setInt(
          'ps_synced_at', DateTime.now().millisecondsSinceEpoch);
      return gained;
    } catch (_) {
      return 0; // 同步失败不打扰：本地数据照常，下次连接再合
    }
  }
}
