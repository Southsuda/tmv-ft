/// The player URL contract — a pure function, ported 1:1 from `PlayerViewModel.kt`.
///
/// The whole app is a client of someone else's query-param API, so this is the
/// highest-value thing to unit-test. `test/player_url_builder_test.dart` holds a
/// golden table taken from the Kotlin behaviour.
library;

import 'play_sources.dart';

class PlayerUrlBuilder {
  /// `startAt` is the resume position in whole seconds (0 = from the beginning).
  /// [serverOverride] lets the player's server picker rebuild the URL without
  /// touching the saved preference (`PlayerViewModel` reads the setting, but the
  /// in-player dropdown has to be able to try a server first).
  static String build({
    required int itemId,
    required String itemType, // 'movie' | 'tv'
    required int season,
    required int episode,
    required PlaybackSettings settings,
    int startAt = 0,
    PlaySource? sourceOverride,
    String? serverOverride,
  }) {
    final source = sourceOverride ?? settings.source;

    // Hard invariant, not defensive noise. A `direct` source resolves to a raw
    // range-served stream URL (`core/debrid/`), never to a page we can point a
    // WebView at. Building a URL for one means the caller skipped the resolve
    // step, and the resulting URL would look plausible while silently playing
    // nothing — so fail loudly instead. `direct_player_screen.dart` is the only
    // legal caller path for those sources.
    if (source.kind != SourceKind.embed) {
      throw StateError(
        'PlayerUrlBuilder.build cannot build a URL for ${source.label}: it is a '
        '${source.kind.name} source. Use DirectPlayerScreen '
        '(features/player/direct_player_screen.dart) instead.',
      );
    }

    final base = switch (source) {
      // `auto` is unreachable: the guard above throws for any non-embed kind.
      // Listed explicitly so adding a kind cannot silently fall into the
      // embed URL shape.
      PlaySource.auto => throw StateError('unreachable: direct source'),
      PlaySource.vidsuper => itemType == 'movie'
          ? '${source.host}/movie/$itemId'
          : '${source.host}/tv/$itemId/$season/$episode',
      PlaySource.vidcore => itemType == 'movie'
          ? '${source.host}/movie/$itemId'
          : '${source.host}/tv/$itemId/$season/$episode',
      PlaySource.vidfast => itemType == 'movie'
          ? '${source.host}/movie/$itemId'
          : '${source.host}/tv/$itemId/$season/$episode',
      // Web sources: same shape, optionally behind a path segment.
      PlaySource.vixsrc ||
      PlaySource.vidzee ||
      PlaySource.vidapi ||
      PlaySource.hexa =>
        itemType == 'movie'
            ? '${source.host}${source.pathPrefix}/movie/$itemId'
            : '${source.host}${source.pathPrefix}/tv/$itemId/$season/$episode',
    };

    if (source == PlaySource.vidsuper) {
      // Vidsuper used a completely different parameter set.
      return '$base?autoplay=${settings.autoplay}'
          '&nextEpisode=${settings.nextButton}'
          '&autoplayNextEpisode=${settings.autoNext}'
          '&episodeSelector=true'
          '&overlay=true'
          '&skip_intro=true'
          '&color=E50914'
          '&progress=$startAt';
    }

    if (source == PlaySource.vixsrc ||
        source == PlaySource.vidzee ||
        source == PlaySource.vidapi ||
        source == PlaySource.hexa) {
      // These players take no query parameters of ours; their own UI owns
      // server selection, autoplay and resume.
      return base;
    }

    final serverName = serverOverride ??
        (source == PlaySource.vidcore
            ? settings.preferredVidcoreServer
            : settings.preferredServer);
    final cleanServer = _encodeServer(serverName);

    var url = '$base?server=$cleanServer'
        '&autoPlay=${settings.autoplay}'
        '&title=${settings.showTitle}'
        '&hideServer=${settings.hideServer}'
        '&fullscreenButton=false'
        '&nextButton=${settings.nextButton}'
        '&autoNext=${settings.autoNext}'
        '&theme=E50914';

    final sub = settings.subCode;
    if (sub.isNotEmpty) url += '&sub=$sub';

    url += '&startAt=$startAt';
    return url;
  }

  /// Kotlin: `URLEncoder.encode(currentServer.substringBefore("(").trim(), "UTF-8")`
  /// Dart's `Uri.encodeQueryComponent` encodes a space as '+', Kotlin's
  /// URLEncoder does the same, so the two agree.
  static String _encodeServer(String server) {
    final stripped = server.split('(').first.trim();
    return Uri.encodeQueryComponent(stripped);
  }
}
