import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 主题模式管理（v2.9.22）：跟随系统 / 浅色 / 深色，SP 持久化。
/// 以后新增主题（如护眼、品牌色）在这里扩 entries 即可。
class ThemeStore {
  static const _key = 'theme_mode';

  static Future<ThemeMode> load() async {
    try {
      final sp = await SharedPreferences.getInstance();
      return ThemeMode.values[sp.getInt(_key) ?? 0];
    } catch (_) {
      return ThemeMode.system;
    }
  }

  static Future<void> save(ThemeMode m) async {
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setInt(_key, m.index);
    } catch (_) {}
  }
}
