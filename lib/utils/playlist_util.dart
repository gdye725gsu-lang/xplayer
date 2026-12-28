import 'package:intl/intl.dart';
import 'package:xplayer/data/models/programme_model.dart';

class PlaylistUtil {
  static final RegExp _xmltvDateRegex = RegExp(
    r'^(\d{4})(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})\s*([+-]\d{4}|Z)?\s*$',
  );

  static final List<DateFormat> _fallbackFormats = [
    DateFormat('yyyyMMddHHmmss'),
    DateFormat('yyyy-MM-dd HH:mm:ss'),
    DateFormat('yyyy/MM/dd HH:mm:ss'),
    DateFormat("yyyy-MM-dd'T'HH:mm:ss.SSSZ"),
    DateFormat("yyyy-MM-dd'T'HH:mm:ssZ"),
    DateFormat("yyyy-MM-dd'T'HH:mm:ss"),
  ];

  /// 在已按 `start` 升序排列的单频道节目列表中二分查找当前与下一节目（O(log M)）。
  static (
    int currentIndex,
    Programme? currentProgramme,
    Programme? nextProgramme,
  ) findCurrentAndNextFromSorted(
    List<Programme> sortedChannelProgrammes, [
    DateTime? now,
  ]) {
    if (sortedChannelProgrammes.isEmpty) return (-1, null, null);
    final currentTime = now ?? DateTime.now();

    // 找到第一个 start > currentTime 的位置 upper
    var lo = 0;
    var hi = sortedChannelProgrammes.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (sortedChannelProgrammes[mid].start.isAfter(currentTime)) {
        hi = mid;
      } else {
        lo = mid + 1;
      }
    }

    int currentIndex = -1;
    Programme? currentProgramme;
    // start <= currentTime 的最后一个节目最可能是当前节目；兼容重叠节目向前检查最多几项
    for (int i = lo - 1; i >= 0 && i >= lo - 4; i--) {
      final candidate = sortedChannelProgrammes[i];
      if (!currentTime.isBefore(candidate.start) &&
          currentTime.isBefore(candidate.stop)) {
        currentIndex = i;
        currentProgramme = candidate;
        break;
      }
    }
    final nextProgramme =
        lo < sortedChannelProgrammes.length ? sortedChannelProgrammes[lo] : null;
    return (currentIndex, currentProgramme, nextProgramme);
  }

  // 查找当前时间点的节目和下一个节目
  static (
    int currentIndex,
    Programme? currentProgramme,
    Programme? nextProgramme,
  ) findCurrentAndNextProgramme(
    List<Programme> programmes,
    String? channel, [
    DateTime? now,
  ]) {
    if (channel == null || channel.isEmpty) return (-1, null, null);

    final target = channel.toLowerCase();
    final channelProgrammes = programmes
        .where((programme) => programme.channel.toLowerCase() == target)
        .toList()
      ..sort((a, b) => a.start.compareTo(b.start));

    return findCurrentAndNextFromSorted(channelProgrammes, now);
  }

  static DateTime parseCustomDateTime(String dateString) {
    final trimmed = dateString.trim();
    if (trimmed.isEmpty) return DateTime.utc(1970, 1, 1);

    final match = _xmltvDateRegex.firstMatch(trimmed);
    if (match != null) {
      final year = int.parse(match.group(1)!);
      final month = int.parse(match.group(2)!);
      final day = int.parse(match.group(3)!);
      final hour = int.parse(match.group(4)!);
      final minute = int.parse(match.group(5)!);
      final second = int.parse(match.group(6)!);
      final tz = match.group(7);

      if (tz == null || tz.isEmpty) {
        // 无时区后缀时按本地时间解析，避免 toLocal() 产生时区二次偏移
        return DateTime(year, month, day, hour, minute, second);
      }
      if (tz == 'Z') {
        return DateTime.utc(year, month, day, hour, minute, second);
      }
      final sign = tz.codeUnitAt(0) == 0x2B /* '+' */ ? 1 : -1;
      final hours = int.parse(tz.substring(1, 3));
      final minutes = int.parse(tz.substring(3, 5));
      final offsetMinutes = sign * (hours * 60 + minutes);
      return DateTime.utc(year, month, day, hour, minute, second)
          .subtract(Duration(minutes: offsetMinutes));
    }

    final iso = DateTime.tryParse(trimmed);
    if (iso != null) return iso;

    for (final format in _fallbackFormats) {
      try {
        return format.parseLoose(trimmed);
      } catch (_) {}
    }

    return DateTime.utc(1970, 1, 1);
  }
}
