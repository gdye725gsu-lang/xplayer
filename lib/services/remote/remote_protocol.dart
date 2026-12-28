// Minimal remote input protocol contracts and message types.

enum RemoteMessageType { hello, text, key, ack, error }

class RemoteMessage {
  final RemoteMessageType type;
  final Map<String, dynamic> payload;

  RemoteMessage(this.type, this.payload);

  Map<String, dynamic> toJson() => {
        'type': type.name,
        'payload': payload,
      };

  static RemoteMessage fromJson(Map<String, dynamic> json) {
    final typeStr = json['type']?.toString() ?? 'error';
    final type = RemoteMessageType.values.firstWhere(
      (e) => e.name == typeStr,
      orElse: () => RemoteMessageType.error,
    );
    final rawPayload = json['payload'];
    final payload = rawPayload is Map
        ? Map<String, dynamic>.from(rawPayload)
        : <String, dynamic>{};
    return RemoteMessage(type, payload);
  }
}

class RemoteDeviceInfo {
  final String id; // uuid
  final String name; // friendly name
  final String host;
  final int port;

  RemoteDeviceInfo({
    required this.id,
    required this.name,
    required this.host,
    required this.port,
  });

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is RemoteDeviceInfo && other.id == id);

  @override
  int get hashCode => id.hashCode;
}
