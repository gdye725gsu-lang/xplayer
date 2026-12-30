final RegExp _playbackUrlRegex = RegExp(r'(?:https?|rtmps?|rtsp)://\S+');
final RegExp _playbackQueryRegex = RegExp(r'''\?[^\s'"\]]+''');
final RegExp _playbackCredentialsRegex = RegExp(
  r'^(?:.*\b)?(?:authorization|cookie|set-cookie):.*$',
  caseSensitive: false,
  multiLine: true,
);

/// Native messages can contain authenticated URLs, relative signed requests and
/// headers. Keep one redaction rule for opt-in device and command-line logs.
String redactPlaybackLog(String message) => message
    .replaceAll(_playbackUrlRegex, '[source URL]')
    .replaceAll(_playbackQueryRegex, '?[query omitted]')
    .replaceAll(_playbackCredentialsRegex, '[credentials omitted]');
