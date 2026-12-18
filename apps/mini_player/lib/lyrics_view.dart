import 'dart:async';

import 'package:audio_service/audio_service.dart' as asvc;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;

import 'audio_handler.dart';
import 'subsonic.dart';

/// 歌词行：毫秒时间戳 + 文本。
class LyricLine {
  final int startMs;
  final String text;
  const LyricLine(this.startMs, this.text);
}

/// 播放页歌词（v2.9.44 二次对齐 QQ 音乐）：
/// - **顶部信息区**：歌名 + 歌手固定在歌词列表上方（QQ 式，用户 11-22 点单）；
/// - **卡拉OK永远跟真实播放位置**：当前行单字平滑填充（ShaderMask 宽度渐扫，
///   字内平滑）；任何滚动状态下都持续刷新（v2.9.43 之前在选中态冻结 = 加粗
///   半截停住的根因之一）；
/// - **正常播放态没有任何时间徽标**；
/// - **用户拖动时**：视口 40% 处那行实时加粗+挂时间胶囊（拖动中就全显示，
///   不等停稳，v2.9.45 按用户点单）；点选中行/胶囊 = 跳转；点其他行 = 带到选中位。
///   v2.9.43 bug 修复：自动跟滚不再误触发"停稳选中"逻辑（正常播放凭空出现
///   加粗+胶囊的根因）。
/// - **双锚点（v2.9.46 QQ 式）**：自动跟滚把当前行放在**离顶部两行**处；
///   用户拖动浏览时加粗行仍在视口中间（40%）。
/// - 暂停/未播放进入歌词页也定位到当前句（v2.9.46 修复：之前 positionStream
///   暂停时不发事件，进来永远停在列表开头）。
class LyricsView extends StatefulWidget {
  final Subsonic client;
  final AudioHandler handler;
  const LyricsView({super.key, required this.client, required this.handler});

  @override
  State<LyricsView> createState() => _LyricsViewState();
}

class _LyricsViewState extends State<LyricsView> {
  List<LyricLine>? lines; // null = loading; [] = 无歌词
  // v2.9.74: word-level yrc words (null = no yrc, fall back to line karaoke)
  List<YrcWord>? _yrc;
  // per-line index into _yrc: first word index of each line
  List<int>? _yrcLineStarts;
  String? _loadedFor;
  StreamSubscription<Duration>? _posSub;
  // mediaItem 广播经 rxdart 转发，元素类型非空 MediaItem
  StreamSubscription<asvc.MediaItem?>? _mediaSub;
  final ScrollController _scroll = ScrollController();
  int _curLine = -1;
  DateTime _userScrollUntil = DateTime.now(); // 手动滚动后暂停自动跟滚动
  Duration _lastPos = Duration.zero; // 卡拉OK进度用（每帧位置）
  // 选中行（视口 40% 处那行）：加粗+挂时间。v2.9.45：拖动中就实时显示
  // （不等停稳，行号随滚动位置持续跟随）。
  int? _idleLine;
  // v2.9.44：只有用户真正拖过列表才进入"浏览选中"态。
  // 之前用 addListener 判滚动，自动跟滚的 animateTo 也会触发 → 正常播放
  // 时凭空出现加粗行+时间胶囊（用户点单 bug）。
  bool _browsing = false;

  /// v2.9.54 歌词同步校准：LRC 行首时间戳普遍比实际人声**晚**
  /// 0.5~1.5s（各源抓取的通病——声音唱到这句中段，时间戳才到）。
  /// 全局负偏移：比对时把播放位置提前 [kLyricsLeadMs]。
  /// 凭实测「唱到难过了加粗还在挥、整行切换晚两字」取 800ms；
  /// 再偏差可按歌微调（无字级时间戳的 LRC 格式上限，非 bug）。
  static const int kLyricsLeadMs = 800;

