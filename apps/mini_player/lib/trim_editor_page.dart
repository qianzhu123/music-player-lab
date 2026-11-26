import 'dart:async';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:just_audio/just_audio.dart';

import 'audio_handler.dart';
import 'offline_store.dart';
import 'player_bottom_bar.dart';
import 'subsonic.dart';
import 'toast.dart';

/// 可视化裁剪器（v2.9.27）：选歌后进入播放器式界面——
/// 歌词随进度滚动，点歌词行直接设为起点/终点；双滑杆选区间 +
/// 时间轴区间条可视化 + 片段循环预览；确认后走服务端 /trim_audio 入库。
class TrimEditorPage extends StatefulWidget {
  final Subsonic client;
  final AudioHandler handler;
  final Song song;
  const TrimEditorPage({
    super.key,
    required this.client,
    required this.handler,
    required this.song,
  });

  @override
  State<TrimEditorPage> createState() => _TrimEditorPageState();
}

class _TrimEditorPageState extends State<TrimEditorPage> {
  final AudioPlayer _player = AudioPlayer();
  Duration _pos = Duration.zero;
  Duration _dur = const Duration(seconds: 1);
  bool _ready = false;
  bool _loopClip = true;
  bool _submitting = false;

  // 起止（秒）
  double _start = 0, _end = 0;
  // 歌词
  List<({int startMs, String text})>? _lyrics;
  final ScrollController _lrcScroll = ScrollController();
  int _curLrc = -1;
  StreamSubscription<Duration>? _posSub;

  Song get _song => widget.song;

  /// 独立播放器拉流：本地缓存优先，否则 Navidrome stream 直链。
  /// 注意：这是裁剪预览专用播放器，不碰全局 handler 的队列/统计。
  Future<void> _load() async {
    String? path;
    try {
      path = await OfflineStore.pathOfSmart(_song.id,
          title: _song.title, artist: _song.artist);
    } catch (_) {}
    try {
      Duration? d;
      if (path != null) {
        d = await _player.setFilePath(path);
      } else {
        d = await _player.setUrl(widget.client.streamUrlFor(_song.id));
      }
      _posSub = _player.positionStream.listen(_onPos);
      _player.playerStateStream.listen((st) {
        if (st.processingState == ProcessingState.completed) {
          if (_loopClip && _end > _start) {
            _player.seek(Duration(milliseconds: (_start * 1000).round()));
            _player.play();
          }
        }
      });
      setState(() {
        _dur = d ?? const Duration(seconds: 1);
        _start = 0;
        _end = _dur.inMilliseconds / 1000.0;
        _ready = true;
      });
      _loadLyrics();
    } catch (e) {
      if (mounted) showAppToast(context, '拉流失败：$e');
    }
  }

  Future<void> _loadLyrics() async {
    try {
      final l = await widget.client.lyrics(_song.id);
      if (mounted) setState(() => _lyrics = l);
    } catch (_) {
      if (mounted) setState(() => _lyrics = []);
    }
  }

  void _onPos(Duration p) {
    if (!mounted) return;
    setState(() => _pos = p);
    // 循环预览：越过终点即回起点
    if (_loopClip && _end > _start && p.inMilliseconds >= (_end * 1000).round()) {
      _player.seek(Duration(milliseconds: (_start * 1000).round()));
    }
    _scrollLrc();
  }

  void _scrollLrc() {
    final ls = _lyrics;
    if (ls == null || ls.isEmpty || !_lrcScroll.hasClients) return;
    final ms = _pos.inMilliseconds;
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
    if (found != _curLrc) {
      setState(() => _curLrc = found);
      if (found >= 0) {
        const lineH = 40.0;
        final target = (found * lineH - _lrcScroll.position.viewportDimension * 0.4)
            .clamp(0.0, _lrcScroll.position.maxScrollExtent);
        _lrcScroll.animateTo(target,
            duration: const Duration(milliseconds: 300), curve: Curves.easeOut);
      }
    }
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _posSub?.cancel();
    _player.dispose();
    _lrcScroll.dispose();
    super.dispose();
  }

  Future<void> _togglePlay() async {
    if (_player.playing) {
      await _player.pause();
    } else {
      await _player.play();
    }
    if (mounted) setState(() {});
  }

