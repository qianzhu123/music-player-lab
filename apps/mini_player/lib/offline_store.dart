import 'dart:convert';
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
///
/// v2.9.61 标题索引：Navidrome 重建库会**重新生成全部 song id**
/// （2026-11-23 实测 100/114 首 id 变了）——id 键的离线文件集体失联，
/// 离线播放报「还没下载到手机」。修法：入库时把 (title|artist) ->
/// 文件名 写进 SP 索引（offline_title_index），按 id 找不到时按
/// 标题+歌手兜底命中，旧文件自动续用；下次连接 autoDownloadLibrary
/// 会把新 id 补齐（跳过已有是按 id 判的，索引命中后走 import 复用
/// 不重复下载）。
class OfflineStore {
  static Directory? _dir;

  /// 缓存上限（SharedPreferences key，默认 3GB），超出按最久未播淘汰。
  static const maxBytesKey = 'offline_max_bytes';
  static const defaultMaxBytes = 3 * 1024 * 1024 * 1024;
  static const _titleIndexKey = 'offline_title_index';
  static const _libraryFilesKey = 'offline_library_files';
  static final _downloads = <String, Future<bool>>{};
  static Future<void> _indexWrite = Future<void>.value();

  static Future<void> protectLibrary(List<Song> songs) async {
    final index = await _loadIndex();
    final files = <String>{
      for (final song in songs) '${_safeName(song.id)}.mp3',
    };
    for (final song in songs) {
      final previous = index[_metaKey(song.title, song.artist)];
      if (previous != null) files.add(previous);
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_libraryFilesKey, files.toList());
  }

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

  /// 标题索引键：归一化 title + '\n' + artist（与歌曲元数据对齐即可，
  /// 不做繁复清洗——同一首在 Navidrome 里 title/artist 是稳定的）。
  static String _metaKey(String title, String artist) =>
      '${title.trim().toLowerCase()}\n${artist.trim().toLowerCase()}';

  static Future<Map<String, String>> _loadIndex() async {
    try {
      final sp = await SharedPreferences.getInstance();
      final m =
          jsonDecode(sp.getString(_titleIndexKey) ?? '{}')
              as Map<String, dynamic>;
      return m.map((k, v) => MapEntry(k, v as String));
    } catch (_) {
      return {};
    }
  }

