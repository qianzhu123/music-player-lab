import 'dart:async';

import 'package:flutter/material.dart';

/// 统一提示弹窗（v2.9.61 简化定稿）：深色圆角胶囊——不带图标/毛玻璃
/// （用户点单「不要花里胡哨」），只保留圆角深底+细描边，成功类右侧
/// 一个小对勾。操作按钮保留小胶囊。
///
/// 调用方式不变：
///   showAppToast(context, '已删除「xxx」');
///   showAppToast(context, '已连接服务器', kind: AppToastKind.success);
/// 带操作按钮（如撤销/重试）时用 [actionLabel]+[onAction]。
///
/// 保留历史铁律：Overlay 版自带 Timer 硬超时，弹窗不会挂几十秒不消失。
///
/// v2.9.64：同一时刻只保留一个 toast（单槽）。旧实现每次 insert 新 entry
/// 都叠在前一个上面——重复提示（如每 3s 轮询弹一次失败）时，后弹胶囊的
/// 圆角边缘从前一个上下露出来，就是用户看到的「文字下方两道横线」。
/// 新 toast 先移除旧槽再入槽，永远只有一枚胶囊在屏。
OverlayEntry? _activeToast;

void showAppToast(
  BuildContext context,
  String message, {
  VoidCallback? onAction,
  String actionLabel = '撤销',
  AppToastKind kind = AppToastKind.info,
}) {
  final overlay = Overlay.maybeOf(context, rootOverlay: true);
  if (overlay == null) return;

  // 单槽：先收掉还挂着的上一枚（含它的 Timer——controller.dismissed 后
  // 其 fade-out Timer 回调自己会短路返回）
  _activeToast?.remove();
  _activeToast = null;

  late final OverlayEntry entry;
  final controller = _ToastEntryController();
  final hasAction = onAction != null;

  void dismiss() {
    if (controller.dismissed) return;
    controller.dismissed = true;
    if (_activeToast == entry) _activeToast = null;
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
  _activeToast = entry;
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
                    ),
                  ),
                ),
                if (widget.kind == AppToastKind.success) ...[
                  const SizedBox(width: 8),
                  Icon(Icons.check_rounded,
                      size: 16, color: const Color(0xFF34C77B)),
                ],
                if (widget.actionLabel != null) ...[
                  const SizedBox(width: 12),
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: widget.onAction,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 5),
                      decoration: BoxDecoration(
                        color: const Color(0xFF9F8CFF).withValues(alpha: 0.18),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color:
                              const Color(0xFF9F8CFF).withValues(alpha: 0.55),
                        ),
                      ),
                      child: Text(
                        widget.actionLabel!,
                        style: const TextStyle(
                          color: Color(0xFF9F8CFF),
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
    );
  }
}
