import 'dart:convert';
import 'package:flutter/foundation.dart' show compute;
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

/// 下载服务基址（= Navidrome 主机 :45332）：搜索下载/云账号/统计共用。
String serverBase(String navidromeServer) {
  final u = Uri.parse(navidromeServer);
  return '${u.scheme}://${u.host}:45332';
}

/// 逐字歌词单元（v2.9.74）：一个字/词 + 毫秒级起止。
class YrcWord {
  final int lineIndex; // 所属行（行高亮/滚动仍按行走）
  final int startMs;
  final int durMs;
  final String text;
  const YrcWord(this.lineIndex, this.startMs, this.durMs, this.text);
}

/// 解析网易 yrc 原文。
/// 行头 "[start,dur]"（开头几行可能是 JSON 元数据行——作词/作曲，跳过），
/// 字块 "(start,dur,0)字"。
List<YrcWord> parseYrc(String raw) {
  final out = <YrcWord>[];
  final lineRe = RegExp(r'^\[(\d+),(\d+)\](.*)$');
  final wordRe = RegExp(r'\((\d+),(\d+),\d+\)([^(]*)');
  var lineIdx = 0;
  for (final line in raw.split('\n')) {
    final m = lineRe.firstMatch(line.trim());
    if (m == null) continue; // JSON metadata lines and blanks
    final content = m.group(3) ?? '';
    // gather words of this line (strip trailing whitespace-only blocks)
    final words = <YrcWord>[];
    for (final wm in wordRe.allMatches(content)) {
      final t = (wm.group(3) ?? '').replaceAll(RegExp(r'\s+$'), '');
      if (t.isEmpty) continue;
      words.add(YrcWord(lineIdx, int.parse(wm.group(1)!),
          int.parse(wm.group(2)!), t));
    }
    out.addAll(words);
    lineIdx++;
  }
  return out;
}

/// yrc 行文本（该行全部字拼接，用于行级渲染/无字级时的回退显示）。
String yrcLineText(List<YrcWord> words, int lineIndex) =>
    words.where((w) => w.lineIndex == lineIndex).map((w) => w.text).join();

/// Subsonic API client for Navidrome.
/// All calls are GET with u/p/v/c/f params; auth = user + plain password
/// (Navidrome accepts plain p= on LAN, or token+salt MD5 — we use token+salt
/// to avoid plaintext-in-log issues).
class Subsonic {
  String server; // e.g. http://192.168.43.30:4533
  String user;
  String password;
  final String client = 'mini_player';
  final String apiVersion = '1.16.1';

  /// 当前是否已连接服务器（手动连接成功置 true）。
  /// 未连接时所有请求直接走本地缓存回退，不再傻等网络超时。
  bool online = false;
  void Function(List<Song>)? onLibraryLoaded;
  Future<List<Song>>? _libraryRequest;
  Future<List<Song>>? _cachedSongsRequest;
  Future<void> _lyricsWrite = Future<void>.value();

  Subsonic({required this.server, required this.user, required this.password});

  Map<String, String> _params([Map<String, String>? extra]) {
    final p = {
      'u': user,
      'p': password, // plain-p auth (Navidrome accepts on LAN)
      'v': apiVersion,
      'c': client,
      'f': 'json',
    };
    extra?.forEach((k, v) => p[k] = v);
    return p;
  }

  Uri _uri(String endpoint, [Map<String, String>? extra]) {
    final base = server.endsWith('/')
        ? server.substring(0, server.length - 1)
        : server;
    return Uri.parse(
      '$base/rest/$endpoint',
    ).replace(queryParameters: _params(extra));
  }

  Future<http.Response> _get(String endpoint, [Map<String, String>? extra]) {
    return http.get(_uri(endpoint, extra)).timeout(const Duration(seconds: 6));
  }

  dynamic _unwrap(http.Response r) {
    final j = json.decode(utf8.decode(r.bodyBytes));
    final resp = j['subsonic-response'];
    if (resp['status'] != 'ok') {
      throw Exception(
        'subsonic error: ${resp['status']} ${resp['error'] ?? ''}',
      );
    }
    return resp;
  }

