import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:xplayer/localization/app_localizations.dart';
import 'package:xplayer/presentation/screens/player.dart';
import 'package:xplayer/providers/global_provider.dart';
import 'package:xplayer/providers/mini_player_controller.dart';
import 'package:xplayer/services/player/x_player_backend.dart';
import 'package:xplayer/shared/navigation.dart';

/// 全局右上角小窗。mode==mini 时显示;点击展开回全屏,X 关闭。
class MiniPlayerOverlay extends StatefulWidget {
  const MiniPlayerOverlay({super.key});

  @override
  State<MiniPlayerOverlay> createState() => _MiniPlayerOverlayState();
}

class _MiniPlayerOverlayState extends State<MiniPlayerOverlay> {
  XPlayerBackend? _lastSyncedBackend;
  Rect? _lastVideoRect;
  double? _lastDpr;

  void _syncNativeBoundsIfNeeded(
    XPlayerBackend backend,
    Rect videoRect,
    double dpr,
  ) {
    if (identical(_lastSyncedBackend, backend) &&
        _lastVideoRect == videoRect &&
        _lastDpr == dpr) {
      return;
    }
    _lastSyncedBackend = backend;
    _lastVideoRect = videoRect;
    _lastDpr = dpr;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final ctrl = Provider.of<MiniPlayerController>(context, listen: false);
      if (ctrl.hasMini && identical(ctrl.backend, backend)) {
        backend.setSurfaceBounds(videoRect, dpr);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return Consumer<MiniPlayerController>(
      builder: (context, c, _) {
        if (!c.hasMini) {
          _lastSyncedBackend = null;
          _lastVideoRect = null;
          _lastDpr = null;
          return const SizedBox.shrink();
        }
        final isTv = Provider.of<GlobalProvider>(context, listen: false).isTV;
        final isAndroidMobile =
            defaultTargetPlatform == TargetPlatform.android && !isTv;
        final media = MediaQuery.of(context);
        final card = miniCardRect(
          media.size,
          media.padding,
          videoOnly: isAndroidMobile,
        );
        final videoRect = miniVideoRect(
          media.size,
          media.padding,
          videoOnly: isAndroidMobile,
        );
        final backend = c.backend!;
        _syncNativeBoundsIfNeeded(backend, videoRect, media.devicePixelRatio);

        final l = AppLocalizations.of(context)!;
        void expand() {
          final ch = c.channel;
          if (ch == null) return;
          // 先在点击回调里(非 build 阶段)切回全屏 → 浮层立即干净隐藏;
          // 若放到新路由 initState 里 take(),notifyListeners 落在 build 期会被吞掉,小窗不消失。
          c.take();
          AppNav.key.currentState?.push(
            MaterialPageRoute(
              builder: (_) =>
                  PlayerScreen(channel: ch, favoriteChannels: c.favorites),
            ),
          );
        }

        return Positioned(
          left: card.left,
          top: card.top,
          width: card.width,
          height: card.height,
          child: Material(
            elevation: 8,
            color: Colors.black,
            borderRadius: BorderRadius.circular(8),
            clipBehavior: Clip.antiAlias,
            child: isAndroidMobile
                ? GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: expand,
                    child: backend.buildView(),
                  )
                : Column(
                    children: [
                      // 顶部操作条:画在视频之上(原生小窗 SurfaceView 置顶,只盖住下方视频区)。
                      SizedBox(
                        height: kMiniHeader,
                        child: Row(
                          children: [
                            const SizedBox(width: 6),
                            Expanded(
                              child: GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTap: expand,
                                child: isTv
                                    ? Align(
                                        alignment: Alignment.centerLeft,
                                        child: Text(
                                          l.tvResumeHint,
                                          style: const TextStyle(
                                            color: Colors.white70,
                                            fontSize: 11,
                                          ),
                                        ),
                                      )
                                    : const Align(
                                        alignment: Alignment.centerLeft,
                                        child: Icon(
                                          Icons.open_in_full,
                                          color: Colors.white70,
                                          size: 14,
                                        ),
                                      ),
                              ),
                            ),
                            if (!isTv)
                              InkWell(
                                onTap: () => c.close(),
                                child: const Padding(
                                  padding: EdgeInsets.symmetric(horizontal: 6),
                                  child: Icon(
                                    Icons.close,
                                    color: Colors.white,
                                    size: 18,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                      // 视频区:video_player 后端显示 Flutter 视图;原生后端为透明占位,
                      // 由置顶的 SurfaceView 在此矩形渲染。点击放大回全屏。
                      Expanded(
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: expand,
                          child: backend.buildView(),
                        ),
                      ),
                    ],
                  ),
          ),
        );
      },
    );
  }
}
