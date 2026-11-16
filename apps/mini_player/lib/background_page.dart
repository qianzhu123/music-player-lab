import 'dart:async';
import 'dart:io' show File;
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import 'background_store.dart';
import 'player_bar.dart' show PlayerBarHolder;
import 'player_bottom_bar.dart';
import 'toast.dart';

/// 自定义背景管理页（v2.9.27）：
/// - 相册选图 → 上传时按屏幕比例手动裁剪（拖动取景框）→ 存本机
/// - 多张可加；模式：固定一张 / 每次打开轮换 / 每次打开随机 / 会话内轮播
/// - 单张删除（fixedIndex 自动收缩）
class BackgroundPage extends StatefulWidget {
  final VoidCallback onChanged; // 改完通知 RootPage 重读
  const BackgroundPage({super.key, required this.onChanged});

  @override
  State<BackgroundPage> createState() => _BackgroundPageState();
}

class _BackgroundPageState extends State<BackgroundPage> {
  BackgroundStore? _bg;

  static const _modes = [
    ('fixed', '固定一张', '一直展示标记 ★ 的那张'),
    ('rotate', '每次打开轮换', '每次打开 app 依次换下一张'),
    ('shuffle', '每次打开随机', '每次打开 app 随机挑一张'),
    ('carousel', '定时轮播', '使用中每隔 N 分钟自动换'),
  ];

  @override
  void initState() {
    super.initState();
    BackgroundStore.load().then((b) {
      if (mounted) setState(() => _bg = b);
    });
  }

  Future<void> _save() async {
    await _bg?.save();
    widget.onChanged();
    if (mounted) setState(() {});
  }

  /// 选图 → 裁剪 → 入库
  Future<void> _addImage() async {
    final picker = ImagePicker();
    final x = await picker.pickImage(source: ImageSource.gallery, imageQuality: 92);
    if (x == null) return;
    final bytes = await x.readAsBytes();
    if (!mounted) return;
    final cropped = await Navigator.of(context).push<List<int>>(
      MaterialPageRoute(builder: (_) => BgCropPage(bytes: bytes)),
    );
    if (cropped == null || _bg == null) return;
    await _bg!.addImage(cropped);
    await _save();
    if (mounted) showAppToast(context, '已添加（共 ${_bg!.files.length} 张背景）');
  }

