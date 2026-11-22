import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'subsonic.dart';

/// 离线曲库：整库 mp3 下载到应用【文件目录】(files dir)。
/// 与 LockCachingAudioSource 的 cache dir 不同：系统「清理缓存」/
/// 管家一键清理不会动 files 目录，只有卸载 app 才会丢——
/// 这保证清理缓存后离线仍能播放。
/// 无索引文件：LRU 顺序直接用文件 mtime（播放时 touch 更新），零状态。
class OfflineStore {
  static Directory? _dir;

  /// 缓存上限（SharedPreferences key，默认 3GB），超出按最久未播淘汰。
  static const maxBytesKey = 'offline_max_bytes';
  static const defaultMaxBytes = 3 * 1024 * 1024 * 1024;

  static Future<Directory> _ensureDir() async {
    if (_dir != null) return _dir!;
    final base = await getApplicationDocumentsDirectory();
    final d = Directory('${base.path}/offline_songs');
    if (!await d.exists()) await d.create(recursive: true);
    _dir = d;
    return d;
  }

  static String _safeName(String id) =>
      id.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');

  static Future<File> _fileOf(String songId) async {
    final d = await _ensureDir();
    return File('${d.path}/${_safeName(songId)}.mp3');
  }

  /// 该歌是否已在手机本地（离线可播）。
  static Future<bool> exists(String songId) async {
    try {
      return await (await _fileOf(songId)).exists();
    } catch (_) {
      return false;
    }
  }

  /// 本地文件路径（播放器用，调用前先 exists）。
  static Future<String> pathOf(String songId) async =>
      (await _fileOf(songId)).path;

  /// 播放成功后 touch：mtime 刷新 = 最近使用（LRU 淘汰依据）。
  static Future<void> touch(String songId) async {
    try {
      final f = await _fileOf(songId);
      if (await f.exists()) await f.setLastModified(DateTime.now());
    } catch (_) {}
  }

  /// 删除单曲的本地离线文件（曲库页删除时同步清掉，v2.9.47）。
  static Future<void> removeFile(String songId) async {
    try {
      final f = await _fileOf(songId);
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }

  /// 已缓存歌曲 id 集合（由文件名反解，safeName 是无损替换所以可逆）。
  static Future<Set<String>> cachedIds() async {
    final d = await _ensureDir();
    final out = <String>{};
    await for (final f in d.list()) {
      if (f is File && f.path.endsWith('.mp3')) {
        out.add(f.uri.pathSegments.last.replaceAll('.mp3', ''));
      }
    }
    return out;
  }

  /// 总占用字节数。
  static Future<int> totalBytes() async {
    final d = await _ensureDir();
    int total = 0;
    await for (final f in d.list()) {
      if (f is File) {
        try {
          total += await f.length();
        } catch (_) {}
      }
    }
    return total;
  }

  /// 全量下载到手机（跳过已有的）。逐首串行，回调汇报进度。
  /// 返回失败数（单首失败不中断整体）。
  static Future<int> downloadAll(
      List<Song> songs, void Function(int done, int total, String title) onProgress) async {
    final d = await _ensureDir();
    int failed = 0, done = 0;
    for (final song in songs) {
      done++;
      onProgress(done, songs.length, song.title);
      final f = File('${d.path}/${_safeName(song.id)}.mp3');
      if (await f.exists()) continue; // 已缓存：跳过
      try {
        final r = await http.get(Uri.parse(song.streamUrl))
            .timeout(const Duration(minutes: 5));
        if (r.statusCode != 200 || r.bodyBytes.isEmpty) {
          failed++;
          continue;
        }
        // 先写临时文件再改名：中断不会留下半截文件冒充已缓存
        final tmp = File('${f.path}.part');
        await tmp.writeAsBytes(r.bodyBytes, flush: true);
        await tmp.rename(f.path);
      } catch (_) {
        failed++;
      }
    }
    await enforceLimit();
    return failed;
  }

  /// 把已完整落盘的文件导入离线曲库（v2.9.37）：播完的歌自动转存
  /// （LockCaching 的缓存在 temp 目录，系统「清理缓存」会清掉——
  /// 转存到 files 目录后离线必播，这就是「播过的歌离线失灵」的根因）。
  /// 先写 .part 再改名，避免半截文件冒充已缓存。
  static Future<bool> importFile(String songId, File src) async {
    try {
      if (!await src.exists()) return false;
      final len = await src.length();
      if (len < 1024) return false; // 防空/残文件入库
      final f = await _fileOf(songId);
      if (await f.exists()) return true;
      final tmp = File('${f.path}.part');
      await src.copy(tmp.path);
      await tmp.rename(f.path);
      await enforceLimit();
      return true;
    } catch (_) {
      return false;
    }
  }

  /// 超上限时按最久未播（mtime 最旧）淘汰，直到回到上限内。
  static Future<void> enforceLimit() async {
    try {
      final sp = await SharedPreferences.getInstance();
      final max = sp.getInt(maxBytesKey) ?? defaultMaxBytes;
      final d = await _ensureDir();
      final files = <File>[];
      await for (final f in d.list()) {
        if (f is File && f.path.endsWith('.mp3')) files.add(f);
      }
      // 按 mtime 旧→新排：旧的先淘汰
      files.sort((a, b) =>
          (a.lastModifiedSync().millisecondsSinceEpoch)
              .compareTo(b.lastModifiedSync().millisecondsSinceEpoch));
      int total = 0;
      for (final f in files) {
        try {
          total += await f.length();
        } catch (_) {}
      }
      for (final f in files) {
        if (total <= max) break;
        final len = await f.length();
        await f.delete();
        total -= len;
      }
    } catch (_) {}
  }

  /// 清空全部本地缓存（设置页按钮）。
  static Future<void> clearAll() async {
    final d = await _ensureDir();
    await for (final f in d.list()) {
      if (f is File) {
        try {
          await f.delete();
        } catch (_) {}
      }
    }
  }

  static String fmtBytes(int b) {
    if (b < 1024 * 1024) return '${(b / 1024).toStringAsFixed(0)} KB';
    if (b < 1024 * 1024 * 1024) return '${(b / 1024 / 1024).toStringAsFixed(1)} MB';
    return '${(b / 1024 / 1024 / 1024).toStringAsFixed(2)} GB';
  }
}
