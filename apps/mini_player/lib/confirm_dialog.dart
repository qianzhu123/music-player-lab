import 'package:flutter/material.dart';

/// 统一确认弹窗（v2.9.29）：替代裸 AlertDialog。
/// - 遮罩可点关闭（barrierDismissible）+ Esc/返回关闭
/// - v2.9.55 简化：确认弹窗回归极简——去掉图标徽章等装饰，只留
///   标题 + 内容 + 按钮（v2.9.53 的 AppDialogShell 徽章壳用在纯确认
///   场景显得过量杂乱，用户点单）。AppDialogShell 保留给二维码/登录/
///   更新等富内容弹窗（更新弹窗用户已认可）。
/// - v2.9.54 热修回归：换壳时漏传 actions = 弹窗没有按钮（删除等操作
///   卡死）。此处按钮直接写在 AlertDialog.actions，不再有此坑。
/// 返回 true=确认，false/null=取消。
Future<bool> showConfirmDialog(
  BuildContext context, {
  required String title,
  String? content,
  String confirmText = '确定',
  String cancelText = '取消',
  bool danger = false, // 危险操作（删除等）：确认钮红色
}) async {
  final cs = Theme.of(context).colorScheme;
  final res = await showDialog<bool>(
    context: context,
    barrierDismissible: true,
    builder: (ctx) => AlertDialog(
      backgroundColor: cs.surface,
      elevation: 12,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      titlePadding: const EdgeInsets.fromLTRB(24, 20, 24, 0),
      contentPadding: const EdgeInsets.fromLTRB(24, 12, 24, 8),
      actionsPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      title: Text(title,
          style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
      content: content == null
          ? null
          : Text(content,
              style: TextStyle(
                  fontSize: 14, height: 1.5, color: cs.onSurfaceVariant)),
      actionsAlignment: MainAxisAlignment.end,
      actions: [
        TextButton(
          style: TextButton.styleFrom(
            shape: const StadiumBorder(),
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
          ),
          onPressed: () => Navigator.of(ctx).pop(false),
          child: Text(cancelText),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            shape: const StadiumBorder(),
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
            backgroundColor: danger ? cs.error : null,
          ),
          onPressed: () => Navigator.of(ctx).pop(true),
          child: Text(confirmText),
        ),
      ],
    ),
  );
  return res == true;
}
