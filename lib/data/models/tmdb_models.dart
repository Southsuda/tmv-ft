/// TMDB models — field-for-field port of `data/remote/TmdbModels.kt`
/// (including the display helpers, which drive real UI decisions such as
/// `resolvedMediaType`, used as the dedupe key and the player route type).
library;

import '../../core/config.dart';

class TmdbListResponse {
  TmdbListResponse({
    required this.page,
    required this.results,
    required this.totalPages,
    required this.totalResults,
  });

  final int page;
  final List<TmdbItem> results;
  final int totalPages;
  final int totalResults;

  factory TmdbListResponse.fromJson(Map<String, dynamic> j) => TmdbListResponse(
    page: j['page'] as int? ?? 1,
    results: (j['results'] as List? ?? [])
        .map((e) => TmdbItem.fromJson(e as Map<String, dynamic>))
        .toList(),
    totalPages: j['total_pages'] as int? ?? 1,
    totalResults: j['total_results'] as int? ?? 0,
  );
}

class TmdbItem {
  TmdbItem({
    required this.id,
    this.title,
    this.name,
    this.overview,
    this.posterPath,
    this.backdropPath,
    this.releaseDate,
    this.firstAirDate,
    this.voteAverage = 0.0,
    this.mediaType,
    this.genreIds = const [],
    this.runtime,
    this.episodeRunTime,
    this.genres,
    this.belongsToCollection,
    this.numberOfSeasons,
    this.seasons,
  });

  final int id;
  final String? title;
  final String? name;
  final String? overview;
  final String? posterPath;
  final String? backdropPath;
  final String? releaseDate;
  final String? firstAirDate;
  final double voteAverage;
  final String? mediaType;
  final List<int> genreIds;
  final int? runtime;
  final List<int>? episodeRunTime;
  final List<Genre>? genres;
  final CollectionInfo? belongsToCollection;
  final int? numberOfSeasons;
  final List<Season>? seasons;

  // ── helpers (identical semantics to the Kotlin) ────────────────────────────
  String get displayTitle => title ?? name ?? 'Unknown';
  String get displayYear => (releaseDate ?? firstAirDate ?? '').length >= 4
      ? (releaseDate ?? firstAirDate ?? '').substring(0, 4)
      : '';
  String get displayRating => voteAverage.toStringAsFixed(1);
  String get resolvedMediaType => mediaType ?? (title != null ? 'movie' : 'tv');

  String get posterUrl => AppConfig.poster(posterPath);
  String get backdropUrl => AppConfig.backdrop(backdropPath);

  String get runtimeDisplay {
    final mins =
        runtime ??
        (episodeRunTime?.isNotEmpty == true ? episodeRunTime!.first : null);
    if (mins == null) return '';
    final h = mins ~/ 60;
    final m = mins % 60;
    return h > 0 ? '${h}h ${m}m' : '${m}m';
  }

  factory TmdbItem.fromJson(Map<String, dynamic> j) => TmdbItem(
    id: j['id'] as int? ?? 0,
    title: j['title'] as String?,
    name: j['name'] as String?,
    overview: j['overview'] as String?,
    posterPath: j['poster_path'] as String?,
    backdropPath: j['backdrop_path'] as String?,
    releaseDate: j['release_date'] as String?,
    firstAirDate: j['first_air_date'] as String?,
    voteAverage: (j['vote_average'] as num?)?.toDouble() ?? 0.0,
    mediaType: j['media_type'] as String?,
    genreIds: (j['genre_ids'] as List?)?.cast<int>() ?? const [],
    runtime: j['runtime'] as int?,
    episodeRunTime: (j['episode_run_time'] as List?)?.cast<int>(),
    genres: (j['genres'] as List?)
        ?.map((e) => Genre.fromJson(e as Map<String, dynamic>))
        .toList(),
    belongsToCollection: j['belongs_to_collection'] == null
        ? null
        : CollectionInfo.fromJson(
            j['belongs_to_collection'] as Map<String, dynamic>,
          ),
    numberOfSeasons: j['number_of_seasons'] as int?,
    seasons: (j['seasons'] as List?)
        ?.map((e) => Season.fromJson(e as Map<String, dynamic>))
        .toList(),
  );
}