  /// v2.9.74：yrc 逐字时间戳本身是准的（来自官方逐字轴），800ms 提前量
  /// 只对行级 LRC 的滞后时间戳有意义——yrc 模式下行查找与字级渲染都用 0，
  /// 否则会整体提前 0.8s 点亮。
  int get _leadMs => _yrc != null ? 0 : kLyricsLeadMs;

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
    // v2.9.51：mediaItem 订阅必须存起来并在 dispose 取消——之前裸 listen
    // 永不取消，页面销毁后事件仍打到旧 State（配合 mounted 闸双保险，
    // 闪退根因修复）。
    _mediaSub = widget.handler.mediaItem.listen(_onMediaChanged);
    // v2.9.54：默认 positionStream 对 3-5 分钟的歌每 ~200ms 才发一次
    //（800 步钳制 maxPeriod 200ms）——行切换/卡拉OK整体滞后半拍
    //（用户 11-24 点单「唱到难过了加粗还在挥」的延迟成分之一）。
    // 歌词页自建 50ms 粒度位置流（minPeriod 20ms），页面销毁即停。
    _posSub = widget.handler.player
        .createPositionStream(
          steps: 800,
          minPeriod: const Duration(milliseconds: 20),
          maxPeriod: const Duration(milliseconds: 50),
        )
        .listen(_onPosition);
    _scroll.addListener(_onScroll);
  }

  @override
  void dispose() {
    _mediaSub?.cancel();
    _posSub?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  void _onMediaChanged(asvc.MediaItem? item) {
    // ⚠️ 闪退真凶（v2.9.51，crash_log 实锤）：mediaItem 广播事件到达时
    // State 可能已从树上卸载（切歌瞬间页面重建/生命周期竞态），此时
    // setState 撞上 element==null 直接抛未捕获异常带崩整个 App。
    // 特征与用户描述完全吻合：「点一首没播过的歌闪退，第二次正常」——
    // 切歌触发 mediaItem 同步广播，竞态窗口就一次。
    if (!mounted) return;
    final id = item?.id;
    if (id == null || id == _loadedFor) return;
    setState(() {
      lines = null;
      _yrc = null;
      _yrcLineStarts = null;
      _loadedFor = id;
      _curLine = -1;
      _idleLine = null;
      _browsing = false;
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
    // v2.9.74: in parallel, try word-level yrc (title/artist from the media
    // item locate the server-side sidecar). On success, rebuild with word
    // timing; on miss keep line-level LRC rendering.
    final mi = widget.handler.mediaItem.value;
    if (mi != null && mi.title.isNotEmpty) {
      try {
        final words = await widget.client
            .yrc(id, mi.title, mi.artist ?? '');
        if (mounted && _loadedFor == id && words != null && words.isNotEmpty) {
          setState(() {
            _yrc = words;
            // derive per-line display rows from yrc itself (line text = join
            // of its words); replace lines with yrc-derived rows so scroll/
            // seek use yrc line starts.
            final byLine = <int, List<YrcWord>>{};
            for (final w in words) {
              (byLine[w.lineIndex] ??= []).add(w);
            }
            final lineIdxs = byLine.keys.toList()..sort();
            _yrcLineStarts = [
              for (final li in lineIdxs)
                words.indexOf(byLine[li]!.first),
            ];
            lines = [
              for (final li in lineIdxs)
                LyricLine(
                  byLine[li]!.first.startMs,
                  byLine[li]!.map((w) => w.text).join(),
                ),
            ];
          });
        }
      } catch (_) {}
    }
    // v2.9.46：歌词加载完立即按当前位置定位一次（暂停态 positionStream
    // 不发事件，之前进来永远从头展示）。等一帧让 ListView 完成布局
    // （hasClients），否则首次 jumpTo 静默失败。
    if (mounted) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _onPosition(widget.handler.player.position);
      });
    }
  }

  /// 自动跟滚目标 offset：当前行落在**离顶部两行**（QQ 式，v2.9.46 点单）。
  /// ListView 上下 padding 各 120：offset=0 时首行顶在 120px 处，
  /// 行 i 的顶 = i*52 - 120（offset 系），要对齐到视口顶下 2 行。
  double _followOffset(int i) {
    final raw = i * _lineH - 2 * _lineH;
    return raw.clamp(0.0, _maxFollowOffset());
  }

  /// 滚动极限（v2.9.52 用户点单）：自动跟滚的行程以"最后一句到达视口中间"
  /// 为上限，不再用底部 420 padding 撑出的 maxScrollExtent——末尾几句
  /// 不会一路顶到屏幕最下方，最后一句最多停在视口中间。
  /// 视口中间 = (viewport - lineH) / 2；行 i 顶在视口中间所需 offset =
  /// i*lineH - 120(padding) - (viewport/2 - lineH/2)。
  double _maxFollowOffset() {
    if (!_scroll.hasClients) return 0;
    final vp = _scroll.position.viewportDimension;
    final mid = ls_lastIndex * _lineH -
        120 -
        (vp / 2 - _lineH / 2);
    return mid.clamp(0.0, _scroll.position.maxScrollExtent);
  }

  int get ls_lastIndex {
    final ls = lines;
    return ls == null || ls.isEmpty ? 0 : ls.length - 1;
  }

  // v2.9.47：自动跟滚平滑动画进行中（屏蔽 _onScroll 的浏览态误触发）
  bool _animatingFollow = false;

  /// 自动跟滚平滑滚动（350ms easeOut）。若上一次动画还在跑，直接
  /// 跳目标（连续快速换行时不堆积动画）。用户手势一来立即让位
  ///（_onScroll 里检测到真实拖动会打断）。
  void _animateFollow(double target) {
    if (_animatingFollow) {
      _scroll.jumpTo(target);
      return;
    }
    _animatingFollow = true;
    _scroll
        .animateTo(
      target,
      duration: const Duration(milliseconds: 350),
      curve: Curves.easeOutCubic,
    )
        .whenComplete(() => _animatingFollow = false);
  }

  /// 二分查找当前时间所在行（最后一个 start <= pos 的行）。
  /// v2.9.54：行查找与卡拉OK插值都用**提前 kLyricsLeadMs 的比对位置**
  /// （LRC 行首时间戳普遍晚于实际人声，见字段注释）。
  void _onPosition(Duration pos) {
    _lastPos = pos;
    final ls = lines;
    if (ls == null || ls.isEmpty || !mounted) return;
    // v2.9.57：用户停止滑动、自动跟滚恢复时清掉浏览选中态（加粗+时间胶囊
    // 随之消失）——用户点单「不滑动状态下自动回到当前歌词时，滑动的标记
    // 可以消失」。此前 _exitBrowsing 只在点行跳转时触发，浏览标记会一直挂着。
    if (_browsing &&
        DateTime.now().isAfter(_userScrollUntil) &&
        _scroll.position.userScrollDirection == ScrollDirection.idle) {
      _exitBrowsing();
    }
    // v2.9.57：纯文本歌词（无时间戳）不参与行查找/跟滚/卡拉OK。
    if (!_lyricsSynced) return;
    final ms = pos.inMilliseconds - _leadMs;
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
      // 自动滚动：当前行滚到**离顶部两行**（QQ 式 v2.9.46）；用户刚滑动过
      // 则不打扰。v2.9.47：改 350ms 平滑动画（用户点单「切换突变不自然」）；
      // 动画期间 _animatingFollow=true，让 _onScroll 屏蔽（不会误触发
      // 浏览选中态）。
      if (found >= 0 &&
          DateTime.now().isAfter(_userScrollUntil) &&
          _scroll.hasClients) {
        _animateFollow(_followOffset(found));
      }
    } else {
      // 同一行内推进：卡拉OK字级进度必须持续刷新。
      // v2.9.43 bug：这里曾带 `_idleLine == null` 条件 → 一旦出现选中行
      // （哪怕是误触发），卡拉OK填充就冻结在原地 =「加粗到一半停止」。
      // v2.9.57：只有当前行真的在视口内、且确实处于播放中才逐帧重建；
      // 暂停态位置流不再发事件（天然静默）。无脑 setState 会把整个
      // ListView 以 20fps 全量重建（百行级列表=可感知卡顿，用户点单
      // 「点一下时间歌词会卡死」的成分之一）。
      if (_curLine >= 0 && (_yrc != null || _karaokeFrac < 1.0)) {
        setState(() {});
      }
    }
  }

  /// 用户拖动/滚动期间：视口 40% 处那行实时加粗+挂时间（拖动中就全显示，
  /// 不等停稳，v2.9.45 点单）。自动跟滚不进这里（jumpTo 仍会触发 listener，
  /// 用 userScrollDirection 屏蔽）。
  void _onScroll() {
    if (!mounted || !_scroll.hasClients) return;
    final ls = lines;
    if (ls == null || ls.isEmpty) return;
    // v2.9.47：自动跟滚的平滑动画本身引发的滚动——不算用户浏览。
    // （userScrollDirection 在 animateTo 期间是 idle，但保险起见双闸。）
    if (_animatingFollow &&
        _scroll.position.userScrollDirection == ScrollDirection.idle) {
      return;
    }
    if (!_browsing) {
      // 非用户手势引发的滚动（自动跟滚）：忽略
      if (_scroll.position.userScrollDirection == ScrollDirection.idle) {
        return;
      }
      // 真实用户手势：打断跟滚动画
      _animatingFollow = false;
      _browsing = true;
    }
    final offset =
        _scroll.offset + _scroll.position.viewportDimension * 0.4 - 120;
    final i = (offset / _lineH).floor().clamp(0, ls.length - 1);
    if (i != _idleLine) {
      setState(() => _idleLine = i);
    }
  }

  /// 退出浏览态（回滑到自动跟滚）：清掉全部选中态。
  void _exitBrowsing() {
    if (mounted && (_browsing || _idleLine != null)) {
      setState(() {
        _browsing = false;
        _idleLine = null;
      });
    }
  }

  /// 点任意行：把该行动画滚到选中位（视口 40%），停稳后它就是选中行
  /// （加粗+时间胶囊）。不 seek。
  void _bringToCenter(int i) {
    final ls = lines;
    if (ls == null || i < 0 || i >= ls.length || !_scroll.hasClients) return;
    _browsing = true; // 点选进入浏览态（否则停稳检测被屏蔽）
    _userScrollUntil = DateTime.now().add(const Duration(seconds: 4));
    final target = (i * _lineH - _scroll.position.viewportDimension * 0.4)
        .clamp(0.0, _scroll.position.maxScrollExtent);
    setState(() => _idleLine = i); // 立即标亮+挂时间（不等动画）
    _scroll.animateTo(
      target,
      duration: const Duration(milliseconds: 320),
      curve: Curves.easeOutCubic,
    );
  }

  /// 跳到第 i 句：seek 到该行起始时间并退出浏览态（回到正常播放高亮）。
  Future<void> _jumpTo(int i) async {
    final ls = lines;
    if (ls == null || i < 0 || i >= ls.length) return;
    _userScrollUntil = DateTime.now().add(const Duration(seconds: 2));
    _exitBrowsing();
    await widget.handler.seek(Duration(milliseconds: ls[i].startMs));
  }

  /// 行时长（下一行 start - 本行 start，末行兜底 8s）：字级插值用。
  Duration _lineDur(int i) {
    final ls = lines!;
    final next = i + 1 < ls.length ? ls[i + 1].startMs : ls[i].startMs + 8000;
    final d = next - ls[i].startMs;
    return Duration(milliseconds: d <= 0 ? 8000 : d);
  }

  /// 歌词是否可用（有真实时间戳）。部分来源下载时带的是纯文本「歌词」
  ///（无 [mm:ss] 行），App 端曾把全部行 start 折叠成 0 → 所有行显示
  /// 00:00、点行 seek(0) 卡死、卡拉OK原地全亮。服务端已过滤（v2.9.57），
  /// 历史脏数据靠这里兜底：按纯文本浏览渲染，不做跟滚/卡拉OK/时间胶囊。
  bool get _lyricsSynced {
    final ls = lines;
    if (ls == null || ls.isEmpty) return false;
    return ls.any((l) => l.startMs > 0);
  }

  /// 当前行字级进度 0.0~1.0（线性插值：行内均匀推进）。
  /// v2.9.54：与行查找同用提前 kLyricsLeadMs 的比对位置——填充和
  /// 行切换必须一致，否则切换早了、填充还慢半拍。
  /// v2.9.74：yrc 逐字模式下不再走行级插值（渲染直接用每字的 startMs），
  /// 这个 getter 仅在无 yrc 时被消费；但 _onPosition 的「继续刷新」闸门
  /// 需要在 yrc 模式下也放行（每帧都有字在推进）。
  double get _karaokeFrac {
    final ls = lines;
    if (ls == null || _curLine < 0 || _curLine >= ls.length) return 0;
    if (!_lyricsSynced) return 0;
    if (_yrc != null) return 0; // word-level mode: not consumed
    final line = ls[_curLine];
    final durMs = _lineDur(_curLine).inMilliseconds;
    if (durMs <= 0) return 1;
    final into = _lastPos.inMilliseconds - kLyricsLeadMs - line.startMs;
    return (into / durMs).clamp(0.0, 1.0);
  }

  /// v2.9.74: 当前渲染行 i（= lines 索引）对应的 yrc 字列表；无 yrc 或行号
  /// 越界返回 null（走行级插值）。lines 在 yrc 模式下就是按 yrc 行构建的，
  /// 索引一一对应。
  List<YrcWord>? _yrcLine(int i) {
    final words = _yrc;
    if (words == null) return null;
    final lineIdx = _yrcDisplayLineIndex(i);
    if (lineIdx == null) return null;
    return words.where((w) => w.lineIndex == lineIdx).toList();
  }

  /// lines[i] 是按 yrc 行序重建的（_load 里 lineIdxs 排序后逐行 push），
  /// 第 i 行显示文本对应原始 yrc lineIndex = 第 i 个不同行号。直接从
  /// _yrcLineStarts 反查：start 数组第 i 项的字.lineIndex 即原始行号。
  int? _yrcDisplayLineIndex(int i) {
    final starts = _yrcLineStarts;
    final words = _yrc;
    if (starts == null || words == null || i < 0 || i >= starts.length) {
      return null;
    }
    return words[starts[i]].lineIndex;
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
        child: Text('暂无歌词', style: TextStyle(color: Colors.grey, fontSize: 14)),
      );
    }
    // v2.9.52：恢复顶部歌名+歌手（用户 11-24 点单「上方应该是歌曲名称和
    // 歌手名称」——v2.9.51 按 11-23 指令撤回过，以最新指令为准）。
    // 下方列表仍然只放歌词（不出现一行歌词等任何其他内容）。
    final mi = widget.handler.mediaItem.value;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(40, 24, 40, 8),
          child: SizedBox(
            width: double.infinity,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  mi?.title ?? '',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 20,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  mi?.artist ?? '',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: Colors.white.withOpacity(0.6),
                    fontSize: 14,
                  ),
                ),
              ],
            ),
          ),
        ),
        Expanded(
          child: GestureDetector(
      // 用户手动滚动后 4 秒内不自动跟滚
      onPanDown: (_) =>
          _userScrollUntil = DateTime.now().add(const Duration(seconds: 4)),
      child: ShaderMask(
        // 上下淡出，视觉聚焦当前行
        shaderCallback: (bounds) => const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Colors.transparent,
            Colors.white,
            Colors.white,
            Colors.transparent,
          ],
          stops: [0.0, 0.12, 0.85, 1.0],
        ).createShader(bounds),
        blendMode: BlendMode.dstIn,
        child: ListView.builder(
          controller: _scroll,
          // v2.9.47：底部 padding 加大到 420——之前 120 时最后一行
          // 滚不到视口中间（40% 锚点），差两行；420 让末行也能到中间。
          padding: const EdgeInsets.fromLTRB(40, 120, 40, 420),
          itemExtent: _lineH,
          itemCount: ls.length,
          itemBuilder: (context, i) {
            final active = i == _curLine;
            // 选中行：用户拖动中实时跟随/点中的那行（加粗+时间，拖动中
            // 就全显示，v2.9.45 点单）
            final idle = i == _idleLine;
            // 点击语义：选中的行再点 = 跳转该句；未选中的行点 =
            // 把它带到选中位（动画滚到中间+出现时间胶囊），不 seek
            return SizedBox(
              height: _lineH,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                // v2.9.57：纯文本歌词（无时间戳）点行无跳转语义（seek 会
                // 全部跳 0）；仅保留浏览选中。
                onTap: !_lyricsSynced
                    ? () => _bringToCenter(i)
                    : idle
                        ? () => _jumpTo(i)
                        : () => _bringToCenter(i),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Expanded(
                      child: active
                          // 当前行：卡拉OK填充。v2.9.74：有 yrc 时按每字真实
                          // 时间逐字点亮（QQ 式）；否则行级线性插值填充。
                          ? (_yrcLine(i) != null
                              ? _KaraokeYrc(
                                  words: _yrcLine(i)!,
                                  posMs: _lastPos.inMilliseconds - _leadMs,
                                  done: Colors.white,
                                  todo: Colors.white.withOpacity(0.35),
                                  fontSize: 18,
                                  bold: true,
                                )
                              : _KaraokeText(
                                  text: ls[i].text,
                                  frac: _karaokeFrac,
                                  done: Colors.white,
                                  todo: Colors.white.withOpacity(0.35),
                                  fontSize: 18,
                                  bold: true,
                                ))
                          : Text(
                              ls[i].text,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.left,
                              style: TextStyle(
                                fontSize: idle ? 17 : 15,
                                fontWeight: idle
                                    ? FontWeight.bold
                                    : FontWeight.normal,
                                color: Colors.white.withOpacity(
                                  idle ? 0.9 : 0.35,
                                ),
                              ),
                            ),
                    ),
                    // 仅选中的行右侧显示时间（正常播放态无任何徽标）
                    if (idle) ...[
                      const SizedBox(width: 8),
                      _TimeChip(
                        startMs: ls[i].startMs,
                        onTap: () => _jumpTo(i),
                      ),
                    ],
                  ],
                ),
              ),
            );
          },
        ),
              ),
            ),
        ),
      ],
    );
  }
}

