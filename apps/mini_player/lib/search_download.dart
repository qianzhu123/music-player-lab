import 'dart:async';
import 'dart:convert';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart' show mapEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'audio_handler.dart';
import 'dialog_theme.dart';
import 'player_bar.dart' show PlayerBarHolder;
import 'player_bottom_bar.dart';
import 'subsonic.dart';
import 'toast.dart';

/// 搜索下载页：向电脑端下载服务(45332)提交搜索/下载请求。
/// 下载完成后 Navidrome 自动扫库，首页刷新即可见新歌。
class SearchDownloadPage extends StatefulWidget {
  final Subsonic client;
  final AudioHandler handler;
  final VoidCallback? onLibraryChanged;
  const SearchDownloadPage({
    super.key,
    required this.client,
    required this.handler,
    this.onLibraryChanged,
  });

  @override
  State<SearchDownloadPage> createState() => _SearchDownloadPageState();
}

Future<bool> canSearchOnline(Subsonic client) async {
  if (!client.online) return false;
  try {
    final hasNetwork = await const MethodChannel('mini_player/network')
        .invokeMethod<bool>('hasActiveNetwork');
    if (hasNetwork == false) return false;
  } on MissingPluginException {
    // Other platforms can still check the LAN service directly.
  } on PlatformException {
    // Fall back to the LAN service check if the platform status is unavailable.
  }
  final httpClient = http.Client();
  try {
    final response = await httpClient
        .get(Uri.parse('${serverBase(client.server)}/health'))
        .timeout(const Duration(seconds: 2));
    return client.online && response.statusCode == 200;
  } catch (_) {
    return false;
  } finally {
    httpClient.close();
  }
}

Future<void> showSearchUnavailable(BuildContext context) =>
    _showSearchNotice(context, '无法搜索', '请先连接电脑上的下载服务，然后重试。');

Future<void> _showSearchNotice(
  BuildContext context, String title, String content,
) => showDialog<void>(
  context: context,
  builder: (dialogContext) => AppDialogShell(
    icon: Icons.cloud_off_outlined,
    title: title,
    content: Text(content),
    actions: [
      FilledButton(
        onPressed: () => Navigator.of(dialogContext).pop(),
        child: const Text('确定'),
      ),
    ],
  ),
);

bool _jobMatchesResult(Map job, _SearchResult result) {
  final title = job['title'];
  final artist = job['artist'];
  if (title is String && artist is String) {
    return title == result.title && artist == result.artist;
  }
  return job['name'] == '${result.title} - ${result.artist}';
}

String selectedDownloadPath(String provider) =>
    provider == 'qq' ? '/download/selected' : '/download';

class _SearchResult {
  final String provider, id, title, artist, album;
  final bool vip;
  final int? hot; // 热度：netease=popularity(0-100)，migu=播放数
  final int? duration; // 秒（服务端搜索透出）
  final String pic; // 封面 URL（v2.9.34：各源搜索透出，空则显示图标）
  final String artistPic; // kuwo 无专辑图时的歌手图兜底
  // v2.9.52：服务端用曲库匹配标记的「已在本地曲库」（title+artist 归一化
  // 匹配 Navidrome）。删除过的歌重搜时为 false——对号以它为准，stale
  // 本地账本自动失效，放行重新下载。
  // v2.9.58：改为非 final——下载完成后 _refreshInstalledFlags 原地更新，
  // 对号即时亮起且 90s GC 后不再消失。
  bool installed;
  _SearchResult(this.provider, this.id, this.title, this.artist, this.album,
      this.vip, this.hot, this.duration,
      {this.installed = false, this.pic = '', this.artistPic = ''});
}

/// 结果行封面（v2.9.34）：专辑图 > 歌手图 > 唱片图标。
/// v2.9.55：去掉右下角音源缩写角标（用户点单「不再按照源头分类」，
/// 结果统一以歌呈现，不标来源）。
class _ResultCover extends StatelessWidget {
  final _SearchResult r;
  final String Function(String) _picProxy;
  const _ResultCover({required this.r, required String Function(String) picProxy})
      : _picProxy = picProxy;

