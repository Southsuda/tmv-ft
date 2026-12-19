/// Pure rules extracted from `MovieRepository.getContinueWatching` so they can be
/// unit-tested without a database: a finished movie drops out of the row, TV
/// items and duration-less rows are always kept.
library;

bool keepInContinueWatching({
  required String mediaType,
  required int progressMs,
  required int durationMs,
}) {
  if (mediaType == 'movie' && durationMs > 0) {
    final progress = progressMs / durationMs;
    return progress <= 0.95;
  }
  return true;
}

/// Android parity: a resume offer requires more than 30 s of history.
bool shouldOfferResume(int progressMs) => progressMs > 30000;
