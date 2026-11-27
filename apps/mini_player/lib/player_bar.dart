import 'dart:async' show StreamSubscription;
import 'dart:math' show pi;
import 'dart:io' show File;
import 'dart:ui' show ImageFilter;

import 'package:audio_service/audio_service.dart' as asvc;
import 'package:flutter/material.dart';
import 'audio_handler.dart';
import 'cover_store.dart';
import 'background_store.dart';
import 'lyrics_view.dart';
import 'pinned_store.dart';
import 'player_bottom_bar.dart' show DraggableProgressBar;
import 'player_prefs.dart';
import 'playlist_page.dart';
import 'queue_page.dart';
import 'subsonic.dart';
import 'toast.dart';

/// 播放页（点歌后从首页推入）：v2.9.34 黑胶改版——
/// 背景 = 用户自设背景（BackgroundStore，模糊度可调；未设背景退回黑底）
/// + 圆形旋转封面（播放时顺时针转）
/// + 单行操作（模式/上一首/播放/下一首/队列/设置）+ 设置弹层（歌单/置顶/倍速/模糊度）。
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
  // 点封面/迷你歌词进歌词页（v2.9.37：之前只 setState 不推 PageView，
  // 页面纹丝不动 = 用户「点歌词跳不过去」的根因）
  final PageController _pageCtrl = PageController();
  // v2.9.51：当前页（0=封面/播放页，1=歌词页）。歌词页上禁止出现
  // 歌名/歌手/一行歌词——信息区在 PageView 外两页共用，必须按页隐藏
  //（用户 11-23 点单近十轮反复出现此问题，根因就是没分页）。
  int _page = 0;

  void _gotoLyrics() {
    _pageCtrl.animateToPage(
      1,
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOutCubic,
    );
  }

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
            // v2.9.34：背景 = 用户自设背景（BackgroundStore，和主界面同一张），
            // 模糊度可调；未设背景退回纯黑。之前的"当前歌封面当背景"是理解偏差。
            ValueListenableBuilder<String?>(
              valueListenable: BackgroundStore.active,
              builder: (context, bgFile, _) => bgFile == null
                  ? Container(color: Colors.black)
                  : _BlurredBackground(file: bgFile, sigma: _blurSigma),
            ),
            SafeArea(
              child: Column(
                children: [
                  AppBar(
                    backgroundColor: Colors.transparent,
                    leading: BackButton(color: Colors.white),
                  ),
                  Expanded(
                    flex: 5,
                    // v2.9.34：封面 ↔ 歌词左右滑动切换（PageView），
                    // 点封面也进歌词（ LyricsView 手动滚动即走，天然支持回滑）
                    child: PageView(
                      controller: _pageCtrl,
                      onPageChanged: (i) {
                        if (mounted) setState(() => _page = i);
                      },
                      children: [
                        GestureDetector(
                          onTap: _gotoLyrics,
                          child: _VinylCover(
                            item: item,
                            spin: _spin,
                            onToggleLyrics: _gotoLyrics,
                          ),
                        ),
                        client != null && item?.id != null
                            ? LyricsView(client: client, handler: handler)
                            : const Center(
                                child: Text(
                                  '暂无歌词',
                                  style: TextStyle(color: Colors.grey),
                                ),
                              ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 20),
                  // v2.9.51 铁律：歌名/歌手/一行歌词**只在播放页**（盘下方）
                  // 显示；滑到歌词页时这块必须彻底消失——信息区在 PageView
                  // 外两页共用，之前没按页隐藏 = 「歌词页下方出现名称和一行
                  // 歌词」近十轮返工的真正根因。歌词页上除了歌词列表不许有
                  // 任何其他内容（用户原话）。
                  if (_page == 0)
                    SizedBox(
                      width: double.infinity,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 28),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              item?.title ?? '',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 24,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              item?.artist ?? '',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: Colors.grey.shade400,
                                fontSize: 14,
                              ),
                            ),
                            const SizedBox(height: 10),
                            _MiniLyrics(
                              client: playerHandlerRef!.client,
                              handler: playerHandlerRef!,
                              onTap: _gotoLyrics,
                            ),
                          ],
                        ),
                      ),
                    ),
                  const Spacer(),
                  const _SeekRow(),
                  // v2.9.34 单行操作：模式 ‹‹ 播放 ›› 队列 设置（六键一行）
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      const _ModeButton(),
                      IconButton(
                        iconSize: 38,
                        color: Colors.white,
                        onPressed: handler.skipToPrevious,
                        icon: const Icon(Icons.skip_previous),
                      ),
                      const _PlayButton(),
                      IconButton(
                        iconSize: 38,
                        color: Colors.white,
                        onPressed: handler.skipToNext,
                        icon: const Icon(Icons.skip_next),
                      ),
                      // 设置入口：加入歌单/置顶/倍速/模糊度/当前播放队列
                      IconButton(
                        iconSize: 24,
                        icon: Icon(Icons.tune, color: Colors.grey.shade300),
                        tooltip: '播放设置',
                        onPressed: () => _showSettingsSheet(context, item),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  /// 设置弹层：只放操作行没有的项目——加入歌单、置顶、倍速、背景模糊度。
  /// （v2.9.35：底部「当前播放」信息条按用户要求删除——播放页顶部本来就
  /// 有歌名/歌手，设置弹层里再放一份是重复；v2.9.34 的看封面/看歌词按钮
  /// 也已退役，歌词切换走封面点击。）
  void _showSettingsSheet(BuildContext context, asvc.MediaItem? item) {
    final handler = playerHandlerRef!;
    final songId = item?.id;
    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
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
                    showAddToPlaylist(
                      context,
                      handler.client!,
                      handler,
                      songId!,
                    );
                  },
                ),
                if (songId != null)
                  _PinSheetTile(songId: songId, onDone: () {}),
                ListTile(
                  leading: const Icon(Icons.speed),
                  title: const Text('倍速'),
                  trailing: ValueListenableBuilder<double>(
                    valueListenable: handler.speed,
                    builder: (context, v, _) => Text(
                      '${v == v.roundToDouble() ? v.toStringAsFixed(1) : v}x',
                      style: const TextStyle(color: Colors.grey),
                    ),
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
                          child: Text(
                            '${_blurSigma.round()}',
                            textAlign: TextAlign.end,
                            style: const TextStyle(
                              color: Colors.grey,
                              fontSize: 12,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                // 当前播放队列挪进设置弹层最下方（v2.9.37 用户点单：
                // 按钮行不再放队列键）
                ListTile(
                  leading: const Icon(Icons.queue_music),
                  title: const Text('当前播放队列'),
                  onTap: () {
                    Navigator.pop(sheetCtx);
                    showQueueSheet(context);
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 模糊背景（v2.9.34）：用户自设背景文件（BackgroundStore.backgrounds/）
/// + 实时 blur（sigma 来自设置）。gaplessPlayback 换图不闪黑。
class _BlurredBackground extends StatelessWidget {
  final String file; // BackgroundStore 背景文件名
  final double sigma;
  const _BlurredBackground({required this.file, required this.sigma});

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<File>(
      future: BackgroundStore.fileOf(file),
      builder: (context, snap) {
        final f = snap.data;
        if (f == null || !f.existsSync()) return Container(color: Colors.black);
        // v2.9.44 性能修复：卡拉OK延迟的根因之一是全屏 ImageFiltered 模糊
        // 每帧重栅格化。RepaintBoundary 把背景锁成独立图层（歌词/唱片刷新
        // 不再连累它重绘）；cacheWidth 降采样到屏宽（原图 4000px 直接模糊
        // 是纯浪费）。
        return RepaintBoundary(
          child: ImageFiltered(
            imageFilter: ImageFilter.blur(
              sigmaX: sigma,
              sigmaY: sigma,
              tileMode: TileMode.decal,
            ),
            child: Image.file(
              f,
              fit: BoxFit.cover,
              cacheWidth: 1080,
              gaplessPlayback: true,
              errorBuilder: (_, __, ___) => Container(color: Colors.black),
            ),
          ),
        );
      },
    );
  }
}

/// 黑胶唱机（v2.9.34 完整版，QQ 音乐式）：盘面（圆封面+黑胶纹理环，
/// 播放时 20s/圈 顺时针转、暂停即停不回卷）+ 唱针臂（播放落下压盘、
/// 暂停抬起，AnimatedRotation 700ms 过渡）。
/// 点按进歌词。
class _VinylCover extends StatelessWidget {
  final asvc.MediaItem? item;
  final AnimationController spin;
  final VoidCallback onToggleLyrics;
  const _VinylCover({
    required this.item,
    required this.spin,
    required this.onToggleLyrics,
  });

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
        // 布局（v2.9.43）：唱片居中 + QQ 式大长臂（杆 120 = 盘半径 0.89，
        // v2.9.42 杆 56 太小被用户否掉）；信息区在盘下，不再放页面顶部。
        return Center(
          child: SizedBox(
            width: 320,
            height: 320,
            child: Stack(
              clipBehavior: Clip.none,
              alignment: Alignment.center,
              children: [
                // ---- 盘面（旋转层，v2.9.44 加 RepaintBoundary：20s/圈连续
                // 旋转 previously 连累全页（含模糊背景）每帧重绘 = 卡顿元凶）----
                RepaintBoundary(
                  child: RotationTransition(
                    turns: spin,
                    child: Container(
                      width: 270,
                      height: 270,
                      decoration: const BoxDecoration(
                        shape: BoxShape.circle,
                        // 黑胶外圈：径向渐变模拟盘面光泽 + 纹理细沟
                        gradient: RadialGradient(
                          colors: [
                            Color(0xFF2A2A2A),
                            Color(0xFF3A3A3A),
                            Color(0xFF1C1C1C),
                            Color(0xFF303030),
                          ],
                          stops: [0.5, 0.58, 0.8, 1.0],
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black45,
                            blurRadius: 24,
                            spreadRadius: 4,
                          ),
                        ],
                      ),
                      child: Center(
                        child: Container(
                          width: 180,
                          height: 180,
                          // v2.9.41：黑边框删除（用户反馈图像周围黑框丑）——
                          // 封面直接贴盘面，仅靠明度差自然分层
                          decoration: const BoxDecoration(
                            shape: BoxShape.circle,
                            color: Color(0xFF262626),
                          ),
                          child: ClipOval(
                            child: uri != null
                                ? PlayerCover(
                                    uri: uri,
                                    fit: BoxFit.cover,
                                    placeholder: const Icon(
                                      Icons.album,
                                      size: 60,
                                      color: Colors.grey,
                                    ),
                                  )
                                : const Icon(
                                    Icons.album,
                                    size: 60,
                                    color: Colors.grey,
                                  ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                // ---- 唱针臂（v2.9.47 QQ 完全同款：配重锤+长杆+S 弯头壳）。
                // 容器 160×310 @ left:170,top:-12；未播放针尖悬在盘右下外
                // （距盘心 179.7），播放整臂摆 17.5° 针尖落盘缘黑带（117）。
                // 几何验算 tmp/arm_geom_v53.py（v2.9.52 的 13° 坐标系混用
                // 算错，实机验证仍在盘外）。
                Positioned(
                  left: 170,
                  top: -12,
                  child: _ToneArm(playing: playing),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// 歌手下方的一行当前句歌词（v2.9.47 恢复，用户点单：播放页要有一行
/// 歌词用来点击进歌词页；歌词页已有歌词列表不重复放）。单行左对齐，
/// 白色半透。数据流独立：mediaItem.value 取当前曲 → lyrics 拉行表，
/// positionStream 二分当前行（与 LyricsView 同算法，轻量复制）。
class _MiniLyrics extends StatefulWidget {
  final Subsonic? client;
  final AudioHandler handler;
  final VoidCallback onTap;
  const _MiniLyrics({
    required this.client,
    required this.handler,
    required this.onTap,
  });

  @override
  State<_MiniLyrics> createState() => _MiniLyricsState();
}

class _MiniLyricsState extends State<_MiniLyrics> {
  List<({int startMs, String text})>? lines; // null = 加载中/无
  String? _loadedFor;
  StreamSubscription<Duration>? _posSub;
  StreamSubscription<asvc.MediaItem?>? _mediaSub;
  int _curLine = -1;

  @override
  void initState() {
    super.initState();
    _loadFor(widget.handler.mediaItem.value);
    _mediaSub = widget.handler.mediaItem.listen(_loadFor);
    _posSub = widget.handler.player.positionStream.listen(_onPosition);
  }

  @override
  void dispose() {
    _posSub?.cancel();
    _mediaSub?.cancel();
    super.dispose();
  }

  Future<void> _loadFor(asvc.MediaItem? item) async {
    final id = item?.id;
    if (id == null || id == _loadedFor) return;
    _loadedFor = id;
    List<({int startMs, String text})> result = [];
    try {
      if (widget.client != null) result = await widget.client!.lyrics(id);
    } catch (_) {}
    if (!mounted || _loadedFor != id) return;
    setState(() {
      lines = result;
      _curLine = -1;
    });
    _onPosition(widget.handler.player.position);
  }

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
    if (found != _curLine) setState(() => _curLine = found);
  }

  @override
  Widget build(BuildContext context) {
    final ls = lines;
    // v2.9.51：前奏期（还没有任何歌词行）保留一行高度（布局不跳），但
    // 不再显示「…」占位符（用户 11-23 点单：省略号不合理）——空白即可，
    // 区域本身可点击进歌词页。
    if (ls == null || ls.isEmpty)
      return const SizedBox(height: 20, width: double.infinity);
    final cur = (_curLine >= 0 && _curLine < ls.length)
        ? ls[_curLine].text
        : '';
    return GestureDetector(
      onTap: widget.onTap,
      behavior: HitTestBehavior.opaque,
      child: SizedBox(
        height: 20,
        width: double.infinity,
        child: cur.isEmpty
            ? null
            : Text(
                cur,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.left,
                style: TextStyle(
                  color: Colors.white.withValues(alpha: 0.75),
                  fontSize: 14,
                ),
              ),
      ),
    );
  }
}

/// 唱针臂（v2.9.47 QQ 完全同款结构，几何经脚本验算 tmp/arm_geom_v47.py）：
/// **配重锤（轴心上方圆柱）+ 长直杆 + 末端 S 弯头壳（弯向盘面）+ 针尖**。
/// 唱针臂（v2.9.52 修正摆角，QQ 参考图同款**一根连续金属杆**）：
/// CustomPaint 一条 path 从轴心画到针尖（先直后 S 弯），stroke 渐变
/// 金属高光——不再是「竖条+方块」拼接（用户 11-23 点单「明显的拼接痕迹」）。
/// 末端白圆头罩（QQ 式）+ 细针。几何验算（v2.9.53 二次修正摆角）：
/// ⚠️ v2.9.50 的 +5° 验算错在坐标系——盘心必须取 Stack 全局 (160,160)，
/// 唱臂容器 @ left:170,top:-12 有偏移。v2.9.52 的 +13° 验算又把旋转轴心
/// 传成了 local(138,18) 而点用了全局坐标——两套坐标混用，+13° 实际头罩
/// 距盘心 159 仍在盘外（用户 11-24 实拍「播放态尾侧根本没碰到唱片」）。
/// v2.9.53 全局坐标统一重算（tmp/arm_geom_v53.py）：+17.5° 时针尖落
/// 117（盘缘黑带 118-133 内缘）、头罩心 109.8（未压中心图 90）、杆最近
/// 94.6 > 90 不压封面；静止 0° 头罩 174.1 / 针尖 179.7 盘外悬空。
/// 细针改为斜向盘心（local (118,296)→(112,304)），落针更贴盘缘。
/// ⚠️ 旋转方向铁律：y-down 坐标正角=顺时针=(0,1)甩向左（盘侧）。
/// 容器 160×310 @ left:170, top:-12；轴心 local(138,18)=全局(308,6)。
class _ToneArm extends StatelessWidget {
  final bool playing;
  const _ToneArm({required this.playing});

  @override
  Widget build(BuildContext context) {
    return AnimatedRotation(
      turns: (playing ? 17.5 : 0) / 360,
      duration: const Duration(milliseconds: 700),
      curve: Curves.easeOutCubic,
      alignment: const Alignment(-1 + 2 * 138 / 160, -1 + 2 * 18 / 310),
      child: SizedBox(
        width: 160,
        height: 310,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            // ---- 配重锤（轴心上方金属圆柱，QQ 同款）----
            Positioned(
              left: 128,
              top: -34,
              child: Container(
                width: 20,
                height: 40,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(6),
                  gradient: const LinearGradient(
                    begin: Alignment.centerLeft,
                    end: Alignment.centerRight,
                    colors: [
                      Color(0xFF8A8A90),
                      Color(0xFFE8E8EC),
                      Color(0xFFB9B9BF),
                      Color(0xFF6F6F75),
                    ],
                    stops: [0.0, 0.32, 0.62, 1.0],
                  ),
                  boxShadow: const [
                    BoxShadow(
                      color: Colors.black38,
                      blurRadius: 4,
                      offset: Offset(2, 2),
                    ),
                  ],
                ),
              ),
            ),
            // ---- 底座圆盘（轴心，QQ 同款白圆座）----
            Positioned(
              left: 121,
              top: 1,
              child: Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: const RadialGradient(
                    center: Alignment(-0.35, -0.5),
                    radius: 1.15,
                    colors: [
                      Color(0xFFF6F6F8),
                      Color(0xFFC9C9CE),
                      Color(0xFF8D8D93),
                    ],
                    stops: [0.0, 0.55, 1.0],
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black38,
                      blurRadius: 7,
                      offset: const Offset(2, 3),
                    ),
                  ],
                ),
                child: Center(
                  child: Container(
                    width: 11,
                    height: 11,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: const Color(0xFF6E6E74),
                      border: Border.all(
                        color: const Color(0xFFDFDFE4),
                        width: 1.5,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            // ---- 连续 S 曲线臂杆 + 白圆头罩 + 细针（一条 CustomPaint）----
            // 杆：轴心(138,18) 直落肘点(138,248)，贝塞尔 S 弯到头罩心
            // (118,290)；头罩白色圆 (r9)，针从罩底 (118,300) 伸出 6px。
            const Positioned(
              left: 0,
              top: 0,
              child: SizedBox(
                width: 160,
                height: 320,
                child: CustomPaint(painter: _ToneArmPainter()),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 臂杆画笔：一条 path（直段+贝塞尔 S 弯）+ 白圆头罩 + 细针。
/// 几何与 tmp/arm_geom_v50.py 验算一致，勿单改一端。
class _ToneArmPainter extends CustomPainter {
  const _ToneArmPainter();

  @override
  void paint(Canvas canvas, Size size) {
    const pivot = Offset(138, 18);
    const elbow = Offset(138, 248);
    const head = Offset(118, 290); // 头罩圆心
    final rod = Path()
      ..moveTo(pivot.dx, pivot.dy)
      ..lineTo(elbow.dx, elbow.dy)
      ..cubicTo(138, 272, 126, 272, head.dx, head.dy);

    // 金属杆：叠三层 stroke——底粗深色、中亮高光、细白芯，模拟圆柱高光
    final deep = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 7
      ..strokeCap = StrokeCap.round
      ..shader = const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Color(0xFF9A9AA0), Color(0xFF7E7E84), Color(0xFF6F6F75)],
      ).createShader(Rect.fromPoints(pivot, head));
    canvas.drawPath(rod, deep);
    final mid = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4.5
      ..strokeCap = StrokeCap.round
      ..shader = const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Color(0xFFEDEDF1), Color(0xFFC9C9CF), Color(0xFFB0B0B6)],
      ).createShader(Rect.fromPoints(pivot, head));
    canvas.drawPath(rod, mid);
    final core = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.8
      ..strokeCap = StrokeCap.round
      ..color = const Color(0xFFF8F8FA);
    canvas.drawPath(rod, core);

    // 白圆头罩（QQ 式小圆头，针藏里面）
    final shell = Paint()
      ..shader = const RadialGradient(
        center: Alignment(-0.3, -0.4),
        radius: 1.2,
        colors: [Color(0xFFFDFDFE), Color(0xFFE4E4E9), Color(0xFFB9B9BF)],
        stops: [0.0, 0.6, 1.0],
      ).createShader(Rect.fromCircle(center: head, radius: 9));
    canvas.drawCircle(head, 9, Paint()..color = Colors.black26);
    canvas.drawCircle(head.translate(0.8, 1.2), 9, shell); // 底影+主体微错位=立体
    // 罩上高光点
    canvas.drawCircle(
      head.translate(-3, -3.5),
      2.2,
      Paint()..color = Colors.white.withValues(alpha: 0.85),
    );

    // 细针：从头罩底部斜向盘心伸出（v2.9.53：竖直针改为斜针，
    // 播放态落针更贴盘缘黑带，tmp/arm_geom_v53.py 验算）
    final needle = Paint()
      ..strokeWidth = 1.6
      ..strokeCap = StrokeCap.round
      ..color = const Color(0xFF5A5A60);
    canvas.drawLine(const Offset(118, 296), const Offset(112, 304), needle);
  }

  @override
  bool shouldRepaint(covariant _ToneArmPainter oldDelegate) => false;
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
        color: mode == PlayMode.sequence
            ? Colors.grey.shade500
            : const Color(0xFF7C4DFF),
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
              color: v == 1.0 ? Colors.grey.shade600 : const Color(0xFF7C4DFF),
            ),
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

  String _fmt(double v) => v == v.roundToDouble()
      ? '${v.toStringAsFixed(0)}x'
      : '${v.toStringAsFixed(2)}x';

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
            const Text(
              '播放倍速',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
            ),
            // 一键回原速
            TextButton(
              onPressed: () {
                setState(() => _dragging = null);
                _commit(1.0);
              },
              child: Text(
                '回 1.0x',
                style: TextStyle(color: Theme.of(context).colorScheme.primary),
              ),
            ),
          ],
        ),
        // 大号当前值展示
        Center(
          child: Text(
            _fmt(cur),
            style: const TextStyle(fontSize: 32, fontWeight: FontWeight.bold),
          ),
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
            Text(
              '0.25x',
              style: TextStyle(fontSize: 11, color: Colors.grey.shade600),
            ),
            ...[
              for (final t in _ticks)
                GestureDetector(
                  onTap: () {
                    setState(() => _dragging = t);
                    _commit(t);
                  },
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 4,
                    ),
                    child: Text(
                      _fmt(t),
                      style: TextStyle(
                        fontSize: 12,
                        color: (cur - t).abs() < 0.001
                            ? Theme.of(context).colorScheme.primary
                            : Colors.grey.shade600,
                        fontWeight: (cur - t).abs() < 0.001
                            ? FontWeight.bold
                            : FontWeight.normal,
                      ),
                    ),
                  ),
                ),
            ],
            Text(
              '4.0x',
              style: TextStyle(fontSize: 11, color: Colors.grey.shade600),
            ),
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
          icon: Icon(
            playing ? Icons.pause_circle_filled : Icons.play_circle_filled,
          ),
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
        // 切歌瞬间 setAudioSource 会把 player.duration 清零（加载完才恢复），
        // 总时间闪 0——回退 mediaItem 预载时长（切歌即有，v2.9.36）
        final dur =
            handler.player.duration ??
            handler.mediaItem.value?.duration ??
            Duration.zero;
        final cur = pos.data ?? Duration.zero;
        return Row(
          children: [
            Text(
              _fmt(cur),
              style: const TextStyle(color: Colors.grey, fontSize: 11),
            ),
            Expanded(
              child: Slider(
                value: dur.inMilliseconds > 0
                    ? cur.inMilliseconds / dur.inMilliseconds
                    : 0,
                onChanged: (v) => handler.seek(dur * v),
              ),
            ),
            Text(
              _fmt(dur),
              style: const TextStyle(color: Colors.grey, fontSize: 11),
            ),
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
      child: Center(child: DraggableProgressBar()),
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
            border: Border(
              top: BorderSide(color: Colors.grey.shade800, width: 0.5),
            ),
          ),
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
                IconButton(
                  icon: const Icon(Icons.skip_next),
                  onPressed: handler.skipToNext,
                ),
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
