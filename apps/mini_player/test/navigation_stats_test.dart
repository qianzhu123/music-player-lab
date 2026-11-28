import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:mini_player/audio_handler.dart';
import 'package:mini_player/background_store.dart';
import 'package:mini_player/custom_audio_page.dart';
import 'package:mini_player/home_page.dart';
import 'package:mini_player/main.dart' show MiniPlayerApp;
import 'package:mini_player/mine_page.dart';
import 'package:mini_player/play_stats.dart';
import 'package:mini_player/playlist_page.dart';
import 'package:mini_player/player_bar.dart' show setHandlerRef;
import 'package:mini_player/search_download.dart';
import 'package:mini_player/subsonic.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _LoopbackHttpOverrides extends HttpOverrides {}

class _TestLibrary extends Subsonic {
  _TestLibrary() : super(server: 'http://localhost', user: 'u', password: 'p');

  int libraryReads = 0;
  Future<List<Song>>? pendingLibrary;

  @override
  Future<List<Song>> allSongs() async {
    libraryReads++;
    return pendingLibrary ?? <Song>[];
  }
}

Future<void> _checkOfflineSearch(
  WidgetTester tester,
  _TestLibrary client,
) async {
  final player = AudioPlayer();
  await tester.pumpWidget(
    MaterialApp(
      home: HomePage(
        client: client,
        handler: AudioHandler(player),
        connected: client.online,
        connecting: false,
        onConnect: () {},
      ),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.byTooltip('搜索下载新歌'));
  await tester.pumpAndSettle();
  expect(find.widgetWithText(AlertDialog, '无法搜索'), findsOneWidget);
  expect(find.byType(SearchDownloadPage), findsNothing);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('cached local playlist opens and returns without a refresh', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'playlists_json':
          '[{"id":"local","name":"Saved mix","songIds":["cached"]}]',
      'songs_cache_json': '[{"id":"cached","title":"Cached song"}]',
    });
    final client = _TestLibrary()
      ..online = true
      ..pendingLibrary = Completer<List<Song>>().future;
    await tester.pumpWidget(
      MaterialApp(
        home: PlaylistListPage(
          client: client,
          handler: AudioHandler(AudioPlayer()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Saved mix'));
    await tester.pumpAndSettle();
    expect(find.text('Cached song'), findsOneWidget);
    expect(client.libraryReads, 0);

    await tester.pageBack();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    expect(find.byType(PlaylistDetailPage), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.byType(PlaylistDetailPage), findsNothing);
    expect(find.text('Saved mix'), findsOneWidget);
    expect(client.libraryReads, 0);
  });

  test('large cached library decodes off the UI isolate', () async {
    final entries = [
      for (var i = 0; i < 4000; i++)
        {'id': 'song-$i', 'title': 'Cached song $i', 'artist': 'Artist'},
    ];
    SharedPreferences.setMockInitialValues({
      'songs_cache_json': jsonEncode(entries),
      'songs_cache_order': [for (var i = 3999; i >= 0; i--) 'song-$i'],
    });
    final client = Subsonic(
      server: 'http://localhost:4533',
      user: 'u',
      password: 'p',
    );

    final songs = await client.cachedSongs();

    expect(songs, hasLength(4000));
    expect(songs.first.id, 'song-3999');
    expect(songs.last.id, 'song-0');
    expect(songs.first.streamUrl, contains('id=song-3999'));
  });

  testWidgets('wallpaper routes overlap only during the transition', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'server': 'http://localhost:4533',
      'songs_cache_json': '[{"id":"cached","title":"Cached song"}]',
    });
    final dir = Directory('.dart_tool').createTempSync('wallpaper-test-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    messenger.setMockMethodCallHandler(channel, (_) async => dir.absolute.path);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    addTearDown(() => BackgroundStore.active.value = null);
    final handler = AudioHandler(AudioPlayer());
    setHandlerRef(handler);
    await tester.pumpWidget(MiniPlayerApp(handler: handler));
    await tester.runAsync(() async {
      await Directory('${dir.path}/backgrounds').create(recursive: true);
    });
    await tester.pumpAndSettle();
    BackgroundStore.active.value = 'wallpaper.jpg';
    await tester.pumpAndSettle();

    await tester.tap(find.text('本地曲库'));
    await tester.pump();
    await tester.pumpAndSettle();
    expect(find.byType(LibraryPage), findsOneWidget);
    expect(find.byType(HomePage), findsNothing);
    await tester.enterText(find.byType(TextField), 'Cached');
    await tester.pump();
    expect(find.text('Cached song'), findsOneWidget);

    await tester.pageBack();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    expect(find.byType(HomePage), findsOneWidget);
    expect(find.byType(LibraryPage), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.byType(HomePage), findsOneWidget);
    expect(find.byType(LibraryPage), findsNothing);
  });

  testWidgets(
    'local library shows cached songs while server refresh is pending',
    (tester) async {
      SharedPreferences.setMockInitialValues({
        'songs_cache_json': '[{"id":"cached","title":"Cached song"}]',
      });
      final refresh = Completer<List<Song>>();
      final client = _TestLibrary()
        ..online = true
        ..pendingLibrary = refresh.future;
      await tester.pumpWidget(
        MaterialApp(
          home: LibraryPage(
            client: client,
            handler: AudioHandler(AudioPlayer()),
            connected: true,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(client.libraryReads, 1);
      expect(find.text('Cached song'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'missing');
      await tester.pump();
      expect(find.text('Cached song'), findsNothing);
      final replacement = Song.fromJson(
        {'id': 'new', 'title': 'Missing from cache'},
        '',
        '',
        '',
      );
      refresh.complete([replacement]);
      await tester.pumpAndSettle();
      expect(find.text('Missing from cache'), findsOneWidget);
    },
  );

  testWidgets('quickly leaving the library skips its automatic refresh', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'songs_cache_json': '[{"id":"cached","title":"Cached song"}]',
    });
    final client = _TestLibrary()..online = true;
    final handler = AudioHandler(AudioPlayer());
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        home: const Scaffold(body: Text('Home')),
      ),
    );
    navigator.currentState!.push(
      LocalMusicRoute<void>(
        builder: (_) =>
            LibraryPage(client: client, handler: handler, connected: true),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    expect(client.libraryReads, 0);
    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    expect(find.text('Home'), findsOneWidget);
    expect(client.libraryReads, 0);
  });

  testWidgets('custom audio loads songs only when opening the picker', (
    tester,
  ) async {
    final client = _TestLibrary()..online = true;
    final handler = AudioHandler(AudioPlayer());
    await tester.pumpWidget(
      MaterialApp(
        home: MinePage(client: client, handler: handler),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('自定义音频'));
    await tester.pumpAndSettle();
    expect(find.byType(CustomAudioPage), findsOneWidget);
    expect(client.libraryReads, 0);
    await tester.pageBack();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    expect(find.byType(CustomAudioPage), findsOneWidget);
    expect(find.byType(MinePage), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.byType(MinePage), findsOneWidget);
    expect(client.libraryReads, 0);

    final pending = Completer<List<Song>>();
    client.pendingLibrary = pending.future;
    await tester.tap(find.text('自定义音频'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('裁剪片段'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('点按选择要裁剪的歌'));
    await tester.pump();
    expect(client.libraryReads, 1);
    await tester.pageBack();
    await tester.pumpAndSettle();
    pending.complete([
      Song.fromJson({'id': 'cached', 'title': 'Cached song'}, '', '', ''),
    ]);
    await tester.pumpAndSettle();
    expect(find.byType(MinePage), findsOneWidget);
    expect(find.text('选择歌曲'), findsNothing);
  });

  testWidgets('offline search opens a dialog without navigating', (
    tester,
  ) async {
    await _checkOfflineSearch(tester, _TestLibrary());
  });

  testWidgets('Android network loss overrides a stale online flag', (
    tester,
  ) async {
    const channel = MethodChannel('mini_player/network');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'hasActiveNetwork');
      return false;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await _checkOfflineSearch(tester, _TestLibrary()..online = true);
  });

  testWidgets('opening and closing recents reads only the cached library', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'ps_recent': '[{"id":"cached"},{"id":"deleted"}]',
      'songs_cache_json': '[{"id":"cached","title":"Saved song"}]',
    });
    final library = _TestLibrary()..online = true;
    final player = AudioPlayer();
    await tester.pumpWidget(
      MaterialApp(
        home: MinePage(client: library, handler: AudioHandler(player)),
      ),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('最近播放'), 250);
    await tester.tap(find.text('最近播放'));
    await tester.pumpAndSettle();
    expect(find.text('Saved song'), findsOneWidget);
    expect(find.byType(RecentPlayPage), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.byType(MinePage), findsOneWidget);
    expect(library.libraryReads, 0);
  });

  test('old counts reset once and old snapshots cannot restore them', () async {
    SharedPreferences.setMockInitialValues({
      'ps_plays': '{"song":120000}',
      'ps_total_plays': 120000,
      'ps_total_seconds': 60,
      'ps_recent': '[{"id":"song","ts":100}]',
    });
    expect(await PlayStats.allPlays(), isEmpty);
    expect(await PlayStats.totalPlays(), 0);
    expect(await PlayStats.totalSeconds(), 60);
    expect(await PlayStats.recent(), [
      {'id': 'song', 'ts': 100},
    ]);

    await HttpOverrides.runWithHttpOverrides(() async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final posted = <Map<String, dynamic>>[];
      var tagged = false;
      server.listen((request) async {
        if (request.method == 'GET') {
          expect(request.uri.queryParameters['play_count_epoch'], '2.9.68');
          request.response.write(
            jsonEncode({
              'merged': {
                if (tagged) 'play_count_epoch': '2.9.68',
                'plays': {'song': tagged ? 2 : 120000},
              },
            }),
          );
        } else {
          final body =
              jsonDecode(await utf8.decoder.bind(request).join()) as Map;
          posted.add(body['snapshot'] as Map<String, dynamic>);
        }
        await request.response.close();
      });

      final base = 'http://127.0.0.1:${server.port}';
      expect(await PlayStats.syncFromServer(base), 0);
      expect(await PlayStats.totalPlays(), 0);
      expect(posted.single['play_count_epoch'], '2.9.68');

      await Future.wait([
        PlayStats.addPlay('song'),
        PlayStats.addPlay('another'),
      ]);
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      expect(await PlayStats.totalPlays(), 2);
      expect(await PlayStats.allPlays(), {'song': 1, 'another': 1});

      tagged = true;
      expect(await PlayStats.syncFromServer(base), 1);
      expect(await PlayStats.totalPlays(), 3);
      expect(await PlayStats.syncFromServer(base), 0);
      expect(await PlayStats.totalPlays(), 3);
    }, _LoopbackHttpOverrides());
  });
}
