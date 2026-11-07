import 'package:flutter/material.dart';

/// 统一提示 toast：悬浮在屏幕**中间**（不挡底部迷你播放条/标签栏）。
/// 全 app 替代 ScaffoldMessenger.showSnackBar —— 调用方式：
///   showAppToast(context, '已删除「xxx」');
/// 带操作按钮（如撤销）时用 [action]。
void showAppToast(
  BuildContext context,
  String message, {
  SnackBarAction? action,
}) {
  ScaffoldMessenger.of(context)
    ..clearSnackBars()
    ..showSnackBar(SnackBar(
      content: Text(message),
      action: action,
      behavior: SnackBarBehavior.floating,
      // floating 默认贴底；给一个很大的 bottom margin 把它顶到屏幕中部
      margin: EdgeInsets.only(
          bottom: MediaQuery.of(context).size.height * 0.42,
          left: 24,
          right: 24),
      duration: const Duration(seconds: 2),
    ));
}
