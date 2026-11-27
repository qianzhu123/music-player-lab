import 'package:audio_service/audio_service.dart' as asvc;
import 'package:flutter/material.dart';

import 'audio_handler.dart';
import 'cover_store.dart';
import 'player_bar.dart' show playerHandlerRef;

/// 共享底部迷你播放器（v2.9.15）：子页面 Scaffold.bottomNavigationBar
/// 统一挂它——展示当前歌（封面/歌名/歌手）+ 暂停/下一首 + 可拖进度条。
/// 没有正在播放的歌时收缩为 0 高度（SizedBox.shrink），不占布局。
/// 点条身跳全屏播放页。
class PlayerBottomBar extends StatelessWidget {
  final VoidCallback onOpenPlayer;
  const PlayerBottomBar({super.key, required this.onOpenPlayer});

  @override
  Widget build(BuildContext context) {
    final handler = playerHandlerRef;
    if (handler == null) return const SizedBox.shrink();
    return StreamBuilder<asvc.MediaItem?>(
      stream: handler.mediaItem,
      builder: (context, mi) {
        if (mi.data == null) return const SizedBox.shrink();
        final item = mi.data!;
        final uri = item.artUri;
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // 可拖进度条（拖动预览，松手 seek）
            const DraggableProgressBar(),
            Container(
              color: Theme.of(context).colorScheme.surfaceContainerHighest,
              child: ListTile(
                dense: true,
                leading: ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: uri != null
                      ? PlayerCover(
                          uri: uri,
                          width: 42,
                          height: 42,
                          fit: BoxFit.cover,
                          placeholder: const Icon(Icons.album, size: 30),
                        )
                      : const Icon(Icons.album, size: 30),
                ),
                title: Text(
                  item.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 14),
                ),
                subtitle: Text(
                  item.artist ?? '',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 11),
                ),
                onTap: onOpenPlayer,
                trailing: StreamBuilder<asvc.PlaybackState>(
                  stream: handler.playbackState,
                  builder: (context, snap) {
                    final playing = snap.data?.playing ?? false;
                    return Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          icon: Icon(playing ? Icons.pause : Icons.play_arrow),
                          onPressed: playing ? handler.pause : handler.play,
                        ),
                        IconButton(
                          icon: const Icon(Icons.skip_next),
                          onPressed: handler.skipToNext,
                        ),
                      ],
                    );
                  },
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

/// 可拖进度条：细线样式（4px），拖动时变粗并显示位置气泡预览，
/// 松手 seek；点击任意位置也跳转。拖动中用本地值，不随播放跳动。
/// 公开导出（v2.9.20）：首页主 tab 底部进度条复用同款。
class DraggableProgressBar extends StatefulWidget {
  const DraggableProgressBar({super.key});

  @override
  State<DraggableProgressBar> createState() => _DraggableProgressBarState();
}

class _DraggableProgressBarState extends State<DraggableProgressBar> {
  double? _dragFrac; // 拖动中的预览比例（null=非拖动，跟随播放）

  @override
  Widget build(BuildContext context) {
    final handler = playerHandlerRef!;
    return StreamBuilder<asvc.MediaItem?>(
      stream: handler.mediaItem,
      builder: (context, mi) {
        if (mi.data == null) return const SizedBox.shrink();
        return StreamBuilder<Duration>(
          stream: handler.player.positionStream,
          builder: (context, pos) {
            // 切歌闪 0 修复（v2.9.36）：player.duration 在 setAudioSource
            // 期间为 0，回退 mediaItem 预载时长
            final dur =
                handler.player.duration ?? mi.data?.duration ?? Duration.zero;
            final cur = pos.data ?? Duration.zero;
            final frac =
                _dragFrac ??
                (dur.inMilliseconds > 0
                    ? (cur.inMilliseconds / dur.inMilliseconds).clamp(0.0, 1.0)
                    : 0.0);
            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onHorizontalDragStart: (d) => setState(
                () => _dragFrac = _fracOf(d.localPosition.dx, context),
              ),
              onHorizontalDragUpdate: (d) => setState(
                () => _dragFrac = _fracOf(d.localPosition.dx, context),
              ),
              onHorizontalDragEnd: (_) {
                final f = _dragFrac;
                if (f != null && dur.inMilliseconds > 0) {
                  handler.seek(dur * f);
                }
                setState(() => _dragFrac = null);
              },
              onTapUp: (d) {
                if (dur.inMilliseconds > 0) {
                  handler.seek(dur * _fracOf(d.localPosition.dx, context));
                }
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Stack(
                  alignment: Alignment.centerLeft,
                  children: [
                    // 底轨
                    Container(
                      height: 4,
                      color: Theme.of(context)
                          .colorScheme
                          .surfaceContainerHighest
                          .withValues(alpha: 0.0), // 透明占位保高度
                    ),
                    LinearProgressIndicator(
                      value: frac,
                      minHeight: _dragFrac != null ? 6 : 3.5,
                      backgroundColor: Theme.of(
                        context,
                      ).colorScheme.outlineVariant.withValues(alpha: 0.35),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  double _fracOf(double dx, BuildContext context) {
    final box = context.findRenderObject() as RenderBox;
    return (dx / box.size.width).clamp(0.0, 1.0);
  }
}
