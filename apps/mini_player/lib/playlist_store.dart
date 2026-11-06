import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// 歌单（本地，QQ 音乐式）：
/// - 每个歌单 = {id, name, songIds(有序), createdAtMs}
/// - 添加入口：歌曲列表行 / 播放详情页；支持从全部歌曲批量拉取
/// - 歌单内歌曲有序，可整单播放
class Playlist {
  final String id;
  final String name;
  final List<String> songIds; // ordered
  final int createdAtMs;

  Playlist({
    required this.id,
    required this.name,
    required this.songIds,
    required this.createdAtMs,
  });

  Map<String, dynamic> toJson() =>
      {'id': id, 'name': name, 'songIds': songIds, 'createdAtMs': createdAtMs};

  factory Playlist.fromJson(Map<String, dynamic> j) => Playlist(
        id: j['id'] as String,
        name: (j['name'] ?? '') as String,
        songIds: ((j['songIds'] ?? []) as List).cast<String>(),
        createdAtMs: (j['createdAtMs'] ?? 0) as int,
      );
}

class PlaylistStore {
  static const _key = 'playlists_json';

  static Future<List<Playlist>> all() async {
    final sp = await SharedPreferences.getInstance();
    final raw = sp.getString(_key);
    if (raw == null) return [];
    try {
      return (jsonDecode(raw) as List)
          .map((e) => Playlist.fromJson(e as Map<String, dynamic>))
          .toList();
    } catch (_) {
      return [];
    }
  }

  static Future<void> _save(List<Playlist> list) async {
    final sp = await SharedPreferences.getInstance();
    await sp.setString(
        _key, jsonEncode(list.map((p) => p.toJson()).toList()));
  }

  static Future<Playlist> create(String name) async {
    final list = await all();
    final p = Playlist(
      id: 'pl_${DateTime.now().millisecondsSinceEpoch}',
      name: name.trim(),
      songIds: [],
      createdAtMs: DateTime.now().millisecondsSinceEpoch,
    );
    list.add(p);
    await _save(list);
    return p;
  }

  static Future<void> rename(String id, String name) async {
    final list = await all();
    final i = list.indexWhere((p) => p.id == id);
    if (i == -1) return;
    list[i] = Playlist(
        id: list[i].id,
        name: name.trim(),
        songIds: list[i].songIds,
        createdAtMs: list[i].createdAtMs);
    await _save(list);
  }

  static Future<void> delete(String id) async {
    final list = await all()..removeWhere((p) => p.id == id);
    await _save(list);
  }

  /// 追加歌曲（已存在的不重复加，保持原有位置）。
  static Future<void> addSongs(String id, List<String> songIds) async {
    final list = await all();
    final i = list.indexWhere((p) => p.id == id);
    if (i == -1) return;
    final ids = list[i].songIds.toList();
    for (final sid in songIds) {
      if (!ids.contains(sid)) ids.add(sid);
    }
    list[i] = Playlist(
        id: list[i].id,
        name: list[i].name,
        songIds: ids,
        createdAtMs: list[i].createdAtMs);
    await _save(list);
  }

  /// 从歌单移除一首（不删歌本身）。
  static Future<void> removeSong(String id, String songId) async {
    final list = await all();
    final i = list.indexWhere((p) => p.id == id);
    if (i == -1) return;
    final ids = list[i].songIds.toList()..remove(songId);
    list[i] = Playlist(
        id: list[i].id,
        name: list[i].name,
        songIds: ids,
        createdAtMs: list[i].createdAtMs);
    await _save(list);
  }

  /// 歌单内重排（QQ 音乐式长按拖动）。
  static Future<void> reorderWithin(String id, int oldI, int newI) async {
    final list = await all();
    final i = list.indexWhere((p) => p.id == id);
    if (i == -1) return;
    final ids = list[i].songIds.toList();
    if (newI > oldI) newI -= 1;
    final s = ids.removeAt(oldI);
    ids.insert(newI, s);
    list[i] = Playlist(
        id: list[i].id,
        name: list[i].name,
        songIds: ids,
        createdAtMs: list[i].createdAtMs);
    await _save(list);
  }
}
