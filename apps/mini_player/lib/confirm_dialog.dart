import 'package:flutter/material.dart';

/// 统一确认弹窗（v2.9.29）：替代裸 AlertDialog。
/// - 遮罩可点关闭（barrierDismissible）+ Esc/返回关闭
/// - 图标 + 圆角 20 + 无分隔线标题区，风格与全局主题一致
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
    builder: (ctx) => AlertDialog(
      icon: Icon(icon, size: 32, color: iconColor ?? (danger ? cs.error : cs.primary)),
      title: Text(title, style: const TextStyle(fontSize: 18)),
      content: content == null
          ? null
          : Text(content,
              style: TextStyle(fontSize: 14, color: cs.onSurfaceVariant)),
      actionsAlignment: MainAxisAlignment.end,
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(false),
          child: Text(cancelText),
        ),
        FilledButton(
          style: danger
              ? FilledButton.styleFrom(backgroundColor: cs.error)
              : null,
          onPressed: () => Navigator.of(ctx).pop(true),
          child: Text(confirmText),
        ),
      ],
    ),
  );
  return res == true;
}
