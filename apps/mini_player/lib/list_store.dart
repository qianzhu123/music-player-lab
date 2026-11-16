import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// Local trash for songs removed from the home list.
///
/// Stored in SharedPreferences as JSON (song count is ~100s, fine).
/// Items auto-expire 30 days after deletion; restore puts them back in
/// the home list; purge deletes permanently (just forgets the entry —
/// the actual audio file stays on the server).
class TrashItem {
  final String id, title, artist, album;
  final String? coverId;
  final int? duration;
  final int deletedAtMs; // epoch ms
  final int order; // position the song had in the list

  TrashItem({
    required this.id,
    required this.title,
    required this.artist,
    required this.album,
    this.coverId,
    this.duration,
    required this.deletedAtMs,
    required this.order,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'artist': artist,
        'album': album,
        'coverId': coverId,
        'duration': duration,
        'deletedAtMs': deletedAtMs,
        'order': order,
      };

  factory TrashItem.fromJson(Map<String, dynamic> j) => TrashItem(
        id: j['id'] as String,
        title: (j['title'] ?? '') as String,
        artist: (j['artist'] ?? '') as String,
        album: (j['album'] ?? '') as String,
        coverId: j['coverId'] as String?,
        duration: j['duration'] as int?,
        deletedAtMs: (j['deletedAtMs'] ?? 0) as int,
        order: (j['order'] ?? 0) as int,
      );

  bool get expired =>
      DateTime.now().millisecondsSinceEpoch - deletedAtMs >
      30 * 24 * 3600 * 1000;
}

/// Home list ordering. Custom order is a list of song ids; songs not in
/// it (newly added on the server) append at the end.
class ListStore {
  static const _orderKey = 'home_song_order';
  static const _trashKey = 'home_song_trash';
  static const _hiddenKey = 'home_song_hidden'; // trash ids (redundant w/ trash, kept for fast filter)

  /// Drop expired trash entries. Call on app start.
  static Future<int> purgeExpired() async {
    final sp = await SharedPreferences.getInstance();
    final items = _trash(sp);
    final keep = items.where((t) => !t.expired).toList();
    if (keep.length != items.length) {
      await sp.setString(_trashKey, jsonEncode(keep.map((t) => t.toJson()).toList()));
      await _syncHidden(sp, keep);
    }
    return items.length - keep.length;
  }

  /// Days left before a trash item auto-purges.
  static int daysLeft(TrashItem t) {
    final elapsed = DateTime.now().millisecondsSinceEpoch - t.deletedAtMs;
    final left = 30 - (elapsed / (24 * 3600 * 1000)).floor();
    return left < 0 ? 0 : left;
  }

  static Future<void> moveToTrash(
      List<TrashItem> items, List<String> allIdsInOrder) async {
    final sp = await SharedPreferences.getInstance();
    // 同 id 去重：重复删除会追加新记录把 deletedAtMs 刷新，
    // 回收站倒序展示后永远显示「刚删 1 天」——保留最早删除时间
    final trash = _trash(sp)
      ..removeWhere((t) => items.any((n) => n.id == t.id))
      ..addAll(items);
    await sp.setString(_trashKey, jsonEncode(trash.map((t) => t.toJson()).toList()));
    await sp.setString(_orderKey, jsonEncode(allIdsInOrder));
    await _syncHidden(sp, trash);
  }

  static Future<List<String>> customOrder() async {
    final sp = await SharedPreferences.getInstance();
    final raw = sp.getString(_orderKey);
    if (raw == null) return [];
    return (jsonDecode(raw) as List).cast<String>();
  }

  static Future<void> saveOrder(List<String> idsInOrder) async {
    final sp = await SharedPreferences.getInstance();
    await sp.setString(_orderKey, jsonEncode(idsInOrder));
  }

  static Future<List<TrashItem>> trash() async =>
      _trash(await SharedPreferences.getInstance());

  static Future<void> restoreFromTrash(String id) async {
    final sp = await SharedPreferences.getInstance();
    final trash = _trash(sp)..removeWhere((t) => t.id == id);
    await sp.setString(_trashKey, jsonEncode(trash.map((t) => t.toJson()).toList()));
    await _syncHidden(sp, trash);
  }

  static Future<void> purgeForever(String id) async {
    final sp = await SharedPreferences.getInstance();
    final trash = _trash(sp)..removeWhere((t) => t.id == id);
    await sp.setString(_trashKey, jsonEncode(trash.map((t) => t.toJson()).toList()));
    await _syncHidden(sp, trash);
  }

  static Future<Set<String>> hiddenIds() async {
    final sp = await SharedPreferences.getInstance();
    return (sp.getStringList(_hiddenKey) ?? []).toSet();
  }

  static List<TrashItem> _trash(SharedPreferences sp) {
    final raw = sp.getString(_trashKey);
    if (raw == null) return [];
    try {
      final all = (jsonDecode(raw) as List)
          .map((e) => TrashItem.fromJson(e as Map<String, dynamic>))
          .toList();
      // 读路径归一：同 id 只留最早删除时间（修复重复条目把
      // 「X 天后自动清除」永远顶在 29 天的问题，存量数据即时生效）
      final byId = <String, TrashItem>{};
      for (final t in all) {
        final old = byId[t.id];
        if (old == null || t.deletedAtMs < old.deletedAtMs) byId[t.id] = t;
      }
      return byId.values.toList();
    } catch (_) {
      return [];
    }
  }

  static Future<void> _syncHidden(SharedPreferences sp, List<TrashItem> trash) async {
    await sp.setStringList(_hiddenKey, trash.map((t) => t.id).toList());
  }
}
