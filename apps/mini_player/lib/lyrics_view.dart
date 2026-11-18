import 'dart:async';

import 'package:audio_service/audio_service.dart' as asvc;
import 'package:flutter/material.dart';

import 'audio_handler.dart';
import 'subsonic.dart';

/// 歌词行：毫秒时间戳 + 文本。
class LyricLine {
  final int startMs;
  final String text;
  const LyricLine(this.startMs, this.text);
}

/// 播放页歌词：Navidrome getLyricsBySongId 拉取（.lrc 已由服务端解析），
/// positionStream 驱动当前行高亮 + 自动滚动（用户拖动后 4s 内不抢滚动）。
/// v2.9.33：非当前行行尾显示时间徽标（如 ▶ 00:52），点击跳转到该句；
/// 当前行放大加粗（参考 QQ 音乐样式），徽标只在非当前行显示。
class LyricsView extends StatefulWidget {
  final Subsonic client;
  final AudioHandler handler;
  const LyricsView({super.key, required this.client, required this.handler});

  @override
  State<LyricsView> createState() => _LyricsViewState();
}

class _LyricsViewState extends State<LyricsView> {
  List<LyricLine>? lines; // null = loading; [] = 无歌词
  String? _loadedFor;
  StreamSubscription<Duration>? _posSub;
  final ScrollController _scroll = ScrollController();
  int _curLine = -1;
  DateTime _userScrollUntil = DateTime.now(); // 手动滚动后暂停自动跟滚动

  @override
  void initState() {
    super.initState();
    widget.handler.mediaItem.listen(_onMediaChanged);
    _posSub = widget.handler.player.positionStream.listen(_onPosition);
  }

  @override
  void dispose() {
    _posSub?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  void _onMediaChanged(asvc.MediaItem? item) {
    final id = item?.id;
    if (id == null || id == _loadedFor) return;
    setState(() {
      lines = null;
      _loadedFor = id;
      _curLine = -1;
    });
    _load(id);
  }

  Future<void> _load(String id) async {
    List<LyricLine> result = [];
    try {
      final raw = await widget.client.lyrics(id);
      result = raw.map((l) => LyricLine(l.startMs, l.text)).toList();
    } catch (_) {
      result = [];
    }
    if (mounted && _loadedFor == id) setState(() => lines = result);
  }

  /// 二分查找当前时间所在行（最后一个 start <= pos 的行）。
  void _onPosition(Duration pos) {
    final ls = lines;
    if (ls == null || ls.isEmpty || !mounted) return;
    final ms = pos.inMilliseconds;
    int lo = 0, hi = ls.length - 1, found = -1;
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      if (ls[mid].startMs <= ms) {
        found = mid;
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    if (found == _curLine) return;
    setState(() => _curLine = found);
    // 自动滚动：当前行滚到视口约 40% 高度处；用户刚滑动过则不打扰
    if (found >= 0 && DateTime.now().isAfter(_userScrollUntil) && _scroll.hasClients) {
      final target = (found * _lineH - _scroll.position.viewportDimension * 0.4)
          .clamp(0.0, _scroll.position.maxScrollExtent);
      _scroll.animateTo(target,
          duration: const Duration(milliseconds: 300), curve: Curves.easeOut);
    }
  }

  /// 跳到第 i 句：seek 到该行起始时间，并给一点自动滚动豁免前的余量。
  Future<void> _jumpTo(int i) async {
    final ls = lines;
    if (ls == null || i < 0 || i >= ls.length) return;
    _userScrollUntil = DateTime.now().add(const Duration(seconds: 2));
    await widget.handler.seek(Duration(milliseconds: ls[i].startMs));
  }

  static const double _lineH = 46.0;

  @override
  Widget build(BuildContext context) {
    final ls = lines;
    if (ls == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (ls.isEmpty) {
      return const Center(
          child: Text('暂无歌词',
              style: TextStyle(color: Colors.grey, fontSize: 14)));
    }
    return GestureDetector(
      // 用户手动滚动后 4 秒内不自动跟滚
      onPanDown: (_) => _userScrollUntil = DateTime.now().add(const Duration(seconds: 4)),
      child: ShaderMask(
        // 上下淡出，视觉聚焦当前行
        shaderCallback: (bounds) => const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Colors.transparent, Colors.white, Colors.white, Colors.transparent],
          stops: [0.0, 0.12, 0.85, 1.0],
        ).createShader(bounds),
        blendMode: BlendMode.dstIn,
        child: ListView.builder(
          controller: _scroll,
          padding: const EdgeInsets.symmetric(vertical: 120),
          itemExtent: _lineH,
          itemCount: ls.length,
          itemBuilder: (context, i) {
            final active = i == _curLine;
            final row = Row(
              children: [
                Expanded(
                  child: Text(
                    ls[i].text,
                    textAlign: active ? TextAlign.left : TextAlign.center,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: active ? 19 : 14,
                      fontWeight: active ? FontWeight.bold : FontWeight.normal,
                      color: active ? Colors.white : Colors.white.withOpacity(0.35),
                    ),
                  ),
                ),
                // 时间徽标：仅非当前行显示，点击跳转到该句
                if (!active)
                  _TimeChip(startMs: ls[i].startMs, onTap: () => _jumpTo(i)),
              ],
            );
            return Center(child: SizedBox(height: _lineH, child: row));
          },
        ),
      ),
    );
  }
}

/// 行尾时间徽标（▶ 00:52）：浅色小胶囊，点击 seek 到该句。
class _TimeChip extends StatelessWidget {
  final int startMs;
  final VoidCallback onTap;
  const _TimeChip({required this.startMs, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final s = startMs ~/ 1000;
    final label =
        '${(s ~/ 60).toString().padLeft(2, '0')}:${(s % 60).toString().padLeft(2, '0')}';
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Container(
        margin: const EdgeInsets.only(left: 8),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: Colors.white.withOpacity(0.14),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.play_arrow, size: 12, color: Colors.white.withOpacity(0.75)),
            const SizedBox(width: 2),
            Text(label,
                style: TextStyle(
                    fontSize: 11, color: Colors.white.withOpacity(0.75))),
          ],
        ),
      ),
    );
  }
}