  Future<void> _delete(int i) async {
    final b = _bg;
    if (b == null) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除这张背景？'),
        content: const Text('将从手机删除该图片，不可恢复。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('删除', style: TextStyle(color: Colors.redAccent)),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await b.removeAt(i);
    await _save();
  }

  @override
  Widget build(BuildContext context) {
    final b = _bg;
    return Scaffold(
      appBar: AppBar(title: const Text('自定义背景')),
      bottomNavigationBar: PlayerBottomBar(
        onOpenPlayer: () => Navigator.of(context).push(
            MaterialPageRoute(builder: (_) => const PlayerBarHolder())),
      ),
      body: b == null
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Text('展示模式', style: Theme.of(context).textTheme.titleSmall),
                const SizedBox(height: 8),
                ..._modes.map((m) => RadioListTile<String>(
                      dense: true,
                      title: Text(m.$2),
                      subtitle: Text(m.$3, style: const TextStyle(fontSize: 12)),
                      value: m.$1,
                      groupValue: b.mode,
                      onChanged: (v) {
                        if (v == null) return;
                        setState(() => b.mode = v);
                        _save();
                      },
                    )),
                if (b.mode == 'carousel' && b.files.length > 1)
                  ListTile(
                    dense: true,
                    title: Text('轮播间隔：${b.intervalMin} 分钟'),
                    subtitle: Slider(
                      value: b.intervalMin.toDouble(),
                      min: 1,
                      max: 30,
                      divisions: 29,
                      label: '${b.intervalMin} 分钟',
                      onChanged: (v) => setState(() => b.intervalMin = v.round()),
                      onChangeEnd: (_) => _save(),
                    ),
                  ),
                const Divider(height: 24),
                Row(
                  children: [
                    Text('背景图（${b.files.length}）',
                        style: Theme.of(context).textTheme.titleSmall),
                    const Spacer(),
                    FilledButton.tonalIcon(
                      onPressed: _addImage,
                      icon: const Icon(Icons.add_photo_alternate_outlined, size: 18),
                      label: const Text('添加'),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                if (b.files.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 24),
                    child: Center(
                      child: Text('还没有背景图，点「添加」从相册选一张',
                          style: TextStyle(color: Colors.grey)),
                    ),
                  )
                else
                  ...List.generate(b.files.length, (i) {
                    final isFixed = b.mode == 'fixed' && b.fixedIndex == i;
                    return FutureBuilder<File>(
                      future: BackgroundStore.fileOf(b.files[i]),
                      builder: (context, snap) {
                        final f = snap.data;
                        return Card(
                          margin: const EdgeInsets.symmetric(vertical: 4),
                          child: Row(
                            children: [
                              Container(
                                width: 96,
                                height: 64,
                                margin: const EdgeInsets.all(8),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(6),
                                  color: Colors.grey.shade300,
                                ),
                                clipBehavior: Clip.antiAlias,
                                child: f != null && f.existsSync()
                                    ? Image.file(f, fit: BoxFit.cover)
                                    : const Icon(Icons.image, color: Colors.grey),
                              ),
                              Expanded(
                                child: ListTile(
                                  dense: true,
                                  title: Text(b.files[i],
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(fontSize: 13)),
                                  subtitle: isFixed
                                      ? const Text('★ 当前固定展示',
                                          style: TextStyle(
                                              fontSize: 11,
                                              color: Color(0xFF7C4DFF)))
                                      : (b.mode == 'fixed'
                                          ? const Text('点 ★ 设为固定展示',
                                              style: TextStyle(
                                                  fontSize: 11,
                                                  color: Colors.grey))
                                          : null),
                                  onTap: () {
                                    if (b.mode == 'fixed') {
                                      setState(() => b.fixedIndex = i);
                                      _save();
                                    }
                                  },
                                ),
                              ),
                              if (b.mode == 'fixed')
                                IconButton(
                                  icon: Icon(
                                    b.fixedIndex == i
                                        ? Icons.star
                                        : Icons.star_border,
                                    color: b.fixedIndex == i
                                        ? const Color(0xFF7C4DFF)
                                        : Colors.grey,
                                  ),
                                  tooltip: '设为固定展示',
                                  onPressed: () {
                                    setState(() => b.fixedIndex = i);
                                    _save();
                                  },
                                ),
                              IconButton(
                                icon: const Icon(Icons.delete_outline,
                                    color: Colors.redAccent),
                                tooltip: '删除',
                                onPressed: () => _delete(i),
                              ),
                            ],
                          ),
                        );
                      },
                    );
                  }),
                const SizedBox(height: 16),
                Text(
                  '· 背景展示在首页与「我的」两个页面，垫在所有内容之下\n'
                  '· 图片自动压暗一层保证文字可读\n'
                  '· 尺寸不匹配的图在添加时手动裁剪成屏幕比例\n'
                  '· 背景只存本机，不影响其他设备',
                  style: TextStyle(
                      fontSize: 12.5, color: Colors.grey.shade600, height: 1.7),
                ),
              ],
            ),
    );
  }
}

/// 裁剪页：整图 contain 展示，屏幕宽高比取景框可拖动，确认后按取景框
/// 从原图裁出（dart:ui instantiateImageCodec sourceRect，服务不依赖服务端）。
class BgCropPage extends StatefulWidget {
  final List<int> bytes;
  const BgCropPage({super.key, required this.bytes});

  @override
  State<BgCropPage> createState() => _BgCropPageState();
}

class _BgCropPageState extends State<BgCropPage> {
  Size? _imgSize; // 原图像素尺寸
  // 取景框（0..1 相对整图）
  double _left = 0, _top = 0, _w = 1, _h = 1;
  Offset? _dragStart;
  double _startLeft = 0, _startTop = 0;
  bool _cropping = false;

  @override
  void initState() {
    super.initState();
    _decodeSize();
  }

  Future<void> _decodeSize() async {
    final buffer = await ui.ImmutableBuffer.fromUint8List(Uint8List.fromList(widget.bytes));
    final codec = await ui.instantiateImageCodecFromBuffer(buffer);
    final frame = await codec.getNextFrame();
    if (mounted) {
      setState(() => _imgSize = Size(frame.image.width.toDouble(),
          frame.image.height.toDouble()));
    }
    frame.image.dispose();
    codec.dispose();
  }

  /// 屏幕宽高比（物理像素，跟背景展示一致的裁剪目标）。
  double get _screenRatio {
    final v = View.of(context);
    return v.physicalSize.width / v.physicalSize.height;
  }

  /// 以屏幕比例取中央最大框。
  void _snapScreenRatio() {
    final img = _imgSize;
    if (img == null) return;
    final r = _screenRatio;
    // 相对域：w/h 满足 (w*imgW)/(h*imgH) = r
    double w = 1, h = img.width / (r * img.height);
    if (h > 1) {
      h = 1;
      w = r * img.height / img.width;
    }
    setState(() {
      _w = w; _h = h;
      _left = (1 - w) / 2; _top = (1 - h) / 2;
    });
  }

