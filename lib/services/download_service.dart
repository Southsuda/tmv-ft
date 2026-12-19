library;

import 'dart:async';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../data/models/download_item.dart';

class DownloadService {
  DownloadService(this._prefs) {
    _load();
  }

  final SharedPreferences _prefs;
  static const String _storageKey = 'tmovies_user_downloads_v1';

  final _controller = StreamController<List<DownloadedItem>>.broadcast();
  List<DownloadedItem> _items = const [];

  Stream<List<DownloadedItem>> get downloadsStream {
    // Emit current state immediately to new listeners
    return Stream<List<DownloadedItem>>.multi((listener) {
      listener.add(_items);
      final sub = _controller.stream.listen(
        listener.add,
        onError: listener.addError,
        onDone: listener.close,
      );
      listener.onCancel = sub.cancel;
    });
  }

  List<DownloadedItem> get currentDownloads => List.unmodifiable(_items);

  static Future<DownloadService> create() async {
    final prefs = await SharedPreferences.getInstance();
    return DownloadService(prefs);
  }

  void _load() {
    final raw = _prefs.getString(_storageKey);
    if (raw == null || raw.isEmpty) {
      _items = const [];
      return;
    }
    try {
      final list = jsonDecode(raw) as List<dynamic>;
      _items = list
          .map((e) {
            final item = DownloadedItem.fromJson(e as Map<String, dynamic>);
            if (item.status == 'downloading' || item.status == 'starting') {
              return item.copyWith(status: 'paused', downloadSpeed: 0, peers: 0);
            }
            return item;
          })
          .toList()
        ..sort((a, b) => b.downloadedAt.compareTo(a.downloadedAt));
    } catch (_) {
      _items = const [];
    }
  }

  Future<void> _save() async {
    final raw = jsonEncode(_items.map((e) => e.toJson()).toList());
    await _prefs.setString(_storageKey, raw);
    _controller.add(_items);
  }

  Future<void> addDownload(DownloadedItem item) async {
    final existingIndex = _items.indexWhere((e) => e.id == item.id);
    final mutable = List<DownloadedItem>.from(_items);
    if (existingIndex >= 0) {
      mutable[existingIndex] = item;
    } else {
      mutable.insert(0, item);
    }
    _items = mutable;
    await _save();
  }

  Future<void> removeDownload(String id) async {
    final mutable = List<DownloadedItem>.from(_items);
    mutable.removeWhere((e) => e.id == id);
    _items = mutable;
    await _save();
  }

  bool isDownloaded(int tmdbId, {int? season, int? episode}) {
    if (season != null && episode != null) {
      return _items.any(
        (e) => e.tmdbId == tmdbId && e.season == season && e.episode == episode,
      );
    }
    return _items.any((e) => e.tmdbId == tmdbId);
  }

  void dispose() {
    _controller.close();
  }
}
