import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

typedef ChildCallback = Widget Function(bool isFocus);

class XBaseButton extends StatefulWidget {
  final ChildCallback child;
  final VoidCallback? onPressed;
  final VoidCallback? onMore;
  final String? tooltipMessage;
  final ValueChanged<bool>? onFocusChange;
  final FocusNode? focusNode;
  // 方向键回调（TV 遥控）
  final VoidCallback? onArrowUp;
  final VoidCallback? onArrowDown;
  final VoidCallback? onArrowLeft;
  final VoidCallback? onArrowRight;

  /// 菜单键(MENU/contextMenu)是否触发 onMore。默认 true;
  /// 设 false 时菜单键不被本按钮消费(可让上层用菜单键做别的,如"回到在播小窗"),
  /// onMore 仍可通过长按 OK 触发。
  final bool menuKeyAsMore;

  /// 挂载时自动获取焦点(TV:弹窗打开后焦点落到当前项/默认按钮)
  final bool autofocus;

  const XBaseButton({
    super.key,
    required this.child,
    this.onPressed,
    this.onMore,
    this.tooltipMessage,
    this.onFocusChange,
    this.focusNode,
    this.onArrowUp,
    this.onArrowDown,
    this.onArrowLeft,
    this.onArrowRight,
    this.menuKeyAsMore = true,
    this.autofocus = false,
  });

  @override
  State<XBaseButton> createState() => _XBaseButtonState();
}

class _XBaseButtonState extends State<XBaseButton> {
  late FocusNode _focusNode;
  bool _ownsFocusNode = false;
  bool _isHovered = false;
  DateTime? _pressStart;
  final GlobalKey<TooltipState> _tooltipKey = GlobalKey<TooltipState>();

  @override
  void initState() {
    super.initState();
    _attachFocusNode(widget.focusNode);
  }

  @override
  void didUpdateWidget(covariant XBaseButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.focusNode != oldWidget.focusNode) {
      _detachFocusNode();
      _attachFocusNode(widget.focusNode);
    }
  }

  void _attachFocusNode(FocusNode? externalNode) {
    if (externalNode != null) {
      _focusNode = externalNode;
      _ownsFocusNode = false;
    } else {
      _focusNode = FocusNode();
      _ownsFocusNode = true;
    }
    _focusNode.addListener(_onFocusNodeChanged);
  }

  void _detachFocusNode() {
    _focusNode.removeListener(_onFocusNodeChanged);
    if (_ownsFocusNode) {
      _focusNode.dispose();
      _ownsFocusNode = false;
    }
  }

  void _onFocusNodeChanged() {
    if (!mounted) return;
    setState(() {});
    final focused = _focusNode.hasFocus || _isHovered;
    if (widget.tooltipMessage != null) {
      _toggleTooltip(focused);
    }
    widget.onFocusChange?.call(focused);
  }

  @override
  void dispose() {
    _detachFocusNode();
    super.dispose();
  }

  void _handleKeyPress(RawKeyEvent event) {
    if (event is RawKeyDownEvent) {
      if (event.logicalKey == LogicalKeyboardKey.arrowUp &&
          widget.onArrowUp != null) {
        widget.onArrowUp!();
        return;
      }
      if (event.logicalKey == LogicalKeyboardKey.arrowDown &&
          widget.onArrowDown != null) {
        widget.onArrowDown!();
        return;
      }
      if (event.logicalKey == LogicalKeyboardKey.arrowLeft &&
          widget.onArrowLeft != null) {
        widget.onArrowLeft!();
        return;
      }
      if (event.logicalKey == LogicalKeyboardKey.arrowRight &&
          widget.onArrowRight != null) {
        widget.onArrowRight!();
        return;
      }
      if (event.logicalKey == LogicalKeyboardKey.select) {
        _pressStart ??= DateTime.now();
        return;
      }
      // TV端菜单事件(仅在按下且非长按重复帧触发一次,避免按下+抬起重复触发两次)
      if (widget.onMore != null &&
          widget.menuKeyAsMore &&
          !event.repeat &&
          event.logicalKey == LogicalKeyboardKey.contextMenu) {
        widget.onMore!();
        return;
      }
      // 桌面与外接键盘回车确认(仅在按下且非自动连发时触发一次)
      if (!event.repeat &&
          (Platform.isWindows ||
              Platform.isMacOS ||
              Platform.isLinux ||
              Platform.isAndroid) &&
          (event.logicalKey == LogicalKeyboardKey.enter ||
              event.logicalKey == LogicalKeyboardKey.numpadEnter)) {
        widget.onPressed?.call();
        return;
      }
    }

    // 模拟 TV 端 OK 键短按 / 长按事件
    if (event is RawKeyUpEvent &&
        event.logicalKey == LogicalKeyboardKey.select) {
      final start = _pressStart;
      if (start == null) return;
      _pressStart = null;

      final duration = DateTime.now().difference(start).inMilliseconds;
      final longPress = duration > 500;

      if (longPress && widget.onMore != null) {
        widget.onMore!();
      } else if (!longPress && widget.onPressed != null) {
        widget.onPressed!();
      }
    }
  }

  void _handleTap() {
    widget.onPressed?.call();
  }

  void _handleLongPress() {
    widget.onMore?.call();
  }

  void _handleRightClick(PointerDownEvent event) {
    if (event.kind == PointerDeviceKind.mouse &&
        event.buttons == kSecondaryMouseButton) {
      widget.onMore?.call();
    }
  }

  void _toggleTooltip(bool show) {
    if (widget.tooltipMessage == null) return;
    if (show) {
      _tooltipKey.currentState?.ensureTooltipVisible();
    } else {
      Tooltip.dismissAllToolTips();
    }
  }

  @override
  Widget build(BuildContext context) {
    final bool isFocus = _focusNode.hasFocus || _isHovered;
    final Widget content = MouseRegion(
      onEnter: (_) {
        if (!_isHovered) {
          setState(() => _isHovered = true);
        }
        _toggleTooltip(true);
      },
      onExit: (_) {
        if (_isHovered) {
          setState(() => _isHovered = false);
        }
        _toggleTooltip(false);
      },
      child: widget.child(isFocus),
    );

    final Widget contentWithTooltip = widget.tooltipMessage != null
        ? Tooltip(
            key: _tooltipKey,
            message: widget.tooltipMessage!,
            triggerMode: TooltipTriggerMode.manual,
            showDuration: const Duration(seconds: 2),
            waitDuration: Duration.zero,
            child: content,
          )
        : content;

    return GestureDetector(
      onTap: _handleTap,
      onLongPress: _handleLongPress,
      child: RawKeyboardListener(
        focusNode: _focusNode,
        autofocus: widget.autofocus,
        onKey: _handleKeyPress,
        child: Listener(
          onPointerDown: _handleRightClick,
          child: contentWithTooltip,
        ),
      ),
    );
  }
}
