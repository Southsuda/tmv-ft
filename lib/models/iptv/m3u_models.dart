/// M3U playlist models.
///
/// Kept separate from the Xtream models in `iptv_models.dart` because a playlist
/// and a portal are different sources with different lifecycles: a playlist is
/// an opaque URL (or pasted text) the user supplied, a portal is a credential
/// triple the app verified.
library;

class M3uChannel {
  const M3uChannel({
    required this.name,
    required this.url,
    this.group = '',
    this.logo = '',
    this.tvgId = '',
    this.tvgName = '',
  });

  final String name;
  final String url;
  final String group;
  final String logo;

  /// `tvg-id`, used for EPG matching where available.
  final String tvgId;
  final String tvgName;

  bool get isHls => url.toLowerCase().contains('.m3u8');

  Map<String, dynamic> toJson() => {
        'name': name,
        'url': url,
        'group': group,
        'logo': logo,
        'tvgId': tvgId,
        'tvgName': tvgName,
      };

  factory M3uChannel.fromJson(Map<String, dynamic> json) => M3uChannel(
        name: json['name']?.toString() ?? '',
        url: json['url']?.toString() ?? '',
        group: json['group']?.toString() ?? '',
        logo: json['logo']?.toString() ?? '',
        tvgId: json['tvgId']?.toString() ?? '',
        tvgName: json['tvgName']?.toString() ?? '',
      );
}

class M3uPlaylist {
  const M3uPlaylist({
    required this.id,
    required this.name,
    required this.addedAt,
    required this.updatedAt,
    required this.channels,
    this.sourceUrl,
  });

  final String id;
  final String name;

  /// Null when the user pasted the playlist text instead of giving a URL.
  final String? sourceUrl;
  final int addedAt;
  final int updatedAt;
  final List<M3uChannel> channels;

  M3uPlaylist copyWith({
    String? name,
    String? sourceUrl,
    int? updatedAt,
    List<M3uChannel>? channels,
  }) =>
      M3uPlaylist(
        id: id,
        name: name ?? this.name,
        sourceUrl: sourceUrl ?? this.sourceUrl,
        addedAt: addedAt,
        updatedAt: updatedAt ?? this.updatedAt,
        channels: channels ?? this.channels,
      );

  factory M3uPlaylist.fromJson(Map<String, dynamic> json) => M3uPlaylist(
        id: json['id']?.toString() ?? '',
        name: json['name']?.toString() ?? 'Playlist',
        sourceUrl: json['sourceUrl']?.toString(),
        addedAt: _asInt(json['addedAt']),
        updatedAt: _asInt(json['updatedAt']),
        channels: (json['channels'] as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(M3uChannel.fromJson)
            .toList(),
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'sourceUrl': sourceUrl,
        'addedAt': addedAt,
        'updatedAt': updatedAt,
        'channels': channels.map((c) => c.toJson()).toList(),
      };
}

int _asInt(Object? v) => switch (v) {
      final num n => n.toInt(),
      final String s => int.tryParse(s.trim()) ?? 0,
      _ => 0,
    };