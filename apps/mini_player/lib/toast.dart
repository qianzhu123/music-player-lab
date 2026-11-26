import 'dart:async';
import 'dart:ui';

import 'package:flutter/material.dart';

/// 统一提示弹窗（v2.9.60 三改）：毛玻璃深色卡片——iOS 风格 blur 背景、
/// 左侧状态图标（成功绿/信息紫）、操作按钮胶囊化，替代旧纯黑胶囊
/// （用户多次反馈「底部胶囊不美观」）。
///
/// 调用方式不变：
///   showAppToast(context, '已删除「xxx」');
///   showAppToast(context, '已连接服务器', kind: AppToastKind.success);
/// 带操作按钮（如撤销/重试）时用 [actionLabel]+[onAction]。
///
/// 保留历史铁律：Overlay 版自带 Timer 硬超时，弹窗不会挂几十秒不消失。
void showAppToast(
  BuildContext context,
  String message, {
  VoidCallback? onAction,
  String actionLabel = '撤销',
  AppToastKind kind = AppToastKind.info,
}) {
  final overlay = Overlay.maybeOf(context, rootOverlay: true);
  if (overlay == null) return;

  late final OverlayEntry entry;
  final controller = _ToastEntryController();
  final hasAction = onAction != null;

  void dismiss() {
    if (controller.dismissed) return;
    controller.dismissed = true;
    entry.remove();
  }

  entry = OverlayEntry(
    builder: (ctx) => Positioned(
      left: 0,
      right: 0,
      bottom: 110, // 悬在底部操作区上方，不贴屏幕底边
      child: IgnorePointer(
        ignoring: false,
        child: SafeArea(
          minimum: const EdgeInsets.symmetric(horizontal: 40),
          child: _ToastCard(
            controller: controller,
            message: message,
            kind: kind,
            actionLabel: hasAction ? actionLabel : null,
            onAction: () {
              dismiss();
              onAction!();
            },
          ),
        ),
      ),
    ),
  );

  overlay.insert(entry);
  // 硬超时兜底：普通提示 2.8s 自动收；带按钮的给 5s（够点）
  Timer(Duration(milliseconds: hasAction ? 5000 : 2800), dismiss);
}

/// 提示类型：决定左侧图标与配色。
enum AppToastKind { info, success }

/// 给卡片内部淡入/淡出动画用的开关。
class _ToastEntryController {
  bool dismissed = false;
}

/// 毛玻璃提示卡片：模糊背景 + 状态图标 + 操作胶囊按钮。
class _ToastCard extends StatefulWidget {
  final _ToastEntryController controller;
  final String message;
  final AppToastKind kind;
  final String? actionLabel;
  final VoidCallback? onAction;
  const _ToastCard({
    required this.controller,
    required this.message,
    required this.kind,
    this.actionLabel,
    this.onAction,
  });

  @override
  State<_ToastCard> createState() => _ToastCardState();
}

class _ToastCardState extends State<_ToastCard>
    with SingleTickerProviderStateMixin {
  late final AnimationController _anim = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 260),
  );

  @override
  void initState() {
    super.initState();
    _anim.forward();
    // 收场前先淡出（留 260ms 动画时间）
    _armFadeOut();
  }

  void _armFadeOut() {
    final total = widget.actionLabel != null ? 5000 : 2800;
    Timer(Duration(milliseconds: total - 260), () {
      if (widget.controller.dismissed) return;
      if (mounted) _anim.reverse();
    });
  }

  @override
  void dispose() {
    _anim.dispose();
    super.dispose();
  }

  (IconData, Color, Color) get _visual => switch (widget.kind) {
        // success：绿色圆标 + 对勾；info：紫色圆标 + 信息符
        AppToastKind.success => (
            Icons.check_rounded,
            const Color(0xFF34C77B),
            const Color(0xFF223528),
          ),
        AppToastKind.info => (
            Icons.info_outline_rounded,
            const Color(0xFF9F8CFF),
            const Color(0xFF2B2740),
          ),
      };

  @override
  Widget build(BuildContext context) {
    final (icon, accent, iconBg) = _visual;
    return FadeTransition(
      opacity: CurvedAnimation(parent: _anim, curve: Curves.easeOut),
      child: SlideTransition(
        position: Tween<Offset>(
          begin: const Offset(0, 0.5),
          end: Offset.zero,
        ).animate(CurvedAnimation(parent: _anim, curve: Curves.easeOutBack)),
        child: Center(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(18),
            child: BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 22, sigmaY: 22),
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                decoration: BoxDecoration(
                  color: const Color(0xCC1C1C20), // 80% 不透明近黑
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(
                    color: Colors.white.withValues(alpha: 0.10),
                  ),
                  gradient: const LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [Color(0xD126262C), Color(0xB819191D)],
                  ),
                  boxShadow: const [
                    BoxShadow(
                      color: Colors.black54,
                      blurRadius: 24,
                      offset: Offset(0, 6),
                    ),
                  ],
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // 左侧状态圆标
                    Container(
                      width: 26,
                      height: 26,
                      decoration: BoxDecoration(
                        color: iconBg,
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: accent.withValues(alpha: 0.45),
                        ),
                      ),
                      child: Icon(icon, size: 16, color: accent),
                    ),
                    const SizedBox(width: 10),
                    Flexible(
                      child: Text(
                        widget.message,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Color(0xFFF2F2F5),
                          fontSize: 13.5,
                          height: 1.35,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                    if (widget.actionLabel != null) ...[
                      const SizedBox(width: 12),
                      // 操作按钮：实色小胶囊（不再是裸文字）
                      GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: widget.onAction,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 12, vertical: 5),
                          decoration: BoxDecoration(
                            color: accent.withValues(alpha: 0.18),
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                              color: accent.withValues(alpha: 0.55),
                            ),
                          ),
                          child: Text(
                            widget.actionLabel!,
                            style: TextStyle(
                              color: accent,
                              fontSize: 12.5,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