  /// Verify credentials + reachability. Throws with a human-readable reason
  /// so the login page can show which part is wrong.
  Future<void> pingChecked() async {
    final Uri uri;
    try {
      uri = _uri('ping.view');
    } catch (_) {
      throw Exception('地址格式不对（应以 http:// 开头）');
    }
    http.Response r;
    try {
      r = await _get('ping.view').timeout(const Duration(seconds: 8));
    } catch (e) {
      final msg = e.toString();
      if (msg.contains('Cleartext') || msg.contains('cleartext')) {
        throw Exception('APP 禁止明文 HTTP（需重新打包）');
      }
      throw Exception('服务器连不上：$server 不通（检查电脑 IP 和 Navidrome 是否在跑）');
    }
    if (r.statusCode != 200) {
      throw Exception('服务器返回异常 HTTP ${r.statusCode}');
    }
    final j = json.decode(r.body)['subsonic-response'];
    if (j['status'] != 'ok') {
      final err = j['error'];
      final code = err is Map ? err['code'] : null;
      if (code == 40) {
        throw Exception('用户名或密码错误');
      }
      throw Exception('服务端拒绝：${err is Map ? err['message'] : j['status']}');
    }
  }

  /// Legacy boolean ping (used after login for silent checks).
  Future<bool> ping() async {
    try {
      await pingChecked();
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Full song list (all songs in library, via search3 with empty query).
  /// 未连接/离线直接回退本地缓存（不碰网络）；在线成功后刷新缓存。
  /// 成功后还会同步一次服务端排序（电脑管理页拖的顺序以服务端为准）。
  Future<List<Song>> allSongs() {
    if (!online) return cachedSongs();
    return _libraryRequest ??= _fetchLibrary().whenComplete(() {
      _libraryRequest = null;
    });
  }

  Future<List<Song>> _fetchLibrary() async {
    try {
      const pageSize = 500;
      final songs = <Song>[];
      final ids = <String>{};
      for (var offset = 0; online; offset += pageSize) {
        final r = await _get('search3.view', {
          'query': '',
          'songCount': '$pageSize',
          'songOffset': '$offset',
          'albumCount': '0',
          'artistCount': '0',
        });
        final resp = _unwrap(r);
        final page = resp['searchResult3']?['song'] as List? ?? [];
        var added = 0;
        for (final item in page) {
          final song = Song.fromJson(item, server, user, password);
          if (ids.add(song.id)) {
            songs.add(song);
            added++;
          }
        }
        if (page.length < pageSize || added == 0) break;
      }
      if (!online) return cachedSongs();
      // 服务端顺序（电脑管理页拖动保存的）：拉取并缓存，离线也能按它排
      await syncServerOrder();
      final serverOrder = await serverOrderIds();
      // v2.9.52 顺序稳定性修复：Navidrome 重扫/重建库会**重新生成全部
      // song id**（实测 111 条 order 与曲库 118 首交集为 0），旧排序表
      // 完全失配时若仍套用会掉进「不在表里按入库时间重排」分支——
      // 列表顺序凭空洗牌（用户点单「顺序不能因版本更新等操作而改变」）。
      // 对策：命中率高才套用；失配过高视为无排序表，按入库时间排
      //（与曲库自然顺序一致），并把当前顺序回写服务端让表自我修复。
      final libIds = songs.map((s) => s.id).toSet();
      final hitCount = serverOrder.where(libIds.contains).length;
      if (serverOrder.isNotEmpty && hitCount * 2 >= serverOrder.length) {
        final idx = {
          for (var i = 0; i < serverOrder.length; i++) serverOrder[i]: i,
        };
        songs.sort((a, b) {
          final ia = idx[a.id], ib = idx[b.id];
          // 已排序的按服务端位置；新入库的不在表里按入库时间新→旧放最前
          if (ia == null && ib == null) {
            return (b.created ?? '').compareTo(a.created ?? '');
          }
          if (ia == null) return -1;
          if (ib == null) return 1;
          return ia.compareTo(ib);
        });
      } else {
        songs.sort((a, b) => (b.created ?? '').compareTo(a.created ?? ''));
        if (serverOrder.isNotEmpty) {
          // 失配的旧表立即用当前顺序覆盖（fire-and-forget）
          _rewriteOrder(songs);
        }
      }
      // 缓存整表（离线回退用）——连同排好序的顺序一起
      try {
        final sp = await SharedPreferences.getInstance();
        await sp.setString(
          'songs_cache_json',
          jsonEncode(songs.map((s) => s.toJson()).toList()),
        );
        await sp.setStringList(
          'songs_cache_order',
          songs.map((s) => s.id).toList(),
        );
      } catch (_) {}
      _cachedSongsRequest = Future<List<Song>>.value(songs);
      if (online) onLibraryLoaded?.call(songs);
      return songs;
    } catch (_) {
      // 在线标志下网络仍不通（离线/换了网络）：置回离线，
      // 后续请求直接走缓存不再等超时（v2.9.18 曲库离线打不开的根因）
      online = false;
      return cachedSongs();
    }
  }

  /// Resolve the requested IDs from the local library in the caller's order.
  Future<List<Song>> cachedSongsByIds(Iterable<String> ids) async {
    final orderedIds = ids.toList();
    if (orderedIds.isEmpty) return [];
    final sp = await SharedPreferences.getInstance();
    final raw = sp.getString('songs_cache_json');
    if (raw == null) return [];
    final wanted = orderedIds.toSet();
    try {
      final byId = <String, Song>{};
      final entries = jsonDecode(raw);
      if (entries is! List) return [];
      for (final entry in entries.whereType<Map<String, dynamic>>()) {
        final id = entry['id'];
        if (id is String && wanted.contains(id)) {
          byId[id] = Song.fromJson(entry, server, user, password);
        }
      }
      return [
        for (final id in orderedIds)
          if (byId.containsKey(id)) byId[id]!,
      ];
    } on FormatException {
      return [];
    }
  }

  /// 本地缓存的全量列表（含上次保存的服务端顺序）。
  Future<List<Song>> cachedSongs() async {
    final cached = _cachedSongsRequest;
    if (cached != null) return cached;
    final request = _readCachedSongs();
    _cachedSongsRequest = request;
    try {
      return await request;
    } catch (_) {
      if (identical(_cachedSongsRequest, request)) _cachedSongsRequest = null;
      rethrow;
    }
  }

  Future<List<Song>> _readCachedSongs() async {
    final sp = await SharedPreferences.getInstance();
    final raw = sp.getString('songs_cache_json');
    if (raw == null) {
      throw Exception('no songs cached yet');
    }
    final order = sp.getStringList('songs_cache_order') ?? const [];
    final input = <String, dynamic>{
      'raw': raw,
      'order': order,
      'server': server,
      'user': user,
      'password': password,
    };
    if (raw.length >= 256 * 1024) {
      return compute(_decodeCachedSongs, input);
    }
    return _decodeCachedSongs(input);
  }

  /// 从下载服务(45332)拉服务端排序表。失败静默（排序不是关键功能）。
  Future<void> syncServerOrder() async {
    try {
      final u = Uri.parse(server);
      final base = '${u.scheme}://${u.host}:45332';
      final r = await http
          .get(Uri.parse('$base/order'))
          .timeout(const Duration(seconds: 5));
      final j = jsonDecode(r.body) as Map<String, dynamic>;
      final order = (j['order'] as List? ?? []).cast<String>();
      if (order.isNotEmpty) {
        final sp = await SharedPreferences.getInstance();
        await sp.setStringList('server_song_order', order);
      }
    } catch (_) {}
  }

  /// v2.9.52：旧排序表失配时用当前顺序回写服务端（fire-and-forget）。
  void _rewriteOrder(List<Song> songs) {
    try {
      final u = Uri.parse(server);
      final base = '${u.scheme}://${u.host}:45332';
      http
          .post(
            Uri.parse('$base/order'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({'order': songs.map((s) => s.id).toList()}),
          )
          .timeout(const Duration(seconds: 5));
    } catch (_) {}
  }

  /// 服务端排序表（最近一次成功同步的）。
  Future<List<String>> serverOrderIds() async {
    final sp = await SharedPreferences.getInstance();
    return sp.getStringList('server_song_order') ?? const [];
  }

  /// Random sample for first-open when library is big.
  Future<List<Song>> randomSongs(int n) async {
    final r = await _get('getRandomSongs.view', {'size': '$n'});
    final resp = _unwrap(r);
    final list = resp['randomSongs']['song'] as List? ?? [];
    return list.map((s) => Song.fromJson(s, server, user, password)).toList();
  }

  String coverUrl(String coverId, {int size = 300}) {
    return _uri('getCoverArt.view', {
      'id': coverId,
      'size': '$size',
    }).toString();
  }

  /// Build the stream URL for an arbitrary song id (used by recycled songs
  /// whose metadata is stored locally).
  String streamUrlFor(String songId) {
    return _streamUri(server, user, password, songId).toString();
  }

  /// Star (favorite) a song.
  Future<void> star(String id) async =>
      _unwrap(await _get('star.view', {'id': id}));

  Future<void> unstar(String id) async =>
      _unwrap(await _get('unstar.view', {'id': id}));

  /// Starred song ids.
  Future<Set<String>> starredIds() async {
    final r = await _get('getStarred2.view');
    final resp = _unwrap(r);
    final list = resp['starred2']?['song'] as List? ?? [];
    return list.map((s) => s['id'] as String).toSet();
  }

  /// Most recently played (server-side scrobbles via audioscrobble).
  Future<List<Song>> recentlyPlayed() async {
    final r = await _get('getAlbumList2.view', {
      'type': 'recent',
      'size': '20',
    });
    final resp = _unwrap(r);
    final albums = resp['albumList2']['album'] as List? ?? [];
    // flatten: fetch songs of the first few albums
    final out = <Song>[];
    for (final a in albums.take(10)) {
      final r2 = await _get('getAlbum.view', {'id': a['id']});
      final resp2 = _unwrap(r2);
      final songs = resp2['album']['song'] as List? ?? [];
      out.addAll(songs.map((s) => Song.fromJson(s, server, user, password)));
    }
    return out;
  }

  /// Submit scrobble so "recently played" works server-side.
  Future<void> scrobble(String id) async {
    try {
      await _get('scrobble.view', {'id': id});
    } catch (_) {}
  }

  /// 逐字歌词（v2.9.74）：从下载服务 /yrc 端点拉网易 yrc（字级毫秒时间）。
  /// [title]/[artist] 用于服务端定位 sidecar（library/.yrc/ 下同名文件）。
  /// 返回 null = 没有逐字歌词（调用方回退行级 LRC）；空表也走回退。
  /// SP 缓存同 lyrics()：拉到即存，离线可看。
  Future<List<YrcWord>?> yrc(String songId, String title, String artist) async {
    if (!online) {
      // offline: read cache only
      final cached = await _yrcFromCache(songId);
      return (cached == null || cached.isEmpty) ? null : cached;
    }
    final sp = await SharedPreferences.getInstance();
    try {
      final base = serverBase(server);
      final uri = Uri.parse('$base/yrc').replace(queryParameters: {
        'title': title,
        'artist': artist,
      });
      final r = await http
          .get(uri)
          .timeout(const Duration(seconds: 4));
      if (r.statusCode != 200) return null;
      final j = jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>;
      final raw = (j['yrc'] ?? '') as String;
      if (raw.isEmpty) return null;
      final words = parseYrc(raw);
      if (words.isEmpty) return null;
      // cache (bounded: keep map small by dropping old entries past 300 songs)
      await (_lyricsWrite = _lyricsWrite.then((_) async {
        try {
          final m = jsonDecode(sp.getString('yrc_cache_json') ?? '{}')
              as Map<String, dynamic>;
          if (m.length > 300) {
            final keys = m.keys.take(m.length - 300).toList();
            for (final k in keys) {
              m.remove(k);
            }
          }
          m[songId] = words.map((w) => {
                'l': w.lineIndex,
                's': w.startMs,
                'd': w.durMs,
                't': w.text,
              }).toList();
          await sp.setString('yrc_cache_json', jsonEncode(m));
        } catch (_) {}
      }));
      return words;
    } catch (_) {
      final cached = await _yrcFromCache(songId);
      return (cached == null || cached.isEmpty) ? null : cached;
    }
  }

  Future<List<YrcWord>?> _yrcFromCache(String songId) async {
    try {
      final sp = await SharedPreferences.getInstance();
      final m = jsonDecode(sp.getString('yrc_cache_json') ?? '{}')
          as Map<String, dynamic>;
      final arr = m[songId] as List?;
      if (arr == null) return null;
      final words = arr
          .whereType<Map<String, dynamic>>()
          .map((w) => YrcWord(
                w['l'] as int? ?? 0,
                w['s'] as int? ?? 0,
                w['d'] as int? ?? 0,
                w['t'] as String? ?? '',
              ))
          .toList();
      return words.isEmpty ? null : words;
    } catch (_) {
      return null;
    }
  }

  /// 同步歌词（毫秒时间戳行）。无歌词/解析失败返回空表。
  /// Navidrome 0.64+ 支持 OpenSubsonic getLyricsBySongId（.lrc 已解析成结构化行）。
  /// v2.9.30 起带 SP 缓存（lyrics_cache_json）：在线拉到即存，离线/失败读缓存，
  /// 歌词看过一次后离线也能看。
  /// v2.9.47：离线（!online）直接读缓存，不再等 6s 网络超时——
  /// 用户点单「离线状态下歌词加载过慢」的根因。
  Future<List<({int startMs, String text})>> lyrics(String songId) async {
    final sp = await SharedPreferences.getInstance();
    Future<List<({int startMs, String text})>> readCache() async {
      try {
        final m =
            jsonDecode(sp.getString('lyrics_cache_json') ?? '{}')
                as Map<String, dynamic>;
        final arr = m[songId] as List?;
        if (arr == null) return [];
        return arr
            .whereType<Map<String, dynamic>>()
            .map(
              (l) => (
                startMs: (l['start'] ?? 0) as int,
                text: (l['value'] ?? '') as String,
              ),
            )
            .toList();
      } catch (_) {
        return [];
      }
    }

    final cached = await readCache();
    if (!online || cached.isNotEmpty) return cached;
    final fetchedAt = sp.getInt('lyrics_empty_$songId');
    if (fetchedAt != null &&
        DateTime.now().difference(
              DateTime.fromMillisecondsSinceEpoch(fetchedAt),
            ) <
            const Duration(hours: 24)) {
      return cached;
    }

    List<({int startMs, String text})> fetched = [];
    try {
      final r = await _get('getLyricsBySongId.view', {'id': songId});
      final resp = _unwrap(r);
      final structured = resp['lyricsList']?['structuredLyrics'] as List? ?? [];
      if (structured.isNotEmpty) {
        final sl = structured[0] as Map<String, dynamic>;
        final lines = sl['line'] as List? ?? [];
        fetched = lines
            .whereType<Map<String, dynamic>>()
            .map(
              (l) => (
                startMs: (l['start'] ?? 0) as int,
                text: (l['value'] ?? '') as String,
              ),
            )
            .toList();
        await (_lyricsWrite = _lyricsWrite.then((_) async {
          try {
            final m =
                jsonDecode(sp.getString('lyrics_cache_json') ?? '{}')
                    as Map<String, dynamic>;
            m[songId] = [
              for (final line in fetched)
                {'start': line.startMs, 'value': line.text},
            ];
            await sp.setString('lyrics_cache_json', jsonEncode(m));
          } catch (_) {}
        }));
      }
      if (fetched.isEmpty) {
        await sp.setInt(
          'lyrics_empty_$songId',
          DateTime.now().millisecondsSinceEpoch,
        );
      }
    } catch (_) {
      // 网络失败：读缓存兜底（离线仍可看）
      return readCache();
    }
    if (fetched.isEmpty) return readCache(); // 在线也没歌词：缓存里可能有
    return fetched;
  }

  // ---- persisted settings -------------------------------------------------
  static Future<void> saveConn(
    String server,
    String user,
    String password,
  ) async {
    final sp = await SharedPreferences.getInstance();
    await sp.setString('server', server);
    await sp.setString('user', user);
    await sp.setString('password', password);
  }

  /// 上次连接成功的标记（v2.9.7）：启动时读到就静默自动回连一次，
  /// 成功恢复「已连接」态——app 进程被杀后连接无从保持，这是
  /// 「只要不断就一直连」在重启场景的等价实现。
  static Future<bool> wasConnected() async {
    final sp = await SharedPreferences.getInstance();
    return sp.getBool('was_connected') ?? false;
  }

  static Future<void> setWasConnected(bool v) async {
    final sp = await SharedPreferences.getInstance();
    await sp.setBool('was_connected', v);
  }

  static Future<Subsonic?> load() async {
    final sp = await SharedPreferences.getInstance();
    final s = sp.getString('server');
    if (s == null || s.isEmpty) return null;
    return Subsonic(
      server: s.endsWith('/') ? s.substring(0, s.length - 1) : s,
      user: sp.getString('user') ?? '',
      password: sp.getString('password') ?? '',
    );
  }
}

List<Song> _decodeCachedSongs(Map<String, dynamic> input) {
  final arr = jsonDecode(input['raw'] as String) as List;
  final server = input['server'] as String;
  final user = input['user'] as String;
  final password = input['password'] as String;
  final songs = arr
      .map(
        (entry) => Song.fromJson(
          entry as Map<String, dynamic>,
          server,
          user,
          password,
        ),
      )
      .toList();
  final order = input['order'] as List<String>;
  if (order.isNotEmpty) {
    final idx = {for (var i = 0; i < order.length; i++) order[i]: i};
    songs.sort((a, b) {
      final ia = idx[a.id], ib = idx[b.id];
      if (ia == null && ib == null) return 0;
      if (ia == null) return -1;
      if (ib == null) return 1;
      return ia.compareTo(ib);
    });
  }
  return songs;
}

Uri _streamUri(String server, String user, String password, String songId) {
  final base = server.endsWith('/')
      ? server.substring(0, server.length - 1)
      : server;
  return Uri.parse('$base/rest/stream.view').replace(
    queryParameters: {
      'u': user,
      'v': '1.16.1',
      'c': 'mini_player',
      'f': 'json',
      'id': songId,
      'p': password,
    },
  );
}

class Song {
  final String id, title, artist, album;
  final String? coverId;
  final int? duration; // seconds
  final int? size; // 文件字节数（v2.9.66 离线孤儿文件配对修复用）
  final String? created; // ISO 入库时间（Navidrome search3 返回，新歌排序用）
  String streamUrl; // 可写：云占位曲懒解析出直链后写回队列条目
  Song({
    required this.id,
    required this.title,
    required this.artist,
    required this.album,
    this.coverId,
    this.duration,
    this.size,
    this.created,
    required this.streamUrl,
  });

  factory Song.fromJson(
    Map<String, dynamic> s,
    String server,
    String user,
    String password,
  ) {
    final id = s['id'] as String;
    final stream = server.isEmpty
        ? ''
        : _streamUri(server, user, password, id).toString();
    return Song(
      id: id,
      title: (s['title'] ?? '') as String,
      artist: (s['artist'] ?? '') as String,
      album: (s['album'] ?? '') as String,
      coverId: s['coverArt'] as String?,
      duration: s['duration'] as int?,
      size: (s['size'] as num?)?.toInt(),
      created: s['created'] as String?,
      // v2.9.24 播放状态恢复：队列序列化时带出的懒解析直链优先（云占位曲），
      // 没有时回退按当前登录信息拼标准 stream URL
      streamUrl: (s['streamUrl'] as String?) ?? stream,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'artist': artist,
    'album': album,
    if (coverId != null) 'coverArt': coverId,
    if (duration != null) 'duration': duration,
    if (size != null) 'size': size,
    if (created != null) 'created': created,
    if (streamUrl.isNotEmpty && !streamUrl.contains('stream.view'))
      'streamUrl': streamUrl, // 云占位曲懒解析出的直链（恢复播放态用）
  };
}