class Genre {
  Genre({required this.id, required this.name});
  final int id;
  final String name;
  factory Genre.fromJson(Map<String, dynamic> j) =>
      Genre(id: j['id'] as int? ?? 0, name: j['name'] as String? ?? '');
}

class CollectionInfo {
  CollectionInfo({
    required this.id,
    required this.name,
    this.posterPath,
    this.backdropPath,
  });
  final int id;
  final String name;
  final String? posterPath;
  final String? backdropPath;
  factory CollectionInfo.fromJson(Map<String, dynamic> j) => CollectionInfo(
    id: j['id'] as int? ?? 0,
    name: j['name'] as String? ?? '',
    posterPath: j['poster_path'] as String?,
    backdropPath: j['backdrop_path'] as String?,
  );
}

class Season {
  Season({
    required this.id,
    required this.seasonNumber,
    this.name,
    this.episodeCount = 0,
    this.posterPath,
  });
  final int id;
  final int seasonNumber;
  final String? name;
  final int episodeCount;
  final String? posterPath;
  factory Season.fromJson(Map<String, dynamic> j) => Season(
    id: j['id'] as int? ?? 0,
    seasonNumber: j['season_number'] as int? ?? 0,
    name: j['name'] as String?,
    episodeCount: j['episode_count'] as int? ?? 0,
    posterPath: j['poster_path'] as String?,
  );
}

class CreditsResponse {
  CreditsResponse({required this.cast, required this.crew});
  final List<CastMember> cast;
  final List<CrewMember> crew;
  factory CreditsResponse.fromJson(Map<String, dynamic> j) => CreditsResponse(
    cast: (j['cast'] as List? ?? [])
        .map((e) => CastMember.fromJson(e as Map<String, dynamic>))
        .toList(),
    crew: (j['crew'] as List? ?? [])
        .map((e) => CrewMember.fromJson(e as Map<String, dynamic>))
        .toList(),
  );
}

class CastMember {
  CastMember({
    required this.id,
    required this.name,
    this.character,
    this.profilePath,
  });
  final int id;
  final String name;
  final String? character;
  final String? profilePath;
  String get profileUrl => AppConfig.profile(profilePath);
  factory CastMember.fromJson(Map<String, dynamic> j) {
    String? char = j['character'] as String?;
    if (char == null && j['roles'] is List && (j['roles'] as List).isNotEmpty) {
      char = (j['roles'][0] as Map<String, dynamic>)['character'] as String?;
    }
    return CastMember(
      id: j['id'] as int? ?? 0,
      name: j['name'] as String? ?? '',
      character: char,
      profilePath: j['profile_path'] as String?,
    );
  }
}

class CrewMember {
  CrewMember({
    required this.id,
    required this.name,
    required this.job,
    this.department,
    this.profilePath,
  });
  final int id;
  final String name;
  final String job;
  final String? department;
  final String? profilePath;
  String get profileUrl => AppConfig.profile(profilePath);
  factory CrewMember.fromJson(Map<String, dynamic> j) {
    String jobStr = j['job'] as String? ?? '';
    String? dept = j['department'] as String?;
    if (jobStr.isEmpty && j['jobs'] is List && (j['jobs'] as List).isNotEmpty) {
      final firstJob = j['jobs'][0] as Map<String, dynamic>;
      jobStr = firstJob['job'] as String? ?? '';
    }
    return CrewMember(
      id: j['id'] as int? ?? 0,
      name: j['name'] as String? ?? '',
      job: jobStr,
      department: dept,
      profilePath: j['profile_path'] as String?,
    );
  }
}

