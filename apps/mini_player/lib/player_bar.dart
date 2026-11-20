import 'dart:async' show StreamSubscription;
import 'dart:io' show File;
import 'dart:ui' show ImageFilter;

import 'package:audio_service/audio_service.dart' as asvc;
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'audio_handler.dart';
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
  // 点封面切换：大封面 ↔ 歌词滚动
  bool _showLyrics = false;
  // 点封面/迷你歌词进歌词页（v2.9.37：之前只 setState 不推 PageView，
  // 页面纹丝不动 = 用户「点歌词跳不过去」的根因）
  final PageController _pageCtrl = PageController();

  void _gotoLyrics() {
    _pageCtrl.animateToPage(1,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOutCubic);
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
                      onPageChanged: (i) =>
                          setState(() => _showLyrics = i == 1),
                      children: [
                        GestureDetector(
                          onTap: _gotoLyrics,
                          child: _VinylCover(
                              item: item,
                              spin: _spin,
                              onToggleLyrics: _gotoLyrics),
                        ),
                        client != null && item?.id != null
                            ? LyricsView(client: client, handler: handler)
                            : const Center(
                                child: Text('暂无歌词',
                                    style: TextStyle(color: Colors.grey))),
                      ],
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
                  // v2.9.34 单行操作：模式 ‹‹ 播放 ›› 队列 设置（六键一行）
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      const _ModeButton(),
                      IconButton(
                          iconSize: 38,
                          color: Colors.white,
                          onPressed: handler.skipToPrevious,
                          icon: const Icon(Icons.skip_previous)),
                      const _PlayButton(),
                      IconButton(
                          iconSize: 38,
                          color: Colors.white,
                          onPressed: handler.skipToNext,
                          icon: const Icon(Icons.skip_next)),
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
        return ImageFiltered(
          imageFilter: ImageFilter.blur(
              sigmaX: sigma, sigmaY: sigma, tileMode: TileMode.decal),
          child: Image.file(f,
              fit: BoxFit.cover,
              gaplessPlayback: true,
              errorBuilder: (_, __, ___) => Container(color: Colors.black)),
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
        // 布局：右上角唱针臂（不转）叠在盘面（转）上，整体 320 宽；
        // 盘下方两行迷你歌词（当前句 + 下一句，点击进歌词页）
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 320,
              height: 320,
              child: Stack(
            alignment: Alignment.center,
            children: [
              // ---- 盘面（旋转层）----
              RotationTransition(
                turns: spin,
                child: Container(
                  width: 270,
                  height: 270,
                  decoration: const BoxDecoration(
                    shape: BoxShape.circle,
                    // 黑胶外圈：径向渐变模拟盘面光泽 + 纹理细沟
                    gradient: RadialGradient(
                      colors: [
                        Color(0xFF2A2A2A), Color(0xFF3A3A3A),
                        Color(0xFF1C1C1C), Color(0xFF303030),
                      ],
                      stops: [0.5, 0.58, 0.8, 1.0],
                    ),
                    boxShadow: [
                      BoxShadow(
                          color: Colors.black45,
                          blurRadius: 24, spreadRadius: 4),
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
                                errorWidget: (_, __, ___) => const Icon(
                                    Icons.album,
                                    size: 60, color: Colors.grey),
                              )
                            : const Icon(Icons.album,
                                size: 60, color: Colors.grey),
                      ),
                    ),
                  ),
                ),
              ),
              // ---- 唱针臂（不随盘转）：底座整体在盘右缘之外
              //（v2.9.39 第三次重做，用户 11-21：根必须在盘外）----
              Positioned(
                left: 284,
                top: 2,
                child: _ToneArm(playing: playing),
              ),
            ],
            ),
          ),
            // ---- 两行迷你歌词（v2.9.35）：当前句（高亮）+ 下一句（灰），
            // 点击整块进歌词页。复用 LyricsView 的数据加载逻辑（独立轻量
            // 拉取，避免 LyricsView 必须切页才挂载的初始化耦合）----
            _MiniLyrics(
              client: playerHandlerRef!.client,
              handler: playerHandlerRef!,
              onTap: onToggleLyrics,
            ),
          ],
        );
      },
    );
  }
}

