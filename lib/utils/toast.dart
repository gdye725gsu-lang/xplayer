import 'package:bot_toast/bot_toast.dart';

/// 显示简单的 Toast 消息。
void showToast(
  String message, {
  Duration duration = const Duration(seconds: 2),
}) {
  BotToast.showText(
    text: message,
    duration: duration,
    onlyOne: true,
  );
}

void hideToast() {
  BotToast.cleanAll();
}
