class Playlist {
  final int? id;
  final String name;
  final String url;
  final String? epgUrl;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  Playlist({
    this.id,
    required this.name,
    required this.url,
    this.epgUrl,
    this.createdAt,
    this.updatedAt,
  });

  // 从 Map 转换为对象
  factory Playlist.fromMap(Map<String, dynamic> map) {
    return Playlist(
      id: (map['id'] as num?)?.toInt(),
      name: map['name']?.toString() ?? '',
      url: map['url']?.toString() ?? '',
      epgUrl: map['epgUrl']?.toString(),
      createdAt: map['created_at'] != null
          ? DateTime.tryParse(map['created_at'].toString())
          : null,
      updatedAt: map['updated_at'] != null
          ? DateTime.tryParse(map['updated_at'].toString())
          : null,
    );
  }

  // 创建 copyWith 方法
  Playlist copyWith({
    int? id,
    String? name,
    String? url,
    String? epgUrl,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) {
    return Playlist(
      id: id ?? this.id,
      name: name ?? this.name,
      url: url ?? this.url,
      epgUrl: epgUrl ?? this.epgUrl,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }
}
