import 'package:flutter/material.dart';

/// 统一提示弹窗（v2.9.2 定案：恢复 Material 默认的**底部**弹出，
/// 居中方案有"带操作按钮的 SnackBar 不自动消失"的问题，已废弃）。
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
      // 必须显式给时长：带 action 的 SnackBar 不给 duration 会一直挂着不消失
      duration: const Duration(seconds: 4),
    ));
}
