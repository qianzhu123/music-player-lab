import 'dart:async';
import 'dart:convert';
import 'dart:io' show File, FileSystemException;
import 'dart:math';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' show Color;
import 'package:just_audio/just_audio.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'cover_store.dart';
import 'offline_store.dart';
import 'play_stats.dart';
import 'subsonic.dart';

/// 播放模式：顺序 / 随机 / 单曲循环。
enum PlayMode { sequence, shuffle, repeatOne }

/// Bridges just_audio to the Android notification/lockscreen media session.
class AudioHandler extends BaseAudioHandler with SeekHandler {
  final AudioPlayer player;
  List<Song> songQueue = [];
  int index = -1;
  Subsonic? client; // set after login; used for scrobble + cover art

  /// 当前播放模式（UI 用 ValueListenableBuilder 监听）。
  final ValueNotifier<PlayMode> playMode = ValueNotifier(PlayMode.sequence);

  /// 统计数据变化（总次数/总时长），UI 监听刷新。
  final ValueNotifier<int> statsVersion = ValueNotifier(0);

  /// 队列内容变化（UI 队列抽屉监听）。
  final ValueNotifier<int> queueVersion = ValueNotifier(0);

  /// 单曲播放失败提示（UI 弹 toast 用；null=无）。
  final ValueNotifier<String?> playError = ValueNotifier(null);

  /// 云歌单懒解析钩子（v2.9.12）：播到 streamUrl 为空的占位曲（未入库的
  /// 云平台歌）时调它拿直链；null/空=解不出（VIP），自动跳下一首。
  Future<String?> Function(Song song)? urlResolver;
  int _cloudSkipStreak = 0; // 连续跳过计数（全 VIP 歌单防打转：跳满 30 停）

  /// 播放倍速（v2.9.20）：支持任意合法值 0.25–4.0，持久化跨会话。
  final ValueNotifier<double> speed = ValueNotifier(1.0);

  /// 设置倍速并立即生效（切歌不重置——just_audio 的 speed 独立于音源）。
  Future<void> setSpeed(double v) async {
    final clamped = v.clamp(0.25, 4.0);
    speed.value = clamped;
    await player.setSpeed(clamped);
    final sp = await SharedPreferences.getInstance();
    await sp.setDouble('playback_speed', clamped);
  }

  /// 启动时恢复上次倍速（init 时调用，player 就绪前设置也安全）。
  Future<void> _loadSpeed() async {
    try {
      final sp = await SharedPreferences.getInstance();
      final v = sp.getDouble('playback_speed') ?? 1.0;
      speed.value = v;
      await player.setSpeed(v);
    } catch (_) {}
  }

  Timer? _listenTimer; // 计听时长的秒级心跳
  StreamSubscription<Duration>? _posSub; // 80% 计次监听

  // 本次播放会话的 80% 计次状态（每次切歌重置）
  int _listenedMs = 0; // 单调推进的已听毫秒数（seek 跳变不计）
  Duration _lastPos = Duration.zero;
  bool _countedThisSession = false; // 本次会话已计次（只计 1 次）

  AudioHandler(this.player) {
    _loadMode();
    _loadSpeed(); // 恢复上次倍速
    _wipeLegacyCounts(); // v2.3.1：清除旧的“开始播放即计次”数据，改用 80% 规则重新计
    player.playerStateStream.listen((ps) {
      final playing = ps.playing;
      final state = ps.processingState;
      if (state == ProcessingState.completed) {
        _autoAdvance();
        return;
      }
      playbackState.add(
        playbackState.value.copyWith(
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
        ),
      );
    });
  }

  /// 一次性清除旧计次数据（旧规则=开始播放即计，数据不可信）。
  /// 带 done 标记：清过一次就不再清（否则每次启动都会把正常攒的次数删光）。
  static const _wipeDoneKey = 'legacy_counts_wiped_v2';
  Future<void> _wipeLegacyCounts() async {
    final sp = await SharedPreferences.getInstance();
    if (sp.getBool(_wipeDoneKey) == true) return;
    if (sp.getString('play_counts_json') != null ||
        (sp.getInt('total_play_count') ?? 0) > 0) {
      await sp.remove('play_counts_json');
      await sp.remove('total_play_count');
      statsVersion.value++;
    }
    await sp.setBool(_wipeDoneKey, true);
  }