class Creator {
  Creator({required this.id, required this.name, this.profilePath});
  final int id;
  final String name;
  final String? profilePath;
  String get profileUrl => AppConfig.profile(profilePath);
  factory Creator.fromJson(Map<String, dynamic> j) => Creator(
    id: j['id'] as int? ?? 0,
    name: j['name'] as String? ?? '',
    profilePath: j['profile_path'] as String?,
  );
}

class CollectionResponse {
  CollectionResponse({
    required this.id,
    required this.name,
    required this.parts,
  });
  final int id;
  final String name;
  final List<TmdbItem> parts;
  factory CollectionResponse.fromJson(Map<String, dynamic> j) =>
      CollectionResponse(
        id: j['id'] as int? ?? 0,
        name: j['name'] as String? ?? '',
        parts: (j['parts'] as List? ?? [])
            .map((e) => TmdbItem.fromJson(e as Map<String, dynamic>))
            .toList(),
      );
}

class SeasonDetails {
  SeasonDetails({
    required this.id,
    required this.seasonNumber,
    required this.episodes,
  });
  final int id;
  final int seasonNumber;
  final List<Episode> episodes;
  factory SeasonDetails.fromJson(Map<String, dynamic> j) => SeasonDetails(
    id: j['id'] as int? ?? 0,
    seasonNumber: j['season_number'] as int? ?? 0,
    episodes: (j['episodes'] as List? ?? [])
        .map((e) => Episode.fromJson(e as Map<String, dynamic>))
        .toList(),
  );
}

class Episode {
  Episode({
    required this.id,
    required this.episodeNumber,
    this.name,
    this.overview,
    this.stillPath,
    this.voteAverage = 0.0,
    this.runtime,
  });
  final int id;
  final int episodeNumber;
  final String? name;
  final String? overview;
  final String? stillPath;
  final double voteAverage;
  final int? runtime;
  String get stillUrl => AppConfig.poster(stillPath);
  factory Episode.fromJson(Map<String, dynamic> j) => Episode(
    id: j['id'] as int? ?? 0,
    episodeNumber: j['episode_number'] as int? ?? 0,
    name: j['name'] as String?,
    overview: j['overview'] as String?,
    stillPath: j['still_path'] as String?,
    voteAverage: (j['vote_average'] as num?)?.toDouble() ?? 0.0,
    runtime: (j['runtime'] as num?)?.toInt(),
  );
}

class ReleaseDate {
  ReleaseDate({this.certification, this.descriptors = const []});
  final String? certification;
  final List<String> descriptors;
  factory ReleaseDate.fromJson(Map<String, dynamic> j) => ReleaseDate(
    certification: j['certification'] as String?,
    descriptors:
        (j['descriptors'] as List?)
            ?.map((e) => e.toString())
            .where((s) => s.isNotEmpty)
            .toList() ??
        const [],
  );
}

class ReleaseDateCountry {
  ReleaseDateCountry({required this.country, required this.releaseDates});
  final String country;
  final List<ReleaseDate> releaseDates;
  factory ReleaseDateCountry.fromJson(Map<String, dynamic> j) =>
      ReleaseDateCountry(
        country: j['iso_3166_1'] as String? ?? '',
        releaseDates: (j['release_dates'] as List? ?? [])
            .map((e) => ReleaseDate.fromJson(e as Map<String, dynamic>))
            .toList(),
      );
}

class ReleaseDatesResponse {
  ReleaseDatesResponse({required this.results});
  final List<ReleaseDateCountry> results;
  factory ReleaseDatesResponse.fromJson(Map<String, dynamic> j) =>
      ReleaseDatesResponse(
        results: (j['results'] as List? ?? [])
            .map((e) => ReleaseDateCountry.fromJson(e as Map<String, dynamic>))
            .toList(),
      );
}

