import 'package:flutter/material.dart';
import 'package:xplayer/shared/theme/theme_settings.dart';

/// XPlayer Design Token 系统 — 统一对齐播放器深色毛玻璃（Dark-Glass）视觉语言。
class AppTokens {
  AppTokens._();

  // ========== 品牌色 Brand ==========
  /// 主色种子。由用户在「界面 → 主题色」中设定，默认 #00DC82。
  static Color get brand => themeColor.value;

  // ========== 文字 Text ==========
  static const Color textPrimary = Colors.white;
  static const Color textSecondary = Colors.white70;
  static const Color textTertiary = Colors.white54;
  static const Color textDisabled = Colors.white38;

  // ========== 图标 Icon ==========
  static const Color iconPrimary = Colors.white;
  static const Color iconSecondary = Colors.white70;

  // ========== 背景 / 表面 Surface（对齐播放器 Dark-Glass 面板） ==========
  /// 页面底层深邃画布背景。
  static const Color surfaceCanvas = Color(0xFF0B0E14);

  /// 抽屉、对话框、侧边浮层深色玻璃面板背景（与播放器侧栏一致）。
  static const Color surfacePanel = Color(0xF012151C);

  /// 顶部栏、卡片与浮动控制坞深色玻璃表面（与播放器底部控制坞一致）。
  static const Color surfaceGlass = Color(0xEB12151C);

  /// 次级卡片表面。
  static const Color surfaceCard = Color(0xD9161A23);

  /// 频道项缩略图深色玻璃底面。
  static const Color surfaceThumb = Color(0xBA141821);

  /// 角标 / 标签背景。
  static const Color surfaceBadge = Color(0xCC10131A);

  /// 细微高光描边（white 12%，与播放器控制坞一致）。
  static const Color borderSubtle = Color(0x1FFFFFFF);

  // ========== 遮罩 Overlay ==========
  /// 背景图之上的统一暗化遮罩（BgWrapper 用）。单层，避免叠加过暗。
  static const Color scrim = Color(0x88080A0F);

  /// 聚焦态播放遮罩。
  static const Color focusPlayOverlay = Color(0xAD0A0D14);

  // ========== 焦点高亮 Focus（TV 遥控）==========
  /// 默认文字按钮：聚焦态填充（white 0.28）。
  static const Color focusFillDefault = Color(0x47FFFFFF);

  /// 默认文字按钮：非聚焦态填充（white 0.10）。
  static const Color fillDefault = Color(0x1AFFFFFF);

  /// 焦点高亮基色。
  static Color get focusRing => brand;

  // ========== 语义色 Semantic ==========
  static const Color success = Color(0xFF4CAF50);
  static const Color warning = Color(0xFFFF9800);
  static const Color error = Color(0xFFF44336);
  static const Color info = Color(0xFF2196F3);
}

/// 尺寸令牌（间距 / 圆角）。
class AppDimens {
  AppDimens._();

  // 间距
  static const double s4 = 4;
  static const double s8 = 8;
  static const double s12 = 12;
  static const double s16 = 16;
  static const double s24 = 24;
  static const double s32 = 32;

  // 圆角（对齐播放器圆润几何）
  static const double radiusSm = 6;
  static const double radius = 12;
  static const double radiusLg = 16;
  static const double radiusXl = 20;
  static const double radiusPill = 24;
}

/// 动效时长令牌。
class AppDurations {
  AppDurations._();
  static const Duration fast = Duration(milliseconds: 150);
  static const Duration normal = Duration(milliseconds: 220);
}
