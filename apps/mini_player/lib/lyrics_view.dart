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
/// v2.9.34：时间徽标只在「屏幕中下的固定提示行」上显示一条（悬停行），
/// 不再每行都挂——滚动停在哪儿，那一行就是可点跳转的提示行。
/// 全行统一左对齐（v2.9.33 的「当前行左对齐+其余居中」混排会导致
/// 行内容左右横跳、视觉上像整片左移出屏）。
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
  // 悬停行（时间徽标挂在这一行上）：滚动停止后按视口位置计算
  double? _idleScrollOffset;

  @override
  void initState() {
    super.initState();
    // v2.9.35 修复「歌词页永远转圈」：mediaItem 是 BehaviorSubject 风格的
    // 状态流，但 listen 订阅在切到歌词页时才挂上——若此期间没有新的
    // MediaItem 事件（歌一直在播），回调永远不来，lines 停在 null。
    // 改为 initState 先取当前值立即加载，再订阅后续变化。
    final cur = widget.handler.mediaItem.value;
    if (cur?.id != null) {
      _loadedFor = cur!.id;
      _load(cur.id);
    }
    widget.handler.mediaItem.listen(_onMediaChanged);
    _posSub = widget.handler.player.positionStream.listen(_onPosition);
    // 滚动停止后计算悬停行——时间徽标只在停稳后出现（v2.9.34 定案）
    _scroll.addListener(_onScrollChanged);
  }

  void _onScrollChanged() {
    if (!mounted || !_scroll.hasClients) return;
    final scrolling = _scroll.position.isScrollingNotifier.value;
    if (scrolling) {
      if (_idleScrollOffset != null) setState(() => _idleScrollOffset = null);
    } else if (_idleScrollOffset != _scroll.offset) {
      _updateIdleLine();
    }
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
      _idleScrollOffset = null;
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
      setState(() => _idleScrollOffset = null); // 跟滚中隐藏徽标
    }
  }

  /// 滚动停止后：记录当前偏移（时间徽标按它落到固定屏幕位置的行上）。
  /// 提示位置固定在屏幕「歌词中间靠下一点」（视口 62% 高度处），
  /// 滚到哪行，徽标就落到那行——屏幕位置恒定，符合 v2.9.34 定案。
  void _updateIdleLine() {
    if (!mounted || lines == null || !_scroll.hasClients) return;
    setState(() => _idleScrollOffset = _scroll.offset);
  }

  /// 悬停行 index（由固定屏幕位置反推）；-1 = 无。
  int get _idleLine {
    final ls = lines;
    final off = _idleScrollOffset;
    if (ls == null || off == null || !_scroll.hasClients) return -1;
    final h = _scroll.position.viewportDimension;
    final idx = ((off + h * 0.62 - 120) / _lineH).floor(); // 120 = 上下 padding
    if (idx < 0 || idx >= ls.length) return -1;
    if (idx == _curLine) return -1; // 当前行不加徽标（高亮即提示）
    return idx;
  }

  /// 跳到第 i 句：seek 到该行起始时间，并给一点自动滚动豁免前的余量。
  Future<void> _jumpTo(int i) async {
    final ls = lines;
    if (ls == null || i < 0 || i >= ls.length) return;
    _userScrollUntil = DateTime.now().add(const Duration(seconds: 2));
    setState(() => _idleScrollOffset = null); // 跳转后徽标隐藏，跟滚到位再算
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
            // v2.9.34：时间徽标只挂悬停行（屏幕固定位置停住的那一行），
            // 不再每行都挂。行内容全行左对齐（居中/左对齐混排左右横跳
            // 就是「大量左移出屏」的观感来源）。
            final showChip = i == _idleLine;
            final row = Row(
              children: [
                Expanded(
                  child: Text(
                    ls[i].text,
                    textAlign: TextAlign.left,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: active ? 19 : 14,
                      fontWeight: active ? FontWeight.bold : FontWeight.normal,
                      color: active ? Colors.white : Colors.white.withOpacity(0.35),
                    ),
                  ),
                ),
                if (showChip)
                  _TimeChip(startMs: ls[i].startMs, onTap: () => _jumpTo(i)),
              ],
            );
            return Center(
                child: SizedBox(
                    height: _lineH,
                    // v2.9.36：任意行可点跳转（此前只有停稳后固定屏位行的
                    // 徽标可点，用户想跳的句子经常没有徽标）。徽标仍只挂
                    // 固定屏位行（v2.9.34 定案不变），点行=跳到该句开头。
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => _jumpTo(i),
                      child: row,
                    )));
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
