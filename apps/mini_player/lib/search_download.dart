import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import 'audio_handler.dart';
import 'subsonic.dart';

/// 搜索下载页：向电脑端下载服务(45332)提交搜索/下载请求。
/// 下载完成后 Navidrome 自动扫库，首页刷新即可见新歌。
class SearchDownloadPage extends StatefulWidget {
  final Subsonic client;
  final AudioHandler handler;
  const SearchDownloadPage({super.key, required this.client, required this.handler});

  @override
  State<SearchDownloadPage> createState() => _SearchDownloadPageState();
}

class _SearchResult {
  final String provider, id, title, artist, album;
  final bool vip;
  final int? hot; // 热度：netease=popularity(0-100)，migu=播放数
  _SearchResult(this.provider, this.id, this.title, this.artist, this.album,
      this.vip, this.hot);
}

class _SearchDownloadPageState extends State<SearchDownloadPage> {
  final kw = TextEditingController();
  List<_SearchResult>? results;
  String? err;
  bool searching = false;
  // 下载状态：jobKey -> state (downloading/done/failed)
  Map<String, String> jobs = {};
  Timer? _poll;

  /// 下载服务地址：和 Navidrome 同一台电脑，端口 45332。
  String get _base {
    final u = Uri.parse(widget.client.server);
    return '${u.scheme}://${u.host}:45332';
  }

  @override
  void initState() {
    super.initState();
    _pollStatus();
    _poll = Timer.periodic(const Duration(seconds: 3), (_) => _pollStatus());
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _pollStatus() async {
    try {
      final r = await http.get(Uri.parse('$_base/status')).timeout(const Duration(seconds: 4));
      final j = json.decode(r.body) as Map<String, dynamic>;
      final list = (j['jobs'] as List? ?? []);
      final map = <String, String>{};
      for (final item in list) {
        // key is not echoed back; use name matching as we re-request search
        map['${item['name']}'] = item['state'] as String;
      }
      if (mounted && map.isNotEmpty) setState(() => jobs = map);
    } catch (_) {}
  }

  Future<void> _search() async {
    final q = kw.text.trim();
    if (q.isEmpty) return;
    setState(() {
      searching = true;
      err = null;
      results = null;
    });
    try {
      final r = await http
          .get(Uri.parse('$_base/search?kw=${Uri.encodeQueryComponent(q)}'))
          .timeout(const Duration(seconds: 20));
      final j = json.decode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>;
      final out = <_SearchResult>[];
      for (final item in (j['results'] as List? ?? [])) {
        out.add(_SearchResult(
          item['provider'] as String,
          '${item['id']}',
          (item['title'] ?? '') as String,
          (item['artist'] ?? '') as String,
          (item['album'] ?? '') as String,
          (item['fee'] == 1 || item['fee'] == 8),
          (item['hot'] as num?)?.toInt(),
        ));
      }
      if (mounted) setState(() => results = out);
    } catch (e) {
      if (mounted) {
        setState(() => err = '搜索失败：$e（检查电脑 45332 下载服务是否在跑）');
      }
    } finally {
      if (mounted) setState(() => searching = false);
    }
    // 同名歌曲区分正版：热度高的排前面（null 沉底）
    if (mounted && results != null) {
      setState(() {
        results!.sort((a, b) => (b.hot ?? -1).compareTo(a.hot ?? -1));
      });
    }
  }

  Future<void> _download(_SearchResult r) async {
    final jobKey = '${r.provider}:${r.id}';
    try {
      final resp = await http.post(
        Uri.parse('$_base/download'),
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({'provider': r.provider, 'id': r.id, 'kw': kw.text.trim()}),
      ).timeout(const Duration(seconds: 15));
      if (resp.statusCode == 200) {
        setState(() => jobs[jobKey] = 'downloading');
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('已提交下载：${r.title}（下载完在首页下拉刷新可见）')));
      } else {
        setState(() => jobs[jobKey] = 'failed');
      }
    } catch (e) {
      setState(() => jobs[jobKey] = 'failed');
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('提交失败：$e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('搜索下载')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: kw,
                    decoration: const InputDecoration(
                      prefixIcon: Icon(Icons.search),
                      hintText: '歌名 / 歌手（咪咕 + 网易云）',
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                    onSubmitted: (_) => _search(),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: searching ? null : _search,
                  child: Text(searching ? '搜索中' : '搜索'),
                ),
              ],
            ),
          ),
          if (err != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Text(err!, style: const TextStyle(color: Colors.red, fontSize: 12)),
            ),
          Expanded(
            child: results == null
                ? (searching
                    ? const Center(child: CircularProgressIndicator())
                    : const Center(
                        child: Text('输入关键词搜索，点下载按钮提交给电脑后台下载',
                            style: TextStyle(color: Colors.grey))))
                : ListView.builder(
                    itemCount: results!.length,
                    // 同名歌曲多：热度高的排前面（原曲通常热度最高）
                    itemBuilder: (context, i) {
                      final r = results![i];
                      final state = jobs['${r.provider}:${r.id}'] ?? jobs['${r.title} - ${r.artist}'];
                      final hotBadge = r.hot == null
                          ? ''
                          : (r.provider == 'netease'
                              ? (r.hot! >= 95 ? ' · 正版原曲' : ' · 热度${r.hot}')
                              : ' · 播放${r.hot}');
                      return ListTile(
                        dense: true,
                        leading: Icon(
                          r.provider == 'migu' ? Icons.album : Icons.music_note,
                          color: r.provider == 'migu' ? Colors.teal : Colors.redAccent,
                        ),
                        title: Text(r.title,
                            maxLines: 1, overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 14)),
                        subtitle: Text(
                            '${r.artist} · ${r.album}${r.vip ? " · VIP" : ""}$hotBadge · ${r.provider}',
                            maxLines: 1, overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontSize: 11,
                                // 正版原曲绿字醒目；其余灰
                                color: r.provider == 'netease' && (r.hot ?? 0) >= 95
                                    ? Colors.green.shade700
                                    : Colors.grey.shade500)),
                        trailing: state == 'downloading'
                            ? const SizedBox(
                                width: 20, height: 20,
                                child: CircularProgressIndicator(strokeWidth: 2))
                            : state == 'done'
                                ? const Icon(Icons.check_circle, color: Colors.green)
                                : IconButton(
                                    icon: const Icon(Icons.download),
                                    tooltip: '下载到曲库',
                                    onPressed: () => _download(r),
                                  ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
