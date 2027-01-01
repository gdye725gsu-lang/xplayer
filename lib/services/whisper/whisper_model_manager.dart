import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:xplayer/services/update/update_proxy.dart';

/// Describes a multilingual GGML model compatible with ggml-org/whisper.cpp.
class WhisperModelSpec {
  final String id;
  final String fileName;
  final int minValidBytes;
  final List<String> downloadUrls;

  const WhisperModelSpec({
    required this.id,
    required this.fileName,
    required this.minValidBytes,
    required this.downloadUrls,
  });
}

class WhisperModelManager {
  static const List<WhisperModelSpec> models = [
    WhisperModelSpec(
      id: 'tiny',
      fileName: 'ggml-tiny.bin',
      minValidBytes: 30 * 1024 * 1024,
      downloadUrls: [
        'https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-tiny.bin',
        'https://hf-mirror.com/ggerganov/whisper.cpp/resolve/main/ggml-tiny.bin',
      ],
    ),
    WhisperModelSpec(
      id: 'base',
      fileName: 'ggml-base.bin',
      minValidBytes: 60 * 1024 * 1024,
      downloadUrls: [
        'https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.bin',
        'https://hf-mirror.com/ggerganov/whisper.cpp/resolve/main/ggml-base.bin',
      ],
    ),
  ];

  final Future<Directory> Function()? directoryResolver;

  WhisperModelManager({this.directoryResolver});

  static WhisperModelSpec specFor(String modelId) {
    for (final m in models) {
      if (m.id == modelId) return m;
    }
    return models.first;
  }

  Future<Directory> modelsDirectory() async {
    final baseDir = directoryResolver != null
        ? await directoryResolver!()
        : await getApplicationSupportDirectory();
    final dir = Directory(p.join(baseDir.path, 'whisper_models'));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<File> modelFile(String modelId) async {
    final spec = specFor(modelId);
    final dir = await modelsDirectory();
    return File(p.join(dir.path, spec.fileName));
  }

  Future<bool> isModelDownloaded(String modelId) async {
    try {
      final spec = specFor(modelId);
      final file = await modelFile(modelId);
      if (!await file.exists()) return false;
      final len = await file.length();
      return len >= spec.minValidBytes;
    } catch (_) {
      return false;
    }
  }

  Future<String> ensureModelDownloaded(
    String modelId, {
    void Function(double progress)? onProgress,
    bool Function()? isCancelled,
  }) async {
    final spec = specFor(modelId);
    final target = await modelFile(modelId);
    if (await target.exists() && await target.length() >= spec.minValidBytes) {
      onProgress?.call(1.0);
      return target.path;
    }

    Object? lastError;
    for (final url in spec.downloadUrls) {
      if (isCancelled?.call() ?? false) {
        throw StateError('Model download cancelled');
      }
      try {
        await _downloadFromUrl(
          url: url,
          target: target,
          minBytes: spec.minValidBytes,
          onProgress: onProgress,
          isCancelled: isCancelled,
        );
        return target.path;
      } catch (e) {
        lastError = e;
      }
    }
    throw HttpException('Failed to download ${spec.fileName}: $lastError');
  }

  Future<void> _downloadFromUrl({
    required String url,
    required File target,
    required int minBytes,
    void Function(double progress)? onProgress,
    bool Function()? isCancelled,
  }) async {
    final client = HttpClient();
    client.connectionTimeout = const Duration(seconds: 20);
    client.badCertificateCallback = (_, __, ___) => true;
    final proxy = await UpdateProxy.forSource();
    if (proxy != null && proxy.isNotEmpty) {
      client.findProxy = (_) => 'PROXY $proxy';
    }

    final partFile = File('${target.path}.part');
    IOSink? sink;
    try {
      final req = await client.getUrl(Uri.parse(url));
      req.headers.set(HttpHeaders.userAgentHeader, 'XPlayer/2.8.3');
      final resp = await req.close();
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        throw HttpException('HTTP ${resp.statusCode} for $url');
      }

      if (await partFile.exists()) {
        await partFile.delete();
      }
      sink = partFile.openWrite();
      final total = resp.contentLength;
      var received = 0;
      await for (final chunk in resp) {
        if (isCancelled?.call() ?? false) {
          throw StateError('Model download cancelled');
        }
        sink.add(chunk);
        received += chunk.length;
        if (total > 0 && onProgress != null) {
          onProgress((received / total).clamp(0.0, 0.99));
        }
      }
      await sink.flush();
      await sink.close();
      sink = null;

      if (received < minBytes) {
        throw HttpException(
          'Incomplete GGML model ($received bytes < $minBytes)',
        );
      }
      if (await target.exists()) {
        await target.delete();
      }
      await partFile.rename(target.path);
      onProgress?.call(1.0);
    } catch (_) {
      try {
        await sink?.close();
      } catch (_) {}
      try {
        if (await partFile.exists()) await partFile.delete();
      } catch (_) {}
      rethrow;
    } finally {
      client.close(force: true);
    }
  }
}
