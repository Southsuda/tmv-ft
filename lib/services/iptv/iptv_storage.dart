/// Persistence for verified portals, playlists, favourites and settings.
///
/// `SharedPreferences` rather than Drift, deliberately. The volume does not
/// justify a schema change: a user keeps tens of portals and a handful of
/// playlists, and the one large dataset (the Cloud Vault CSV) is never
/// persisted at all — see `cloud_vault.dart` for why.
///
/// Favourites and per-channel results are stored separately from the portal list
/// so that "re-verify my portals" (which rewrites the list from scratch) cannot
/// take a user's favourites with it.
library;

import 'dart:convert';
import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../models/iptv/iptv_models.dart';
import '../../models/iptv/m3u_models.dart';
import 'iptv_scraper.dart';

class IptvStore {
  IptvStore(this._prefs);

  final SharedPreferences _prefs;

  static const _kPortals = 'iptv.verified_portals.v1';
  static const _kFavouritePortals = 'iptv.favourite_portals.v1';
  static const _kSeenPastes = 'iptv.seen_pastes.v1';
  static const _kPlaylists = 'iptv.m3u_playlists.v1';
  static const _kChannelResults = 'iptv.channel_results.v1';
  static const _kChannelFavourites = 'iptv.channel_favourites.v1';
  static const _kAliveSnapshots = 'iptv.alive_snapshots.v1';
  static const _kSource = 'iptv.catalog_source';

  /// Seen-paste keys are capped so storage stays bounded.
  static const int _maxSeenPastes = 5000;

  static Future<IptvStore> create() async =>
      IptvStore(await SharedPreferences.getInstance());

  static List<T> _decodeList<T>(String? raw, T Function(Map<String, dynamic>) f) {
    if (raw == null) return <T>[];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return <T>[];
      return decoded
          .whereType<Map<String, dynamic>>()
          .map(f)
          .toList();
    } catch (_) {
      // Corrupt blob: start clean rather than crash on launch.
      return <T>[];
    }
  }

  // ── portals ───────────────────────────────────────────────────────────────

  List<VerifiedPortal> loadPortals() =>
      _decodeList(_prefs.getString(_kPortals), VerifiedPortal.fromJson);

  Future<void> savePortals(List<VerifiedPortal> portals) =>
      _prefs.setString(_kPortals,
          jsonEncode(portals.map((p) => p.toJson()).toList()));

  Set<String> loadFavouritePortals() =>
      (_prefs.getStringList(_kFavouritePortals) ?? const []).toSet();

  Future<void> saveFavouritePortals(Set<String> keys) =>
      _prefs.setStringList(_kFavouritePortals, keys.toList());

  // ── seen pastes ───────────────────────────────────────────────────────────

  Set<String> loadSeenPastes() =>
      (_prefs.getStringList(_kSeenPastes) ?? const []).toSet();

  Future<void> saveSeenPastes(Set<String> keys) {
    // Oldest out first when trimming, so the cap evicts the least recent.
    final list = keys.toList();
    final trimmed =
        list.length > _maxSeenPastes ? list.sublist(list.length - _maxSeenPastes) : list;
    return _prefs.setStringList(_kSeenPastes, trimmed);
  }

  // ── M3U playlists ─────────────────────────────────────────────────────────

  List<M3uPlaylist> loadPlaylists() =>
      _decodeList(_prefs.getString(_kPlaylists), M3uPlaylist.fromJson);

  Future<void> savePlaylists(List<M3uPlaylist> playlists) => _prefs.setString(
      _kPlaylists, jsonEncode(playlists.map((p) => p.toJson()).toList()));

  /// Collision-resistant enough for a local list and sortable by creation.
  static String newPlaylistId() {
    final ts = DateTime.now().millisecondsSinceEpoch;
    final rand = Random.secure().nextInt(1 << 32).toRadixString(16);
    return '${ts.toRadixString(16)}_$rand';
  }

  // ── per-channel results (the named-channel scanner's output) ──────────────

  List<Map<String, dynamic>> loadChannelResults(String channelId) =>
      _decodeList(_perChannel(_kChannelResults, channelId),
          (m) => m);

  Future<void> saveChannelResults(
          String channelId, List<Map<String, dynamic>> hits) =>
      _prefs.setString(_perChannel(_kChannelResults, channelId),
          jsonEncode(hits));

  Set<String> loadChannelFavourites(String channelId) =>
      (_perChannelList(_kChannelFavourites, channelId)).toSet();

  Future<void> saveChannelFavourites(String channelId, Set<String> urls) =>
      _prefs.setStringList(_perChannel(_kChannelFavourites, channelId), urls.toList());

  String _perChannel(String prefix, String channelId) => '$prefix.$channelId';

  List<String> _perChannelList(String prefix, String channelId) =>
      _prefs.getStringList(_perChannel(prefix, channelId)) ?? const [];

  // ── live-stream health snapshots ──────────────────────────────────────────

  Map<String, dynamic>? loadAliveSnapshot(String portalKey) {
    final all = _prefs.getString(_kAliveSnapshots);
    if (all == null) return null;
    try {
      final decoded = jsonDecode(all);
      if (decoded is! Map<String, dynamic>) return null;
      final entry = decoded[portalKey];
      return entry is Map<String, dynamic> ? entry : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> saveAliveSnapshot(
      String portalKey, Map<String, dynamic> snapshot) async {
    final all = _prefs.getString(_kAliveSnapshots);
    Map<String, dynamic> decoded;
    try {
      final existing = all == null ? null : jsonDecode(all);
      decoded = existing is Map<String, dynamic> ? existing : {};
    } catch (_) {
      decoded = {};
    }
    decoded[portalKey] = snapshot;
    await _prefs.setString(_kAliveSnapshots, jsonEncode(decoded));
  }

  // ── harvester source preference ───────────────────────────────────────────

  IptvCatalogSource loadCatalogSource() {
    final name = _prefs.getString(_kSource);
    return IptvCatalogSource.values.firstWhere(
      (s) => s.name == name,
      orElse: () => IptvCatalogSource.cloudVault,
    );
  }

  Future<void> saveCatalogSource(IptvCatalogSource source) =>
      _prefs.setString(_kSource, source.name);
}

final iptvStoreProvider = Provider<IptvStore>(
  (ref) => throw UnimplementedError('iptvStoreProvider must be overridden'),
);