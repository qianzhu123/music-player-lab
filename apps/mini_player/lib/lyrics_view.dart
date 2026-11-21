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

/// 播放页歌词（v2.9.41 对齐 QQ 音乐，参照用户截图 10-13 分析）：
/// - **绿色卡拉OK永远跟真实播放位置**（与滑动选中完全独立）：当前行
///   单字平滑填充（ShaderMask 宽度渐扫，字内也平滑，非整字跳变）；
/// - **正常播放态没有任何时间徽标**（截图 #10）；
/// - **滑动浏览时**：点任意行 → 该行动画滚到选中位（视口 ~40%）并显示
///   右侧时间胶囊；选中的行加粗（可与播放行同一行共存，截图 #12）；
///   点选中的行或时间胶囊 → 跳转该句（截图 #11/#13 语义）；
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

  /// 点任意行（v2.9.41 用户点单）：把该行动画滚到选中位（视口 40%），
  /// 停稳后它就是选中行（加粗+时间胶囊）。不 seek。
  void _bringToCenter(int i) {
    final ls = lines;
    if (ls == null || i < 0 || i >= ls.length || !_scroll.hasClients) return;
    _settleTimer?.cancel();
    _userScrollUntil = DateTime.now().add(const Duration(seconds: 4));
    final target = (i * _lineH - _scroll.position.viewportDimension * 0.4)
        .clamp(0.0, _scroll.position.maxScrollExtent);
    _scroll.animateTo(target,
        duration: const Duration(milliseconds: 320), curve: Curves.easeOutCubic);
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
            final idle = i == _idleLine; // 选中行（滑动停稳/点中）：加粗+时间
            // 点击语义（v2.9.41）：选中的行再点 = 跳转该句；未选中的行点 =
            // 把它带到选中位（动画滚到中间+出现时间胶囊），不 seek
            return SizedBox(
              height: _lineH,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: idle ? () => _jumpTo(i) : () => _bringToCenter(i),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Expanded(
                      child: active
                          // 当前行：单字平滑卡拉OK填充（绿色渐扫，截图 #10-13
                          // 的语义：永远跟真实播放位置，与选中态独立叠加）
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
                    // 仅选中的行右侧显示时间（正常播放态无任何徽标，截图 #10）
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

/// 逐字卡拉OK文本（v2.9.41 平滑填充版）：整行画成 [todo] 底色文字，
/// 上面叠一层 ShaderMask——按 [frac] 把前缀宽度内的字"扫"成 [done] 色。
/// 渐变带有个 ~1 字宽的过渡区，所以单个字内部也是平滑填充（QQ 音乐式），
/// 而不是 v2.9.38 的整字跳变。行级时间戳没有字级精度，frac 按字符数
/// 线性插值（中文歌词逐字均匀推进）。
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
    final baseStyle = TextStyle(
      fontSize: fontSize,
      fontWeight: bold ? FontWeight.bold : FontWeight.normal,
      color: todo,
    );
    final doneStyle = baseStyle.copyWith(color: done);
    return LayoutBuilder(builder: (context, constraints) {
      // 量出文本实际宽度（填充进度按文本宽度算，与行居中无关）
      final tp = TextPainter(
        text: TextSpan(text: text, style: baseStyle),
        textDirection: TextDirection.ltr,
        maxLines: 1,
      )..layout(maxWidth: constraints.maxWidth);
      final totalW = tp.size.width;
      tp.dispose();
      final fillW = (totalW * frac.clamp(0.0, 1.0)).clamp(0.0, totalW);
      const feather = 14.0; // 过渡带宽度（px）：单字内部也平滑渐变
      return Center(
        child: SizedBox(
          width: totalW,
          child: Stack(children: [
            // 底层：整行未唱色
            Text(text, maxLines: 1, style: baseStyle),
            // 上层：已唱色文本，用 ShaderMask 把 fillW 之外裁掉
            //（过渡带内 alpha 渐变 = 字内平滑填充；blendMode.dstIn =
            // 上层只保留遮罩不透明部分）
            Positioned.fill(
              child: ShaderMask(
                shaderCallback: (bounds) => LinearGradient(
                  begin: Alignment.centerLeft,
                  end: Alignment.centerRight,
                  colors: const [
                    Color(0xFFFFFFFF), Color(0xFFFFFFFF), Color(0x00000000)
                  ],
                  stops: [
                    0.0,
                    (fillW / bounds.width).clamp(0.0, 1.0),
                    ((fillW + feather) / bounds.width).clamp(0.0, 1.0),
                  ],
                ).createShader(bounds),
                blendMode: BlendMode.dstIn,
                child: Text(text, maxLines: 1, style: doneStyle),
              ),
            ),
          ]),
        ),
      );
    });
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