  Future<void> _confirm() async {
    final img = _imgSize;
    if (img == null || _cropping) return;
    setState(() => _cropping = true);
    try {
      final x = (_left * img.width).round().clamp(0, img.width.toInt() - 1);
      final y = (_top * img.height).round().clamp(0, img.height.toInt() - 1);
      final w = (_w * img.width).round().clamp(1, img.width.toInt() - x);
      final h = (_h * img.height).round().clamp(1, img.height.toInt() - y);
      // sourceRect 裁剪 + 限制最大边 1600（省存储/内存）
      final buffer = await ui.ImmutableBuffer.fromUint8List(Uint8List.fromList(widget.bytes));
      final codec = await ui.instantiateImageCodecFromBuffer(
        buffer,
        targetWidth: w <= 1600 ? null : 1600,
        targetHeight: w <= 1600 ? null : (h * 1600 / w).round(),
      );
      final frame = await codec.getNextFrame();
      final data = await frame.image.toByteData(format: ui.ImageByteFormat.png);
      frame.image.dispose();
      codec.dispose();
      if (data != null && mounted) {
        Navigator.pop(context, data.buffer.asUint8List());
      }
    } catch (_) {
      if (mounted) {
        showAppToast(context, '裁剪失败，重试或换一张图');
        setState(() => _cropping = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final img = _imgSize;
    return Scaffold(
      appBar: AppBar(
        title: const Text('裁剪背景'),
        actions: [
          TextButton(
            onPressed: (_imgSize == null || _cropping) ? null : _confirm,
            child: Text(_cropping ? '处理中…' : '确认'),
          ),
        ],
      ),
      body: img == null
          ? const Center(child: CircularProgressIndicator())
          : Column(
              children: [
                Expanded(
                  child: LayoutBuilder(builder: (context, cons) {
                    final imgRect = _containedRect(cons.biggest, img);
                    final frame = _frameRect(imgRect);
                    return Stack(
                      children: [
                        Positioned.fromRect(
                          rect: imgRect,
                          child: Image.memory(
                            Uint8List.fromList(widget.bytes),
                            fit: BoxFit.fill,
                            width: imgRect.width,
                            height: imgRect.height,
                          ),
                        ),
                        // 取景框外遮罩
                        Positioned.fromRect(
                          rect: imgRect,
                          child: CustomPaint(
                            size: imgRect.size,
                            painter: _CropMaskPainter(frame.shift(-imgRect.topLeft)),
                          ),
                        ),
                        // 取景框边 + 拖动手势
                        Positioned.fromRect(
                          rect: frame,
                          child: GestureDetector(
                            onPanStart: (d) {
                              _dragStart = d.localPosition;
                              _startLeft = _left;
                              _startTop = _top;
                            },
                            onPanUpdate: (d) {
                              final s = _dragStart;
                              if (s == null) return;
                              final dx =
                                  (d.localPosition.dx - s.dx) / imgRect.width;
                              final dy =
                                  (d.localPosition.dy - s.dy) / imgRect.height;
                              setState(() {
                                _left = (_startLeft + dx).clamp(0.0, 1 - _w);
                                _top = (_startTop + dy).clamp(0.0, 1 - _h);
                              });
                            },
                            child: Container(
                              decoration: BoxDecoration(
                                border: Border.all(
                                    color: Colors.white, width: 2),
                              ),
                            ),
                          ),
                        ),
                      ],
                    );
                  }),
                ),
                SafeArea(
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: [
                        OutlinedButton(
                          onPressed: () => setState(() {
                            _left = 0; _top = 0; _w = 1; _h = 1;
                          }),
                          child: const Text('全图'),
                        ),
                        OutlinedButton(
                          onPressed: _snapScreenRatio,
                          child: const Text('屏幕比例'),
                        ),
                        const Text('拖白框选择区域',
                            style: TextStyle(
                                fontSize: 12, color: Colors.grey)),
                      ],
                    ),
                  ),
                ),
              ],
            ),
    );
  }

  Rect _containedRect(Size viewport, Size img) {
    final scale = math.min(viewport.width / img.width, viewport.height / img.height);
    final w = img.width * scale, h = img.height * scale;
    return Rect.fromLTWH((viewport.width - w) / 2, (viewport.height - h) / 2, w, h);
  }

  Rect _frameRect(Rect imgRect) {
    return Rect.fromLTWH(
      imgRect.left + _left * imgRect.width,
      imgRect.top + _top * imgRect.height,
      _w * imgRect.width,
      _h * imgRect.height,
    );
  }
}

/// 取景框外半透明黑遮罩。
class _CropMaskPainter extends CustomPainter {
  final Rect frame; // 相对画布
  _CropMaskPainter(this.frame);

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = Colors.black.withValues(alpha: 0.55);
    final full = Offset.zero & size;
    canvas.drawPath(
      Path()
        ..addRect(full)
        ..addRect(frame)
        ..fillType = PathFillType.evenOdd,
      paint,
    );
  }

  @override
  bool shouldRepaint(covariant _CropMaskPainter old) => old.frame != frame;
}