  @override
  Widget build(BuildContext context) {
    final url = r.pic.isNotEmpty ? r.pic : r.artistPic;
    return ClipRRect(
      borderRadius: BorderRadius.circular(6),
      child: url.isNotEmpty
          ? CachedNetworkImage(
              // v2.9.60：封面统一走 PC 代理 /pic，手机直连 CDN 常失败
              imageUrl: url.startsWith('http') ? _picProxy(url) : url,
              width: 48, height: 48, fit: BoxFit.cover,
              memCacheWidth: (48 * MediaQuery.devicePixelRatioOf(context)).ceil(),
              errorWidget: (_, __, ___) => Container(
                width: 48, height: 48,
                color: Colors.grey.shade800,
                child: const Icon(Icons.album, size: 30, color: Colors.grey),
              ),
            )
          : Container(
              width: 48, height: 48,
              color: Colors.grey.shade800,
              child: const Icon(Icons.album, size: 30, color: Colors.grey),
            ),
    );
  }
}

class _SearchDownloadPageState extends State<SearchDownloadPage> {
  final kw = TextEditingController();
  List<_SearchResult>? results;
  final _requests = http.Client();
  bool _checkingSearch = false;

  bool get _routeActive => mounted && (ModalRoute.of(context)?.isActive ?? true);
  bool _polling = false;
  Timer? _installedRefresh;
  bool searching = false;
  // 下载状态：jobKey -> state (downloading/done/failed)
  Map<String, String> jobs = {};
  Map<String, Map> _jobTracks = {};
  // 下载进度：jobKey -> (已下载字节, 总字节|null)
  Map<String, (int, int?)> progress = {};
  Map<String, DateTime> _doneAt = {}; // done 落地时间（90s 后回落可下载）
  final Set<String> _toastNames = {}; // 同一首只 toast 一次
  // v2.9.58：done 后静默刷新 installed 标记的防重入闸
  bool _installRefreshing = false;
  final Set<String> _failedToasted = {}; // 失败只 toast 一次
  Timer? _poll;
  // 上次搜索的关键词（下拉刷新重搜用）
  String _lastQuery = '';
  // 服务端 job 只保留 90s；对号要"永久"显示就得本地记账（key -> 完成时间戳 ms）。
  // 提交下载时记 pending，确认失败移除，确认完成转 done——重启 app 也还在。
  // v2.9.64：pending 改「key -> 提交时间戳」。旧实现是纯 Set 且只有失败/完成
  // 才移除——若轮询间隙错过服务端 90s 的终态窗口（app 切后台/换页），pending
  // 永远挂着 → 该行永远转圈（用户「两首歌一直卡死」真因：服务端其实已
  // done，见 /history）。现在带时间戳，超过 pendingTtl 自动过期回落下载按钮。
  Map<String, int> _doneBook = {};
  Map<String, int> _pendingBook = {};
  static const _doneBookKey = 'download_done_book_v1';
  static const _pendingBookKey = 'download_pending_book_v2';
  // pending 过期时长：服务端 GC 只留终态 90s，这里留 3 分钟余量
  static const _pendingTtl = Duration(minutes: 3);
  // ---- 搜索历史 + 联想（v2.9.34）----
  List<String> _history = []; // 新的在前，去重
  static const _historyKey = 'search_history_v1';
  List<Map<String, String>> _suggestions = []; // [{text,type}]
  Timer? _suggestDebounce;
  final FocusNode _kwFocus = FocusNode();
  // v2.9.45：搜索执行后屏蔽联想，直到输入框文本再次被编辑。
  // 根因：_search() 清了 _suggestions，但输入框仍聚焦，_onKwChanged 的
  // 350ms 防抖一过联想又回来，浮层挡住刚出的搜索结果（用户点单）。
  bool _suppressSuggest = false;

  @override
  void initState() {
    super.initState();
    unawaited(_startPolling());
    _loadHistory();
    kw.addListener(_onKwChanged);
  }

  Future<void> _startPolling() async {
    await _loadBooks();
    if (!mounted || !widget.client.online) return;
    unawaited(_pollStatus());
    _poll = Timer.periodic(const Duration(seconds: 3), (_) => _pollStatus());
  }

  Future<void> _loadBooks() async {
    try {
      final sp = await SharedPreferences.getInstance();
      _doneBook = Map<String, int>.from(
          (sp.getString(_doneBookKey) != null)
              ? (jsonDecode(sp.getString(_doneBookKey)!)
                  as Map<String, dynamic>)
              : {});
      _pendingBook = Map<String, int>.from(
          (sp.getString(_pendingBookKey) != null)
              ? (jsonDecode(sp.getString(_pendingBookKey)!)
                  as Map<String, dynamic>)
              : {});
      if (mounted) setState(() {});
    } catch (_) {}
  }

