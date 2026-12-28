import 'dart:async';
import 'dart:io';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:xplayer/localization/app_localizations.dart';
import 'package:xplayer/shared/components/x_text_button.dart';
import 'update_cache.dart';
import 'update_checker.dart';
import 'update_proxy.dart';
import 'update_result.dart';

/// 更新下载管理类
class UpdateDownloader {
  UpdateDownloader._();

  static final RegExp _versionRegex = RegExp(r'([0-9]+\.[0-9]+\.[0-9]+)');

  /// 下载安装包
  static Future<UpdateResult> downloadFile(
    BuildContext context,
    String url,
    String fileName, {
    void Function(double progress, String status)? onProgress,
  }) async {
    final dio = Dio();
    BuildContext? dialogCtx;
    bool isDialogOpen = false;

    void closeProgressDialogIfOpen() {
      if (!isDialogOpen) return;
      isDialogOpen = false;
      final ctx = dialogCtx;
      dialogCtx = null;
      if (ctx != null && ctx.mounted) {
        Navigator.of(ctx).pop();
      }
    }

    String? tempFilePath;
    try {
      Directory? downloadDir;
      if (Platform.isAndroid) {
        downloadDir = await getExternalStorageDirectory();
      }
      downloadDir ??= await getApplicationDocumentsDirectory();

      final uri = Uri.tryParse(url);
      final rawAssetName =
          (uri != null && uri.pathSegments.isNotEmpty) ? uri.pathSegments.last : '';
      final safeBase = rawAssetName.isNotEmpty
          ? rawAssetName.replaceAll(RegExp(r'[^A-Za-z0-9._\-]'), '_')
          : 'xplayer_$fileName.apk';

      final filePath = '${downloadDir.path}/$safeBase';
      tempFilePath = '$filePath.part';

      final file = File(filePath);
      if (await file.exists()) {
        await file.delete();
      }
      final tempFile = File(tempFilePath);
      if (await tempFile.exists()) {
        await tempFile.delete();
      }

      double progress = 0.0;
      bool cancelled = false;
      StateSetter? dialogSetState;
      final cancelToken = CancelToken();

      if (context.mounted) {
        final localizations = AppLocalizations.of(context)!;
        isDialogOpen = true;
        unawaited(
          showDialog<void>(
            context: context,
            barrierDismissible: false,
            builder: (dCtx) => StatefulBuilder(
              builder: (sCtx, setState) {
                dialogCtx = dCtx;
                dialogSetState = setState;
                final progressPercent = (progress * 100).toStringAsFixed(1);
                return AlertDialog(
                  backgroundColor: const Color.fromRGBO(34, 34, 34, 1),
                  title: Text(
                    localizations.downloadingUpdate,
                    style: const TextStyle(color: Colors.white),
                  ),
                  content: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        localizations.downloading(progressPercent),
                        style: const TextStyle(color: Colors.white),
                      ),
                      const SizedBox(height: 16),
                      LinearProgressIndicator(value: progress),
                    ],
                  ),
                  actionsOverflowButtonSpacing: 8,
                  actions: [
                    XTextButton(
                      text: localizations.cancel,
                      size: XTextButtonSize.flexible,
                      onPressed: () {
                        cancelled = true;
                        cancelToken.cancel('User cancelled');
                        closeProgressDialogIfOpen();
                      },
                    ),
                    const SizedBox(width: 8),
                    XTextButton(
                      text: localizations.downloadInBackground,
                      size: XTextButtonSize.flexible,
                      type: XTextButtonType.primary,
                      onPressed: closeProgressDialogIfOpen,
                    ),
                  ],
                );
              },
            ),
          ).whenComplete(() {
            isDialogOpen = false;
            dialogCtx = null;
            dialogSetState = null;
          }),
        );
      }

      final proxy = await UpdateProxy.forUpdate();
      if (proxy != null) {
        dio.httpClientAdapter = IOHttpClientAdapter(
          createHttpClient: () {
            final client = HttpClient();
            client.findProxy = (_) => 'PROXY $proxy';
            return client;
          },
        );
      }

      await dio.download(
        url,
        tempFilePath,
        options: Options(
          headers: {
            'User-Agent': UpdateChecker.generateRandomUserAgent(),
          },
        ),
        onReceiveProgress: (received, total) {
          if (total > 0 && !cancelled) {
            final newProgress = received / total;
            progress = newProgress;
            final progressPercent = (progress * 100).round();
            onProgress?.call(newProgress, '下载中: $progressPercent%');
            final setter = dialogSetState;
            if (isDialogOpen && setter != null) {
              try {
                setter(() {});
              } catch (_) {}
            }
          }
        },
        cancelToken: cancelToken,
      );

      if (cancelled) {
        if (await tempFile.exists()) await tempFile.delete();
        onProgress?.call(0.0, '');
        return UpdateResult.userCancelled();
      }

      await tempFile.rename(filePath);
      tempFilePath = null;

      closeProgressDialogIfOpen();
      await Future.delayed(const Duration(milliseconds: 300));

      final versionMatch =
          _versionRegex.firstMatch(fileName) ?? _versionRegex.firstMatch(safeBase);
      if (versionMatch != null) {
        await UpdateCache.saveFilePath(
          filePath,
          versionMatch.group(1)!,
          downloadUrl: url,
        );
      }

      onProgress?.call(1.0, '下载完成');
      return UpdateResult.downloadSuccess(filePath);
    } catch (e) {
      if (tempFilePath != null) {
        try {
          final partial = File(tempFilePath);
          if (await partial.exists()) await partial.delete();
        } catch (_) {}
      }
      closeProgressDialogIfOpen();
      if (e is DioException && e.type == DioExceptionType.cancel) {
        onProgress?.call(0.0, '');
        return UpdateResult.userCancelled();
      }
      onProgress?.call(0.0, '');
      return UpdateResult.downloadFailed('$e');
    } finally {
      dio.close();
    }
  }
}
