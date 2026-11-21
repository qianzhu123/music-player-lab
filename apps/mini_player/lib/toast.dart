import 'dart:async';

import 'package:flutter/material.dart';

/// 统一提示弹窗（v2.9.41 重做）：屏幕下方悬浮的**深色圆角胶囊**，
/// 浮在内容之上（Overlay），不占布局、不带白色横条背景——替代之前
/// 的 Material SnackBar（用户反馈「最下方的白色弹窗太丑」）。
///
/// 调用方式不变：
///   showAppToast(context, '已删除「xxx」');
/// 带操作按钮（如撤销）时用 [action]（Overlay 版手动计时收场）。
///
/// 保留历史铁律：SnackBar 时代的「弹窗挂几十秒不消失」根因是 duration
/// 计时被打断——Overlay 版自己起 Timer，超时无论发生什么强收，天然免疫。
void showAppToast(
  BuildContext context,
  String message, {
  VoidCallback? onAction,
  String actionLabel = '撤销',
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
      bottom: 120, // 悬在底部操作区上方，不贴屏幕底边
      child: IgnorePointer(
        ignoring: false,
        child: SafeArea(
          minimum: const EdgeInsets.symmetric(horizontal: 32),
          child: _ToastPill(
            controller: controller,
            message: message,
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
  // 硬超时兜底：普通提示 2.6s 自动收；带撤销按钮的给 5s（够点）
  Timer(Duration(milliseconds: hasAction ? 5000 : 2600), dismiss);
}

/// 给 pill 内部淡入/淡出动画用的开关。
class _ToastEntryController {
  bool dismissed = false;
}

/// 深色圆角胶囊（半透明黑 + 细白描边），淡入弹出 + 超时前淡出。
class _ToastPill extends StatefulWidget {
  final _ToastEntryController controller;
  final String message;
  final String? actionLabel;
  final VoidCallback? onAction;
  const _ToastPill({
    required this.controller,
    required this.message,
    this.actionLabel,
    this.onAction,
  });

  @override
  State<_ToastPill> createState() => _ToastPillState();
}

class _ToastPillState extends State<_ToastPill>
    with SingleTickerProviderStateMixin {
  late final AnimationController _anim = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
  );

  @override
  void initState() {
    super.initState();
    _anim.forward();
    // 收场前先淡出（留 220ms 动画时间）：由 holder 在 remove 前触发不了
    // （entry.remove 是同步的），这里用 dismissed 标记 + 反向动画后插除——
    // 简化：超时 dismiss 前先调 controller 的淡出回调
    _armFadeOut();
  }

  void _armFadeOut() {
    final total = widget.actionLabel != null ? 5000 : 2600;
    Timer(Duration(milliseconds: total - 220), () {
      if (widget.controller.dismissed) return;
      if (mounted) _anim.reverse();
    });
  }

  @override
  void dispose() {
    _anim.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: CurvedAnimation(parent: _anim, curve: Curves.easeOut),
      child: SlideTransition(
        position: Tween<Offset>(
          begin: const Offset(0, 0.35),
          end: Offset.zero,
        ).animate(CurvedAnimation(parent: _anim, curve: Curves.easeOutCubic)),
        child: Center(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            decoration: BoxDecoration(
              color: const Color(0xE6222222), // 90% 不透明深灰
              borderRadius: BorderRadius.circular(24),
              border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
              boxShadow: const [
                BoxShadow(
                    color: Colors.black45, blurRadius: 16, offset: Offset(0, 4)),
              ],
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Text(
                    widget.message,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 13.5,
                      height: 1.3,
                    ),
                  ),
                ),
                if (widget.actionLabel != null) ...[
                  const SizedBox(width: 12),
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: widget.onAction,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 4, vertical: 2),
                      child: Text(
                        widget.actionLabel!,
                        style: const TextStyle(
                          color: Color(0xFFB39DFF),
                          fontSize: 13.5,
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
    );
  }
}

