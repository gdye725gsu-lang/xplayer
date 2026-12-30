import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:xplayer/data/models/channel_model.dart';
import 'package:xplayer/data/models/channel_test_result.dart';
import 'package:xplayer/services/update/update_proxy.dart';
import 'package:xplayer_player/playback.dart';

class ChannelTestService {
  static const int _concurrentLimit = 50;
  static const Duration _testTimeout = Duration(seconds: 5);

  int _batchGeneration = 0;

  HttpClient _createClient(String? sourceProxy) {
    final client = HttpClient()
      ..connectionTimeout = _testTimeout
      ..idleTimeout = const Duration(seconds: 8)
      ..maxConnectionsPerHost = 12
      ..badCertificateCallback = (cert, host, port) => true;
    if (sourceProxy != null) {
      client.findProxy = (_) => 'PROXY $sourceProxy';
    }
    return client;
  }

  /// 网络首包延时与清单/分片可用性，不代表设备已成功解码。
  /// 返回：延迟毫秒数，null 表示失败；抛出 TimeoutException 表示超时。
  Future<int?> testLatency(
    String url, {
    Map<String, String> attributes = const {},
    HttpClient? sharedClient,
    bool Function()? isCancelled,
  }) async {
    final sourceProxy = sharedClient == null
        ? await UpdateProxy.forSource()
        : null;
    final client = sharedClient ?? _createClient(sourceProxy);
    try {
      final stopwatch = Stopwatch()..start();
      await _probe(
        PlaybackSource.parse(url, attributes: attributes),
        0,
        client: client,
        isCancelled: isCancelled,
      );
      stopwatch.stop();
      return stopwatch.elapsedMilliseconds;
    } finally {
      if (sharedClient == null) {
        client.close(force: true);
      }
    }
  }

  /// 递归探测一个地址是否真的可播（master → media → segment）。
  Future<void> _probe(
    PlaybackSource source,
    int depth, {
    required HttpClient client,
    bool Function()? isCancelled,
  }) async {
    if (isCancelled?.call() ?? false) {
      throw const _TestCancelledException();
    }
    final uri = Uri.parse(source.url);
    if (uri.scheme != 'http' && uri.scheme != 'https') {
      throw Exception('Unsupported scheme: ${uri.scheme}');
    }

    final ua =
        source.headers.entries
            .where((e) => e.key.toLowerCase() == 'user-agent')
            .firstOrNull
            ?.value ??
        'XPlayer';

    var effectiveUri = uri;
    late HttpClientResponse response;
    for (var redirectHop = 0; ; redirectHop++) {
      if (isCancelled?.call() ?? false) {
        throw const _TestCancelledException();
      }
      final request = await client.getUrl(effectiveUri).timeout(_testTimeout);
      request.followRedirects = false;
      request.headers.set(HttpHeaders.userAgentHeader, ua);
      source.headers.forEach((key, value) => request.headers.set(key, value));
      response = await request.close().timeout(_testTimeout);

      final code = response.statusCode;
      final isRedirect =
          code == HttpStatus.movedPermanently ||
          code == HttpStatus.found ||
          code == HttpStatus.seeOther ||
          code == HttpStatus.temporaryRedirect ||
          code == HttpStatus.permanentRedirect;
      final location = response.headers.value(HttpHeaders.locationHeader);
      if (isRedirect && location != null && location.isNotEmpty) {
        await response.drain<void>().timeout(_testTimeout).catchError((_) {});
        if (redirectHop >= 5) {
          throw Exception('Too many redirects');
        }
        final nextUri = effectiveUri.resolve(location);
        if (nextUri.scheme != 'http' && nextUri.scheme != 'https') {
          throw Exception('Unsupported scheme: ${nextUri.scheme}');
        }
        effectiveUri = nextUri;
        continue;
      }
      break;
    }

    if (response.statusCode < 200 || response.statusCode >= 300) {
      await response.drain<void>().timeout(_testTimeout).catchError((_) {});
      throw Exception('HTTP ${response.statusCode}');
    }

    final contentType = response.headers.contentType?.mimeType.toLowerCase();
    if (contentType == 'application/json') {
      await response.drain<void>().timeout(_testTimeout).catchError((_) {});
      throw Exception('Response is not media');
    }

    final data = <int>[];
    bool? isHls =
        (source.format == StreamFormat.hls ||
            (contentType?.contains('mpegurl') ?? false))
        ? true
        : null;

    final sub = response.timeout(_testTimeout).listen(null);
    final completer = Completer<void>();
    sub.onData((chunk) {
      if (isCancelled?.call() ?? false) {
        sub.cancel();
        if (!completer.isCompleted) {
          completer.completeError(const _TestCancelledException());
        }
        return;
      }
      final needed = 65536 - data.length;
      if (needed > 0) {
        data.addAll(chunk.length <= needed ? chunk : chunk.sublist(0, needed));
      }
      if (isHls == null && data.length >= 7) {
        isHls = utf8
            .decode(data.take(32).toList(), allowMalformed: true)
            .replaceFirst('\uFEFF', '')
            .trimLeft()
            .startsWith('#EXTM3U');
      }
      if (data.length >= 65536 || (isHls == false && data.length >= 1024)) {
        sub.cancel();
        if (!completer.isCompleted) completer.complete();
      }
    });
    sub.onError((Object e, StackTrace st) {
      if (!completer.isCompleted) completer.completeError(e, st);
    });
    sub.onDone(() {
      if (!completer.isCompleted) completer.complete();
    });
    await completer.future;

    if (data.isEmpty) throw Exception('No data');

    // 仅对头部小片段检查 HTML 错误页，避免对 64KB 二进制媒体数据做整段 UTF-8 解码与拷贝
    final headSample = utf8
        .decode(
          data.length <= 128 ? data : data.sublist(0, 128),
          allowMalformed: true,
        )
        .replaceFirst('\uFEFF', '')
        .trimLeft()
        .toLowerCase();
    if (headSample.startsWith('<html') ||
        headSample.startsWith('<!doctype html')) {
      throw Exception('Response is not media');
    }

    Uri? nextHls;
    if (isHls == true) {
      final text = utf8
          .decode(data, allowMalformed: true)
          .replaceFirst('\uFEFF', '')
          .trimLeft();
      if (!text.startsWith('#EXTM3U')) {
        throw Exception('Invalid HLS playlist');
      }
      if (depth >= 3) throw Exception('HLS nesting limit');
      nextHls = _firstHlsUri(text, effectiveUri);
      if (nextHls == null) throw Exception('Empty HLS playlist');
    }

    if (nextHls != null) {
      await _probe(
        source.withUrl(nextHls.toString()),
        depth + 1,
        client: client,
        isCancelled: isCancelled,
      );
    }
  }

