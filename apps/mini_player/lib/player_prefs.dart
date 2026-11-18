import 'package:shared_preferences/shared_preferences.dart';

/// 播放页视觉设置（v2.9.33）：背景模糊程度持久化。
class PlayerPrefs {
  /// 背景模糊 sigma（0 = 不模糊，30 = 最糊）。默认 18。
  static Future<double> blurSigma() async {
    try {
      final sp = await SharedPreferences.getInstance();
      return sp.getDouble('player_bg_blur') ?? 18.0;
    } catch (_) {
      return 18.0;
    }
  }

  static Future<void> setBlurSigma(double v) async {
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setDouble('player_bg_blur', v);
    } catch (_) {}
  }
}
