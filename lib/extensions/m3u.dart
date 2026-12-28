import 'package:m3u_parser_nullsafe/m3u_parser_nullsafe.dart';

import 'package:xplayer/data/models/channel_model.dart';

String? _nonEmptyAttr(String? value) {
  final trimmed = value?.trim();
  return (trimmed == null || trimmed.isEmpty) ? null : trimmed;
}

extension M3uItemExtension on M3uItem {
  Channel toChannel() {
    final resolvedName = (_nonEmptyAttr(attributes['tvg-name']) ??
            _nonEmptyAttr(title) ??
            link.trim())
        .toUpperCase();
    final resolvedId =
        (_nonEmptyAttr(attributes['tvg-id']) ?? resolvedName).toUpperCase();
    return Channel(
      id: resolvedId,
      name: resolvedName,
      logo: _nonEmptyAttr(attributes['tvg-logo']),
      source: [
        Source(
          attributes: attributes,
          title: title,
          link: link,
          groupTitle: groupTitle,
          duration: duration,
        ),
      ],
    );
  }
}

extension M3uListExtension on M3uList {
  List<Channel> toChannels() {
    return items.map((element) => element.toChannel()).toList();
  }
}
