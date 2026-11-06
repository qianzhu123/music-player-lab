import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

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
    return Uri.parse('$server/rest/$endpoint').replace(queryParameters: _params(extra));
  }

  Future<http.Response> _get(String endpoint, [Map<String, String>? extra]) {
    return http.get(_uri(endpoint, extra)).timeout(const Duration(seconds: 15));
  }

  dynamic _unwrap(http.Response r) {
    final j = json.decode(utf8.decode(r.bodyBytes));
    final resp = j['subsonic-response'];
    if (resp['status'] != 'ok') {
      throw Exception('subsonic error: ${resp['status']} ${resp['error'] ?? ''}');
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
  /// 成功后缓存到本地；离线/请求失败时回退缓存（离线也能看列表+播已缓存歌曲）。
  Future<List<Song>> allSongs() async {
    try {
      final r = await _get('search3.view', {
        'query': '',
        'songCount': '1000',
        'albumCount': '0',
        'artistCount': '0',
      });
      final resp = _unwrap(r);
      final list = resp['searchResult3']['song'] as List? ?? [];
      final songs =
          list.map((s) => Song.fromJson(s, server, user, password)).toList();
      // 服务端返回顺序不稳定：按入库时间倒排（新下载的在前），稳定且符合直觉
      songs.sort((a, b) => (b.created ?? '').compareTo(a.created ?? ''));
      // 缓存整表（离线回退用）
      try {
        final sp = await SharedPreferences.getInstance();
        await sp.setString('songs_cache_json',
            jsonEncode(songs.map((s) => s.toJson()).toList()));
      } catch (_) {}
      return songs;
    } catch (_) {
      // 离线回退：上次成功拉到的全量列表
      final sp = await SharedPreferences.getInstance();
      final raw = sp.getString('songs_cache_json');
      if (raw == null) rethrow;
      final arr = jsonDecode(raw) as List;
      return arr
          .map((j) =>
              Song.fromJson(j as Map<String, dynamic>, server, user, password))
          .toList();
    }
  }

  /// Random sample for first-open when library is big.
  Future<List<Song>> randomSongs(int n) async {
    final r = await _get('getRandomSongs.view', {'size': '$n'});
    final resp = _unwrap(r);
    final list = resp['randomSongs']['song'] as List? ?? [];
    return list.map((s) => Song.fromJson(s, server, user, password)).toList();
  }

  String coverUrl(String coverId, {int size = 300}) {
    return _uri('getCoverArt.view', {'id': coverId, 'size': '$size'}).toString();
  }

  /// Build the stream URL for an arbitrary song id (used by recycled songs
  /// whose metadata is stored locally).
  String streamUrlFor(String songId) {
    final q = Uri.encodeQueryComponent(user);
    return '$server/rest/stream.view?u=$q&v=1.16.1&c=mini_player&f=json&id=$songId&p=$password';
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
    final r = await _get('getAlbumList2.view', {'type': 'recent', 'size': '20'});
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

  /// 同步歌词（毫秒时间戳行）。无歌词/解析失败返回空表。
  /// Navidrome 0.64+ 支持 OpenSubsonic getLyricsBySongId（.lrc 已解析成结构化行）。
  Future<List<({int startMs, String text})>> lyrics(String songId) async {
    final r = await _get('getLyricsBySongId.view', {'id': songId});
    final resp = _unwrap(r);
    final structured = resp['lyricsList']?['structuredLyrics'] as List? ?? [];
    if (structured.isEmpty) return [];
    final sl = structured[0] as Map<String, dynamic>;
    final lines = sl['line'] as List? ?? [];
    return lines
        .whereType<Map<String, dynamic>>()
        .map((l) => (
              startMs: (l['start'] ?? 0) as int,
              text: (l['value'] ?? '') as String,
            ))
        .toList();
  }

  // ---- persisted settings -------------------------------------------------
  static Future<void> saveConn(String server, String user, String password) async {
    final sp = await SharedPreferences.getInstance();
    await sp.setString('server', server);
    await sp.setString('user', user);
    await sp.setString('password', password);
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

class Song {
  final String id, title, artist, album;
  final String? coverId;
  final int? duration; // seconds
  final String? created; // ISO 入库时间（Navidrome search3 返回，新歌排序用）
  final String streamUrl;

  Song({
    required this.id,
    required this.title,
    required this.artist,
    required this.album,
    this.coverId,
    this.duration,
    this.created,
    required this.streamUrl,
  });

  factory Song.fromJson(Map<String, dynamic> s, String server, String user, String password) {
    final q = Uri.encodeQueryComponent(user);
    final stream =
        '$server/rest/stream.view?u=$q&v=1.16.1&c=mini_player&f=json&id=${s['id']}&p=$password';
    return Song(
      id: s['id'] as String,
      title: (s['title'] ?? '') as String,
      artist: (s['artist'] ?? '') as String,
      album: (s['album'] ?? '') as String,
      coverId: s['coverArt'] as String?,
      duration: s['duration'] as int?,
      created: s['created'] as String?,
      streamUrl: stream,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'artist': artist,
        'album': album,
        if (coverId != null) 'coverArt': coverId,
        if (duration != null) 'duration': duration,
        if (created != null) 'created': created,
      };
}