  Future<void> _loadMode() async {
    final sp = await SharedPreferences.getInstance();
    final raw = sp.getString('play_mode');
    if (raw == PlayMode.shuffle.name) playMode.value = PlayMode.shuffle;
    if (raw == PlayMode.repeatOne.name) playMode.value = PlayMode.repeatOne;
  }

  /// 循环切换 顺序 → 随机 → 单曲循环，并持久化。
  Future<void> cyclePlayMode() async {
    final next =
        PlayMode.values[(playMode.value.index + 1) % PlayMode.values.length];
    playMode.value = next;
    final sp = await SharedPreferences.getInstance();
    await sp.setString('play_mode', next.name);
  }

  /// 播完自动接续的下一曲下标（-1 = 队列结束）。
  int _nextAutoIndex() {
    if (songQueue.isEmpty) return -1;
    switch (playMode.value) {
      case PlayMode.repeatOne:
        return index; // replay handled by seek(0) in _autoAdvance
      case PlayMode.shuffle:
        return songQueue.length == 1 ? 0 : Random().nextInt(songQueue.length);
      case PlayMode.sequence:
        return index + 1 < songQueue.length ? index + 1 : -1;
    }
  }

  void _autoAdvance() {
    if (playMode.value == PlayMode.repeatOne) {
      player.seek(Duration.zero);
      player.play();
      return;
    }
    final i = _nextAutoIndex();
    if (i == -1) {
      player.pause();
      player.seek(Duration.zero);
    } else {
      _playAt(i);
    }
  }

  static Future<AudioHandler> init(AudioPlayer player) async {
    return await AudioService.init(
      builder: () => AudioHandler(player),
      config: const AudioServiceConfig(
        androidNotificationChannelId: 'com.qianzhu.mini_player.audio',
        androidNotificationChannelName: '音乐播放',
        androidNotificationChannelDescription: '音悦正在播放通知与锁屏控制',
        // v2.9.47：白线稿音符小图标（drawable/ic_notification.xml）替代
        // 默认 mipmap/ic_launcher——通知栏/状态栏不再是彩色方块
        androidNotificationIcon: 'drawable/ic_notification',
        notificationColor: const Color(0xFF7C4DFF), // 与 App 主题紫一致
        androidNotificationOngoing: true,
        androidStopForegroundOnPause: true,
      ),
    );
  }

  /// Tap-to-play from the list: replaces queue with [songs] and plays [index].
  Future<void> playNow(List<Song> songs, int index) async {
    songQueue = songs;
    this.index = index;
    queueVersion.value++;
    await _playAt(index);
  }

  /// 从队列中移除一首（播放队列抽屉的删除按钮）。
  /// 删的是当前播放曲：只移除不停止（继续播完当前流）。
  Future<void> removeFromQueue(String songId) async {
    final i = songQueue.indexWhere((s) => s.id == songId);
    if (i == -1) return;
    songQueue.removeAt(i);
    if (i < index) index--; // 保持 index 仍指向当前曲
    queueVersion.value++;
  }

  /// 队列里点播某首（不重建队列，只跳过去）。
  Future<void> playFromQueue(String songId) async {
    final i = songQueue.indexWhere((s) => s.id == songId);
    if (i != -1) await _playAt(i);
  }

