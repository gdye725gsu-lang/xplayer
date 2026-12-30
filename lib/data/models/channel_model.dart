import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

final Converter<List<int>, Object?> _utf8JsonDecoder = utf8.decoder.fuse(
  json.decoder,
);

class Source {
  final String title;
  final String link;
  final String groupTitle;
  final Map<String, String> attributes;
  final int duration;

  Source({
    required this.title,
    required this.link,
    required this.groupTitle,
    required this.attributes,
    required this.duration,
  });

  factory Source.fromJson(Map<String, dynamic> json) {
    return Source(
      title: json['title']?.toString() ?? '',
      link: json['link']?.toString() ?? '',
      groupTitle: json['groupTitle']?.toString() ?? '',
      attributes: _parseAttributes(json['attributes']),
      duration: int.tryParse('${json['duration']}') ?? -1,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'title': title,
      'link': link,
      'groupTitle': groupTitle,
      'attributes': attributes,
      'duration': duration,
    };
  }
}

class Channel {
  final String id;
  final String name;
  final String? logo;
  final List<Source> source;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  Channel({
    required this.id,
    required this.name,
    this.logo,
    required this.source,
    this.createdAt,
    this.updatedAt,
  });

  factory Channel.fromJson(Map<String, dynamic> json) {
    List<Source> sources = [];
    final rawSource = json['source'];
    if (rawSource is List) {
      sources = rawSource
          .whereType<Map>()
          .map((item) => Source.fromJson(Map<String, dynamic>.from(item)))
          .toList();
    }

    return Channel(
      id: json['id']?.toString() ?? '',
      name: json['name']?.toString() ?? '',
      logo: json['logo']?.toString(),
      source: sources,
      createdAt: json['created_at'] != null
          ? DateTime.tryParse(json['created_at'].toString())
          : null,
      updatedAt: json['updated_at'] != null
          ? DateTime.tryParse(json['updated_at'].toString())
          : null,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'name': name,
      'logo': logo,
      'source': source.map((s) => s.toJson()).toList(),
      'created_at': createdAt?.toIso8601String(),
      'updated_at': updatedAt?.toIso8601String(),
    };
  }
}

// 辅助函数来解析属性字符串为 Map<String, String>
Map<String, String> _parseAttributes(Object? attributesString) {
  if (attributesString is Map) {
    return attributesString.map((key, value) => MapEntry('$key', '$value'));
  }
  final attributesMap = <String, String>{};
  if (attributesString is String && attributesString.isNotEmpty) {
    final attributePairs = attributesString.split(', ');
    for (final pair in attributePairs) {
      final separator = pair.indexOf(': ');
      if (separator > 0) {
        attributesMap[pair.substring(0, separator)] = pair.substring(
          separator + 2,
        );
      }
    }
  }
  return attributesMap;
}

List<Channel> _channelsFromDecoded(Object? decoded) {
  final List<dynamic> channelsJson;
  if (decoded is List) {
    channelsJson = decoded;
  } else if (decoded is Map<String, dynamic>) {
    channelsJson = (decoded['items'] ?? decoded['channels'] ?? []) as List;
  } else {
    return [];
  }
  return channelsJson
      .whereType<Map>()
      .map((item) => Channel.fromJson(Map<String, dynamic>.from(item)))
      .toList();
}

List<Channel> parseChannels(String jsonString) {
  if (jsonString.trim().isEmpty) return [];
  try {
    return _channelsFromDecoded(json.decode(jsonString));
  } catch (_) {
    return [];
  }
}

List<Channel> _readAndParseChannelsFileSync(String filePath) {
  try {
    final file = File(filePath);
    if (!file.existsSync()) return [];
    final bytes = file.readAsBytesSync();
    if (bytes.isEmpty) return [];
    return _channelsFromDecoded(_utf8JsonDecoder.convert(bytes));
  } catch (_) {
    return [];
  }
}

/// 直接在后台 Isolate 读取并解析频道缓存文件，避免在主线程分配与拷贝数 MB 的大字符串。
Future<List<Channel>?> parseChannelsFileAsync(String filePath) async {
  final file = File(filePath);
  if (!await file.exists()) return null;
  final stat = await file.stat();
  if (stat.size <= 0) return const [];
  if (stat.size < 16384) {
    return _readAndParseChannelsFileSync(filePath);
  }
  return Isolate.run(() => _readAndParseChannelsFileSync(filePath));
}

/// 大播放列表 JSON 反序列化放到后台 Isolate，避免阻塞主线程造成掉帧。
Future<List<Channel>> parseChannelsAsync(String jsonString) async {
  if (jsonString.trim().isEmpty) return [];
  if (jsonString.length < 32768) {
    return parseChannels(jsonString);
  }
  return Isolate.run(() => parseChannels(jsonString));
}