/// 封面页两行迷你歌词（v2.9.35，用户点单）：第一行 = 正在播放的句子
/// （白色加粗），第二行 = 下一句（半透灰）；无歌词时整块隐藏不占位。
/// 点击任意处进歌词页。数据流独立：mediaItem.value 取当前曲 → getLyricsBySongId
/// 拉行表，positionStream 二分当前行（与 LyricsView 同算法，轻量复制）。
class _MiniLyrics extends StatefulWidget {
  final Subsonic? client;
  final AudioHandler handler;
  final VoidCallback onTap;
  const _MiniLyrics(
      {required this.client, required this.handler, required this.onTap});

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
    if (ls == null || ls.isEmpty) return const SizedBox.shrink();
    final cur = (_curLine >= 0 && _curLine < ls.length) ? ls[_curLine].text : '';
    final next = (_curLine + 1 < ls.length) ? ls[_curLine + 1].text : '';
    if (cur.isEmpty && next.isEmpty) return const SizedBox.shrink();
    return GestureDetector(
      onTap: widget.onTap,
      behavior: HitTestBehavior.opaque,
      child: Container(
        width: 320,
        padding: const EdgeInsets.only(top: 10),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (cur.isNotEmpty)
              Text(cur,
                  maxLines: 1, overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                      color: Colors.white, fontSize: 15,
                      fontWeight: FontWeight.bold)),
            const SizedBox(height: 4),
            if (next.isNotEmpty)
              Text(next,
                  maxLines: 1, overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.45),
                      fontSize: 13)),
          ],
        ),
      ),
    );
  }
}

/// 唱针臂（v2.9.34）：轴心底座 + 金色臂杆 + 唱针头。播放时旋到压盘
/// 角度（~22°），暂停抬起回位（~-14°），AnimatedRotation 700ms 缓动。
class _ToneArm extends StatelessWidget {
  final bool playing;
  const _ToneArm({required this.playing});

  @override
  Widget build(BuildContext context) {
    // v2.9.39 第三次重做（用户 11-21 两连否后的最终几何）：
    // 用户核心不满 = 唱臂根部一直在盘上方、臂垂进盘里。参照 QQ 音乐：
    // **底座必须立在唱片外右上角，臂竖直垂在唱片外缘右侧**——未播放
    // 完全不碰盘；播放时绕底座轴心顺时针摆 ~18°，针头搭上盘面外缘带。
    //
    // 几何（Stack 320×320，盘 270 → 盘心 (160,160) 半径 135，
    // 盘右缘 x=295）：底座圆心放 (308,26)——在盘缘外右上角。
    // 臂长 108，竖直垂下时针头 (308,134)：距盘心 √(148²+26²)=150 > 135，盘外。
    // 播放摆 18° 后针头落 (241,129)：距盘心 112 ∈ (90,135) 盘面外缘带。
    // 摆动轴 = 底座圆心 (16,16)（容器内坐标）——AnimatedRotation 的
    // alignment 换算：Alignment(x,y) 里 (-1,-1)=左上角，圆心 =
    // (-1 + 2*16/96, -1 + 2*16/160)。
    return AnimatedRotation(
      turns: (playing ? 18 : 0) / 360,
      duration: const Duration(milliseconds: 700),
      curve: Curves.easeOutCubic,
      alignment: const Alignment(-1 + 2 * 16 / 96, -1 + 2 * 16 / 160),
      child: SizedBox(
        width: 96,
        height: 160,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            // 底座（轴心）：容器顶端，圆心即摆动轴
            Positioned(
              left: 2, top: 2,
              child: Container(
                width: 28, height: 28,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: const RadialGradient(colors: [
                    Color(0xFFDDDDDD), Color(0xFF888888)]),
                  boxShadow: [
                    BoxShadow(color: Colors.black38, blurRadius: 6),
                  ],
                ),
              ),
            ),
            // 臂杆：竖直向下（未播放态），金色渐变
            Positioned(
              left: 13, top: 15,
              child: Container(
                width: 6, height: 108,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(3),
                  gradient: const LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Color(0xFFC9A96A), Color(0xFF9A7B3F)],
                  ),
                ),
              ),
            ),
            // 唱针头：杆末端
            Positioned(
              left: 4, top: 121,
              child: Container(
                width: 24, height: 16,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(4),
                  color: const Color(0xFF3B3B3B),
                  border: Border.all(color: Color(0xFFC9A96A), width: 1.5),
                ),
              ),
            ),
          ],
        ),
      ),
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
        // 切歌瞬间 setAudioSource 会把 player.duration 清零（加载完才恢复），
        // 总时间闪 0——回退 mediaItem 预载时长（切歌即有，v2.9.36）
        final dur = handler.player.duration ??
            handler.mediaItem.value?.duration ??
            Duration.zero;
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