  static Future<void> _saveIndex(Map<String, String> m) async {
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setString(_titleIndexKey, jsonEncode(m));
    } catch (_) {}
  }

  /// 入库时登记标题索引（downloadAll/importFile 完成后调用）。
  static Future<void> indexSong(
    String songId,
    String title,
    String artist, {
    String? fileName,
  }) async {
    await (_indexWrite = _indexWrite.then((_) async {
      final index = await _loadIndex();
      index[_metaKey(title, artist)] = fileName ?? '${_safeName(songId)}.mp3';
      await _saveIndex(index);
    }));
  }

  /// 按 id 找不到时按 标题+歌手 兜底（Navidrome 重建库换 id 场景）。
  /// 返回实际文件名（'xxx.mp3'），没有则 null。
  static Future<String?> findByMeta(String title, String artist) async {
    try {
      final m = await _loadIndex();
      final fn = m[_metaKey(title, artist)];
      if (fn == null) return null;
      final d = await _ensureDir();
      final f = File('${d.path}/$fn');
      return await f.exists() && await f.length() > 0 ? fn : null;
    } catch (_) {
      return null;
    }
  }

  static Future<File> _fileOfNamed(String fileName) async {
    final d = await _ensureDir();
    return File('${d.path}/$fileName');
  }

  static Future<File> _fileOf(String songId) async {
    final d = await _ensureDir();
    return File('${d.path}/${_safeName(songId)}.mp3');
  }

  /// 该歌是否已在手机本地（离线可播）。id 未命中走标题索引兜底。
  static Future<bool> exists(
    String songId, {
    String title = '',
    String artist = '',
  }) async {
    try {
      final direct = await _fileOf(songId);
      if (await direct.exists() && await direct.length() > 0) return true;
      if (title.isEmpty) return false;
      final fn = await findByMeta(title, artist);
      return fn != null;
    } catch (_) {
      return false;
    }
  }

  /// 本地文件路径（播放器用）。id 未命中走标题索引兜底；找不到返回 null。
  static Future<String?> pathOfSmart(
    String songId, {
    String title = '',
    String artist = '',
  }) async {
    try {
      final byId = await _fileOf(songId);
      if (await byId.exists() && await byId.length() > 0) return byId.path;
      if (title.isEmpty) return null;
      final fn = await findByMeta(title, artist);
      if (fn == null) return null;
      return (await _fileOfNamed(fn)).path;
    } catch (_) {
      return null;
    }
  }

  /// v2.9.66 孤儿文件配对修复：Navidrome 重建/重扫会重新生成全部 song id
  /// （11-23 实测 100/114 首换 id），2.9.61 前入库的离线文件按旧 id 命名且
  /// 无标题索引 → pathOfSmart 双双失手 → 离线播报「还没下载到手机」。
  /// 修法：按文件字节大小配对——曲库缓存（上次在线 allSongs 的 search3
  /// 结果）里每首歌有 size，与离线目录里未被任何 in-library id 命中的
  /// 文件比对，唯一命中即改名绑定为当前 id 并登记标题索引。
  /// 返回修复后的路径；无配对返回 null。
  static Future<String?> repairOrphan(Song song) async {
    try {
      if (song.size == null || song.size! < 64 * 1024) return null;
      final d = await _ensureDir();
      final prefs = await SharedPreferences.getInstance();
      var bound = prefs.getStringList(_libraryFilesKey);
      if (bound == null) {
        final cached =
            jsonDecode(prefs.getString('songs_cache_json') ?? '[]') as List;
        bound = [
          for (final item in cached) '${_safeName(item['id'] as String)}.mp3',
        ];
      }
      final occupied = {...bound, ...(await _loadIndex()).values};
      final candidates = <File>[];
      await for (final f in d.list()) {
        if (f is! File || !f.path.endsWith('.mp3')) continue;
        final name = f.uri.pathSegments.last;
        if (name == '${_safeName(song.id)}.mp3' || occupied.contains(name))
          continue;
        final len = await f.length();
        if (len == song.size) candidates.add(f);
      }
      if (candidates.isEmpty) return null;
      // 唯一性靠标题索引之外的二次确认：文件大小唯一才动（多个同名大小
      // 不动，防错绑）。把孤儿改名为当前 id 文件并登记索引。
      if (candidates.length == 1) {
        final src = candidates.first;
        final dest = File('${d.path}/${_safeName(song.id)}.mp3');
        if (await dest.exists()) return null;
        await src.rename(dest.path);
        await indexSong(song.id, song.title, song.artist);
        return dest.path;
      }
      return null;
    } catch (_) {
      return null;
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
  static Future<void> removeFile(
    String songId, {
    String title = '',
    String artist = '',
  }) async {
    try {
      final f = await _fileOf(songId);
      if (await f.exists()) await f.delete();
    } catch (_) {}
    // v2.9.61：同步清标题索引（按 meta 找到的文件也要删）
    try {
      if (title.isNotEmpty) {
        final fn = await findByMeta(title, artist);
        if (fn != null) {
          final f2 = await _fileOfNamed(fn);
          if (await f2.exists()) await f2.delete();
        }
        final m = await _loadIndex();
        m.remove(_metaKey(title, artist));
        await _saveIndex(m);
      }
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
    List<Song> songs,
    void Function(int done, int total, String title) onProgress, {
    bool Function()? shouldContinue,
  }) async {
    var failed = 0;
    for (var i = 0; i < songs.length; i++) {
      if (shouldContinue?.call() == false) break;
      final song = songs[i];
      onProgress(i + 1, songs.length, song.title);
      final downloaded = await (_downloads.putIfAbsent(song.id, () async {
        try {
          return await _downloadSong(song, shouldContinue);
        } finally {
          _downloads.remove(song.id);
        }
      }));
      if (!downloaded) failed++;
    }
    await enforceLimit();
    return failed;
  }

  static Future<bool> _downloadSong(
    Song song,
    bool Function()? shouldContinue,
  ) async {
    File? partial;
    final client = http.Client();
    try {
      if (await exists(song.id)) {
        return true;
      }
      final file = await _fileOf(song.id);
      final response = await client
          .send(http.Request('GET', Uri.parse(song.streamUrl)))
          .timeout(const Duration(seconds: 20));
      final type = response.headers['content-type']?.split(';').first;
      if (response.statusCode != 200 ||
          (type != null &&
              !type.startsWith('audio/') &&
              !type.startsWith('video/') &&
              type != 'application/octet-stream' &&
              type != 'application/ogg')) {
        return false;
      }
      partial = File('${file.path}.download.part');
      final sink = partial.openWrite();
      try {
        await for (final bytes in response.stream.timeout(
          const Duration(seconds: 20),
        )) {
          if (shouldContinue?.call() == false) return false;
          sink.add(bytes);
        }
        await sink.flush();
      } finally {
        await sink.close();
      }
      final length = await partial.length();
      if (shouldContinue?.call() == false ||
          length == 0 ||
          (response.contentLength != null &&
              length != response.contentLength)) {
        return false;
      }
      await partial.rename(file.path);
      await indexSong(song.id, song.title, song.artist);
      return true;
    } catch (_) {
      return false;
    } finally {
      client.close();
      if (partial != null && await partial.exists()) {
        try {
          await partial.delete();
        } on FileSystemException {
          // The next attempt will overwrite the partial file.
        }
      }
    }
  }

  /// 把已完整落盘的文件导入离线曲库（v2.9.37）：播完的歌自动转存
  /// （LockCaching 的缓存在 temp 目录，系统「清理缓存」会清掉——
  /// 转存到 files 目录后离线必播，这就是「播过的歌离线失灵」的根因）。
  /// 先写 .part 再改名，避免半截文件冒充已缓存。
  static Future<bool> importFile(
    String songId,
    File src, {
    String title = '',
    String artist = '',
  }) async {
    try {
      if (!await src.exists()) return false;
      final len = await src.length();
      if (len < 1024) return false; // 防空/残文件入库
      final f = await _fileOf(songId);
      if (await f.exists()) return true;
      final tmp = File('${f.path}.part');
      await src.copy(tmp.path);
      await tmp.rename(f.path);
      // v2.9.61：登记标题索引（id 重建后兜底命中）
      if (title.isNotEmpty) {
        await indexSong(songId, title, artist);
      }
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
      final protected = (sp.getStringList(_libraryFilesKey) ?? []).toSet();
      final d = await _ensureDir();
      final files = <File>[];
      await for (final f in d.list()) {
        if (f is File &&
            f.path.endsWith('.mp3') &&
            !protected.contains(f.uri.pathSegments.last)) {
          files.add(f);
        }
      }
      // 按 mtime 旧→新排：旧的先淘汰
      files.sort(
        (a, b) => (a.lastModifiedSync().millisecondsSinceEpoch).compareTo(
          b.lastModifiedSync().millisecondsSinceEpoch,
        ),
      );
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
    if (b < 1024 * 1024 * 1024)
      return '${(b / 1024 / 1024).toStringAsFixed(1)} MB';
    return '${(b / 1024 / 1024 / 1024).toStringAsFixed(2)} GB';
  }
}
