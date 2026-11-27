import 'dart:async';

import 'package:flutter/material.dart';

/// 统一提示弹窗（v2.9.66 终版）：**纯文字深色胶囊**——无图标、无对勾、
/// 无描边、无阴影，操作按钮改为实心小胶囊（无外框线）。
/// 历史教训链：v2.9.60 毛玻璃（花里胡哨被否）→ v2.9.61 描边（「横线」）→
/// v2.9.62 去描边（叠 toast 露边仍是「横线」）→ v2.9.64 单槽+success 对勾
/// （对勾/按钮边框仍被读成「横线」）→ v2.9.66 只留纯文字+实心按钮，
/// 胶囊内除文字外再无任何可被读成线条的元素。
///
/// 调用方式不变：
///   showAppToast(context, '已删除「xxx」');
///   showAppToast(context, '已连接服务器', kind: AppToastKind.success);
/// 带操作按钮（如撤销/重试）时用 [actionLabel]+[onAction]。
///
/// 保留历史铁律：Overlay 版自带 Timer 硬超时，弹窗不会挂几十秒不消失。
///
/// v2.9.64：同一时刻只保留一个 toast（单槽），新 toast 先移除旧槽。
VoidCallback? _dismissActiveToast;

void showAppToast(
  BuildContext context,
  String message, {
  VoidCallback? onAction,
  String actionLabel = '撤销',
  AppToastKind kind = AppToastKind.info,
}) {
  final overlay = Overlay.maybeOf(context, rootOverlay: true);
  if (overlay == null) return;

  _dismissActiveToast?.call();

  late final OverlayEntry entry;
  final controller = _ToastEntryController();
  final hasAction = onAction != null;

  void dismiss() {
    if (controller.dismissed) return;
    controller.dismissed = true;
    _dismissActiveToast = null;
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
          child: _ToastPill(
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
  _dismissActiveToast = dismiss;
  // 硬超时兜底：普通提示 2.8s 自动收；带按钮的给 5s（够点）
  Timer(Duration(milliseconds: hasAction ? 5000 : 2800), dismiss);
}

/// 提示类型：success 在文字后带一个小对勾。
enum AppToastKind { info, success }

/// 给 pill 内部淡入/淡出动画用的开关。
class _ToastEntryController {
  bool dismissed = false;
}

/// 深色圆角胶囊（半透明深灰 + 细描边），淡入弹出 + 超时前淡出。
class _ToastPill extends StatefulWidget {
  final _ToastEntryController controller;
  final String message;
  final AppToastKind kind;
  final String? actionLabel;
  final VoidCallback? onAction;
  const _ToastPill({
    required this.controller,
    required this.message,
    required this.kind,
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
    // 收场前先淡出（留 220ms 动画时间）
    _armFadeOut();
  }

  void _armFadeOut() {
    final total = widget.actionLabel != null ? 5000 : 2800;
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
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
            decoration: BoxDecoration(
              color: const Color(0xF0222226), // 94% 不透明深灰
              borderRadius: BorderRadius.circular(22),
              // v2.9.62：去掉描边和阴影——用户反馈「文字底部两道横杠」
              // 就是胶囊的底边框+阴影在浅色内容上形成的双线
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
                      color: Color(0xFFF2F2F5),
                      fontSize: 13.5,
                      height: 1.35,
                      fontWeight: FontWeight.w500,
                      decoration: TextDecoration.none,
                    ),
                  ),
                ),
                // v2.9.66：success 对勾与按钮描边全部移除——胶囊内只留纯文字；
                // 操作按钮改实心底（无外框线，不再有任何可读成横线的元素）
                if (widget.actionLabel != null) ...[
                  const SizedBox(width: 12),
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: widget.onAction,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFF463F6B),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        widget.actionLabel!,
                        style: const TextStyle(
                          color: Color(0xFFB9AEFF),
                          fontSize: 12.5,
                          fontWeight: FontWeight.bold,
                          decoration: TextDecoration.none,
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
