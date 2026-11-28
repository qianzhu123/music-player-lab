import 'package:shared_preferences/shared_preferences.dart';

/// 置顶歌曲（v2.9.15）：SharedPreferences 有序 id 列表。
/// 置顶的固定在本地曲库最上方（按置顶先后排），不随新歌入库/拖动改变。
/// 仅本地曲库生效。
class PinnedStore {
  static const _key = 'pinned_song_ids';

  static Future<List<String>> all() async {
    final sp = await SharedPreferences.getInstance();
    return sp.getStringList(_key) ?? [];
  }

  static Future<void> _save(List<String> ids) async {
    final sp = await SharedPreferences.getInstance();
    await sp.setStringList(_key, ids);
  }

  static Future<bool> isPinned(String songId) async =>
      (await all()).contains(songId);

  /// 置顶（追加到置顶区末尾）。
  static Future<void> pin(String songId) async {
    final ids = await all();
    if (!ids.contains(songId)) {
      ids.add(songId);
      await _save(ids);
    }
  }

  /// 取消置顶。
  static Future<void> unpin(String songId) async {
    final ids = await all()..remove(songId);
    await _save(ids);
  }

  /// 切换置顶状态，返回切换后是否置顶。
  static Future<bool> toggle(String songId) async {
    final ids = await all();
    if (ids.contains(songId)) {
      await unpin(songId);
      return false;
    }
    await pin(songId);
    return true;
  }

  /// 对歌曲列表应用置顶排序：置顶的按置顶顺序在最上，其余保序在后。
  static List<T> applyOrder<T>(
    List<T> songs,
    String Function(T) idOf,
    List<String> pinned,
  ) {
    if (pinned.isEmpty) return songs;
    final pinnedSongs = <String, List<T>>{
      for (final id in pinned) id: <T>[],
    };
    final remaining = <T>[];
    for (final song in songs) {
      (pinnedSongs[idOf(song)] ?? remaining).add(song);
    }
    return [...pinnedSongs.values.expand((group) => group), ...remaining];
  }
}
