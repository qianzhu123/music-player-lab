import 'dart:async';
import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'subsonic.dart';

/// 封面本地缓存（v2.9.46，离线完整体验的一部分）：
/// **本地曲库的封面必须离线可见**（用户 11-22：做这个软件的目的就是
/// 离线可完整使用）。之前封面只走 CachedNetworkImage 默认缓存（cache dir，
/// 「清理缓存」会被系统清掉），离线后大量封面变灰。
///
/// 方案：在线时把全库封面预取进 files 目录（cover_cache/，与离线曲库
/// 同级，不会被「清理缓存」清掉）；UI 查封面一律先查本地文件，
/// 本地没有才走网络（顺带落盘）。文件名 = safeName(coverId)_size.jpg。
class CoverStore {
  static Directory? _dir;
  static final Map<String, Future<File?>> _fileLookups = {};

  static Future<Directory> _ensureDir() async {
    if (_dir != null) return _dir!;
    final base = await getApplicationDocumentsDirectory();
    final d = Directory('${base.path}/cover_cache');
    if (!await d.exists()) await d.create(recursive: true);
    _dir = d;
    return d;
  }

  static String _safeName(String coverId) =>
      coverId.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');

  static Future<File> _fileOf(String coverId, int size) async {
    final d = await _ensureDir();
    return File('${d.path}/${_safeName(coverId)}_$size.jpg');
  }

  /// 封面本地文件（存在即返回，不存在 null）。UI 离线兜底用。
  static Future<File?> fileOf(String coverId, int size) async {
    final key = '$coverId|$size';
    final cached = _fileLookups[key];
    if (cached != null) return cached;
    final lookup = _fileOfCached(coverId, size);
    _fileLookups[key] = lookup;
    return lookup;
  }

  static Future<File?> _fileOfCached(String coverId, int size) async {
    try {
      final f = await _fileOf(coverId, size);
      if (await f.exists() && await f.length() > 0) return f;
      if (size == 120) {
        final full = await _fileOf(coverId, 500);
        if (await full.exists() && await full.length() > 0) return full;
      }
    } catch (_) {}
    return null;
  }

  /// 取封面：先本地，没有就网络拉一张并落盘。返回图片文件（null=失败）。
  static Future<File?> fetch(Subsonic client, String coverId, int size) async {
    final local = await fileOf(coverId, size);
    if (local != null) return local;
    try {
      if (!client.online) return null;
      final r = await http
          .get(
            Uri.parse(client.coverUrl(coverId, size: size)),
            headers: const {'User-Agent': 'mini_player'},
          )
          .timeout(const Duration(seconds: 10));
      if (r.statusCode == 200 &&
          (r.headers['content-type']?.startsWith('image/') ?? false) &&
          r.bodyBytes.isNotEmpty) {
        final f = await _fileOf(coverId, size);
        final tmp = File('${f.path}.part');
        await tmp.writeAsBytes(r.bodyBytes, flush: true);
        await tmp.rename(f.path);
        _fileLookups.remove('$coverId|$size');
        if (size == 500) _fileLookups.remove('$coverId|120');
        return f;
      }
    } catch (_) {}
    return null;
  }

  /// 全库封面预取（连接服务器成功后后台跑）：只拉本地还没有的。
  /// 封面小（size=120 通常几 KB~几十 KB），几百首也只占几 MB。
  /// 返回成功条数（进度提示用，失败静默——下次连接再补）。
  static Future<int> prefetchAll(List<Song> songs, Subsonic client) async {
    int ok = 0;
    final ids = <String>{};
    for (final s in songs) {
      if (!client.online) break;
      final cid = s.coverId;
      if (cid != null && ids.add(cid)) {
        final thumbnail = await fetch(client, cid, 120);
        if (thumbnail != null) ok++;
        await fetch(client, cid, 500);
      }
    }
    return ok;
  }

  /// UI 专用 Provider：本地有就 FileImage（离线可用），否则 NetworkImage
  ///（CachedNetworkImage 会写自己的缓存，但不保证存活；预取会补本地）。
  static Future<ImageProvider?> providerOf(
    Subsonic client,
    String coverId,
    int size,
  ) async {
    final f = await fileOf(coverId, size);
    if (f != null) return FileImage(f);
    // 本地没有：异步拉一张落盘（不阻塞本次返回，下次就有）
    unawaitedFetch(client, coverId, size);
    return NetworkImage(client.coverUrl(coverId, size: size));
  }

  static void unawaitedFetch(Subsonic client, String coverId, int size) {
    // fire-and-forget：失败静默
    // ignore: discarded_futures
    fetch(client, coverId, size).then((_) {}, onError: (_) {});
  }

  /// 清空全部封面缓存（设置页清缓存按钮调用）。
  static Future<void> clearAll() async {
    _fileLookups.clear();
    final d = await _ensureDir();
    await for (final f in d.list()) {
      if (f is File) {
        try {
          await f.delete();
        } catch (_) {}
      }
    }
  }
}

class PlayerCover extends StatelessWidget {
  final Uri uri;
  final Widget placeholder;
  final BoxFit fit;
  final double? width;
  final double? height;

  const PlayerCover({
    super.key,
    required this.uri,
    required this.placeholder,
    required this.fit,
    this.width,
    this.height,
  });

  @override
  Widget build(BuildContext context) {
    if (uri.scheme == 'file') {
      return Image.file(
        File.fromUri(uri),
        width: width,
        height: height,
        fit: fit,
        errorBuilder: (_, _, _) => placeholder,
      );
    }
    return CachedNetworkImage(
      imageUrl: uri.toString(),
      width: width,
      height: height,
      fit: fit,
      errorWidget: (_, _, _) => placeholder,
    );
  }
}
