import 'dart:async';
import 'dart:io';

import 'package:xplayer/shared/build_flags.dart';

/// Specific playback failure categories surfaced to the user with actionable
/// prompts, Refresh, and Detailed Information controls.
enum PlaybackFailureKind {
  permissionDenied,
  sourceExpired,
  unsupportedMethod,
  rateLimited,
  originServerError,
  timeoutOrReset,
  general,
}

class PlaybackFailureDiagnosis {
  final PlaybackFailureKind kind;
  final int? httpStatus;
  final String? statusBadge;
  final String rawError;

  const PlaybackFailureDiagnosis({
    required this.kind,
    this.httpStatus,
    this.statusBadge,
    required this.rawError,
  });

  /// Returns true when the server explicitly rejected the client request with
  /// an HTTP status where repeating identical requests across 4 decoder fallbacks
  /// cannot succeed and may worsen rate-limiting (e.g. 401, 403, 405, 410, 429).
  bool get isDefinitiveHttpRejection =>
      httpStatus == 401 ||
      httpStatus == 403 ||
      httpStatus == 405 ||
      httpStatus == 410 ||
      httpStatus == 429;
}

class PlaybackHttpProbeOutcome {
  final int? httpStatus;
  final String? errorDetail;

  const PlaybackHttpProbeOutcome({this.httpStatus, this.errorDetail});
}

class PlaybackErrorClassifier {
  const PlaybackErrorClassifier._();

  static final RegExp _httpCodePattern = RegExp(
    r'(?:HTTP(?:\s+error)?|Server returned|response code:?|status(?:\s+code)?:?)\s*(\d{3})\b',
    caseSensitive: false,
  );

  static final RegExp _bareStatusPattern = RegExp(
    r'\b(401|403|404|405|408|410|429|451|500|501|502|503|504|520|521|522|523|524)\b',
  );

  static final RegExp _expiryUrlOrMsgPattern = RegExp(
    r'(expir(?:e|ed|es|y)|token|sig=|sign=|signature|auth_key|wssecret|txtime|validuntil|timestamp|stale|gone|manifest\s+missing|stream\s+not\s+found|file\s+not\s+found|410\s+gone)',
    caseSensitive: false,
  );

  static int? extractHttpStatus(String? description, [int? explicitStatus]) {
    if (explicitStatus != null &&
        explicitStatus >= 100 &&
        explicitStatus <= 599) {
      return explicitStatus;
    }
    if (description == null || description.isEmpty) return null;
    final m1 = _httpCodePattern.firstMatch(description);
    if (m1 != null) {
      return int.tryParse(m1.group(1)!);
    }
    // Check for HTTP status codes inside ExoPlayer / libmpv / AVPlayer messages.
    if (description.toLowerCase().contains('http') ||
        description.toLowerCase().contains('response') ||
        description.toLowerCase().contains('status') ||
        description.toLowerCase().contains('server')) {
      final m2 = _bareStatusPattern.firstMatch(description);
      if (m2 != null) {
        return int.tryParse(m2.group(1)!);
      }
    }
    return null;
  }

