import 'package:audio_service/audio_service.dart' as asvc;
import 'package:flutter/material.dart';
import 'audio_handler.dart';

/// 播放页（点歌后从首页推入）：大封面 + 进度条 + 上下曲控制。
/// 底部 mini 播放条常驻首页列表之上。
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
  @override
  Widget build(BuildContext context) {
    final handler = playerHandlerRef!;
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
            const Spacer(),
            ClipRRect(
              borderRadius: BorderRadius.circular(16),
              child: Container(
                width: 260,
                height: 260,
                color: Colors.grey.shade900,
                child: const Icon(Icons.album, size: 80, color: Colors.grey),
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
            const SizedBox(height: 24),
          ],
        );
      },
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

/// Simple global ref set at init — avoids InheritedWidget plumbing for demo scale.
AudioHandler? playerHandlerRef;

void setHandlerRef(AudioHandler h) => playerHandlerRef = h;
