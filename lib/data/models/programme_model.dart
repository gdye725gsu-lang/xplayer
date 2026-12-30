import 'package:xml/xml.dart';
import 'package:xplayer/utils/playlist_util.dart';

class Programme {
  final String channel;
  final DateTime start;
  final DateTime stop;
  final String title;

  Programme({
    required this.channel,
    required this.start,
    required this.stop,
    required this.title,
  });

  factory Programme.fromXmlElement(XmlElement element) {
    final startRaw = element.getAttribute('start');
    final stopRaw = element.getAttribute('stop');
    final start = _parseDateTime(startRaw);
    final stop = (stopRaw == null || stopRaw.trim().isEmpty)
        ? start
        : _parseDateTime(stopRaw);
    return Programme(
      channel: element.getAttribute('channel')?.trim() ?? '',
      start: start,
      stop: stop.isBefore(start) ? start : stop,
      title: element.findElements('title').map((e) => e.innerText).join('\n'),
    );
  }

  /// 安全解析单个 `<programme>` 节点；缺少频道或起始时间时跳过，不中断整份节目单。
  static Programme? tryFromXmlElement(XmlElement element) {
    final channel = element.getAttribute('channel')?.trim() ?? '';
    final startRaw = element.getAttribute('start')?.trim() ?? '';
    if (channel.isEmpty || startRaw.isEmpty) return null;
    final p = Programme.fromXmlElement(element);
    return p.stop.isAfter(p.start) ? p : null;
  }

  static DateTime _parseDateTime(String? dateTimeString) {
    if (dateTimeString == null || dateTimeString.trim().isEmpty) {
      return DateTime.utc(1970, 1, 1);
    }
    return PlaylistUtil.parseCustomDateTime(dateTimeString);
  }

  Map<String, dynamic> toJson() => {
    'c': channel,
    's': start.millisecondsSinceEpoch,
    'e': stop.millisecondsSinceEpoch,
    't': title,
  };

  static Programme? tryFromJson(Map<String, dynamic> json) {
    final channel = (json['c'] as String?)?.trim() ?? '';
    final startMs = (json['s'] as num?)?.toInt();
    final stopMs = (json['e'] as num?)?.toInt();
    if (channel.isEmpty ||
        startMs == null ||
        stopMs == null ||
        stopMs <= startMs) {
      return null;
    }
    return Programme(
      channel: channel,
      start: DateTime.fromMillisecondsSinceEpoch(startMs),
      stop: DateTime.fromMillisecondsSinceEpoch(stopMs),
      title: json['t']?.toString() ?? '',
    );
  }
}