  Future<void> _saveBooks() async {
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setString(_doneBookKey, jsonEncode(_doneBook));
      await sp.setString(_pendingBookKey, jsonEncode(_pendingBook));
    } catch (_) {}
  }

  // ---- 搜索历史（v2.9.34，浏览器式）----
  Future<void> _loadHistory() async {
    try {
      final sp = await SharedPreferences.getInstance();
      _history = (jsonDecode(sp.getString(_historyKey) ?? '[]') as List)
          .cast<String>();
      if (mounted) setState(() {});
    } catch (_) {}
  }

  Future<void> _saveHistory() async {
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setString(_historyKey, jsonEncode(_history));
    } catch (_) {}
  }

  /// 成功搜索后记入历史（最新在前，去重，保留 20 条）。
  void _recordHistory(String q) {
    _history.removeWhere((x) => x == q);
    _history.insert(0, q);
    if (_history.length > 20) _history = _history.sublist(0, 20);
    _saveHistory();
    if (mounted) setState(() {});
  }

  Future<void> _removeHistory(String q) async {
    _history.removeWhere((x) => x == q);
    await _saveHistory();
    if (mounted) setState(() {});
  }

  Future<void> _clearHistory() async {
    _history = [];
    await _saveHistory();
    if (mounted) setState(() {});
  }

  // ---- 搜索联想（v2.9.34，服务端 /suggestions，网易 suggest 接口）----
  void _onKwChanged() {
    setState(() {}); // 刷新清空按钮显隐
    _suggestDebounce?.cancel();
    final q = kw.text.trim();
    if (q.isEmpty) {
      _suggestions = [];
      _suppressSuggest = false; // 清空后重新允许联想
      return;
    }
    // v2.9.45：搜索刚执行过 → 屏蔽联想直到用户再次编辑文本。
    // 注意 addListener 在程序化 set（onPick 把 kw.text=...）时也会触发，
    // 那条路紧接着就 _search()，同样需要闸门，行为一致。
    if (_suppressSuggest || !widget.client.online) return;
    _suggestDebounce = Timer(const Duration(milliseconds: 350), () => _fetchSuggestions(q));
  }

  Future<void> _fetchSuggestions(String q) async {
    try {
      final r = await _requests
          .get(Uri.parse('$_base/suggestions?kw=${Uri.encodeQueryComponent(q)}'))
          .timeout(const Duration(seconds: 5));
      final j = json.decode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>;
      final list = (j['suggestions'] as List? ?? [])
          .map((e) => {'text': '${e['text']}', 'type': '${e['type']}'})
          .toList();
      // 竞态防护：只接受当前关键词的结果
      if (mounted && !_suppressSuggest && kw.text.trim() == q) setState(() => _suggestions = list);
    } catch (_) {}
  }

  /// 下载服务地址：和 Navidrome 同一台电脑，端口 45332。
  String get _base {
    final u = Uri.parse(widget.client.server);
    return '${u.scheme}://${u.host}:45332';
  }

  /// v2.9.60 封面代理：CDN 图统一经 PC 侧 /pic 转发（带 1h 内存缓存）。
  String _picProxy(String url) =>
      '$_base/pic?u=${Uri.encodeQueryComponent(url)}';

  @override
  void dispose() {
    _poll?.cancel();
    _suggestDebounce?.cancel();
    _installedRefresh?.cancel();
    _requests.close();
    kw.dispose();
    _kwFocus.dispose();
    super.dispose();
  }

  Future<void> _pollStatus() async {
    if (_polling || !widget.client.online || ModalRoute.of(context)?.isCurrent == false) return;
    _polling = true;
    try {
      final r = await _requests.get(Uri.parse('$_base/status')).timeout(const Duration(seconds: 4));
      if (!_routeActive || r.statusCode != 200) return;
      final j = json.decode(r.body) as Map<String, dynamic>;
      final list = (j['jobs'] as List? ?? []);
      final map = <String, String>{};
      final prog = <String, (int, int?)>{};
      final tracks = <String, Map>{};
      final visibleResults = {
        for (final row in results ?? const <_SearchResult>[])
          '${row.provider}:${row.id}': row,
      };
      var booksChanged = false;
      for (final item in list) {
        // 服务端现在直接回传 job key（provider:id），精确匹配
        final k = '${item['key']}';
        final row = visibleResults[k];
        if (row != null && !_jobMatchesResult(item as Map, row)) {
          if (_pendingBook.remove(k) != null) booksChanged = true;
          continue;
        }
        tracks[k] = item as Map;
        map[k] = item['state'] as String;
        if (map[k] == 'downloading' && item['dl'] != null) {
          prog[k] = (item['dl'] as int, item['total'] as int?);
        }
        if (map[k] == 'done' && !_doneAt.containsKey(k)) {
          _doneAt[k] = DateTime.now();
          // 完成 moment：toast 告知已入库（v2.9.30）+ 本地永久记账（对号不消失）
          final name = '${item['name']}';
          // v2.9.66：toast 只在「第一次见到这个 job 完成」时弹（以 _doneBook
          // 为准，持久化）。旧实现只靠内存 _toastNames 挡——重进页面/重启
          // app 后 _toastNames 清空，但服务端 job 的 90s 终态窗口还在，
          // 每次进页都弹一遍「已下载入库」（用户实锤无限循环）。
          final firstDone = !_doneBook.containsKey(k);
          if (firstDone) {
            _doneBook[k] = DateTime.now().millisecondsSinceEpoch;
            widget.onLibraryChanged?.call();
            booksChanged = true;
          }
          if (_pendingBook.remove(k) != null) booksChanged = true;
          if (mounted && row != null && firstDone && !_toastNames.contains(name)) {
            _toastNames.add(name);
            showAppToast(context, '「$name」已下载入库，回首页/曲库可见');
            Future.delayed(const Duration(seconds: 95), () => _toastNames.remove(name));
          }
          // v2.9.58：done 后静默重搜一次，拿服务端 installed=true。
          // 此前对号只靠 state=='done' 撑 90s（服务端 GC 后消失），
          // 结果页上「下载完→对号闪没」被用户当成不显示。
          // 延迟 6s：给 ingest 落盘 + Navidrome startScan 留时间。
          if (mounted && _lastQuery.isNotEmpty && !_installRefreshing) {
            _installRefreshing = true;
            _installedRefresh = Timer(const Duration(seconds: 6), () async {
              try {
                await _refreshInstalledFlags(_lastQuery);
              } finally {
                _installRefreshing = false;
              }
            });
          }
        }
        // 失败 moment：明确 toast（v2.9.31）——之前失败只是状态变回
        // 下载按钮，用户完全不知道下载过/失败了什么。同时清掉本地 pending。
        if (map[k] == 'failed' && row != null && !_failedToasted.contains(k)) {
          _failedToasted.add(k);
          if (_pendingBook.remove(k) != null) booksChanged = true;
          final name = '${item['name']}';
          if (mounted) {
            final reason = item['error'] ?? '暂无可用音源，请稍后重试';
            showAppToast(context, '「$name」下载失败：$reason');
            Future.delayed(const Duration(seconds: 95), () => _failedToasted.remove(k));
          }
        }
      }
      if (booksChanged) unawaited(_saveBooks());
      // done 超过 90 秒的状态清除（与服务端 GC 同步）：重新搜索可再下载
      _doneAt.removeWhere((k, t) =>
          DateTime.now().difference(t) > const Duration(seconds: 90));
      map.removeWhere((k, v) =>
          (v == 'done' || v == 'failed') &&
          DateTime.now().difference(_doneAt[k] ?? DateTime.now()) >
              const Duration(seconds: 90));
      final sameTracks = _jobTracks.length == tracks.length &&
          tracks.entries.every((entry) =>
              _jobTracks[entry.key]?['name'] == entry.value['name'] &&
              _jobTracks[entry.key]?['title'] == entry.value['title'] &&
              _jobTracks[entry.key]?['artist'] == entry.value['artist']);
      if (!mapEquals(jobs, map) || !mapEquals(progress, prog) || !sameTracks) {
        setState(() {
          jobs = map;
          _jobTracks = tracks;
          progress = prog;
        });
      }
    } catch (_) {
    } finally {
      _polling = false;
    }
  }

  Future<void> _search() async {
    final q = kw.text.trim();
    if (q.isEmpty || searching || _checkingSearch) return;
    _checkingSearch = true;
    final ready = await canSearchOnline(widget.client);
    _checkingSearch = false;
    if (!mounted || !_routeActive || kw.text.trim() != q) return;
    if (!ready) {
      _kwFocus.unfocus();
      await showSearchUnavailable(context);
      return;
    }
    _lastQuery = q;
    // v2.9.45：搜索三连——收键盘、取消聚焦、闸门屏蔽联想。
    // 只清 _suggestions 不够：输入框仍聚焦，防抖一过联想又回来挡结果。
    _suppressSuggest = true;
    _suggestDebounce?.cancel();
    _suggestions = [];
    _kwFocus.unfocus();
    FocusManager.instance.primaryFocus?.unfocus();
    if (mounted) {
      setState(() {
        searching = true;
        results = null;
      });
    }
    try {
      final r = await _requests
          .get(Uri.parse('$_base/search?kw=${Uri.encodeQueryComponent(q)}'))
          .timeout(const Duration(seconds: 20));
      if (!_routeActive) return;
      if (r.statusCode != 200) throw StateError('Search service returned HTTP ${r.statusCode}');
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
          (item['duration'] as num?)?.toInt(),
          pic: (item['pic'] ?? '') as String,
          artistPic: (item['artist_pic'] ?? '') as String,
          installed: (item['installed'] ?? false) as bool,
        ));
      }
      _recordHistory(q);
      setState(() => results = out);
    } catch (_) {
      if (mounted && _routeActive) {
        unawaited(_showSearchNotice(context, '搜索失败', '暂时无法获取搜索结果，请稍后重试。'));
      }
    } finally {
      if (_routeActive) setState(() => searching = false);
    }
    // v2.9.57：保持服务端的正版优先排序（score 字段），App 不再按 hot 重排
    // ——hot 跨源语义不可比（migu 播放数百万级 vs netease 0-100 榜单热度），
    // 旧逻辑把正版原曲压到高播放翻唱后面（用户点单「正版歌曲非常靠下」）。
  }

  /// v2.9.58：静默刷新结果行的 installed 标记（下载完成后调用）。
  /// 不重建列表：按 provider:id 匹配只更新 installed 位，保滚动位置与顺序。
  Future<void> _refreshInstalledFlags(String q) async {
    if (!_routeActive || !widget.client.online || results == null || results!.isEmpty) return;
    try {
      final r = await _requests
          .get(Uri.parse('$_base/search?kw=${Uri.encodeQueryComponent(q)}'))
          .timeout(const Duration(seconds: 20));
      final j = json.decode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>;
      final fresh = <String, bool>{
        for (final item in (j['results'] as List? ?? []))
          '${item['provider']}:${item['id']}':
              (item['installed'] ?? false) as bool,
      };
      if (!_routeActive || _lastQuery != q || results == null) return;
      final changed = results!.where((r) {
        final flag = fresh['${r.provider}:${r.id}'];
        return flag != null && flag != r.installed;
      }).toList();
      if (changed.isNotEmpty) {
        setState(() {
          for (final r in changed) {
            r.installed = fresh['${r.provider}:${r.id}']!;
          }
        });
      }
    } catch (_) {
      // 静默失败：下次搜索自然校正
    }
  }

  static String _durText(int? secs) {
    if (secs == null || secs <= 0) return '';
    return ' · ${secs ~/ 60}:${(secs % 60).toString().padLeft(2, '0')}';
  }

  Future<void> _download(_SearchResult r) async {
    final jobKey = '${r.provider}:${r.id}';
    // 立即锁按钮（转圈不可点），防止连点发多个请求/多个弹窗
    if (jobs[jobKey] == 'downloading' &&
        (_jobTracks[jobKey] == null || _jobMatchesResult(_jobTracks[jobKey]!, r))) {
      return;
    }
    setState(() {
      jobs[jobKey] = 'downloading';
      _jobTracks.remove(jobKey);
      _doneAt.remove(jobKey);
      _doneBook.remove(jobKey);
      _failedToasted.remove(jobKey);
    });
    // 本地记账 pending：轮询确认失败前按钮保持"进行中"态
    _pendingBook[jobKey] = DateTime.now().millisecondsSinceEpoch;
    _saveBooks();
    showAppToast(context, '正在下载到本地曲库：${r.title}（完成后回首页可见）');
    try {
      final resp = await http.post(
        Uri.parse('$_base${selectedDownloadPath(r.provider)}'),
        headers: {'Content-Type': 'application/json'},
        // v2.9.59：带上点单行的 title/artist——qq→聚合源转发时服务端
        // 按它们挑同名曲，不再盲选聚合源第一行（曾把 BIGBANG 点单
        // 下成 TF家族 Severus 翻唱）。
        body: jsonEncode({
          'provider': r.provider,
          'id': r.id,
          'kw': _lastQuery,
          'title': r.title,
          'artist': r.artist,
        }),
      ).timeout(const Duration(seconds: 30));
      if (resp.statusCode != 200) {
        if (mounted) setState(() => jobs[jobKey] = 'failed');
        _pendingBook.remove(jobKey);
        _saveBooks();
        if (mounted) {
          var message = '提交下载失败（HTTP ${resp.statusCode}）';
          try {
            final body = jsonDecode(utf8.decode(resp.bodyBytes)) as Map;
            if (body['error'] is String) message = body['error'] as String;
          } catch (_) {}
          if (r.provider == 'qq' && message == 'not found') {
            message = '电脑端下载服务需更新后才能下载这首歌';
          }
          showAppToast(context, message);
        }
      }
    } catch (e) {
      if (mounted) {
        setState(() => jobs[jobKey] = 'failed');
        _pendingBook.remove(jobKey);
        _saveBooks();
        showAppToast(context, '提交失败：$e');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('搜索下载'),
      ),
      bottomNavigationBar: PlayerBottomBar(
        onOpenPlayer: () => Navigator.of(context).push(
            MaterialPageRoute(builder: (_) => const PlayerBarHolder())),
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: kw,
                    focusNode: _kwFocus,
                    decoration: InputDecoration(
                      prefixIcon: const Icon(Icons.search),
                      hintText: '歌名 / 歌手 / 关键词',
                      isDense: true,
                      // 全黑框修复（v2.9.37）：M3 默认填 surfaceContainerHighest
                      // 实心色盖住背景图；关掉填充只留描边，透出背景
                      filled: false,
                      // 与联想/历史浮层同款圆角（12）：方角 OutlineInputBorder
                      // 在深色透明主题下是页面上唯一的方框，观感突兀
                      border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12)),
                      enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide(
                              color: Colors.grey.withValues(alpha: 0.35))),
                      focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide(
                              color: Theme.of(context).colorScheme.primary,
                              width: 1.4)),
                      // 有内容才显示 X：点击清空搜索框
                      suffixIcon: kw.text.isEmpty
                          ? null
                          : IconButton(
                              icon: const Icon(Icons.close, size: 20),
                              tooltip: '清空',
                              onPressed: () {
                                kw.clear();
                                _suggestions = [];
                                setState(() {}); // 隐藏 X
                              },
                            ),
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
          // 联想/历史浮层（v2.9.34）：有联想显示联想；无联想且输入框聚焦时
          // 显示历史（浏览器式：最多 5 行可见可滑，单条右侧删除）
          if (kw.text.trim().isNotEmpty && _suggestions.isNotEmpty)
            _SuggestPanel(
              suggestions: _suggestions,
              onPick: (text) {
                kw.text = text;
                kw.selection = TextSelection.fromPosition(
                    TextPosition(offset: text.length));
                _suggestions = [];
                _suppressSuggest = true; // 联想点入也是"执行搜索"，同样闸门
                _search();
              },
            )
          else if (kw.text.trim().isEmpty && _history.isNotEmpty && _kwFocus.hasFocus)
            _HistoryPanel(
              history: _history,
              onPick: (q) {
                kw.text = q;
                _search();
              },
              onRemove: _removeHistory,
              onClear: _clearHistory,
            ),
          Expanded(
            child: results == null
                ? (searching
                    ? const Center(child: CircularProgressIndicator())
                    : Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Text('输入关键词搜索，点下载按钮提交给电脑后台下载',
                                style: TextStyle(color: Colors.grey)),
                            const SizedBox(height: 8),
                            Text('下载完成后回首页下拉刷新即可见',
                                style: TextStyle(
                                    color: Colors.grey.shade400, fontSize: 12)),
                          ],
                        ),
                      ))
                : RefreshIndicator(
                    // 下拉刷新：重发上次搜索（下载完成的歌入库后回首页看）
                    onRefresh: () async {
                      if (_lastQuery.isNotEmpty) {
                        kw.text = _lastQuery;
                        await _search();
                      }
                    },
                    child: ListView.builder(
                      physics: const AlwaysScrollableScrollPhysics(),
                      itemCount: results!.length,
                      // 同名歌曲多：热度高的排前面（原曲通常热度最高）
                      itemBuilder: (context, i) {
                        final r = results![i];
                        final bookKey = '${r.provider}:${r.id}';
                        final jobTrack = _jobTracks[bookKey];
                        final state = jobTrack == null || _jobMatchesResult(jobTrack, r)
                            ? jobs[bookKey]
                            : null;
                        final hotBadge = r.hot == null
                            ? ''
                            : (r.hot! >= 95 ? ' · 正版原曲' : ' · 热度${r.hot}');
                        final pr = progress[bookKey];
                        final isDoneForever = r.installed || state == 'done';
                        // 进度文案：有总量给百分比，没有给已下载 MB
                        String? progText;
                        if (state == 'downloading' && pr != null) {
                          progText = pr.$2 != null && pr.$2! > 0
                              ? '${(pr.$1 * 100 / pr.$2!).clamp(0, 100).toStringAsFixed(0)}%'
                              : '${(pr.$1 / 1048576).toStringAsFixed(1)}MB';
                        }
                        // 行尾状态机：搜索中(转圈)→下载中(进度条+%)→完成(对号,永久)
                        Widget trailing;
                        if (isDoneForever) {
                          trailing = const Icon(Icons.check_circle,
                              color: Colors.green);
                        } else if (state == 'downloading') {
                          // 有字节进度就画 LinearProgressIndicator + 百分比
                          final hasTotal = pr != null &&
                              pr.$2 != null && pr.$2! > 0;
                          final frac = hasTotal
                              ? (pr.$1 / pr.$2!).clamp(0.0, 1.0)
                              : null;
                          trailing = SizedBox(
                            width: 72,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [
                                ClipRRect(
                                  borderRadius: BorderRadius.circular(3),
                                  child: SizedBox(
                                    height: 5,
                                    child: LinearProgressIndicator(
                                      value: frac, // null = 不定长流动条
                                      minHeight: 5,
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  progText ?? '准备中…',
                                  style: TextStyle(
                                      fontSize: 10,
                                      color: Theme.of(context)
                                          .colorScheme
                                          .primary),
                                ),
                              ],
                            ),
                          );
                        } else if (state == 'failed') {
                          // 失败：红色感叹 + 可点重试（点击重新下载）
                          trailing = IconButton(
                            icon: const Icon(Icons.error_outline,
                                color: Colors.redAccent),
                            tooltip: '下载失败，点按重试',
                            onPressed: () => _download(r),
                          );
                        } else {
                          // 服务端已无此 job：本地 pending 记着且未过期 → 仍显示
                          // 进行中（app 端轮询间隙或刚提交还没进服务端列表）。
                          // v2.9.64：pending 带提交时间戳，超 TTL 自动过期回落
                          // 下载按钮——服务端终态只留 90s，错过窗口的 pending
                          // 不再永远转圈（卡死两首歌的真因）。
                          final pendTs =
                              _pendingBook['${r.provider}:${r.id}'];
                          final pendAlive = pendTs != null &&
                              DateTime.now().difference(
                                      DateTime.fromMillisecondsSinceEpoch(
                                          pendTs)) <
                                  _pendingTtl;
                          if (pendAlive) {
                            trailing = const SizedBox(
                                width: 20, height: 20,
                                child: CircularProgressIndicator(
                                    strokeWidth: 2));
                          } else {
                            trailing = IconButton(
                              icon: const Icon(Icons.download),
                              tooltip: '下载到曲库',
                              onPressed: () => _download(r),
                            );
                          }
                        }
                        return ListTile(
                          dense: true,
                          // v2.9.34：结果行带封面（各源搜索透出 pic）；
                          // kuwo 部分行无专辑图 → 歌手图兜底 → 源色唱片图标
                          leading: _ResultCover(
                              r: r, picProxy: _picProxy),
                          title: Text(r.title,
                              maxLines: 1, overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 14)),
                          // v2.9.54：副标题拆两行——原单行「歌手·专辑·VIP·
                          // 播放xx·时长·源」在专辑名长时把播放次数挤进
                          // 省略号看不见（用户点单）。第一行 歌手·专辑，
                          // 第二行 热度/播放·时长·源，两行各自省略。
                          subtitle: Text.rich(
                            TextSpan(children: [
                              TextSpan(
                                  text: '${r.artist} · ${r.album}${r.vip ? " · VIP" : ""}\n',
                                  style: TextStyle(
                                      fontSize: 11,
                                      height: 1.35,
                                      color: Colors.grey.shade500)),
                              TextSpan(
                                  // v2.9.55：副标题去掉源名（不再按源头分类）
                                  text: [
                                    if (hotBadge.isNotEmpty) hotBadge.substring(3),
                                    if (_durText(r.duration).isNotEmpty) _durText(r.duration).substring(3),
                                  ].join(' · '),
                                  style: TextStyle(
                                      fontSize: 11,
                                      height: 1.35,
                                      // 正版原曲绿字醒目；其余灰
                                      color: (r.hot ?? 0) >= 95
                                          ? Colors.green.shade700
                                          : Colors.grey.shade500)),
                            ]),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          trailing: trailing,
                        );
                      },
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}

/// 搜索联想浮层（v2.9.35）：服务端网易 suggest，点一条直接搜。
/// 样式与全局透明背景主题一致：细边框圆角容器 + 分割线行（不再是
/// 悬浮投影 Card——在透明主题下白卡浮层与整页风格脱节）。
class _SuggestPanel extends StatelessWidget {
  final List<Map<String, String>> suggestions;
  final ValueChanged<String> onPick;
  const _SuggestPanel({required this.suggestions, required this.onPick});

  @override
  Widget build(BuildContext context) {
    final bg = Theme.of(context).colorScheme.surface.withValues(alpha: 0.85);
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.grey.withValues(alpha: 0.25)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final s in suggestions)
            ListTile(
              dense: true,
              visualDensity: VisualDensity.compact,
              leading: Icon(
                s['type'] == 'artist'
                    ? Icons.person
                    : s['type'] == 'album'
                        ? Icons.album
                        : Icons.music_note,
                size: 20,
                color: Colors.grey.shade500,
              ),
              title: Text(s['text'] ?? '',
                  maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 13)),
              trailing: const Icon(Icons.north_west,
                  size: 13, color: Colors.grey),
              onTap: () => onPick(s['text'] ?? ''),
            ),
        ],
      ),
    );
  }
}

