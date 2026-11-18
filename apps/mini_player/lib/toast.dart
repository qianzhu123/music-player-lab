import 'dart:async';

import 'package:flutter/material.dart';

/// 统一提示弹窗（v2.9.2 定案：恢复 Material 默认的**底部**弹出，
/// 居中方案有"带操作按钮的 SnackBar 不自动消失"的问题，已废弃）。
/// 全 app 替代 ScaffoldMessenger.showSnackBar —— 调用方式：
///   showAppToast(context, '已删除「xxx」');
/// 带操作按钮（如撤销）时用 [action]。
///
/// v2.9.32：实测偶发「弹窗挂几十秒甚至不消失，退出重进才没」——SnackBar 的
/// duration 计时在某些时机（页面转场中重建、焦点切换）会被打断。加硬超时：
/// 6 秒后无论如何把当前 SnackBar 收掉（带撤销按钮的给 8 秒，够点）。
void showAppToast(
  BuildContext context,
  String message, {
  SnackBarAction? action,
}) {
  final messenger = ScaffoldMessenger.of(context);
  messenger
    ..clearSnackBars()
    ..showSnackBar(SnackBar(
      content: Text(message),
      action: action,
      // 必须显式给时长：带 action 的 SnackBar 不给 duration 会一直挂着不消失
      duration: const Duration(seconds: 4),
    ));
  // 硬超时兜底：duration 计时被打断时（挂住不退）强制收场
  final hardTimeout = Duration(seconds: action != null ? 8 : 6);
  Timer(hardTimeout, () {
    messenger.clearSnackBars();
  });
}
