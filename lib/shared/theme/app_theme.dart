import 'package:flutter/material.dart';
import 'package:xplayer/shared/theme/app_tokens.dart';

/// 集中构建应用主题，使全应用表面、弹窗、抽屉与播放器深色玻璃（Dark-Glass）风格统一。
ThemeData buildAppTheme() {
  final scheme = ColorScheme.fromSeed(
    seedColor: AppTokens.brand,
    brightness: Brightness.dark,
    surface: AppTokens.surfacePanel,
  );
  return ThemeData(
    colorScheme: scheme,
    primaryColor: AppTokens.brand,
    scaffoldBackgroundColor: AppTokens.surfaceCanvas,
    canvasColor: AppTokens.surfacePanel,
    dividerColor: AppTokens.borderSubtle,
    appBarTheme: const AppBarTheme(
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      foregroundColor: Colors.white,
      iconTheme: IconThemeData(color: Colors.white),
    ),
    drawerTheme: const DrawerThemeData(
      backgroundColor: AppTokens.surfacePanel,
      surfaceTintColor: Colors.transparent,
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: AppTokens.surfacePanel,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppDimens.radiusXl),
        side: const BorderSide(color: AppTokens.borderSubtle),
      ),
    ),
    cardTheme: CardThemeData(
      color: AppTokens.surfaceGlass,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppDimens.radiusLg),
        side: const BorderSide(color: AppTokens.borderSubtle),
      ),
    ),
    useMaterial3: true,
  );
}