/// 搜索历史面板（v2.9.35 重绘，浏览器式）：与联想浮层同款细边框圆角容器，
/// 行间细分割线；最多 5 行可见、可滑动看全部，单条右侧删除，右上角清空。
class _HistoryPanel extends StatelessWidget {
  final List<String> history;
  final ValueChanged<String> onPick;
  final ValueChanged<String> onRemove;
  final VoidCallback onClear;
  const _HistoryPanel({
    required this.history,
    required this.onPick,
    required this.onRemove,
    required this.onClear,
  });

  @override
  Widget build(BuildContext context) {
    final bg = Theme.of(context).colorScheme.surface.withValues(alpha: 0.85);
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.grey.withValues(alpha: 0.25)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 8, 0),
            child: Row(
              children: [
                const Icon(Icons.history, size: 15, color: Colors.grey),
                const SizedBox(width: 6),
                Text('搜索历史',
                    style: TextStyle(
                        fontSize: 12, color: Colors.grey.shade600)),
                const Spacer(),
                TextButton(
                  onPressed: onClear,
                  style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      minimumSize: Size.zero,
                      visualDensity: VisualDensity.compact),
                  child: Text('清空',
                      style: TextStyle(
                          fontSize: 12, color: Colors.grey.shade500)),
                ),
              ],
            ),
          ),
          // 最多 5 行可见（约 5×42），其余滑动
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 5 * 42),
            child: ListView.builder(
              shrinkWrap: true,
              itemCount: history.length,
              itemBuilder: (context, i) => ListTile(
                dense: true,
                visualDensity: VisualDensity.compact,
                title: Text(history[i],
                    maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 13)),
                onTap: () => onPick(history[i]),
                trailing: IconButton(
                  icon: Icon(Icons.close,
                      size: 16, color: Colors.grey.shade400),
                  tooltip: '删除该记录',
                  onPressed: () => onRemove(history[i]),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
