import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

/// Self-hosted update check.
///
/// Server side is a single static file: {updateUrlBase}/version.json
/// {
///   "versionCode": 3,            // int, must exceed the installed one
///   "versionName": "1.1.0",
///   "apk": "mini-player-v1.1.apk", // file name under the same base URL
///   "notes": "修复了..."
/// }
class UpdateInfo {
  final int versionCode;
  final String versionName;
  final String apkUrl;
  final String notes;
  UpdateInfo(this.versionCode, this.versionName, this.apkUrl, this.notes);
}

/// Baked-in versionCode. Keep in sync with pubspec.yaml `version: X.Y.Z+N`.
/// (package_info_plus hung/threw in release builds, so we avoid it here.)
const int kAppVersionCode = 37;

/// Baked-in versionName. Keep in sync with pubspec.yaml `version: X.Y.Z+N`.
const String kAppVersionName = '2.9.15';

/// Returns [UpdateInfo] when the server hosts a newer version, else null.
/// updateUrlBase is derived from the Navidrome server address: same host,
/// port 45330 (the tiny updater file server).
Future<UpdateInfo?> checkForUpdate(String navidromeServer) async {
  try {
    final u = Uri.parse(navidromeServer);
    final base = '${u.scheme}://${u.host}:45330';
    final r = await http
        .get(Uri.parse('$base/version.json'))
        .timeout(const Duration(seconds: 5));
    print('[updater] http ${r.statusCode}: ${r.body.substring(0, r.body.length.clamp(0, 120))}');
    if (r.statusCode != 200) return null;
    final j = json.decode(r.body);
    final remote = j['versionCode'] as int?;
    if (remote == null) return null;
    final local = kAppVersionCode;
    print('[updater] remote=$remote local=$local');
    if (remote <= local) return null;
    return UpdateInfo(
      remote,
      j['versionName'] as String? ?? '?',
      '$base/${j['apk'] as String}',
      j['notes'] as String? ?? '',
    );
  } catch (_) {
    return null; // updater must never block app usage
  }
}

/// Downloads the APK to a temp dir, returns the file path.
Future<String> downloadApk(String url, void Function(int, int) onProgress) async {
  final dir = await getTemporaryDirectory();
  final dest = File('${dir.path}/${Uri.parse(url).pathSegments.last}');
  final client = http.Client();
  try {
    final req = http.Request('GET', Uri.parse(url));
    final resp = await client.send(req).timeout(const Duration(seconds: 30));
    final total = resp.contentLength ?? 0;
    final sink = dest.openWrite();
    var got = 0;
    await for (final chunk in resp.stream) {
      got += chunk.length;
      sink.add(chunk);
      onProgress(got, total);
    }
    await sink.close();
    return dest.path;
  } finally {
    client.close();
  }
}
