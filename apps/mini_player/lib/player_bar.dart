import 'dart:ui' show ImageFilter;

import 'package:audio_service/audio_service.dart' as asvc;
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'audio_handler.dart';
import 'lyrics_view.dart';
import 'pinned_store.dart';
import 'player_bottom_bar.dart' show DraggableProgressBar;
import 'player_prefs.dart';
import 'playlist_page.dart';
import 'queue_page.dart';
import 'subsonic.dart';
import 'toast.dart';

/// 播放页（点歌后从首页推入）：v2.9.33 黑胶改版——
/// 模糊封面背景（可调模糊度）+ 圆形旋转封面（播放时顺时针转）
/// + 精简操作行（模式/上一首/播放/下一首/队列）+ 设置弹层（歌单/置顶/倍速/模糊度）。
/// 另有 [MiniBar]：常驻底部导航之上的迷你播放条。
class PlayerBarHolder extends StatelessWidget {
  const PlayerBarHolder({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(child: PlayerFull()),
    );
  }
}

class PlayerFull extends StatefulWidget {
  @override
  State<PlayerFull> createState() => _PlayerFullState();
}

class _PlayerFullState extends State<PlayerFull>
    with SingleTickerProviderStateMixin {
  // 点封面切换：大封面 ↔ 歌词滚动
  bool _showLyrics = false;
  // 封面旋转（播放时顺时针，暂停即停）
  late final AnimationController _spin = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 20),
  );
  // 背景模糊度（设置弹层滑杆调，SP 持久化）
  double _blurSigma = 18.0;

  @override
  void initState() {
    super.initState();
    PlayerPrefs.blurSigma().then((v) {
      if (mounted) setState(() => _blurSigma = v);
    });
  }

  @override
  void dispose() {
    _spin.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final handler = playerHandlerRef!;
    final client = handler.client;
    return StreamBuilder<asvc.MediaItem?>(
      stream: handler.mediaItem,
      builder: (context, mi) {
        final item = mi.data;
        return Stack(
          fit: StackFit.expand,
          children: [
            // 模糊封面背景（v2.9.33）：当前歌封面全屏铺底，模糊度可调；
            // 深色 scrim 压暗保证白字可读。无封面时退回纯黑。
            if (item?.artUri != null)
              _BlurredBackground(url: item!.artUri.toString(), sigma: _blurSigma)
            else
              Container(color: Colors.black),
            SafeArea(
              child: Column(
                children: [
                  AppBar(
                    backgroundColor: Colors.transparent,
                    leading: BackButton(color: Colors.white),
                  ),
                  Expanded(
                    flex: 5,
                    child: _showLyrics
                        ? (client != null && item?.id != null
                            ? LyricsView(client: client, handler: handler)
                            : const Center(
                                child: Text('暂无歌词',
                                    style: TextStyle(color: Colors.grey))))
                        : GestureDetector(
                            onTap: () => setState(() => _showLyrics = true),
                            child: _VinylCover(
                                item: item,
                                spin: _spin,
                                onToggleLyrics: () =>
                                    setState(() => _showLyrics = true)),
                          ),
                  ),
                  const SizedBox(height: 20),
                  Text(item?.title ?? '',
                      style: const TextStyle(
                          color: Colors.white,
                          fontSize: 20,
                          fontWeight: FontWeight.bold),
                      textAlign: TextAlign.center),
                  const SizedBox(height: 6),
                  Text(item?.artist ?? '',
                      style: TextStyle(
                          color: Colors.grey.shade300, fontSize: 14)),
                  const Spacer(),
                  const _SeekRow(),
                  // v2.9.33 精简操作行：模式 ‹‹ 播放 ›› 队列 + 设置
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      const _ModeButton(),
                      IconButton(
                          iconSize: 40,
                          color: Colors.white,
                          onPressed: handler.skipToPrevious,
                          icon: const Icon(Icons.skip_previous)),
                      const _PlayButton(),
                      IconButton(
                          iconSize: 40,
                          color: Colors.white,
                          onPressed: handler.skipToNext,
                          icon: const Icon(Icons.skip_next)),
                      // 播放队列抽屉
                      IconButton(
                        iconSize: 28,
                        icon: const Icon(Icons.queue_music, color: Colors.white),
                        tooltip: '播放队列',
                        onPressed: () => showQueueSheet(context),
                      ),
                    ],
                  ),
                  // 设置入口（v2.9.33）：加入歌单/置顶/倍速/歌词切换/模糊度全在这里
                  IconButton(
                    iconSize: 24,
                    icon:
                        Icon(Icons.tune, color: Colors.grey.shade300),
                    tooltip: '播放设置',
                    onPressed: () => _showSettingsSheet(context, item),
                  ),
                  const SizedBox(height: 12),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  /// 设置弹层：只放操作行没有的项目——加入歌单、置顶、倍速、
  /// 歌词/封面切换、背景模糊度。排他：不与操作行按钮重复。
  void _showSettingsSheet(BuildContext context, asvc.MediaItem? item) {
    final handler = playerHandlerRef!;
    final songId = item?.id;
    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (sheetCtx) => SafeArea(
        child: StatefulBuilder(
          builder: (sheetCtx, setSheet) => Padding(
            padding: const EdgeInsets.fromLTRB(8, 12, 8, 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ListTile(
                  leading: const Icon(Icons.playlist_add),
                  title: const Text('加入歌单'),
                  enabled: songId != null && handler.client != null,
                  onTap: () {
                    Navigator.pop(sheetCtx);
                    showAddToPlaylist(context, handler.client!, handler,
                        songId!);
                  },
                ),
                if (songId != null)
                  _PinSheetTile(songId: songId, onDone: () {}),
                ListTile(
                  leading: const Icon(Icons.lyrics),
                  title: Text(_showLyrics ? '看封面' : '看歌词'),
                  onTap: () {
                    Navigator.pop(sheetCtx);
                    setState(() => _showLyrics = !_showLyrics);
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.speed),
                  title: const Text('倍速'),
                  trailing: ValueListenableBuilder<double>(
                    valueListenable: handler.speed,
                    builder: (context, v, _) => Text(
                        '${v == v.roundToDouble() ? v.toStringAsFixed(1) : v}x',
                        style: const TextStyle(color: Colors.grey)),
                  ),
                  onTap: () {
                    Navigator.pop(sheetCtx);
                    _SpeedButton()._showSpeedSheet(context);
                  },
                ),
                // 背景模糊度滑杆（v2.9.33）：0 = 清晰原图，30 = 最糊
                StatefulBuilder(
                  builder: (sheetCtx, setSlider) => ListTile(
                    leading: const Icon(Icons.blur_on),
                    title: Row(
                      children: [
                        const Text('背景模糊'),
                        Expanded(
                          child: Slider(
                            value: _blurSigma,
                            min: 0,
                            max: 30,
                            divisions: 30,
                            onChanged: (v) {
                              setSlider(() {});
                              setSheet(() {});
                              setState(() => _blurSigma = v);
                            },
                            onChangeEnd: (v) => PlayerPrefs.setBlurSigma(v),
                          ),
                        ),
                        SizedBox(
                            width: 28,
                            child: Text('${_blurSigma.round()}',
                                textAlign: TextAlign.end,
                                style: const TextStyle(
                                    color: Colors.grey, fontSize: 12))),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 模糊封面背景：一次性拉大图（600px）+ 实时 blur（sigma 来自设置）。
/// BackdropFilter 只在 sigma 变化时重采样；切歌换图时 Flutter 自动重建。
class _BlurredBackground extends StatelessWidget {
  final String url;
  final double sigma;
  const _BlurredBackground({required this.url, required this.sigma});

  @override
  Widget build(BuildContext context) {
    return CachedNetworkImage(
      imageUrl: url,
      fit: BoxFit.cover,
      imageBuilder: (context, provider) => ImageFiltered(
        imageFilter: ImageFilter.blur(sigmaX: sigma, sigmaY: sigma, tileMode: TileMode.decal),
        child: Image(image: provider, fit: BoxFit.cover),
      ),
      errorWidget: (_, __, ___) => Container(color: Colors.black),
    );
  }
}

/// 黑胶封面（v2.9.33）：圆形封面 + 外圈黑胶纹理环，播放时整体顺时针
/// 旋转（20s/圈），暂停即停（AnimationController stop，不回卷）。
/// 点按进歌词。
class _VinylCover extends StatelessWidget {
  final asvc.MediaItem? item;
  final AnimationController spin;
  final VoidCallback onToggleLyrics;
  const _VinylCover({required this.item, required this.spin, required this.onToggleLyrics});

  @override
  Widget build(BuildContext context) {
    final uri = item?.artUri;
    return StreamBuilder<asvc.PlaybackState>(
      stream: playerHandlerRef!.playbackState,
      builder: (context, snap) {
        final playing = snap.data?.playing ?? false;
        // 播放转、暂停停（不回卷；恢复时从停的角度继续）
        if (playing) {
          if (!spin.isAnimating) {
            spin.repeat(); // forward + repeat：到 1.0 回卷继续，匀速顺时针
          }
        } else {
          if (spin.isAnimating) spin.stop();
        }
        return RotationTransition(
          turns: spin,
          child: Container(
            width: 280,
            height: 280,
            decoration: const BoxDecoration(
              shape: BoxShape.circle,
              // 黑胶外圈：径向渐变模拟盘面光泽
              gradient: RadialGradient(
                colors: [Color(0xFF3A3A3A), Color(0xFF1C1C1C), Color(0xFF303030)],
                stops: [0.55, 0.8, 1.0],
              ),
              boxShadow: [
                BoxShadow(color: Colors.black45, blurRadius: 24, spreadRadius: 4),
              ],
            ),
            child: Center(
              child: Container(
                width: 180,
                height: 180,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: Colors.grey.shade900,
                  border: Border.all(color: Colors.black54, width: 2),
                ),
                child: ClipOval(
                  child: uri != null
                      ? CachedNetworkImage(
                          imageUrl: uri.toString(),
                          fit: BoxFit.cover,
                          errorWidget: (_, __, ___) => const Icon(Icons.album,
                              size: 60, color: Colors.grey),
                        )
                      : const Icon(Icons.album, size: 60, color: Colors.grey),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// 播放页大封面：有 artUri 用网络封面，否则占位唱片图标。
/// 置顶项（v2.9.33，设置弹层内）：把当前歌固定在本地曲库最上方。
class _PinSheetTile extends StatefulWidget {
  final String songId;
  final VoidCallback onDone;
  const _PinSheetTile({required this.songId, required this.onDone});

  @override
  State<_PinSheetTile> createState() => _PinSheetTileState();
}

class _PinSheetTileState extends State<_PinSheetTile> {
  bool? pinned;

  @override
  void initState() {
    super.initState();
    PinnedStore.isPinned(widget.songId).then((v) {
      if (mounted) setState(() => pinned = v);
    });
  }

  @override
  Widget build(BuildContext context) {
    final v = pinned;
    return ListTile(
      leading: Icon(
        (v ?? false) ? Icons.push_pin : Icons.push_pin_outlined,
        color: (v ?? false) ? const Color(0xFF7C4DFF) : Colors.grey,
      ),
      title: Text(v == true ? '取消置顶' : '置顶（固定在本地曲库最上方）'),
      onTap: v == null
          ? null
          : () async {
              final now = await PinnedStore.toggle(widget.songId);
              if (mounted) setState(() => pinned = now);
              if (context.mounted) {
                showAppToast(context, now ? '已置顶，固定在本地曲库最上方' : '已取消置顶');
              }
              widget.onDone();
            },
    );
  }
}

/// 播放模式切换按钮（顺序/随机/单曲循环）。
class _ModeButton extends StatelessWidget {
  const _ModeButton();

  static const _icons = {
    PlayMode.sequence: Icons.repeat,
    PlayMode.shuffle: Icons.shuffle,
    PlayMode.repeatOne: Icons.repeat_one,
  };
  static const _labels = {
    PlayMode.sequence: '顺序播放',
    PlayMode.shuffle: '随机播放',
    PlayMode.repeatOne: '单曲循环',
  };

  @override
  Widget build(BuildContext context) {
    final handler = playerHandlerRef!;
    return ValueListenableBuilder<PlayMode>(
      valueListenable: handler.playMode,
      builder: (context, mode, _) => IconButton(
        tooltip: _labels[mode],
        iconSize: 28,
        color: mode == PlayMode.sequence ? Colors.grey.shade500 : const Color(0xFF7C4DFF),
        onPressed: handler.cyclePlayMode,
        icon: Icon(_icons[mode]),
      ),
    );
  }
}

/// 倍速按钮（v2.9.20）：显示当前倍速文字（1.0x 灰色低亮），点开底部弹层：
/// 预设 0.5/0.75/1.0/1.25/1.5/2.0/3.0 + 自定义输入（任意 0.25–4.0 合法值）。
class _SpeedButton extends StatelessWidget {
  const _SpeedButton();

  @override
  Widget build(BuildContext context) {
    final handler = playerHandlerRef!;
    return ValueListenableBuilder<double>(
      valueListenable: handler.speed,
      builder: (context, v, _) => GestureDetector(
        onTap: () => _showSpeedSheet(context),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(
            border: Border.all(
                color: v == 1.0 ? Colors.grey.shade600 : const Color(0xFF7C4DFF)),
            borderRadius: BorderRadius.circular(6),
          ),
          child: Text(
            '${v == v.roundToDouble() ? v.toStringAsFixed(1) : v}x',
            style: TextStyle(
              fontSize: 12,
              color: v == 1.0 ? Colors.grey.shade500 : const Color(0xFF7C4DFF),
            ),
          ),
        ),
      ),
    );
  }

  void _showSpeedSheet(BuildContext context) {
    final handler = playerHandlerRef!;
    showModalBottomSheet(
      context: context,
      builder: (sheetCtx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 12),
          child: _SpeedSliderSheet(handler),
        ),
      ),
    );
  }
}

/// 倍速滑动面板（v2.9.22）：滑杆连续选 0.25–4.0 任意值（滑到即生效），
/// 刻度点按快跳 0.5/1.0/1.5/2.0/3.0，右下角一键回 1.0x。
/// 滑动中只预览不写 player，松手才 setSpeed（避免连续 setSpeed 卡顿）。
class _SpeedSliderSheet extends StatefulWidget {
  final AudioHandler handler;
  const _SpeedSliderSheet(this.handler);

  @override
  State<_SpeedSliderSheet> createState() => _SpeedSliderSheetState();
}

class _SpeedSliderSheetState extends State<_SpeedSliderSheet> {
  double? _dragging; // 滑动中的预览值（null=非滑动）

  static const _min = 0.25, _max = 4.0;
  static const _ticks = [0.5, 1.0, 1.5, 2.0, 3.0];

  String _fmt(double v) =>
      v == v.roundToDouble() ? '${v.toStringAsFixed(0)}x' : '${v.toStringAsFixed(2)}x';

  void _commit(double v) {
    widget.handler.setSpeed(v.clamp(_min, _max));
  }

  @override
  Widget build(BuildContext context) {
    final cur = _dragging ?? widget.handler.speed.value;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Text('播放倍速',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
            // 一键回原速
            TextButton(
              onPressed: () {
                setState(() => _dragging = null);
                _commit(1.0);
              },
              child: Text('回 1.0x',
                  style: TextStyle(color: Theme.of(context).colorScheme.primary)),
            ),
          ],
        ),
        // 大号当前值展示
        Center(
          child: Text(_fmt(cur),
              style: const TextStyle(fontSize: 32, fontWeight: FontWeight.bold)),
        ),
        Slider(
          value: cur.clamp(_min, _max),
          min: _min,
          max: _max,
          divisions: ((4.0 - 0.25) / 0.05).round(), // 0.05 步进：平滑又不会碎值
          label: _fmt(cur),
          onChanged: (v) => setState(() => _dragging = v),
          onChangeEnd: (v) {
            _commit(v);
            setState(() => _dragging = null);
          },
        ),
        // 两端范围提示 + 刻度快跳
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text('0.25x', style: TextStyle(fontSize: 11, color: Colors.grey.shade600)),
            ...[
              for (final t in _ticks)
                GestureDetector(
                  onTap: () {
                    setState(() => _dragging = t);
                    _commit(t);
                  },
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                    child: Text(_fmt(t),
                        style: TextStyle(
                            fontSize: 12,
                            color: (cur - t).abs() < 0.001
                                ? Theme.of(context).colorScheme.primary
                                : Colors.grey.shade600,
                            fontWeight: (cur - t).abs() < 0.001
                                ? FontWeight.bold
                                : FontWeight.normal)),
                  ),
                ),
            ],
            Text('4.0x', style: TextStyle(fontSize: 11, color: Colors.grey.shade600)),
          ],
        ),
        const SizedBox(height: 4),
      ],
    );
  }
}

class _PlayButton extends StatelessWidget {
  const _PlayButton();
  @override
  Widget build(BuildContext context) {
    final handler = playerHandlerRef!;
    return StreamBuilder<asvc.PlaybackState>(
      stream: handler.playbackState,
      builder: (context, snap) {
        final playing = snap.data?.playing ?? false;
        return IconButton(
          iconSize: 64,
          color: Colors.white,
          onPressed: playing ? handler.pause : handler.play,
          icon: Icon(playing ? Icons.pause_circle_filled : Icons.play_circle_filled),
        );
      },
    );
  }
}

class _SeekRow extends StatelessWidget {
  const _SeekRow();
  @override
  Widget build(BuildContext context) {
    final handler = playerHandlerRef!;
    return StreamBuilder<Duration>(
      stream: handler.player.positionStream,
      builder: (context, pos) {
        final dur = handler.player.duration ?? Duration.zero;
        final cur = pos.data ?? Duration.zero;
        return Row(
          children: [
            Text(_fmt(cur), style: const TextStyle(color: Colors.grey, fontSize: 11)),
            Expanded(
              child: Slider(
                value: dur.inMilliseconds > 0
                    ? cur.inMilliseconds / dur.inMilliseconds
                    : 0,
                onChanged: (v) =>
                    handler.seek(dur * v),
              ),
            ),
            Text(_fmt(dur), style: const TextStyle(color: Colors.grey, fontSize: 11)),
          ],
        );
      },
    );
  }
}

String _fmt(Duration d) {
  final m = d.inMinutes.remainder(60).toString().padLeft(1, '0');
  final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
  return '$m:$s';
}

/// 细进度条：放在迷你播放条与底部标签栏之间。
/// 没有播放内容时不占位。
class PlayerProgressBar extends StatelessWidget {
  const PlayerProgressBar({super.key});

  @override
  Widget build(BuildContext context) {
    // v2.9.20：换可拖款（与子页面底部迷你条同款）——拖动预览松手 seek，
    // 点击任意位置跳转；之前是纯展示 LinearProgressIndicator 不可拖
    return const SizedBox(
      height: 16,
      child: Center(
        child: DraggableProgressBar(),
      ),
    );
  }
}

/// 底部迷你播放条：展示当前播放歌曲 + 播放/暂停 + 下一曲。
/// 没有正在播放的歌时不显示。放回 RootPage 的 bottomNavigationBar 之上。
class MiniBar extends StatelessWidget {
  final Subsonic client;
  final VoidCallback onOpenPlayer;
  const MiniBar({super.key, required this.client, required this.onOpenPlayer});

  @override
  Widget build(BuildContext context) {
    final handler = playerHandlerRef!;
    return StreamBuilder<asvc.MediaItem?>(
      stream: handler.mediaItem,
      builder: (context, mi) {
        final item = mi.data;
        if (item == null) return const SizedBox.shrink();
        final uri = item.artUri;
        return Container(
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            border: Border(top: BorderSide(color: Colors.grey.shade800, width: 0.5)),
          ),
          child: ListTile(
            dense: true,
            leading: ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: uri != null
                  ? CachedNetworkImage(
                      imageUrl: uri.toString(),
                      width: 42, height: 42, fit: BoxFit.cover,
                      errorWidget: (_, __, ___) =>
                          const Icon(Icons.album, size: 30),
                    )
                  : const Icon(Icons.album, size: 30),
            ),
            title: Text(item.title,
                maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 14)),
            subtitle: Text(item.artist ?? '',
                maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11)),
            onTap: onOpenPlayer,
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                StreamBuilder<asvc.PlaybackState>(
                  stream: handler.playbackState,
                  builder: (context, snap) {
                    final playing = snap.data?.playing ?? false;
                    return IconButton(
                      icon: Icon(playing ? Icons.pause : Icons.play_arrow),
                      onPressed: playing ? handler.pause : handler.play,
                    );
                  },
                ),
                IconButton(icon: const Icon(Icons.skip_next), onPressed: handler.skipToNext),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// Simple global ref set at init — avoids InheritedWidget plumbing for demo scale.
AudioHandler? playerHandlerRef;

void setHandlerRef(AudioHandler h) => playerHandlerRef = h;
