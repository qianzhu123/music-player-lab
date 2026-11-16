import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 自定义背景（v2.9.27）：图片存应用文档目录 backgrounds/，
/// 设置（列表/模式/固定张/轮播间隔）存 SP 'bg_settings_v1'。
class BackgroundStore {
  static const _spKey = 'bg_settings_v1';

  /// 当前会话展示的背景文件名（null=无背景）。
  /// MaterialApp.builder 监听它决定背景层显隐与透明主题（v2.9.28：
  /// 背景层必须挂全路由底层，否则首页/我的各自的不透明 Scaffold
  /// 以及推入的子页面会把 RootPage 的背景全部盖住）。
  static final ValueNotifier<String?> active = ValueNotifier(null);

  /// 展示模式：
  /// fixed   固定展示某一张
  /// rotate  每次打开轮换到下一张
  /// shuffle 每次打开随机换一张
  /// carousel 会话内定时轮播
  String mode = 'fixed';
  int fixedIndex = 0;
  int intervalMin = 5; // carousel 间隔（分钟）
  List<String> files = []; // 文件名（相对 backgrounds/）

  static Future<Directory> _dir() async {
    final base = await getApplicationDocumentsDirectory();
    final d = Directory('${base.path}/backgrounds');
    if (!await d.exists()) await d.create(recursive: true);
    return d;
  }

  static Future<BackgroundStore> load() async {
    final b = BackgroundStore();
    final sp = await SharedPreferences.getInstance();
    final raw = sp.getString(_spKey);
    if (raw != null) {
      try {
        final j = jsonDecode(raw) as Map<String, dynamic>;
        b.mode = '${j['mode'] ?? 'fixed'}';
        b.fixedIndex = (j['fixedIndex'] ?? 0) as int;
        b.intervalMin = (j['intervalMin'] ?? 5) as int;
        b.files = (j['files'] as List? ?? []).cast<String>();
      } catch (_) {}
    }
    // 防御：文件已被系统清掉的条目剔除
    final dir = await _dir();
    b.files = [
      for (final f in b.files)
        if (await File('${dir.path}/$f').exists()) f
    ];
    return b;
  }

  Future<void> save() async {
    final sp = await SharedPreferences.getInstance();
    await sp.setString(_spKey, jsonEncode({
      'mode': mode,
      'fixedIndex': fixedIndex,
      'intervalMin': intervalMin,
      'files': files,
    }));
  }

  /// 保存裁好的图片字节，返回文件名。
  Future<String> addImage(List<int> bytes) async {
    final dir = await _dir();
    final name = 'bg_${DateTime.now().millisecondsSinceEpoch}.jpg';
    await File('${dir.path}/$name').writeAsBytes(bytes);
    files.add(name);
    await save();
    return name;
  }

  /// 删除单张（同步删文件 + 从列表摘除，fixedIndex 收缩防越界）。
  Future<void> removeAt(int i) async {
    if (i < 0 || i >= files.length) return;
    final dir = await _dir();
    try {
      await File('${dir.path}/${files[i]}').delete();
    } catch (_) {}
    files.removeAt(i);
    if (fixedIndex >= files.length) fixedIndex = 0;
    await save();
  }

  /// 按 mode 决定本次展示的文件名；null = 不展示背景。
  /// rotate 用 SP 记录上次下标（跨启动轮换）；shuffle 每次随机。
  String? pickForSession() {
    if (files.isEmpty) return null;
    switch (mode) {
      case 'fixed':
        return files[fixedIndex.clamp(0, files.length - 1)];
      case 'shuffle':
        return files[DateTime.now().millisecondsSinceEpoch % files.length];
      case 'carousel':
        return files[fixedIndex.clamp(0, files.length - 1)]; // 起始张，会话内由定时器切换
      case 'rotate':
      default:
        return files[fixedIndex.clamp(0, files.length - 1)];
    }
  }

  /// rotate 模式：启动时推进一格并落盘。
  Future<String?> advanceRotate() async {
    if (files.isEmpty) return null;
    if (mode == 'rotate') {
      fixedIndex = (fixedIndex + 1) % files.length;
      await save();
    }
    return pickForSession();
  }

  /// carousel 模式会话内切换到下一张（不落盘也行，落了更稳）。
  Future<String?> advanceCarousel() async {
    if (files.isEmpty) return null;
    fixedIndex = (fixedIndex + 1) % files.length;
    await save();
    return pickForSession();
  }

  static Future<File> fileOf(String name) async {
    final dir = await _dir();
    return File('${dir.path}/$name');
  }
}