  /// 从 m3u8 文本取第一个非注释 URL，解析为绝对地址（相对则相对清单地址）。
  Uri? _firstHlsUri(String manifest, Uri base) {
    for (final raw in const LineSplitter().convert(manifest)) {
      final line = raw.trim();
      if (line.isEmpty || line.startsWith('#')) continue;
      return base.resolve(line);
    }
    return null;
  }

  /// 测试单个频道：逐个源探测（最多前 3 个），任一可播即判定成功。
  Future<ChannelTestResult> testChannel(
    Channel channel, {
    HttpClient? sharedClient,
    bool Function()? isCancelled,
  }) async {
    if (channel.source.isEmpty) {
      return ChannelTestResult(status: TestStatus.failed, errorMessage: '无视频源');
    }

    bool sawTimeout = false;
    Object? lastError;

    for (final src in channel.source.take(3)) {
      if (isCancelled?.call() ?? false) {
        throw const _TestCancelledException();
      }
      try {
        final latency = await testLatency(
          src.link,
          attributes: src.attributes,
          sharedClient: sharedClient,
          isCancelled: isCancelled,
        );
        return ChannelTestResult(latency: latency, status: TestStatus.success);
      } on _TestCancelledException {
        rethrow;
      } on TimeoutException {
        sawTimeout = true;
      } catch (e) {
        lastError = e;
      }
    }

    if (sawTimeout && lastError == null) {
      return ChannelTestResult(status: TestStatus.timeout, errorMessage: '超时');
    }
    String errorMsg = '流错误';
    if (lastError != null && lastError.toString().contains('HTTP')) {
      errorMsg = lastError.toString().replaceAll('Exception: ', '');
    }
    return ChannelTestResult(status: TestStatus.failed, errorMessage: errorMsg);
  }

  /// 取消当前正在进行的批量测试
  void cancelTest() {
    _batchGeneration++;
  }

  /// 批量测试频道（滑动工作池并发控制 + 连接池复用 + 安全取消）
  Future<Map<String, ChannelTestResult>> testChannelsBatch(
    List<Channel> channels, {
    void Function(
      int current,
      int total,
      String channelId,
      ChannelTestResult result,
    )?
    onProgress,
  }) async {
    if (channels.isEmpty) return const {};
    final generation = ++_batchGeneration;
    bool isCancelled() => generation != _batchGeneration;

    final results = <String, ChannelTestResult>{};
    final total = channels.length;
    int nextIndex = 0;
    int completed = 0;

    final sourceProxy = await UpdateProxy.forSource();
    if (isCancelled()) return results;

    final client = _createClient(sourceProxy);
    final workerCount = math.min(_concurrentLimit, channels.length);

    Future<void> runWorker() async {
      while (!isCancelled()) {
        final idx = nextIndex++;
        if (idx >= total) break;
        final channel = channels[idx];
        try {
          final result = await testChannel(
            channel,
            sharedClient: client,
            isCancelled: isCancelled,
          );
          if (isCancelled()) break;
          completed++;
          results[channel.id] = result;
          onProgress?.call(completed, total, channel.id, result);
        } on _TestCancelledException {
          break;
        }
      }
    }

    try {
      await Future.wait(List.generate(workerCount, (_) => runWorker()));
    } finally {
      client.close(force: true);
    }

    return results;
  }
}

class _TestCancelledException implements Exception {
  const _TestCancelledException();
}
