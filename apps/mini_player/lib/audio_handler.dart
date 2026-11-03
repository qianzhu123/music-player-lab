import 'package:audio_service/audio_service.dart';
import 'package:just_audio/just_audio.dart';
import 'subsonic.dart';

/// Bridges just_audio to the Android notification/lockscreen media session.
class AudioHandler extends BaseAudioHandler with SeekHandler {
  final AudioPlayer player;
  List<Song> songQueue = [];
  int index = -1;

  AudioHandler(this.player) {
    player.playerStateStream.listen((ps) {
      final playing = ps.playing;
      final state = ps.processingState;
      if (state == ProcessingState.completed) {
        _playAt(index + 1); // auto-advance
        return;
      }
      playbackState.add(playbackState.value.copyWith(
        controls: [
          MediaControl.skipToPrevious,
          if (playing) MediaControl.pause else MediaControl.play,
          MediaControl.skipToNext,
        ],
        systemActions: const {MediaAction.seek},
        processingState: switch (state) {
          ProcessingState.idle => AudioProcessingState.idle,
          ProcessingState.loading => AudioProcessingState.loading,
          ProcessingState.buffering => AudioProcessingState.buffering,
          ProcessingState.ready => AudioProcessingState.ready,
          ProcessingState.completed => AudioProcessingState.completed,
        },
        playing: playing,
        updatePosition: player.position,
      ));
    });
  }

  static Future<AudioHandler> init(AudioPlayer player) async {
    return await AudioService.init(
      builder: () => AudioHandler(player),
      config: const AudioServiceConfig(
        androidNotificationChannelId: 'com.qianzhu.mini_player.audio',
        androidNotificationChannelName: '音乐播放',
        androidNotificationOngoing: true,
        androidStopForegroundOnPause: true,
      ),
    );
  }

  /// Tap-to-play from the list: replaces queue with [songs] and plays [index].
  Future<void> playNow(List<Song> songs, int index) async {
    songQueue = songs;
    this.index = index;
    await _playAt(index);
  }

  Future<void> _playAt(int i) async {
    if (i < 0 || i >= songQueue.length) return; // end of queue
    index = i;
    final song = songQueue[i];
    mediaItem.add(MediaItem(
      id: song.id,
      title: song.title,
      artist: song.artist,
      album: song.album,
      duration: song.duration != null ? Duration(seconds: song.duration!) : null,
    ));
    try {
      await player.setUrl(song.streamUrl);
      await player.play();
      scrobble(song.id);
    } catch (_) {
      // network hiccup: skip forward after a moment
      await Future.delayed(const Duration(seconds: 1));
      if (songQueue.isNotEmpty) await _playAt(i + 1);
    }
  }

  Future<void> scrobble(String id) async {}

  @override
  Future<void> skipToNext() async => _playAt(index + 1);

  @override
  Future<void> skipToPrevious() async => _playAt(index - 1);

  @override
  Future<void> play() async => player.play();

  @override
  Future<void> pause() async => player.pause();

  @override
  Future<void> seek(Duration position) async => player.seek(position);
}