  /// 点歌词行：弹菜单选设为起点还是终点。
  void _lrcTap(int i) {
    final ls = _lyrics;
    if (ls == null || i < 0 || i >= ls.length) return;
    final sec = ls[i].startMs / 1000.0;
    showModalBottomSheet(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.all(12),
              child: Text('「${ls[i].text}」 @ ${_mmss(sec)}',
                  style: const TextStyle(fontWeight: FontWeight.bold)),
            ),
            ListTile(
              leading: const Icon(Icons.login, color: Color(0xFF26A69A)),
              title: Text('设为起点（${_mmss(sec)}）'),
              onTap: () {
                setState(() {
                  _start = sec.clamp(0.0, _end - 1.0);
                });
                Navigator.pop(ctx);
                _player.seek(Duration(milliseconds: ls[i].startMs));
              },
            ),
            ListTile(
              leading: const Icon(Icons.logout, color: Colors.redAccent),
              title: Text('设为终点（${_mmss(sec)}）'),
              onTap: () {
                setState(() {
                  _end = sec.clamp(_start + 1.0, _dur.inMilliseconds / 1000.0);
                });
                Navigator.pop(ctx);
              },
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _submit() async {
    if (_submitting || _end <= _start) return;
    setState(() => _submitting = true);
    try {
      final u = Uri.parse(widget.client.server);
      final base = '${u.scheme}://${u.host}:45332';
      final r = await http
          .post(Uri.parse('$base/trim_audio'),
              headers: {'Content-Type': 'application/json'},
              body: '{"id":"${_song.id}","start":$_start,"end":$_end}')
          .timeout(const Duration(minutes: 5));
      final ok = r.statusCode == 200;
      if (mounted) {
        showAppToast(context, ok ? '片段已入库（首页刷新可见）' : '裁剪失败（服务端返回 $r）');
        if (ok) Navigator.pop(context, true);
      }
    } catch (e) {
      if (mounted) {
        showAppToast(context, '裁剪失败：$e');
        setState(() => _submitting = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text('裁剪 · ${_song.title}', maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
      bottomNavigationBar: PlayerBottomBar(
        onOpenPlayer: () {}, // 裁剪预览独占播放器，此处不再跳全屏播放页
      ),
      body: !_ready
          ? const Center(child: CircularProgressIndicator())
          : Column(
              children: [
                // ---- 歌词区（占大头）----
                Expanded(
                  child: _buildLyrics(),
                ),
                // ---- 区间时间轴 ----
                _buildTimeline(),
                // ---- 双滑杆 ----
                _buildSliders(),
                // ---- 控制行 ----
                _buildControls(),
              ],
            ),
    );
  }

  Widget _buildLyrics() {
    final ls = _lyrics;
    if (ls == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (ls.isEmpty) {
      return Center(
          child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text('暂无歌词，直接拖滑杆选区间',
              style: TextStyle(color: Colors.grey, fontSize: 13)),
          const SizedBox(height: 8),
          Text('当前 ${_mmss(_pos.inMilliseconds / 1000.0)}',
              style: TextStyle(color: Colors.grey.shade500, fontSize: 12)),
        ],
      ));
    }
    const lineH = 40.0;
    return ListView.builder(
      controller: _lrcScroll,
      padding: const EdgeInsets.symmetric(vertical: 80),
      itemExtent: lineH,
      itemCount: ls.length,
      itemBuilder: (context, i) {
        final active = i == _curLrc;
        final inClip = ls[i].startMs / 1000.0 >= _start &&
            ls[i].startMs / 1000.0 < _end;
        return Center(
          child: InkWell(
            onTap: () => _lrcTap(i),
            child: Row(
              children: [
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    ls[i].text,
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: active ? 15 : 13.5,
                      fontWeight: active ? FontWeight.bold : FontWeight.normal,
                      color: active
                          ? Theme.of(context).colorScheme.primary
                          : (inClip
                              ? null
                              : Colors.grey.withValues(alpha: 0.55)),
                    ),
                  ),
                ),
                // 行尾小剪刀提示（点行可设起止）
                Padding(
                  padding: const EdgeInsets.only(right: 12),
                  child: Icon(Icons.content_cut,
                      size: 13,
                      color: Colors.grey.withValues(alpha: 0.5)),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  /// 时间轴：全曲长度条 + 选区间高亮 + 进度针。
  Widget _buildTimeline() {
    final totalMs = _dur.inMilliseconds.clamp(1, 1 << 40);
    final startFrac = (_start * 1000 / totalMs).clamp(0.0, 1.0);
    final endFrac = (_end * 1000 / totalMs).clamp(0.0, 1.0);
    final posFrac = (_pos.inMilliseconds / totalMs).clamp(0.0, 1.0);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Column(
        children: [
          LayoutBuilder(builder: (context, cons) {
            final w = cons.maxWidth;
            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapDown: (d) {
                // 点时间轴跳播放位置
                final f = (d.localPosition.dx / w).clamp(0.0, 1.0);
                _player.seek(_dur * f);
              },
              onHorizontalDragUpdate: (d) {
                final f = (d.localPosition.dx / w).clamp(0.0, 1.0);
                _player.seek(_dur * f);
              },
              child: SizedBox(
                height: 26,
                child: Stack(
                  alignment: Alignment.centerLeft,
                  children: [
                    // 全曲底条
                    Container(
                      height: 6,
                      decoration: BoxDecoration(
                        color: Colors.grey.shade400,
                        borderRadius: BorderRadius.circular(3),
                      ),
                    ),
                    // 选区间高亮
                    Positioned(
                      left: startFrac * w,
                      width: (endFrac - startFrac) * w,
                      child: Container(
                        height: 6,
                        decoration: BoxDecoration(
                          color: const Color(0xFF26A69A),
                          borderRadius: BorderRadius.circular(3),
                        ),
                      ),
                    ),
                    // 进度针
                    Positioned(
                      left: posFrac * w - 6,
                      child: Container(
                        width: 12,
                        height: 12,
                        decoration: const BoxDecoration(
                          color: Color(0xFF7C4DFF),
                          shape: BoxShape.circle,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            );
          }),
        ],
      ),
    );
  }

  Widget _buildSliders() {
    final maxS = _dur.inMilliseconds / 1000.0;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Column(
        children: [
          // 起点
          Row(
            children: [
              SizedBox(
                  width: 58,
                  child: Text('起点 ${_mmss(_start)}',
                      style: const TextStyle(fontSize: 12))),
              Expanded(
                child: SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    trackHeight: 3,
                    thumbShape:
                        const RoundSliderThumbShape(enabledThumbRadius: 9),
                  ),
                  child: Slider(
                    value: _start.clamp(0.0, maxS),
                    max: maxS,
                    onChanged: (v) => setState(() {
                      _start = v;
                      if (_end - _start < 1.0) _end = (_start + 1.0).clamp(0.0, maxS);
                    }),
                    onChangeEnd: (v) =>
                        _player.seek(Duration(milliseconds: (v * 1000).round())),
                  ),
                ),
              ),
            ],
          ),
          // 终点
          Row(
            children: [
              SizedBox(
                  width: 58,
                  child: Text('终点 ${_mmss(_end)}',
                      style: const TextStyle(fontSize: 12))),
              Expanded(
                child: SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    trackHeight: 3,
                    thumbShape:
                        const RoundSliderThumbShape(enabledThumbRadius: 9),
                  ),
                  child: Slider(
                    value: _end.clamp(0.0, maxS),
                    max: maxS,
                    activeColor: Colors.redAccent,
                    onChanged: (v) => setState(() {
                      _end = v;
                      if (_end - _start < 1.0) {
                        _start = (v - 1.0).clamp(0.0, maxS);
                      }
                    }),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildControls() {
    final handler = widget.handler;
    final len = _end - _start;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: Column(
        children: [
          // 播放/暂停 + 循环预览开关 + 区间信息
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              IconButton(
                iconSize: 40,
                onPressed: _togglePlay,
                icon: Icon(_player.playing
                    ? Icons.pause_circle_filled
                    : Icons.play_circle_filled),
              ),
              const SizedBox(width: 8),
              FilterChip(
                label: Text('循环预览片段', style: TextStyle(fontSize: 12)),
                selected: _loopClip,
                onSelected: (v) => setState(() => _loopClip = v),
              ),
              const SizedBox(width: 8),
              Text('片段 ${_mmss(_start)}-${_mmss(_end)} · ${len.toStringAsFixed(0)} 秒',
                  style: TextStyle(fontSize: 12, color: Colors.grey.shade600)),
            ],
          ),
          // 确认裁剪
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: (_submitting || len < 1.0) ? null : _submit,
              icon: _submitting
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.content_cut),
              label: Text(_submitting ? '服务端裁剪中…' : '裁剪并入库'),
            ),
          ),
          const SizedBox(height: 4),
          // 全局播放器占位提示：预览不干扰主播放
          Text(
            '预览用独立播放器，不影响你正在听的歌（全局队列 ${handler.songQueue.length} 首不动）',
            style: TextStyle(fontSize: 11, color: Colors.grey.shade500),
          ),
        ],
      ),
    );
  }
}

String _mmss(double s) {
  final m = s ~/ 60;
  final sec = (s % 60).toInt();
  return '$m:${sec.toString().padLeft(2, '0')}';
}
