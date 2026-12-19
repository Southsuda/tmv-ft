import 'package:flutter_cache_manager/flutter_cache_manager.dart';

/// App-wide tuned cache manager for TMDB media (posters, backdrops, logos).
/// Extends retention to 60 days and capacity to 1,500 items so artwork isn't repeatedly re-fetched.
class AppImageCacheManager {
  static const key = 'tmovies_media_cache';

  static final CacheManager instance = CacheManager(
    Config(
      key,
      stalePeriod: const Duration(days: 60),
      maxNrOfCacheObjects: 1500,
      repo: JsonCacheInfoRepository(databaseName: key),
      fileService: HttpFileService(),
    ),
  );
}
