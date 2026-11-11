import 'package:audio_service/audio_service.dart' as asvc;
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'audio_handler.dart';
import 'lyrics_view.dart';
import 'pinned_store.dart';
import 'player_bottom_bar.dart' show DraggableProgressBar;
import 'playlist_page.dart';
import 'queue_page.dart';
import 'subsonic.dart';
import 'toast.dart';
/// 播放页（点歌后从首页推入）：大封面 + 进度条 + 上下曲 + 播放模式。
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

class _PlayerFullState extends State<PlayerFull> {
  // 点封面切换：大封面 ↔ 歌词滚动
  bool _showLyrics = false;

  @override
  Widget build(BuildContext context) {
    final handler = playerHandlerRef!;
    final client = handler.client;
    return StreamBuilder<asvc.MediaItem?>(
      stream: handler.mediaItem,
      builder: (context, mi) {
        final item = mi.data;
        return Column(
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
                      child: _BigCover(item: item),
                    ),
            ),
            const SizedBox(height: 24),
            Text(item?.title ?? '',
                style: const TextStyle(
                    color: Colors.white, fontSize: 20, fontWeight: FontWeight.bold),
                textAlign: TextAlign.center),
            const SizedBox(height: 6),
            Text(item?.artist ?? '',
                style: TextStyle(color: Colors.grey.shade400, fontSize: 14)),
            const SizedBox(height: 8),
            // 收藏红心 + 置顶 + 加入歌单 + 歌词/封面切换
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                _FavoriteButton(songId: item?.id),
                // 置顶（v2.9.15）：固定在本地曲库最上方，不随新歌入库改变
                if (item?.id != null) _PinButton(songId: item!.id!),
                // 加入歌单（QQ 音乐式：弹层选歌单 / 新建）
                if (item?.id != null && playerHandlerRef!.client != null)
                  IconButton(
                    iconSize: 26,
                    icon: Icon(Icons.playlist_add,
                        color: Colors.grey.shade400),
                    tooltip: '加入歌单',
                    onPressed: () => showAddToPlaylist(
                        context,
                        playerHandlerRef!.client!,
                        handler,
                        item!.id!),
                  ),
                // 歌词 ↔ 封面切换（点封面也能进歌词）
                IconButton(
                  iconSize: 26,
                  icon: Icon(_showLyrics ? Icons.image_outlined : Icons.lyrics,
                      color: Colors.grey.shade400),
                  tooltip: _showLyrics ? '看封面' : '看歌词',
                  onPressed: () => setState(() => _showLyrics = !_showLyrics),
                ),
                // 播放队列抽屉
                IconButton(
                  iconSize: 26,
                  icon: Icon(Icons.queue_music, color: Colors.grey.shade400),
                  tooltip: '播放队列',
                  onPressed: () => showQueueSheet(context),
                ),
                // 倍速（v2.9.20）：预设+任意自定义合法值（0.25–4.0）
                const _SpeedButton(),
              ],
            ),
            const Spacer(),
            const _SeekRow(),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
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
              ],
            ),
            // 播放模式：顺序 → 随机 → 单曲循环（循环点按切换）
            const _ModeButton(),
            const SizedBox(height: 16),
          ],
        );
      },
    );
  }
}

/// 播放页大封面：有 artUri 用网络封面，否则占位唱片图标。
class _BigCover extends StatelessWidget {
  final asvc.MediaItem? item;
  const _BigCover({this.item});

  @override
  Widget build(BuildContext context) {
    final uri = item?.artUri;
    final child = uri != null
        ? CachedNetworkImage(
            imageUrl: uri.toString(),
            width: 260,
            height: 260,
            fit: BoxFit.cover,
            errorWidget: (_, __, ___) => const Icon(Icons.album,
                size: 80, color: Colors.grey),
          )
        : const Icon(Icons.album, size: 80, color: Colors.grey);
    return ClipRRect(
      borderRadius: BorderRadius.circular(16),
      child: Container(width: 260, height: 260, color: Colors.grey.shade900, child: child),
    );
  }
}

/// 播放页收藏按钮：读 Navidrome starred 状态，点击切换。
class _FavoriteButton extends StatefulWidget {
  final String? songId;
  const _FavoriteButton({this.songId});

  @override
  State<_FavoriteButton> createState() => _FavoriteButtonState();
}

class _FavoriteButtonState extends State<_FavoriteButton> {
  bool? starred; // null = loading
  String? _loadedFor;

  @override
  Widget build(BuildContext context) {
    final songId = widget.songId;
    if (songId == null) return const SizedBox.shrink();
    if (_loadedFor != songId) {
      _loadedFor = songId;
      starred = null;
      _load(songId);
    }
    final client = playerHandlerRef!.client;
    if (client == null || starred == null) {
      return const SizedBox(height: 48, width: 48);
    }
    return IconButton(
      iconSize: 30,
      icon: Icon(
        starred! ? Icons.favorite : Icons.favorite_border,
        color: starred! ? Colors.redAccent : Colors.grey.shade400,
      ),
      tooltip: starred! ? '取消收藏' : '收藏',
      onPressed: () async {
        setState(() => starred = !starred!); // optimistic
        try {
          starred! ? await client.star(songId) : await client.unstar(songId);
        } catch (_) {
          if (mounted) setState(() => starred = !starred!); // rollback
        }
      },
    );
  }

  Future<void> _load(String songId) async {
    final client = playerHandlerRef!.client;
    if (client == null) return;
    try {
      final ids = await client.starredIds();
      if (mounted && _loadedFor == songId) setState(() => starred = ids.contains(songId));
    } catch (_) {
      if (mounted && _loadedFor == songId) setState(() => starred = false);
    }
  }
}

/// 置顶按钮（v2.9.15）：把当前歌固定在本地曲库最上方（不随新歌入库改变）。
class _PinButton extends StatefulWidget {
  final String songId;
  const _PinButton({required this.songId});

  @override
  State<_PinButton> createState() => _PinButtonState();
}

class _PinButtonState extends State<_PinButton> {
  bool? pinned;

  @override
  void initState() {
    super.initState();
    PinnedStore.isPinned(widget.songId).then((v) {
      if (mounted) setState(() => pinned = v);
    });
  }

  @override
  void didUpdateWidget(covariant _PinButton old) {
    super.didUpdateWidget(old);
    if (old.songId != widget.songId) {
      pinned = null;
      PinnedStore.isPinned(widget.songId).then((v) {
        if (mounted) setState(() => pinned = v);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final v = pinned;
    if (v == null) return const SizedBox(height: 48, width: 48);
    return IconButton(
      iconSize: 30,
      icon: Icon(
        v ? Icons.push_pin : Icons.push_pin_outlined,
        color: v ? const Color(0xFF7C4DFF) : Colors.grey.shade400,
      ),
      tooltip: v ? '取消置顶' : '置顶（固定在本地曲库最上方）',
      onPressed: () async {
        final now = await PinnedStore.toggle(widget.songId);
        if (mounted) setState(() => pinned = now);
        showAppToast(context, now ? '已置顶，固定在本地曲库最上方' : '已取消置顶');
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
