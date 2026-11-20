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

/// 播放页歌词（v2.9.39 按用户反馈细化）：
/// - 全部歌词**居中偏左**，当前行逐字卡拉OK染色（行级时间戳按字符
///   线性插值出字级进度，唱到哪个字亮到哪个字）；
/// - **正常播放态没有任何时间徽标**（v2.9.38 每行都挂被否掉）：
///   只有卡拉OK高亮，干净；
/// - **滑动浏览时**：滚动停稳后，把停在「正常播放位置」（视口约 40%
///   高度）的那一行**加粗**，且仅该行右侧显示起始时间，点击跳转该句
///   （参照 QQ 音乐：只有停住的中间行有时间胶囊）；
/// - 自动跟滚当前行到视口约 40% 高度；用户手动滚动后 4s 内不抢滚动。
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
  Duration _lastPos = Duration.zero; // 卡拉OK进度用（每帧位置）
  Timer? _settleTimer; // 滚动停稳检测
  int? _idleLine; // 滑动停稳后停在播放位置的那行（仅它加粗+挂时间）

  @override
  void initState() {
    super.initState();
    // v2.9.35 修复「歌词页永远转圈」：initState 先取当前值立即加载，
    // 再订阅后续变化（订阅晚了事件不再来）。
    final cur = widget.handler.mediaItem.value;
    if (cur?.id != null) {
      _loadedFor = cur!.id;
      _load(cur.id);
    }
    widget.handler.mediaItem.listen(_onMediaChanged);
    _posSub = widget.handler.player.positionStream.listen(_onPosition);
    _scroll.addListener(_onScroll);
  }

  @override
  void dispose() {
    _settleTimer?.cancel();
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
      _idleLine = null;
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
    _lastPos = pos;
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
    if (found != _curLine) {
      setState(() => _curLine = found);
      // 自动滚动：当前行滚到视口约 40% 高度处；用户刚滑动过则不打扰
      if (found >= 0 &&
          DateTime.now().isAfter(_userScrollUntil) &&
          _scroll.hasClients) {
        final target = (found * _lineH - _scroll.position.viewportDimension * 0.4)
            .clamp(0.0, _scroll.position.maxScrollExtent);
        _scroll.animateTo(target,
            duration: const Duration(milliseconds: 300), curve: Curves.easeOut);
      }
    } else if (found >= 0 && _idleLine == null) {
      // 同一行内推进：卡拉OK字级进度要跟着刷新
      setState(() {});
    }
  }

  /// 手动滚动期间：清掉停稳行；停稳 300ms 后把停在播放位置的那行标出来。
  void _onScroll() {
    if (!mounted) return;
    _settleTimer?.cancel();
    if (_idleLine != null) setState(() => _idleLine = null);
    _settleTimer = Timer(const Duration(milliseconds: 300), _markIdleLine);
  }

  /// 滚动停稳：算出此刻视口 40% 高度处对应哪行，仅该行加粗+挂时间徽标。
  void _markIdleLine() {
    if (!mounted || !_scroll.hasClients) return;
    final ls = lines;
    if (ls == null || ls.isEmpty) return;
    final offset = _scroll.offset + _scroll.position.viewportDimension * 0.4 - 120;
    final i = (offset / _lineH).floor().clamp(0, ls.length - 1);
    setState(() => _idleLine = i);
  }

  /// 跳到第 i 句：seek 到该行起始时间，并给一点自动滚动豁免前的余量。
  Future<void> _jumpTo(int i) async {
    final ls = lines;
    if (ls == null || i < 0 || i >= ls.length) return;
    _userScrollUntil = DateTime.now().add(const Duration(seconds: 2));
    setState(() => _idleLine = null);
    await widget.handler.seek(Duration(milliseconds: ls[i].startMs));
  }

  /// 行时长（下一行 start - 本行 start，末行兜底 8s）：字级插值用。
  Duration _lineDur(int i) {
    final ls = lines!;
    final next = i + 1 < ls.length ? ls[i + 1].startMs : ls[i].startMs + 8000;
    final d = next - ls[i].startMs;
    return Duration(milliseconds: d <= 0 ? 8000 : d);
  }

  /// 当前行字级进度 0.0~1.0（线性插值：行内均匀推进）。
  double get _karaokeFrac {
    final ls = lines;
    if (ls == null || _curLine < 0 || _curLine >= ls.length) return 0;
    final line = ls[_curLine];
    final durMs = _lineDur(_curLine).inMilliseconds;
    if (durMs <= 0) return 1;
    final into = _lastPos.inMilliseconds - line.startMs;
    return (into / durMs).clamp(0.0, 1.0);
  }

  static const double _lineH = 52.0;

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
      onPanDown: (_) =>
          _userScrollUntil = DateTime.now().add(const Duration(seconds: 4)),
      child: ShaderMask(
        // 上下淡出，视觉聚焦当前行
        shaderCallback: (bounds) => const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Colors.transparent, Colors.white, Colors.white, Colors.transparent
          ],
          stops: [0.0, 0.12, 0.85, 1.0],
        ).createShader(bounds),
        blendMode: BlendMode.dstIn,
        child: ListView.builder(
          controller: _scroll,
          padding: const EdgeInsets.symmetric(vertical: 120, horizontal: 40),
          itemExtent: _lineH,
          itemCount: ls.length,
          itemBuilder: (context, i) {
            final active = i == _curLine;
            final idle = i == _idleLine; // 滑动停稳标记行：加粗+时间
            return SizedBox(
              height: _lineH,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: idle ? () => _jumpTo(i) : null,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Expanded(
                      child: active
                          // 当前行：逐字卡拉OK染色（前段白亮、后段暗）
                          ? _KaraokeText(
                              text: ls[i].text,
                              frac: _karaokeFrac,
                              done: Colors.white,
                              todo: Colors.white.withOpacity(0.35),
                              fontSize: 18,
                              bold: true,
                            )
                          : Text(
                              ls[i].text,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              // 居中偏左：文本块内让开右侧时间列的空间后居中
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: idle ? 17 : 15,
                                fontWeight:
                                    idle ? FontWeight.bold : FontWeight.normal,
                                color: Colors.white
                                    .withOpacity(idle ? 0.9 : 0.35),
                              ),
                            ),
                    ),
                    // 仅滑动停稳的那行右侧显示时间（正常播放态无任何徽标，
                    // v2.9.39 用户点单：「未滑动状态没有任何标记」）
                    if (idle) ...[
                      const SizedBox(width: 8),
                      _TimeChip(
                          startMs: ls[i].startMs, onTap: () => _jumpTo(i)),
                    ],
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

/// 逐字卡拉OK文本（v2.9.38）：把 [text] 按字符切开，前 [frac] 比例的
/// 字画 [done] 色，其余画 [todo] 色。行级时间戳没有字级精度，这里按
/// 字符数线性插值（中文歌词逐字均匀推进，观感接近 QQ 音乐）。
class _KaraokeText extends StatelessWidget {
  final String text;
  final double frac;
  final Color done;
  final Color todo;
  final double fontSize;
  final bool bold;
  const _KaraokeText({
    required this.text,
    required this.frac,
    required this.done,
    required this.todo,
    required this.fontSize,
    required this.bold,
  });

  @override
  Widget build(BuildContext context) {
    final chars = text.characters.toList();
    final nDone = (frac * chars.length).round().clamp(0, chars.length);
    return Text.rich(
      TextSpan(
        children: [
          for (var i = 0; i < chars.length; i++)
            TextSpan(
              text: chars[i],
              style: TextStyle(
                fontSize: fontSize,
                fontWeight: bold ? FontWeight.bold : FontWeight.normal,
                color: i < nDone ? done : todo,
              ),
            ),
        ],
      ),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      textAlign: TextAlign.center,
    );
  }
}

/// 滑动停稳行的时间徽标（00:52）：点击 seek 到该句。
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
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(10),
          color: Colors.white.withOpacity(0.12),
        ),
        child: Text(label,
            style: TextStyle(
              fontSize: 11,
              color: Colors.white.withOpacity(0.85),
            )),
      ),
    );
  }
}