/// 逐字卡拉OK文本（v2.9.41 平滑填充版）：整行画成 [todo] 底色文字，
/// 上面叠一层 ShaderMask——按 [frac] 把前缀宽度内的字"扫"成 [done] 色。
/// 渐变带有个 ~1 字宽的过渡区，所以单个字内部也是平滑填充（QQ 音乐式），
/// 而不是 v2.9.38 的整字跳变。行级时间戳没有字级精度，frac 按字符数
/// 线性插值（中文歌词逐字均匀推进）。
///
/// v2.9.46 修复「最后一个词没了」：长行曾用 SizedBox(width=总宽) 硬排——
/// 文本超出可用宽度时既不省略也不缩放，尾部直接画出界外=看不见。
/// 现按 QQ 式处理：放不下就整体缩小字号（FittedBox），绝不丢字。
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
    return LayoutBuilder(
      builder: (context, constraints) {
        // 先无上限量自然宽度：放得下就原字号左对齐；放不下整体缩小（QQ 式）
        final tp = TextPainter(
          text: TextSpan(text: text, style: baseStyle),
          textDirection: TextDirection.ltr,
          maxLines: 1,
        )..layout();
        final naturalW = tp.size.width;
        tp.dispose();
        final availW = constraints.maxWidth;
        final scale = naturalW > availW ? availW / naturalW : 1.0;
        final displayW = naturalW * scale;
        // 填充宽度按缩放后的显示宽度算（ShaderMask 在缩放后的坐标系上）
        final fillW = (displayW * frac.clamp(0.0, 1.0)).clamp(0.0, displayW);
        const feather = 14.0; // 过渡带宽度（px）：单字内部也平滑渐变
        return Align(
          alignment: Alignment.centerLeft,
          child: SizedBox(
            width: displayW,
            height: fontSize * 1.4,
            child: Stack(
              // ⚠️两层必须同锚点：曾默认 Stack alignment=center，底层
              // FittedBox 居中而 Positioned.fill 从左上铺满 → 缩放行两层
              // 错开 =「重影」（v2.9.47 用户截图实锤）。统一
              // alignment: topLeft + 内部 Align(centerLeft) 后完全重合。
              alignment: Alignment.topLeft,
              children: [
                // 底层：整行未唱色（FittedBox：长行整体缩小，绝不裁字）
                Positioned.fill(
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Text(text, maxLines: 1, style: baseStyle),
                    ),
                  ),
                ),
                // 上层：已唱色文本，用 ShaderMask 把 fillW 之外裁掉
                //（过渡带内 alpha 渐变 = 字内平滑填充；blendMode.dstIn =
                // 上层只保留遮罩不透明部分）
                Positioned.fill(
                  child: ShaderMask(
                    shaderCallback: (bounds) => LinearGradient(
                      begin: Alignment.centerLeft,
                      end: Alignment.centerRight,
                      colors: const [
                        Color(0xFFFFFFFF),
                        Color(0xFFFFFFFF),
                        Color(0x00000000),
                      ],
                      stops: [
                        0.0,
                        (fillW / bounds.width).clamp(0.0, 1.0),
                        ((fillW + feather) / bounds.width).clamp(0.0, 1.0),
                      ],
                    ).createShader(bounds),
                    blendMode: BlendMode.dstIn,
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Text(text, maxLines: 1, style: doneStyle),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// 逐字卡拉OK（v2.9.74）：每个字有真实毫秒起止（网易 yrc），按播放位置
/// 独立点亮。与 _KaraokeText 的区别：不再按整行线性插值——
/// 「唱完整句但加粗还差小半句」的根因（间奏时间摊进行内插值）被根除。
/// 渲染结构同 _KaraokeText（两层文本 + ShaderMask 扫描），但填充宽度按
/// 「已唱完的字的累计宽度 + 当前字内插值」计算：先 TextPainter 量每个字
/// 的前缀宽度，再取 posMs 落在哪个字，字内按 (posMs-start)/dur 平滑。
class _KaraokeYrc extends StatelessWidget {
  final List<YrcWord> words;
  final int posMs;
  final Color done;
  final Color todo;
  final double fontSize;
  final bool bold;
  const _KaraokeYrc({
    required this.words,
    required this.posMs,
    required this.done,
    required this.todo,
    required this.fontSize,
    required this.bold,
  });

  @override
  Widget build(BuildContext context) {
    final text = words.map((w) => w.text).join();
    final baseStyle = TextStyle(
      fontSize: fontSize,
      fontWeight: bold ? FontWeight.bold : FontWeight.normal,
      color: todo,
    );
    final doneStyle = baseStyle.copyWith(color: done);
    return LayoutBuilder(
      builder: (context, constraints) {
        final tp = TextPainter(
          text: TextSpan(text: text, style: baseStyle),
          textDirection: TextDirection.ltr,
          maxLines: 1,
        )..layout();
        final naturalW = tp.size.width;
        // per-word prefix widths (cumulative char offsets). Use
        // getBoxesForRange for precision; fallback: proportional split.
        final prefix = <double>[];
        var acc = 0.0;
        for (var i = 0; i < words.length; i++) {
          prefix.add(acc);
          acc += _wordWidth(tp, text, words, i);
        }
        tp.dispose();
        final availW = constraints.maxWidth;
        final scale = naturalW > availW ? availW / naturalW : 1.0;
        final displayW = naturalW * scale;
        // find current word: last word with startMs <= posMs
        var cur = -1;
        for (var i = 0; i < words.length; i++) {
          if (words[i].startMs <= posMs) cur = i;
        }
        double fillW;
        if (cur < 0) {
          fillW = 0;
        } else {
          final w = words[cur];
          final wordDur = w.durMs > 0 ? w.durMs : 1;
          final frac =
              ((posMs - w.startMs) / wordDur).clamp(0.0, 1.0);
          final wordW =
              (cur + 1 < words.length ? prefix[cur + 1] : naturalW) -
                  prefix[cur];
          fillW = prefix[cur] + wordW * frac;
        }
        fillW = (fillW * scale).clamp(0.0, displayW);
        const feather = 14.0;
        return Align(
          alignment: Alignment.centerLeft,
          child: SizedBox(
            width: displayW,
            height: fontSize * 1.4,
            child: Stack(
              alignment: Alignment.topLeft,
              children: [
                Positioned.fill(
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Text(text, maxLines: 1, style: baseStyle),
                    ),
                  ),
                ),
                Positioned.fill(
                  child: ShaderMask(
                    shaderCallback: (bounds) => LinearGradient(
                      begin: Alignment.centerLeft,
                      end: Alignment.centerRight,
                      colors: const [
                        Color(0xFFFFFFFF),
                        Color(0xFFFFFFFF),
                        Color(0x00000000),
                      ],
                      stops: [
                        0.0,
                        (fillW / bounds.width).clamp(0.0, 1.0),
                        ((fillW + feather) / bounds.width).clamp(0.0, 1.0),
                      ],
                    ).createShader(bounds),
                    blendMode: BlendMode.dstIn,
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Text(text, maxLines: 1, style: doneStyle),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  /// Width of word i in the laid-out text. Words are concatenated without
  /// separators; measure each word's box via getBoxesForRange on its char
  /// range (max 2 boxes: surrogate pairs won't occur for CJK).
  double _wordWidth(TextPainter tp, String text, List<YrcWord> words, int i) {
    var start = 0;
    for (var k = 0; k < i; k++) {
      start += words[k].text.length;
    }
    final end = start + words[i].text.length;
    if (end > text.length) return 0;
    final boxes = tp.getBoxesForSelection(TextSelection(
      baseOffset: start,
      extentOffset: end,
    ));
    if (boxes.isEmpty) return 0;
    final left = boxes.first.left;
    final right = boxes.last.right;
    return (right - left).clamp(0.0, double.infinity);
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
        child: Text(
          label,
          style: TextStyle(fontSize: 11, color: Colors.white.withOpacity(0.85)),
        ),
      ),
    );
  }
}