class ContentRatingCountry {
  ContentRatingCountry({
    required this.country,
    this.rating,
    this.descriptors = const [],
  });
  final String country;
  final String? rating;
  final List<String> descriptors;
  factory ContentRatingCountry.fromJson(Map<String, dynamic> j) =>
      ContentRatingCountry(
        country: j['iso_3166_1'] as String? ?? '',
        rating: j['rating'] as String?,
        descriptors:
            (j['descriptors'] as List?)
                ?.map((e) => e.toString())
                .where((s) => s.isNotEmpty)
                .toList() ??
            const [],
      );
}

class ContentRatingsResponse {
  ContentRatingsResponse({required this.results});
  final List<ContentRatingCountry> results;
  factory ContentRatingsResponse.fromJson(Map<String, dynamic> j) =>
      ContentRatingsResponse(
        results: (j['results'] as List? ?? [])
            .map(
              (e) => ContentRatingCountry.fromJson(e as Map<String, dynamic>),
            )
            .toList(),
      );
}

class MovieDetailResponse {
  MovieDetailResponse({
    required this.id,
    this.title,
    this.name,
    this.overview,
    this.posterPath,
    this.backdropPath,
    this.releaseDate,
    this.firstAirDate,
    this.voteAverage = 0.0,
    this.runtime,
    this.episodeRunTime,
    this.genres,
    this.belongsToCollection,
    this.numberOfSeasons,
    this.seasons,
    this.createdBy,
    this.releaseDates,
    this.contentRatings,
    this.keywords,
  });

  final int id;
  final String? title;
  final String? name;
  final String? overview;
  final String? posterPath;
  final String? backdropPath;
  final String? releaseDate;
  final String? firstAirDate;
  final double voteAverage;
  final int? runtime;
  final List<int>? episodeRunTime;
  final List<Genre>? genres;
  final CollectionInfo? belongsToCollection;
  final int? numberOfSeasons;
  final List<Season>? seasons;
  final List<Creator>? createdBy;
  final ReleaseDatesResponse? releaseDates;
  final ContentRatingsResponse? contentRatings;
  final List<String>? keywords;

  String get displayTitle => title ?? name ?? 'Unknown';
  String get displayYear => (releaseDate ?? firstAirDate ?? '').length >= 4
      ? (releaseDate ?? firstAirDate ?? '').substring(0, 4)
      : '';
  String get displayRating => voteAverage.toStringAsFixed(1);
  String get posterUrl => AppConfig.poster(posterPath);
  String get backdropUrl => AppConfig.backdrop(backdropPath);

  String get runtimeDisplay {
    final mins =
        runtime ??
        (episodeRunTime?.isNotEmpty == true ? episodeRunTime!.first : null);
    if (mins == null) return '';
    final h = mins ~/ 60;
    final m = mins % 60;
    return h > 0 ? '${h}h ${m}m' : '${m}m';
  }

  String get certification {
    final rd = releaseDates;
    if (rd != null) {
      final us = rd.results.where((r) => r.country == 'US').toList();
      if (us.isNotEmpty) {
        for (final d in us.first.releaseDates) {
          if (d.certification != null && d.certification!.isNotEmpty) {
            return d.certification!;
          }
        }
      }
      for (final r in rd.results) {
        for (final d in r.releaseDates) {
          if (d.certification != null && d.certification!.isNotEmpty) {
            return d.certification!;
          }
        }
      }
      return 'NR';
    }
    final cr = contentRatings;
    if (cr != null) {
      final us = cr.results.where((r) => r.country == 'US').toList();
      if (us.isNotEmpty &&
          us.first.rating != null &&
          us.first.rating!.isNotEmpty) {
        return us.first.rating!;
      }
      for (final r in cr.results) {
        if (r.rating != null && r.rating!.isNotEmpty) {
          return r.rating!;
        }
      }
      return 'NR';
    }
    return 'NR';
  }