  Future<void> _playAt(int i) async {
    if (i < 0 || i >= songQueue.length) return; // end of queue
    index = i;
    final song = songQueue[i];
    _sourceLoaded = false;
    final selection = ++_playSelection;
    unawaited(_publishSong(song, selection));
    unawaited(_saveResumeState(positionMs: 0));
    String? localPath;
    try {
      // v2.9.61：id 未命中走标题索引兜底（Navidrome 重建库换 id 场景）
      localPath = await OfflineStore.pathOfSmart(
        song.id,
        title: song.title,
        artist: song.artist,
      );
      // v2.9.66：双双失手时按文件大小配对孤儿文件（2.9.61 前入库的
      // 旧 id 文件无索引，id 重建后永久失联——「还没下载到手机」的
      // 实际来源之一）。配对成功即改名绑定，此后正常命中。
      localPath ??= song.size != null
          ? await OfflineStore.repairOrphan(song)
          : null;
    } catch (_) {}
    // 云歌单占位曲（未入库、无直链）：懒解析一把，解出直链再播
    if (localPath == null &&
        !_offline() &&
        song.streamUrl.isEmpty &&
        song.id.startsWith('cloud_') &&
        urlResolver != null) {
      try {
        final url = await urlResolver!(song);
        if (url != null && url.isNotEmpty) {
          song.streamUrl = url; // 写回队列条目，下次播同一首不再解析
        }
      } catch (_) {}
    }
    // v2.9.62 失败归因修复：localPath != null 只说明「有本地文件」，
    // 不代表本次失败来自本地——在线拉流分支抛错时 localPath 仍是
    // 非 null，曾把网络失败误报成「本地文件读取失败」。用实际播放
    // 来源标记归因。
    if (selection != _playSelection) return;
    bool playedFromLocal = false;
    try {
      if (localPath != null) {
        // v2.9.51：本地文件存在但加载失败（文件损坏/IO 竞态）时不再直接
        // 报「本地文件读取失败」——删掉坏文件、localPath 置空，继续走
        // 下面的在线拉流分支（在线时重新下载，离线时查 LockCaching 缓存）。
        try {
          await player.setFilePath(localPath);
          playedFromLocal = true;
        } on PlayerInterruptedException {
          return;
        } catch (_) {
          if (selection != _playSelection) return;
          try {
            await File(localPath).delete();
          } catch (_) {}
          localPath = null;
        }
      }
      if (localPath == null) {
        if (_offline()) {
          // v2.9.47 纯离线（用户定调：离线播放绝不碰网络）：本地没有整曲文件
          // 时，查 LockCaching 已完整落盘的缓存直接播文件，绝不发起网络请求
          //（之前 LockCaching 离线仍先走网络 = 「Source error」根因）。
          // 注意 cacheFile 路径按 URL 哈希——用重拼后的当前地址查。
          _refreshStreamUrl(song);
          final file = await LockCachingAudioSource(
            Uri.parse(song.streamUrl),
          ).cacheFile;
          if (await file.exists()) {
            await player.setFilePath(file.path);
          } else {
            throw Exception('offline-no-audio');
          }
        } else {
          // 在线：streamUrl 可能带着旧服务器地址（电脑 IP 换了/换了 WiFi，
          // 曲库缓存里存的是当时拼的 URL）——与当前登录 server 主机不一致时
          // 按当前 client 重拼，否则「服务器明明在线却播放出错」。
          _refreshStreamUrl(song);
          // LockCachingAudioSource：边播边落盘，同一首第二次播（含离线）直接读缓存
          final source = LockCachingAudioSource(Uri.parse(song.streamUrl));
          try {
            await player.setAudioSource(source);
          } on PlayerInterruptedException {
            return;
          } catch (e) {
            if (selection != _playSelection) return;
            // 网络拉流失败（中途断开等）：查 LockCaching 已完整落盘的缓存文件，
            // 有就直接播文件；没有则换一个全新 source 重试一次（v2.9.49：
            // 首次点未播过的歌闪退——LockCaching 内部代理竞态，重开一个
            // source 即恢复，与用户实测「第二次点就正常」一致）
            var file = await source.cacheFile;
            if (!await file.exists()) {
              // 换全新 source 重试一次（成功则落回正常流程继续 play）
              try {
                await player.setAudioSource(
                  LockCachingAudioSource(Uri.parse(song.streamUrl)),
                );
              } on PlayerInterruptedException {
                return;
              } catch (_) {
                if (selection != _playSelection) return;
                file = await source.cacheFile;
                if (await file.exists()) {
                  await player.setFilePath(file.path);
                } else {
                  rethrow;
                }
              }
            } else {
              await player.setFilePath(file.path);
            }
          }
        }
      }
      if (selection != _playSelection) return;
      _sourceLoaded = true;
      _cloudSkipStreak = 0; // 成功播放即清零连续跳过计数
      if (localPath != null) {
        OfflineStore.touch(song.id); // LRU: 最近使用
      } else {
        // v2.9.46：开始播放就后台转存（不再等听完）——LockCaching 边播
        // 边落盘，切歌前缓存已有大半；importFile 有最短长度校验兜底。
        // 旧行为等 completed，中途切歌/跳歌 = 白播，离线库增长极慢。
        unawaited(_persistToOffline(song));
      }
      _armCountListener(song); // 听满 80% 才计次 + 提交服务器播放记录
      _startListenTimer();
      unawaited(
        player.play().catchError((Object error) async {
          if (selection != _playSelection || error is PlayerInterruptedException) {
            return;
          }
          _sourceLoaded = false;
          if (playedFromLocal && error is PlayerException && localPath != null) {
            try {
              await File(localPath).rename('$localPath.bad');
            } on FileSystemException {
              // Retry without altering a file that could not be quarantined.
            }
            if (selection == _playSelection &&
                !await File(localPath).exists()) {
              await _playAt(i);
              return;
            }
          }
          if (selection == _playSelection) {
            playError.value =
                '「${song.title}」播放失败（${_playFailReason(error, hasLocal: playedFromLocal)}）';
          }
        }),
      );
    } on PlayerInterruptedException {
      return;
    } catch (e) {
      if (selection != _playSelection) return;
      // 云歌单未入库曲（占位/VIP 解不出）：跳下一首让队列继续走
      // （连续跳满 30 停，防全 VIP 歌单无限打转）；
      // 本地曲库失败不跳片：停在当前曲，弹提示让用户自己决定。
      debugPrint('playAt failed: $e');
      if (song.id.startsWith('cloud_')) {
        _cloudSkipStreak++;
        if (_cloudSkipStreak >= 30) {
          _cloudSkipStreak = 0;
          playError.value = '「${song.title}」播放失败（连续多首不可播，已停止）';
          return;
        }
        playError.value = '「${song.title}」不可播放（VIP/无版权），已跳下一首';
        final i2 = _nextAutoIndex();
        if (i2 != -1 && i2 != i) {
          await _playAt(i2);
        } else if (i2 == -1) {
          player.pause();
        }
        return;
      }
      playError.value =
          '「${song.title}」播放失败（${_playFailReason(e, hasLocal: playedFromLocal)}）';
    }
  }