  static PlaybackFailureDiagnosis classify({
    String? errorDescription,
    int? httpStatus,
    String? url,
  }) {
    final raw = (errorDescription ?? '').trim();
    final lower = raw.toLowerCase();
    final cleanUrl = (url ?? '').trim();
    final status = extractHttpStatus(raw, httpStatus);
    final hasExpiryHint =
        _expiryUrlOrMsgPattern.hasMatch(raw) ||
        _expiryUrlOrMsgPattern.hasMatch(cleanUrl);

    // 1. Excessive request frequency / rate limiting (HTTP 429).
    if (status == 429 ||
        lower.contains('too many requests') ||
        lower.contains('rate limit') ||
        lower.contains('rate-limit') ||
        lower.contains('throttl') ||
        lower.contains('excessive request') ||
        lower.contains('quota exceeded')) {
      return PlaybackFailureDiagnosis(
        kind: PlaybackFailureKind.rateLimited,
        httpStatus: status ?? 429,
        statusBadge: 'HTTP ${status ?? 429}',
        rawError: raw,
      );
    }

    // 2. Unsupported request method / protocol (HTTP 405 / 501).
    if (status == 405 ||
        status == 501 ||
        lower.contains('method not allowed') ||
        lower.contains('unsupported request method') ||
        lower.contains('unsupported method') ||
        lower.contains('not implemented') ||
        lower.contains('protocol not found') ||
        lower.contains('unsupported protocol')) {
      return PlaybackFailureDiagnosis(
        kind: PlaybackFailureKind.unsupportedMethod,
        httpStatus: status,
        statusBadge: status != null ? 'HTTP $status' : 'METHOD',
        rawError: raw,
      );
    }

    // 3. Origin server errors (HTTP 500/502/503/504/52x).
    if ((status != null && status >= 500 && status <= 599) ||
        lower.contains('internal server error') ||
        lower.contains('bad gateway') ||
        lower.contains('service unavailable') ||
        lower.contains('gateway timeout') ||
        lower.contains('origin server') ||
        lower.contains('server returned 5')) {
      return PlaybackFailureDiagnosis(
        kind: PlaybackFailureKind.originServerError,
        httpStatus: status,
        statusBadge: status != null ? 'HTTP $status' : 'HTTP 5XX',
        rawError: raw,
      );
    }

    // 4. Expired source (HTTP 410 / 404, or 401/403 with signed token/expiry markers).
    if (status == 410 ||
        status == 404 ||
        ((status == 401 || status == 403) && hasExpiryHint) ||
        lower.contains('410 gone') ||
        lower.contains('source expired') ||
        lower.contains('link expired') ||
        lower.contains('token expired') ||
        lower.contains('file not found') ||
        lower.contains('stream not found')) {
      return PlaybackFailureDiagnosis(
        kind: PlaybackFailureKind.sourceExpired,
        httpStatus: status,
        statusBadge: status != null ? 'HTTP $status' : 'EXPIRED',
        rawError: raw,
      );
    }

    // 5. Denied permissions (HTTP 401 / 403 / 451 / security / cleartext / geo-block).
    if (status == 401 ||
        status == 403 ||
        status == 451 ||
        lower.contains('permission denied') ||
        lower.contains('access denied') ||
        lower.contains('forbidden') ||
        lower.contains('unauthorized') ||
        lower.contains('not authorized') ||
        lower.contains('cleartext') ||
        lower.contains('securityexception') ||
        lower.contains('geo-block') ||
        lower.contains('geoblock')) {
      return PlaybackFailureDiagnosis(
        kind: PlaybackFailureKind.permissionDenied,
        httpStatus: status,
        statusBadge: status != null ? 'HTTP $status' : 'DENIED',
        rawError: raw,
      );
    }

    // 6. Link timeouts or connection resets.
    if (status == 408 ||
        lower.contains('timeout') ||
        lower.contains('timed out') ||
        lower.contains('time out') ||
        lower.contains('connection reset') ||
        lower.contains('econnreset') ||
        lower.contains('reset by peer') ||
        lower.contains('connection refused') ||
        lower.contains('econnrefused') ||
        lower.contains('broken pipe') ||
        lower.contains('epipe') ||
        lower.contains('connection closed') ||
        lower.contains('prematurely closed') ||
        lower.contains('unexpected end of stream') ||
        lower.contains('socketexception') ||
        lower.contains('network is unreachable') ||
        lower.contains('no route to host') ||
        lower.contains('unknownhost') ||
        lower.contains('unable to resolve host') ||
        lower.contains('handshake') ||
        lower.contains('error_code_io_network_connection')) {
      final isReset =
          lower.contains('reset') ||
          lower.contains('refused') ||
          lower.contains('broken pipe') ||
          lower.contains('closed');
      return PlaybackFailureDiagnosis(
        kind: PlaybackFailureKind.timeoutOrReset,
        httpStatus: status,
        statusBadge: status != null
            ? 'HTTP $status'
            : (isReset ? 'RESET' : 'TIMEOUT'),
        rawError: raw,
      );
    }

    return PlaybackFailureDiagnosis(
      kind: PlaybackFailureKind.general,
      httpStatus: status,
      statusBadge: status != null ? 'HTTP $status' : null,
      rawError: raw,
    );
  }

  /// Performs a fast, zero-body diagnostic HTTP check when a native player
  /// fails without reporting a concrete HTTP status code or socket error.
  static Future<PlaybackHttpProbeOutcome> probeHttpFailure({
    required String url,
    Map<String, String> headers = const {},
    Duration timeout = const Duration(milliseconds: 2800),
  }) async {
    final uri = Uri.tryParse(url.trim());
    if (uri == null || (!uri.isScheme('http') && !uri.isScheme('https'))) {
      return const PlaybackHttpProbeOutcome();
    }

    final client = HttpClient()
      ..connectionTimeout = timeout
      ..badCertificateCallback = (_, __, ___) => true;
    try {
      final req = await client.getUrl(uri).timeout(timeout);
      req.followRedirects = true;
      req.maxRedirects = 4;
      final hasUa = headers.keys.any((k) => k.toLowerCase() == 'user-agent');
      if (!hasUa) {
        req.headers.set(HttpHeaders.userAgentHeader, kAppUserAgent);
      }
      headers.forEach((k, v) {
        try {
          req.headers.set(k, v);
        } catch (_) {}
      });
      final resp = await req.close().timeout(timeout);
      final code = resp.statusCode;
      // Detach socket immediately without downloading stream payload.
      try {
        await resp.detachSocket().then((s) => s.destroy());
      } catch (_) {}
      if (code >= 400) {
        return PlaybackHttpProbeOutcome(
          httpStatus: code,
          errorDetail: 'HTTP $code ${resp.reasonPhrase}'.trim(),
        );
      }
      return PlaybackHttpProbeOutcome(httpStatus: code);
    } on TimeoutException {
      return const PlaybackHttpProbeOutcome(
        errorDetail: 'Connection timed out during diagnostic check',
      );
    } on SocketException catch (e) {
      return PlaybackHttpProbeOutcome(
        errorDetail: 'SocketException: ${e.message}',
      );
    } on HandshakeException catch (e) {
      return PlaybackHttpProbeOutcome(
        errorDetail: 'HandshakeException: ${e.message}',
      );
    } on HttpException catch (e) {
      return PlaybackHttpProbeOutcome(
        errorDetail: 'HttpException: ${e.message}',
      );
    } catch (e) {
      return PlaybackHttpProbeOutcome(errorDetail: '$e');
    } finally {
      client.close(force: true);
    }
  }
}