  List<String> get ratingDescriptors {
    final rd = releaseDates;
    if (rd != null) {
      final us = rd.results.where((r) => r.country == 'US').toList();
      if (us.isNotEmpty) {
        for (final d in us.first.releaseDates) {
          if (d.descriptors.isNotEmpty) return d.descriptors;
        }
      }
      for (final r in rd.results) {
        for (final d in r.releaseDates) {
          if (d.descriptors.isNotEmpty) return d.descriptors;
        }
      }
    }
    final cr = contentRatings;
    if (cr != null) {
      final us = cr.results.where((r) => r.country == 'US').toList();
      if (us.isNotEmpty && us.first.descriptors.isNotEmpty) {
        return us.first.descriptors;
      }
      for (final r in cr.results) {
        if (r.descriptors.isNotEmpty) return r.descriptors;
      }
    }
    return const [];
  }

  factory MovieDetailResponse.fromJson(Map<String, dynamic> j) {
    final kwRaw = j['keywords'];
    List<String>? kwList;
    if (kwRaw is Map<String, dynamic>) {
      final list = (kwRaw['keywords'] ?? kwRaw['results']) as List?;
      if (list != null) {
        kwList = list
            .map((e) => (e['name'] ?? '').toString())
            .where((s) => s.isNotEmpty)
            .map(
              (s) => s.length > 1
                  ? s[0].toUpperCase() + s.substring(1)
                  : s.toUpperCase(),
            )
            .take(6)
            .toList();
      }
    }

    return MovieDetailResponse(
      id: j['id'] as int? ?? 0,
      title: j['title'] as String?,
      name: j['name'] as String?,
      overview: j['overview'] as String?,
      posterPath: j['poster_path'] as String?,
      backdropPath: j['backdrop_path'] as String?,
      releaseDate: j['release_date'] as String?,
      firstAirDate: j['first_air_date'] as String?,
      voteAverage: (j['vote_average'] as num?)?.toDouble() ?? 0.0,
      runtime: j['runtime'] as int?,
      episodeRunTime: (j['episode_run_time'] as List?)?.cast<int>(),
      genres: (j['genres'] as List?)
          ?.map((e) => Genre.fromJson(e as Map<String, dynamic>))
          .toList(),
      belongsToCollection: j['belongs_to_collection'] == null
          ? null
          : CollectionInfo.fromJson(
              j['belongs_to_collection'] as Map<String, dynamic>,
            ),
      numberOfSeasons: j['number_of_seasons'] as int?,
      seasons: (j['seasons'] as List?)
          ?.map((e) => Season.fromJson(e as Map<String, dynamic>))
          .toList(),
      createdBy: (j['created_by'] as List?)
          ?.map((e) => Creator.fromJson(e as Map<String, dynamic>))
          .toList(),
      releaseDates: j['release_dates'] == null
          ? null
          : ReleaseDatesResponse.fromJson(
              j['release_dates'] as Map<String, dynamic>,
            ),
      contentRatings: j['content_ratings'] == null
          ? null
          : ContentRatingsResponse.fromJson(
              j['content_ratings'] as Map<String, dynamic>,
            ),
      keywords: kwList,
    );
  }
}

class ExternalIds {
  const ExternalIds({this.imdbId, this.tvdbId});
  static const empty = ExternalIds();

  final String? imdbId;
  final int? tvdbId;

  factory ExternalIds.fromJson(Map<String, dynamic> j) {
    final imdb = j['imdb_id']?.toString();
    final tvdbRaw = j['tvdb_id'];
    final tvdb = tvdbRaw is int
        ? tvdbRaw
        : (tvdbRaw is num ? tvdbRaw.toInt() : int.tryParse('$tvdbRaw'));
    return ExternalIds(
      imdbId: (imdb != null && imdb.isNotEmpty) ? imdb : null,
      tvdbId: (tvdb != null && tvdb > 0) ? tvdb : null,
    );
  }
}