  /// 播完的歌转存离线曲库（v2.9.37）：等播完（processingState==completed）
  /// 后把 LockCaching 已完整落盘的缓存拷进 OfflineStore。
  Future<void> _persistToOffline(Song song) async {
    // v2.9.46：改为轮询转存（不再等 completed）。播放中途 LockCaching
    // 缓存文件就在增长，边播边试；切歌后本函数已拿到的文件引用不受
    // dispose 影响。轮询直到文件稳定（两次大小一致且 >64KB）或超时。
    try {
      final deadline = DateTime.now().add(const Duration(minutes: 30));
      int lastLen = -1;
      final file = await LockCachingAudioSource(Uri.parse(song.streamUrl)).cacheFile;
      while (DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(seconds: 5));
        if (!await file.exists()) continue;
        final len = await file.length();
        // 大小稳定（≥64KB）视为已完整，立即转存
        if (len >= 64 * 1024 && len == lastLen) {
          await OfflineStore.importFile(
            song.id,
            file,
            title: song.title,
            artist: song.artist,
          );
          return;
        }
        lastLen = len;
      }
    } catch (_) {}
  }

  /// 是否处于纯离线态：未连接，或 online 标志下的快速探活失败。
  /// v2.9.47：离线态下播放/歌词等一律不发起网络请求。
  bool _offline() {
    final c = client;
    return c == null || !c.online;
  }

  /// streamUrl 指向的服务器与当前登录不一致（电脑换 IP）时按当前重拼。
  void _refreshStreamUrl(Song song) {
    final c = client;
    if (c == null ||
        song.streamUrl.isEmpty ||
        !song.streamUrl.contains('stream.view')) {
      return;
    }
    if (Uri.tryParse(song.streamUrl)?.path.endsWith('/rest/stream.view') ==
        true) {
      song.streamUrl = c.streamUrlFor(song.id);
    }
  }

  int _playSelection = 0;

  Future<void> _publishSong(Song song, int selection) async {
    final coverId = song.coverId;
    final c = client;
    Uri? art;
    if (coverId != null) {
      final file =
          await CoverStore.fileOf(coverId, 500) ??
          await CoverStore.fileOf(coverId, 120);
      art = file?.uri;
      if (art == null && c != null && c.online) {
        art = Uri.parse(c.coverUrl(coverId, size: 500));
      }
    }
    if (selection != _playSelection) return;
    mediaItem.add(
      MediaItem(
        id: song.id,
        title: song.title,
        artist: song.artist,
        album: song.album,
        duration: song.duration == null
            ? null
            : Duration(seconds: song.duration!),
        artUri: art,
      ),
    );
  }

  /// 播放失败原因归类（v2.9.36）：此前一律报「无本地缓存且连不上服务器」，
  /// 但本地歌单的歌在连接正常时也可能失败（流中断/解码器错误），
  /// 误导用户去查连接。按异常与本地状态区分。
  /// v2.9.47：不再兜底成模糊的「连接正常但播放出错」——真实原因透传
  /// （用户报「重试也没用」却看不到具体错），HTTP 状态码单独归类。
  String _playFailReason(Object e, {required bool hasLocal}) {
    final raw = e.toString();
    final msg = raw.toLowerCase();
    if (hasLocal) return '本地文件读取失败';
    if (msg.contains('offline-no-audio')) {
      return '这首歌还没有下载到手机；联网后到「我的-一键离线下载」整库下载即可离线听';
    }
    if (msg.contains('socketexception') ||
        msg.contains('connection') ||
        msg.contains('timed out') ||
        msg.contains('timeout') ||
        msg.contains('connectionrefused') ||
        msg.contains('networkunreachable')) {
      return '本机无缓存且当前离线；联网后到「我的-一键离线下载」整库下载即可离线听';
    }
    if (msg.contains('404') || msg.contains('format')) return '音源不可用（404）';
    // v2.9.53：ExoPlayer「(code) Source error」= 拉流/解码中途失败（服务器
    // 瞬断、LockCaching 代理竞态等），与 v2.9.49 闪退同族——重试即恢复。
    // 明文提示用户点 toast 上的「重试」。
    if (msg.contains('source error')) {
      return '拉流中断（Source error），点「重试」通常可恢复';
    }
    // v2.9.47：明文带上原始错误码/类型，用户报障时能对上号
    return '播放出错：${raw.length > 80 ? raw.substring(0, 80) : raw}';
  }

  /// 监听播放位置：单调累计推进量，达歌曲时长 80% 计 1 次（每次播放会话只计一次）。
  /// 快进拖到 80% 不算——只累计相邻两次位置差 ≤ 2 秒的推进（seek 跳变被跳过）。
  void _armCountListener(Song song) {
    _posSub?.cancel();
    _listenedMs = 0;
    _lastPos = Duration.zero;
    _countedThisSession = false;
    _posSub = player.positionStream.listen((pos) {
      if (_countedThisSession) return;
      final delta = pos.inMilliseconds - _lastPos.inMilliseconds;
      _lastPos = pos;
      if (delta > 0 && delta <= 2000) {
        _listenedMs += delta; // 正常推进；seek 向前跳变(>2s)不计
      }
      final durMs =
          player.duration?.inMilliseconds ??
          (song.duration != null ? song.duration! * 1000 : 0);
      if (durMs > 0 && _listenedMs >= durMs * 0.8) {
        _countedThisSession = true;
        _countPlay(song.id);
        scrobble(song.id); // 听满 80% 才向服务器提交播放记录（最近播放只记真听完的）
      }
    });
  }

  // ---- 播放状态持久化（v2.9.24）----------------------------------------------
  // 强杀进程没有任何回调，所以靠「播放中持续存 + 关键节点立即存」：
  // 1 秒心跳顺手写（内容没变不写盘）；切歌成功 / 暂停立即写。
  // 启动时 restoreLast() 恢复队列与当前曲（暂停态），首页播放条即重现。

  static const _resumeKey = 'last_playback_state_v1';
  static const _resumeQueueMax = 200; // 队列封顶，防超长歌单把 SP 撑大
  String? _lastSavedSig; // 内容签名：没变不写盘

  /// 当前播放状态快照 → SP。positionMs<0 表示不更新进度字段（仅队列变化时用）。
  Future<void> _saveResumeState({int positionMs = -1}) async {
    try {
      if (songQueue.isEmpty || index < 0 || index >= songQueue.length) return;
      final song = songQueue[index];
      final pos = positionMs >= 0 ? positionMs : player.position.inMilliseconds;
      final queueJson = jsonEncode(
        songQueue.take(_resumeQueueMax).map((s) => s.toJson()).toList(),
      );
      final sig = '$pos|${song.id}|${songQueue.length}';
      if (sig == _lastSavedSig) return; // 静止播放时零写入
      _lastSavedSig = sig;
      final sp = await SharedPreferences.getInstance();
      await sp.setString(
        _resumeKey,
        jsonEncode({'queue': queueJson, 'index': index, 'positionMs': pos}),
      );
    } catch (_) {} // 持久化失败绝不影响播放
  }

  /// 启动时恢复上次播放状态：重建队列 + 当前曲（mediaItem，驱动首页播放条
  /// 重现），能本地播的（离线曲库/LockCaching 已缓存）带进度暂停就绪；
  /// 纯流媒体曲只展示信息不联网。恢复后保持暂停，不自动出声。
  Future<void> restoreLast() async {
    try {
      final sp = await SharedPreferences.getInstance();
      final raw = sp.getString(_resumeKey);
      if (raw == null) return;
      final j = jsonDecode(raw) as Map<String, dynamic>;
      final arr = jsonDecode(j['queue'] as String) as List;
      final queue = arr
          .map(
            (e) => Song.fromJson(
              e as Map<String, dynamic>,
              client?.server ?? '',
              client?.user ?? '',
              client?.password ?? '',
            ),
          )
          .toList();
      if (queue.isEmpty) return;
      final idx = (j['index'] as int?) ?? 0;
      if (idx < 0 || idx >= queue.length) return;
      songQueue = queue;
      index = idx;
      queueVersion.value++;
      final song = queue[idx];
      final selection = ++_playSelection;
      unawaited(_publishSong(song, selection));
      final posMs = (j['positionMs'] as int?) ?? 0;
      // 本地可播（离线曲库优先，其次 LockCaching 落盘缓存）：加载到暂停就绪，
      // seek 到退出时的进度；否则只展示歌曲信息，点播放走正常解析链路。
      String? localPath;
      try {
        localPath = await OfflineStore.pathOfSmart(
          song.id,
          title: song.title,
          artist: song.artist,
        );
        // v2.9.66：孤儿配对修复（与 _playAt 同口径）
        localPath ??= song.size != null
            ? await OfflineStore.repairOrphan(song)
            : null;
      } catch (_) {}
      if (localPath != null) {
        final dur = await player.setFilePath(localPath);
        _sourceLoaded = true;
        if (posMs > 0 && dur != null && posMs < dur.inMilliseconds) {
          await player.seek(Duration(milliseconds: posMs));
        }
      } else {
        // 恢复队列里的 streamUrl 可能带旧服务器地址（换 IP 后播放必炸），
        // 按当前 client 重拼（与 _playAt 同口径）。只用已落盘的缓存文件
        //（绝不联网拉全量——恢复态保持离线安全）；缓存不存在静默走展示态
        _refreshStreamUrl(song);
        try {
          final cached = LockCachingAudioSource(Uri.parse(song.streamUrl));
          final file = await cached.cacheFile;
          if (await file.exists()) {
            final dur = await player.setFilePath(file.path);
            _sourceLoaded = true;
            if (posMs > 0 && dur != null && posMs < dur.inMilliseconds) {
              await player.seek(Duration(milliseconds: posMs));
            }
          }
        } catch (_) {}
      }
    } catch (_) {} // 恢复失败 = 当作无历史，正常空启动
  }

  // ---- 播放统计（本地 SharedPreferences） ------------------------------------

  /// 计次：听满 80% 后由 _armCountListener 触发，每次播放会话 +1。
  /// 双写：PlayStats（本地权威流水，可多设备合并）+ 旧键（兼容存量 UI 读取路径）。
  Future<void> _countPlay(String songId) async {
    await PlayStats.addPlay(songId);
    final sp = await SharedPreferences.getInstance();
    final counts = sp.getString('play_counts_json');
    final map = counts != null
        ? (jsonDecode(counts) as Map<String, dynamic>).cast<String, int>()
        : <String, int>{};
    map[songId] = (map[songId] ?? 0) + 1;
    await sp.setString('play_counts_json', jsonEncode(map));
    final total = sp.getInt('total_play_count') ?? 0;
    await sp.setInt('total_play_count', total + 1);
    statsVersion.value++;
  }

  /// 听时长心跳：播放中每秒 +1（切歌/暂停自动停）。
  /// v2.9.24 起顺手把播放进度写进恢复快照（内容没变不写盘，静止播放零开销）。
  void _startListenTimer() {
    _listenTimer?.cancel();
    String? currentId;
    String currentTitle = '';
    String currentArtist = '';
    _listenTimer = Timer.periodic(const Duration(seconds: 1), (t) async {
      if (!player.playing) return;
      await PlayStats.addSeconds(mediaItem.value?.id ?? '', 1);
      // 切歌即记最近播放（本地，不等 80%）
      final mi = mediaItem.value;
      if (mi != null && mi.id != currentId) {
        currentId = mi.id;
        currentTitle = mi.title;
        currentArtist = mi.artist ?? '';
        await PlayStats.touchRecent(mi.id, mi.title, mi.artist ?? '');
      }
      final sp = await SharedPreferences.getInstance();
      final secs = sp.getInt('listen_seconds') ?? 0;
      await sp.setInt('listen_seconds', secs + 1);
      statsVersion.value++;
      _saveResumeState();
    });
  }

  static Future<int> totalPlayCount() async {
    // v2.9.30：权威账本是 PlayStats（ps_total_plays，80% 规则 + 多设备合并）。
    // 旧键 total_play_count 被一次性清除过且早已停写，读它永远不动。
    return await PlayStats.totalPlays();
  }

  /// 累计收听时长（秒）。
  static Future<int> listenSeconds() async {
    final sp = await SharedPreferences.getInstance();
    return sp.getInt('listen_seconds') ?? 0;
  }

  /// 指定歌曲的播放次数。
  static Future<int> playCountOf(String songId) async {
    final sp = await SharedPreferences.getInstance();
    final counts = sp.getString('play_counts_json');
    if (counts == null) return 0;
    return ((jsonDecode(counts) as Map<String, dynamic>)[songId] ?? 0) as int;
  }

  static Future<Map<String, int>> allPlayCounts() async {
    // v2.9.30：同 totalPlayCount，改读 PlayStats 权威账本（ps_plays）
    return PlayStats.allPlays();
  }

  void scrobble(String id) => client?.scrobble(id);

  /// 手动下一曲：随机模式随机跳（避开当前曲），其余按顺序，末尾回绕到第一首。
  @override
  Future<void> skipToNext() async {
    if (songQueue.isEmpty) return;
    final int i;
    switch (playMode.value) {
      case PlayMode.shuffle:
        i = _randomOtherIndex();
        break;
      case PlayMode.repeatOne:
      case PlayMode.sequence:
        i = (index + 1) % songQueue.length;
        break;
    }
    await _playAt(i);
  }

  /// 手动上一曲：随机模式随机跳（避开当前曲），其余按顺序，开头回绕到最后一首。
  @override
  Future<void> skipToPrevious() async {
    if (songQueue.isEmpty) return;
    final int i;
    switch (playMode.value) {
      case PlayMode.shuffle:
        i = _randomOtherIndex();
        break;
      case PlayMode.repeatOne:
      case PlayMode.sequence:
        i = (index - 1 + songQueue.length) % songQueue.length;
        break;
    }
    await _playAt(i);
  }

  /// 随机挑一首非当前曲（单首歌队列时只能原地）。
  int _randomOtherIndex() {
    if (songQueue.length <= 1) return 0;
    int i;
    do {
      i = Random().nextInt(songQueue.length);
    } while (i == index);
    return i;
  }

  /// 恢复播放态后 player 可能还没挂音源（restoreLast 只加载了 mediaItem），
  /// 此时点播放要先走 _playAt 建源（v2.9.37：修复恢复后点播放没声音）。
  bool _sourceLoaded = false;

  @override
  Future<void> play() async {
    if (!_sourceLoaded &&
        songQueue.isNotEmpty &&
        index >= 0 &&
        index < songQueue.length) {
      await _playAt(index);
      return;
    }
    await player.play();
  }

  /// 播放失败后的一键重试（v2.9.53：toast 撤销按钮位挂「重试」）。
  /// 当前曲重建音源再播——「Source error」多为拉流瞬断，重开一个
  /// source 即恢复（与 v2.9.49 的重试经验一致）。
  Future<void> retryCurrent() async {
    if (songQueue.isEmpty || index < 0 || index >= songQueue.length) return;
    _sourceLoaded = false;
    await _playAt(index);
  }

  @override
  Future<void> pause() async {
    await player.pause();
    _saveResumeState(); // 暂停即存进度（v2.9.24 播放状态恢复）
  }

  @override
  Future<void> seek(Duration position) async => player.seek(position);
}
