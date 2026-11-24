import 'package:flutter/material.dart';

import 'dialog_theme.dart';

/// 统一确认弹窗（v2.9.29）：替代裸 AlertDialog。
/// - 遮罩可点关闭（barrierDismissible）+ Esc/返回关闭
/// - v2.9.53：换用 AppDialogShell（图标徽章 + 圆角 24 + 胶囊按钮），
///   与全 app 弹窗同一套视觉语言
/// 返回 true=确认，false/null=取消。
Future<bool> showConfirmDialog(
  BuildContext context, {
  required String title,
  String? content,
  IconData icon = Icons.help_outline,
  Color? iconColor,
  String confirmText = '确定',
  String cancelText = '取消',
  bool danger = false, // 危险操作（删除等）：确认钮红色
}) async {
  final cs = Theme.of(context).colorScheme;
  final res = await showDialog<bool>(
    context: context,
    barrierDismissible: true,
    builder: (ctx) => AppDialogShell(
      icon: icon,
      iconColor: danger ? cs.error : iconColor,
      title: title,
      content: content == null
          ? null
          : Text(content,
              style: TextStyle(fontSize: 14, height: 1.5, color: cs.onSurfaceVariant)),
      contentPadding: const EdgeInsets.fromLTRB(24, 12, 24, 8),
    ),
  );
  return res == true;
}
