import 'package:flutter/material.dart';

/// 弹窗美化公共件（v2.9.53：用户点单「弹窗美化」）。
/// 全 app 弹窗统一一套视觉语言：
/// - 圆角 24 + 顶部渐隐图标徽章（圆形色底 + 图标），替代裸 icon 行
/// - 标题 17 bold 居左、内容 14 松排
/// - actionsPadding 加大、按钮胶囊化（StadiumBorder）
/// 自定义内容弹窗（二维码/登录/更新）直接复用 [AppDialogShell] +
/// [dialogActions]，保证与确认弹窗同一风格。
class AppDialogShell extends StatelessWidget {
  final IconData icon;
  final Color? iconColor;
  final String title;
  final Widget? content; // null 时用默认间距，不给也行
  final EdgeInsets contentPadding;
  final List<Widget>? actions; // 按钮组（通常传 dialogActions(...)）
  const AppDialogShell({
    super.key,
    required this.icon,
    required this.title,
    this.content,
    this.iconColor,
    this.actions,
    this.contentPadding = const EdgeInsets.fromLTRB(24, 8, 24, 16),
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return AlertDialog(
      backgroundColor: cs.surface,
      elevation: 12,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      insetPadding:
          const EdgeInsets.symmetric(horizontal: 36, vertical: 24),
      titlePadding: const EdgeInsets.fromLTRB(24, 20, 24, 0),
      contentPadding: contentPadding,
      actionsPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      title: Row(
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  (iconColor ?? cs.primary).withValues(alpha: 0.18),
                  (iconColor ?? cs.primary).withValues(alpha: 0.06),
                ],
              ),
            ),
            child: Icon(icon, size: 21, color: iconColor ?? cs.primary),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(title,
                style:
                    const TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
          ),
        ],
      ),
      content: content,
      actions: actions,
      actionsAlignment: MainAxisAlignment.end,
    );
  }
}

/// 统一按钮组：取消（tonal 胶囊）+ 确认（filled 胶囊，danger 时红色）。
/// v2.9.54 修正：actions 走 AlertDialog 原生 actions 槽（壳里已带
/// actionsPadding/右对齐），这里只返回按钮列表。
List<Widget> dialogActions(
  BuildContext ctx, {
  required VoidCallback onCancel,
  required VoidCallback onConfirm,
  String cancelText = '取消',
  String confirmText = '确定',
  bool danger = false,
  bool confirmEnabled = true,
}) {
  final cs = Theme.of(ctx).colorScheme;
  return [
    TextButton(
      style: TextButton.styleFrom(
        shape: const StadiumBorder(),
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
      ),
      onPressed: onCancel,
      child: Text(cancelText),
    ),
    FilledButton(
      style: FilledButton.styleFrom(
        shape: const StadiumBorder(),
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
        backgroundColor: danger ? cs.error : null,
      ),
      onPressed: confirmEnabled ? onConfirm : null,
      child: Text(confirmText),
    ),
  ];
}
