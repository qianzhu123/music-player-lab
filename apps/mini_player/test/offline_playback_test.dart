import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart';
import 'package:mini_player/audio_handler.dart';
import 'package:mini_player/cover_store.dart';
import 'package:mini_player/offline_store.dart';
import 'package:mini_player/subsonic.dart';
import 'package:mini_player/toast.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _LoopbackHttpOverrides extends HttpOverrides {}

class _RecordingPlayer extends AudioPlayer {
  final sources = <String>[];

  @override
  Future<Duration?> setFilePath(
    String filePath, {
    dynamic tag,
    Duration? initialPosition,
    bool preload = true,
  }) async {
    sources.add(filePath);
    return const Duration(seconds: 3);
  }

  @override
  Future<Duration?> setAudioSource(
    AudioSource audioSource, {
    int? initialIndex,
    Duration? initialPosition,
    bool preload = true,
  }) async {
    sources.add('remote');
    throw StateError('network unavailable');
  }

  @override
  Future<void> play() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory dir;
  setUpAll(() async {
    dir = await Directory('.dart_tool').createTemp('offline-test-');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => dir.absolute.path,
        );
  });
  tearDownAll(() => dir.delete(recursive: true));

  test('offline playback keeps the downloaded audio source', () async {
    SharedPreferences.setMockInitialValues({});
    final local = File('${dir.absolute.path}/offline_songs/song.mp3');
    await local.create(recursive: true);
    await local.writeAsBytes([1]);
    final player = _RecordingPlayer();
    final handler = AudioHandler(player)
      ..client = Subsonic(server: 'http://localhost', user: 'u', password: 'p');
    await handler.playNow([
      Song(
        id: 'song',
        title: 'Song',
        artist: 'Artist',
        album: '',
        streamUrl: 'http://localhost/song.mp3',
      ),
    ], 0);
    expect(player.sources, [local.path]);
    expect(handler.playError.value, isNull);
  });

  test(
    'library audio, both cover sizes and lyrics survive server shutdown',
    () async {
      await HttpOverrides.runWithHttpOverrides(() async {
        SharedPreferences.setMockInitialValues({OfflineStore.maxBytesKey: 1});
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        final prefs = await SharedPreferences.getInstance();
        final songJson = {
          'id': 'downloaded',
          'title': 'Downloaded',
          'coverArt': 'art',
        };
        final calls = <String, int>{};
        server.listen((request) async {
          final endpoint = request.uri.pathSegments.last;
          calls.update(endpoint, (count) => count + 1, ifAbsent: () => 1);
          final response = request.response;
          final query = request.uri.queryParameters;
          if (endpoint == 'stream.view') {
            expect(query['p'], 'a&b+#');
            if (query['id'] == 'broken') {
              response.headers.contentType = ContentType.json;
              response.write('{"error":"unavailable"}');
            } else {
              response.headers.set('content-type', 'audio/mpeg');
              response.add([73, 68, 51, 1, 2, 3, 4]);
            }
          } else if (endpoint == 'getCoverArt.view') {
            response.headers.set('content-type', 'image/png');
            response.add(
              base64Decode(
                'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+XbRkAAAAASUVORK5CYII=',
              ),
            );
          } else {
            response.headers.contentType = ContentType.json;
            final body = switch (endpoint) {
              'search3.view' => {
                'searchResult3': {
                  'song': query['songOffset'] == '0'
                      ? List.generate(
                          500,
                          (i) => {'id': 'entry-$i', 'title': '$i'},
                        )
                      : [songJson],
                },
              },
              'getLyricsBySongId.view' => {
                'lyricsList': {
                  'structuredLyrics': [
                    {
                      'line': [
                        {'start': 1200, 'value': 'A cached line'},
                      ],
                    },
                  ],
                },
              },
              _ => <String, dynamic>{},
            };
            response.write(
              jsonEncode({
                'subsonic-response': {'status': 'ok', ...body},
              }),
            );
          }
          await response.close();
        });

        final client = Subsonic(
          server: 'http://127.0.0.1:${server.port}',
          user: 'test',
          password: 'a&b+#',
        )..online = true;
        List<Song>? published;
        client.onLibraryLoaded = (songs) => published = songs;
        final library = await client.allSongs();
        expect(library.length, 501);
        expect(calls['search3.view'], 2);
        expect(published, same(library));
        final song = library.singleWhere((song) => song.id == 'downloaded');
        final broken = Song.fromJson(
          {'id': 'broken', 'title': 'Broken'},
          client.server,
          client.user,
          client.password,
        );
        await OfflineStore.protectLibrary([song, broken]);
        expect(await OfflineStore.downloadAll([song, broken], (_, _, _) {}), 1);
        expect(await OfflineStore.downloadAll([song], (_, _, _) {}), 0);
        expect(calls['stream.view'], 2);
        expect(await OfflineStore.exists(broken.id), isFalse);
        await CoverStore.prefetchAll([song], client);
        final lyrics = [(startMs: 1200, text: 'A cached line')];
        expect(
          await Future.wait([client.lyrics(song.id), client.lyrics('entry-0')]),
          [lyrics, lyrics],
        );
        await server.close(force: true);
        expect(client.online, isTrue);
        expect((await client.allSongs()).length, 501);
        expect(client.online, isFalse);
        expect(await OfflineStore.exists(song.id), isTrue);
        expect(await CoverStore.fileOf('art', 120), isNotNull);
        expect(await CoverStore.fileOf('art', 500), isNotNull);
        expect(await client.lyrics(song.id), [
          (startMs: 1200, text: 'A cached line'),
        ]);
        expect(await client.lyrics('entry-0'), lyrics);
        expect(prefs.getString('songs_cache_json'), isNotNull);
        expect(
          await File('${dir.path}/offline_songs/broken.mp3').exists(),
          isFalse,
        );
      }, _LoopbackHttpOverrides());
    },
  );

  testWidgets('root overlay toast text has no inherited underline', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showAppToast(context, 'Connected'),
              child: const Text('Connect'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Connect'));
    await tester.pumpAndSettle();
    final richText = tester.widget<RichText>(
      find.descendant(
        of: find.text('Connected'),
        matching: find.byType(RichText),
      ),
    );
    expect(richText.text.style?.decoration, TextDecoration.none);
    await tester.pump(const Duration(seconds: 3));
  });
}
