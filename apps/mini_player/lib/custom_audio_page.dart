import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import 'audio_handler.dart';
import 'player_bar.dart' show PlayerBarHolder;
import 'player_bottom_bar.dart';
import 'subsonic.dart';
import 'trim_editor_page.dart';
import 'toast.dart';

/// 自定义音频页（v2.9.25）：上传音频 + 裁剪片段。
/// 上传：手机选音频文件 → POST /upload_audio（body=原始字节，元数据走 query）
///       服务端 ffmpeg 统一转 320k mp3 入库 → Navidrome 扫描后全端可见。
/// 裁剪：对曲库现有歌 POST /trim_audio {id,start,end}，产物作为独立曲目入库。
class CustomAudioPage extends StatefulWidget {
  final Subsonic client;
  final AudioHandler handler;
  const CustomAudioPage({super.key, required this.client, required this.handler});

  @override
  State<CustomAudioPage> createState() => _CustomAudioPageState();
}

class _CustomAudioPageState extends State<CustomAudioPage>
    with SingleTickerProviderStateMixin {
  late final TabController _tab = TabController(length: 2, vsync: this);

  // ---- 上传状态 ----
  PlatformFile? _picked;
  final _title = TextEditingController();
  final _artist = TextEditingController();
  bool _uploading = false;

  // ---- 裁剪状态 ----
  List<Song>? _songs; // 曲库全量（选歌用）
  bool _loadingSongs = false;
  Song? _trimSong;
  final _startCtl = TextEditingController();
  final _endCtl = TextEditingController();
  bool _trimming = false;

  String get _base {
    final u = Uri.parse(widget.client.server);
    return '${u.scheme}://${u.host}:45332';
  }

  @override
  void dispose() {
    _tab.dispose();
    _title.dispose();
    _artist.dispose();
    _startCtl.dispose();
    _endCtl.dispose();
    super.dispose();
  }

  Future<void> _pickFile() async {
    final r = await FilePicker.platform.pickFiles(
      type: FileType.audio,
      withData: true, // 直接读字节上传（音频文件一般 <50MB 可接受）
    );
    if (r == null || r.files.single.path == null) return;
    final f = r.files.single;
    setState(() {
      _picked = f;
      // 文件名预填歌名（去扩展名）；歌手留空走服务端默认「自定义音频」
      if (_title.text.isEmpty) {
        _title.text = f.name.replaceAll(RegExp(r'\.[^.]+$'), '');
      }
    });
  }

  Future<void> _upload() async {
    final f = _picked;
    if (f == null || _uploading) return;
    if (_title.text.trim().isEmpty) {
      showAppToast(context, '请填歌名');
      return;
    }
    setState(() {
      _uploading = true;
    });
    try {
      final q = Uri(queryParameters: {
        'title': _title.text.trim(),
        'artist': _artist.text.trim(),
        'album': '我的上传',
      }).query;
      final req = http.Request(
        'POST',
        Uri.parse('$_base/upload_audio?$q'),
      );
      req.headers['Content-Type'] = 'application/octet-stream';
      // 分块流式上传（file_picker withData 已读进内存，直接字节流发送）
      final bytes = f.bytes ?? await File(f.path!).readAsBytes();
      req.bodyBytes = bytes;
      final resp =
          await req.send().timeout(const Duration(minutes: 10));
      final body = await resp.stream.bytesToString();
      final j = body.isNotEmpty
          ? (body.startsWith('{') ? body : '{}')
          : '{}';
      if (resp.statusCode == 200) {
        if (mounted) {
          showAppToast(context, '上传成功，已入库（首页刷新可见）');
          setState(() {
            _picked = null;
            _title.clear();
            _artist.clear();
          });
        }
      } else {
        final msg = _errMsg(j, body);
        if (mounted) showAppToast(context, '上传失败：$msg');
              }
    } catch (e) {
      if (mounted) {
        showAppToast(context, '上传失败：$e');
        
      }
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  String _errMsg(String j, String raw) {
    try {
      final m = (j.startsWith('{')) ? j : '{}';
      final d = m == '{}' ? <String, dynamic>{} : _parse(m);
      return (d['error'] as String?) ?? raw.substring(0, raw.length.clamp(0, 80));
    } catch (_) {
      return raw.substring(0, raw.length.clamp(0, 80));
    }
  }

  static Map<String, dynamic> _parse(String s) =>
      (const JsonCodec()).decode(s) as Map<String, dynamic>;

  Future<void> _trim() async {
    final song = _trimSong;
    if (song == null || _trimming) return;
    final start = double.tryParse(_startCtl.text.trim());
    final end = double.tryParse(_endCtl.text.trim());
    if (start == null || end == null || start < 0 || end <= start) {
      showAppToast(context, '起止秒数无效（需 0 ≤ 起点 < 终点）');
      return;
    }
    setState(() => _trimming = true);
    try {
      final r = await http
          .post(Uri.parse('$_base/trim_audio'),
              headers: {'Content-Type': 'application/json'},
              body: '{"id":"${song.id}","start":$start,"end":$end}')
          .timeout(const Duration(minutes: 5));
      final ok = r.statusCode == 200;
      final msg = ok ? '片段已入库（首页刷新可见）' : _errMsg(r.body, r.body);
      if (mounted) showAppToast(context, ok ? msg : '裁剪失败：$msg');
      if (ok && mounted) {
        setState(() {
          _startCtl.clear();
          _endCtl.clear();
        });
      }
    } catch (e) {
      if (mounted) showAppToast(context, '裁剪失败：$e');
    } finally {
      if (mounted) setState(() => _trimming = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('自定义音频'),
        bottom: TabBar(
          controller: _tab,
          tabs: const [
            Tab(icon: Icon(Icons.upload_file), text: '上传音频'),
            Tab(icon: Icon(Icons.content_cut), text: '裁剪片段'),
          ],
        ),
      ),
      bottomNavigationBar: PlayerBottomBar(
        onOpenPlayer: () => Navigator.of(context).push(
            MaterialPageRoute(builder: (_) => const PlayerBarHolder())),
      ),
      body: TabBarView(
        controller: _tab,
        children: [_buildUploadTab(), _buildTrimTab()],
      ),
    );
  }

  Widget _buildUploadTab() {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        // 选文件卡
        Card(
          child: ListTile(
            leading: Icon(_picked != null
                ? Icons.audio_file
                : Icons.library_music_outlined),
            title: Text(_picked?.name ?? '点按选择手机里的音频文件'),
            subtitle: _picked != null
                ? Text(_fmtBytes(_picked!.size), style: const TextStyle(fontSize: 12))
                : const Text('支持 mp3 / m4a / wav / flac 等，服务端统一转 320k mp3',
                    style: TextStyle(fontSize: 12)),
            trailing: _picked != null
                ? IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: () => setState(() => _picked = null),
                  )
                : const Icon(Icons.chevron_right),
            onTap: _uploading ? null : _pickFile,
          ),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _title,
          enabled: !_uploading,
          decoration: const InputDecoration(
            labelText: '歌名 *',
            border: OutlineInputBorder(),
            isDense: true,
          ),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _artist,
          enabled: !_uploading,
          decoration: const InputDecoration(
            labelText: '歌手（留空 = 自定义音频）',
            border: OutlineInputBorder(),
            isDense: true,
          ),
        ),
        const SizedBox(height: 20),
        FilledButton.icon(
          onPressed: (_picked == null || _uploading) ? null : _upload,
          icon: _uploading
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.cloud_upload_outlined),
          label: Text(_uploading ? '上传中…' : '上传并入库'),
        ),
        if (_uploading) ...[
          const SizedBox(height: 12),
          const LinearProgressIndicator(),
          const SizedBox(height: 6),
          const Text('大文件上传 + 服务端转码需要一点时间',
              style: TextStyle(fontSize: 12, color: Colors.grey)),
        ],
        const SizedBox(height: 24),
        Text(
          '· 上传成功后自动入库并触发扫描，首页刷新即可见\n'
          '· 同名曲目已存在会拒绝（换歌名即可）\n'
          '· 单文件上限 200MB',
          style: TextStyle(fontSize: 12.5, color: Colors.grey.shade600, height: 1.7),
        ),
      ],
    );
  }

  Widget _buildTrimTab() {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        // 选歌卡
        Card(
          child: ListTile(
            leading: const Icon(Icons.music_note_outlined),
            title: Text(_trimSong?.title ?? '点按选择要裁剪的歌'),
            subtitle: Text(
                _trimSong != null
                    ? '${_trimSong!.artist}${_trimSong!.duration != null ? " · ${_mmss(_trimSong!.duration!.toDouble())}" : ""}'
                    : '从本地曲库选择（裁剪产物作为独立新曲入库，原曲保留）',
                style: const TextStyle(fontSize: 12)),
            trailing: _loadingSongs
                ? const SizedBox.square(
                    dimension: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.chevron_right),
            onTap: _trimming || _loadingSongs ? null : _pickSong,
          ),
        ),
        const SizedBox(height: 12),
        // 可视化裁剪（v2.9.27）：播放器式界面，歌词定位+循环预览
        FilledButton.icon(
          onPressed: (_trimSong == null || _trimming) ? null : _openVisualEditor,
          icon: const Icon(Icons.lyrics),
          label: const Text('可视化裁剪（看歌词选片段）'),
        ),
        const SizedBox(height: 12),
        // 精确秒数微调（原表单保留）
        Row(children: [
          Expanded(
            child: TextField(
              controller: _startCtl,
              enabled: !_trimming,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(
                labelText: '起点（秒）',
                hintText: '如 58',
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
          ),
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 8),
            child: Text('—'),
          ),
          Expanded(
            child: TextField(
              controller: _endCtl,
              enabled: !_trimming,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: const InputDecoration(
                labelText: '终点（秒）',
                hintText: '如 92',
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
          ),
        ]),
        const SizedBox(height: 20),
        FilledButton.icon(
          onPressed: (_trimSong == null || _trimming) ? null : _trim,
          icon: _trimming
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.content_cut),
          label: Text(_trimming ? '服务端裁剪中…' : '裁剪并入库'),
        ),
        const SizedBox(height: 24),
        Text(
          '· 起止秒数可先在播放页拖进度条确认位置\n'
          '· 片段命名如「晴天 (片段 0:58-1:32)」，与原曲并存\n'
          '· 片段时长 1 秒 ~ 1 小时',
          style: TextStyle(fontSize: 12.5, color: Colors.grey.shade600, height: 1.7),
        ),
      ],
    );
  }

  /// 打开可视化裁剪器：歌词定位 + 循环预览；确认入库后回填提示。
  Future<void> _openVisualEditor() async {
    final song = _trimSong;
    if (song == null) return;
    final ok = await Navigator.of(context).push<bool>(MaterialPageRoute(
        builder: (_) => TrimEditorPage(
            client: widget.client, handler: widget.handler, song: song)));
    if (ok == true && mounted) {
      showAppToast(context, '片段已入库，首页刷新可见');
    }
  }

  Future<void> _pickSong() async {
    if (_songs == null) {
      setState(() => _loadingSongs = true);
      try {
        final songs = await widget.client.allSongs();
        if (songs.isNotEmpty) _songs = songs;
      } catch (_) {
        // Keep the picker retryable if the library is unavailable.
      } finally {
        if (mounted) setState(() => _loadingSongs = false);
      }
    }
    if (!mounted || ModalRoute.of(context)?.isCurrent != true || _tab.index != 1) {
      return;
    }
    final songs = _songs;
    if (songs == null || songs.isEmpty) {
      showAppToast(context, '曲库为空或未加载');
      return;
    }
    final picked = await showDialog<Song>(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: Theme.of(ctx).colorScheme.surface,
        elevation: 12,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 340, maxHeight: 480),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 18, 20, 6),
                child: Row(
                  children: [
                    Container(
                      width: 38,
                      height: 38,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        gradient: LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: [
                            Theme.of(ctx)
                                .colorScheme
                                .primary
                                .withValues(alpha: 0.18),
                            Theme.of(ctx)
                                .colorScheme
                                .primary
                                .withValues(alpha: 0.06),
                          ],
                        ),
                      ),
                      child: Icon(Icons.music_note,
                          size: 21, color: Theme.of(ctx).colorScheme.primary),
                    ),
                    const SizedBox(width: 12),
                    const Text('选择歌曲',
                        style: TextStyle(
                            fontSize: 17, fontWeight: FontWeight.bold)),
                  ],
                ),
              ),
              const Divider(height: 1),
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: songs.length,
                  itemBuilder: (ctx, i) => ListTile(
                    dense: true,
                    title: Text(songs[i].title,
                        maxLines: 1, overflow: TextOverflow.ellipsis),
                    subtitle: Text(songs[i].artist,
                        maxLines: 1, overflow: TextOverflow.ellipsis),
                    onTap: () => Navigator.pop(ctx, songs[i]),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (mounted && picked != null) {
      setState(() {
        _trimSong = picked;
        // 时长已知时预填终点=曲长
        if (picked.duration != null && _endCtl.text.isEmpty) {
          _endCtl.text = '${picked.duration}';
        }
      });
    }
  }

  static String _fmtBytes(int n) {
    if (n < 1024 * 1024) return '${(n / 1024).toStringAsFixed(0)} KB';
    return '${(n / 1024 / 1024).toStringAsFixed(1)} MB';
  }

  static String _mmss(double s) {
    return '${s ~/ 60}:${(s % 60).toInt().toString().padLeft(2, '0')}';
  }
}
