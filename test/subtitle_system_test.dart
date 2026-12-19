/// Embed-parity subtitle system: catalogue fetch (embed `/api/subs` first,
/// local OpenSubtitles fallback), language normalisation, auto-pick rules,
/// persisted preferences, picker grouping, and the dialog/overlay styling.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:archive/archive.dart';
import 'package:tmovies_flutter/core/media/subtitle_file_cache.dart';
import 'package:tmovies_flutter/features/player/widgets/player_audio_subtitles_dialog.dart';
import 'package:tmovies_flutter/features/player/widgets/tv_subtitle_overlay.dart';
import 'package:tmovies_flutter/services/subtitles/subtitle_service.dart';

class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter(this.handler);

  final ResponseBody Function(RequestOptions options, int call) handler;
  int requests = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final call = requests++;
    return handler(options, call);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody _jsonBody(Object body, {int status = 200}) =>
    ResponseBody.fromString(
      jsonEncode(body),
      status,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );

Dio _dioWith(_FakeAdapter adapter) {
  final dio = Dio(BaseOptions(validateStatus: (_) => true));
  dio.httpClientAdapter = adapter;
  return dio;
}

SubtitleItem _item(
  String id, {
  String lang = 'en',
  String language = 'English',
  String? release,
  String provider = '',
}) => SubtitleItem(
  id: id,
  lang: lang,
  language: language,
  url: 'https://subs.example/$id.srt',
  release: release,
  provider: provider,
);

void main() {
  group('normalizeLang (embed coverage)', () {
    test('ISO-639-2/T and regional codes map to display names', () {
      expect(SubtitleItem.normalizeLang('fra'), 'French');
      expect(SubtitleItem.normalizeLang('deu'), 'German');
      expect(SubtitleItem.normalizeLang('zho'), 'Chinese');
      expect(SubtitleItem.normalizeLang('ell'), 'Greek');
      expect(SubtitleItem.normalizeLang('tam'), 'Tamil');
      expect(SubtitleItem.normalizeLang('ben'), 'Bengali');
      expect(SubtitleItem.normalizeLang('urd'), 'Urdu');
      expect(SubtitleItem.normalizeLang('kn'), 'Kannada');
    });

    test('hyphenated variants survive separator normalisation', () {
      expect(SubtitleItem.normalizeLang('zh-hans'), 'Chinese (Simplified)');
      expect(SubtitleItem.normalizeLang('zh-hant'), 'Chinese (Traditional)');
      expect(SubtitleItem.normalizeLang('pt-br'), 'Portuguese (BR)');
    });

    test('catalogue spellings alias to the canonical name', () {
      expect(
        SubtitleItem.normalizeLang('Brazilian Portuguese'),
        'Portuguese (BR)',
      );
      expect(SubtitleItem.normalizeLang('Bosnian'), 'Bosnian');
      expect(SubtitleItem.normalizeLang('Farsi/Persian'), 'Persian');
    });

    test('empty input is Unknown, numbered copies keep their index', () {
      expect(SubtitleItem.normalizeLang(''), 'Unknown');
      expect(SubtitleItem.normalizeLang('English (3)'), 'English (3)');
      expect(SubtitleItem.normalizeLang('en'), 'English');
    });
  });

  group('pickAutoSubtitle (embed auto-pick rule)', () {
    final tracks = [
      _item('a'),
      _item('b', lang: 'es', language: 'Spanish'),
      _item('c', lang: 'hi', language: 'Hindi'),
    ];

    test('saved language wins over the preferred setting', () {
      expect(
        pickAutoSubtitle(
          tracks,
          savedLang: 'Spanish',
          preferredLang: 'English',
        )?.id,
        'b',
      );
    });

    test('nothing saved falls back to the preferred language', () {
      expect(pickAutoSubtitle(tracks, preferredLang: 'Hindi')?.id, 'c');
      expect(pickAutoSubtitle(tracks, preferredLang: 'English')?.id, 'a');
    });

    test("saved '' (explicitly off) never auto-picks", () {
      expect(
        pickAutoSubtitle(tracks, savedLang: '', preferredLang: 'English'),
        isNull,
      );
    });

    test('missing preferred language picks nothing (no silent English)', () {
      expect(pickAutoSubtitle(tracks, preferredLang: 'French'), isNull);
    });

    test('empty track list picks nothing', () {
      expect(pickAutoSubtitle(const [], preferredLang: 'English'), isNull);
    });
  });

  group('SubtitlePreferences', () {
    test('defaults match the embed defaults', () {
      final prefs = SubtitlePreferences();
      expect(prefs.lang, isNull);
      expect(prefs.size, 1);
      expect(prefs.bg, isTrue);
      expect(prefs.delayMs, 0);
    });

    test('size cycles S -> M -> L -> S', () {
      final prefs = SubtitlePreferences(size: 0.8);
      expect(prefs.nextSize(), 1.0);
      prefs.size = 1.0;
      expect(prefs.nextSize(), 1.25);
      prefs.size = 1.25;
      expect(prefs.nextSize(), 0.8);
    });

    test('delay shifts clamp to ±10s', () {
      final prefs = SubtitlePreferences(delayMs: 9900);
      prefs.shiftDelay(250);
      expect(prefs.delayMs, 10000);
      prefs.shiftDelay(-30000);
      expect(prefs.delayMs, -10000);
    });

    test("the '' (off) state round-trips distinctly from unset", () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      SharedPreferences.setMockInitialValues({});
      final prefs = SubtitlePreferences(
        lang: '',
        size: 1.25,
        bg: false,
        delayMs: -500,
      );
      await prefs.save();
      final loaded = await SubtitlePreferences.load();
      expect(loaded.lang, '');
      expect(loaded.size, 1.25);
      expect(loaded.bg, isFalse);
      expect(loaded.delayMs, -500);
    });
  });

  group('groupSubtitlesForPicker', () {
    test('English first, then alphabetical; embedded rows excluded', () {
      final groups = groupSubtitlesForPicker([
        _item('es1', lang: 'es', language: 'Spanish'),
        _item('en1'),
        _item('hi1', lang: 'hi', language: 'Hindi'),
        _item('embedded:1', language: 'English [CC]'),
      ]);
      expect(groups.map((g) => g.language).toList(), [
        'English',
        'Hindi',
        'Spanish',
      ]);
    });

    test('repeated release labels are numbered', () {
      final groups = groupSubtitlesForPicker([
        _item('a', release: 'Movie.2024.WEB'),
        _item('b', release: 'Movie.2024.WEB'),
        _item('c', release: 'Movie.2024.WEB'),
      ]);
      expect(groups.single.names, [
        'Movie.2024.WEB',
        'Movie.2024.WEB (2)',
        'Movie.2024.WEB (3)',
      ]);
    });

    test('name falls back to provider when there is no release', () {
      final groups = groupSubtitlesForPicker([_item('a', provider: 'Wyzie')]);
      expect(groups.single.names, ['Wyzie']);
    });
  });

  group('fetchSubtitles via the embed catalogue', () {
    test('embed tracks are absolutized and keep provider/release', () async {
      final adapter = _FakeAdapter((options, _) {
        expect(options.path, contains('/api/subs'));
        expect(options.queryParameters['imdb'], 'ttEmbedParse1');
        expect(options.queryParameters['tmdb'], '4242');
        return _jsonBody({
          'pending': false,
          'tracks': [
            {
              'id': 'yify:movie-1',
              'lang': 'en',
              'language': 'English',
              'release': 'Movie 2024 BluRay',
              'file': 'movie.srt',
              'provider': 'YIFY',
              'url': '/api/subs/abc123.vtt',
            },
            {
              'id': 'osz:9',
              'lang': 'es',
              'language': 'Spanish',
              'release': '',
              'file': 'movie.es.srt',
              'provider': 'OpenSubtitles',
              'url': 'https://dl.example.com/movie.es.srt',
            },
          ],
        });
      });
      final service = SubtitleService(
        dio: _dioWith(adapter),
        embedBase: 'https://embed.example',
      );
      final tracks = await service.fetchSubtitles(
        imdbId: 'ttEmbedParse1',
        tmdbId: '4242',
        type: 'movie',
      );
      expect(tracks.map((t) => t.id).toList(), ['yify:movie-1', 'osz:9']);
      expect(tracks[0].url, 'https://embed.example/api/subs/abc123.vtt');
      expect(tracks[0].provider, 'YIFY');
      expect(tracks[0].release, 'Movie 2024 BluRay');
      expect(tracks[1].release, 'movie.es.srt'); // file fallback
      expect(tracks[1].language, 'Spanish');
    });

    test(
      'pending lists re-ask and report the fuller merge via onUpdate',
      () async {
        var embedCalls = 0;
        final adapter = _FakeAdapter((options, _) {
          embedCalls++;
          final merged = embedCalls > 1;
          return _jsonBody({
            'pending': !merged,
            'tracks': [
              {
                'id': 'osz:1',
                'lang': 'en',
                'language': 'English',
                'release': 'Fast row',
                'file': '',
                'provider': 'OpenSubtitles',
                'url': '/api/subs/fast.vtt',
              },
              if (merged)
                {
                  'id': 'subdl:2',
                  'lang': 'en',
                  'language': 'English',
                  'release': 'Slow row',
                  'file': '',
                  'provider': 'SubDL',
                  'url': '/api/subs/slow.vtt',
                },
            ],
          });
        });
        final service = SubtitleService(
          dio: _dioWith(adapter),
          embedBase: 'https://embed.example',
        )..embedRefreshDelay = const Duration(milliseconds: 10);
        final updates = <List<SubtitleItem>>[];
        final first = await service.fetchSubtitles(
          imdbId: 'ttEmbedPending1',
          tmdbId: '777',
          type: 'tv',
          season: 2,
          episode: 3,
          onUpdate: updates.add,
        );
        expect(first.map((t) => t.id).toList(), ['osz:1']);
        // Let the refresh timer fire (two re-asks at most).
        await Future<void>.delayed(const Duration(milliseconds: 80));
        expect(updates, hasLength(1));
        expect(updates.single.map((t) => t.id).toList(), ['osz:1', 'subdl:2']);
      },
    );

    test(
      'empty embed falls back to the local OpenSubtitles catalogues',
      () async {
        final adapter = _FakeAdapter((options, _) {
          if (options.path.contains('/api/subs')) {
            return _jsonBody({'tracks': [], 'pending': false});
          }
          if (options.path.contains('opensubtitles-v3')) {
            return _jsonBody({
              'subtitles': [
                {
                  'id': 'v3:1',
                  'lang': 'en',
                  'url': 'https://dl.example.com/local.srt',
                },
              ],
            });
          }
          // Legacy REST search: no rows.
          return ResponseBody.fromString('[]', 500);
        });
        final service = SubtitleService(
          dio: _dioWith(adapter),
          embedBase: 'https://embed.example',
        );
        final tracks = await service.fetchSubtitles(
          imdbId: 'ttLocalFallback1',
          tmdbId: '99',
          type: 'movie',
        );
        expect(tracks.map((t) => t.id).toList(), ['v3:1']);
        expect(tracks.single.source, 'OpenSubtitles');
      },
    );
  });

  group('PlayerAudioSubtitlesDialog (embed-style rows & controls)', () {
    testWidgets(
      'group headers, provider notes, size cycle and bg toggle apply',
      (tester) async {
        AudioSubtitlesSelection? selection;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => ElevatedButton(
                  onPressed: () async {
                    selection = await PlayerAudioSubtitlesDialog.show(
                      context,
                      audioOptions: const [
                        TrackOption(id: 'en', label: 'English [Original]'),
                      ],
                      initialAudioId: 'en',
                      subtitleOptions: const [
                        TrackOption(
                          id: 't1',
                          label: 'Movie 2024 BluRay',
                          note: 'YIFY',
                          section: 'English',
                        ),
                        TrackOption(
                          id: 't2',
                          label: 'Movie 2024 WEB',
                          note: 'OpenSubtitles',
                          section: 'Spanish',
                        ),
                      ],
                      initialSubtitleId: null,
                      showSubtitleSync: true,
                      onPause: () {},
                      onResume: () {},
                    );
                  },
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Open'));
        await tester.pumpAndSettle();

        expect(find.text('English'), findsOneWidget); // group header
        expect(find.text('Spanish'), findsOneWidget); // group header
        expect(find.text('YIFY'), findsOneWidget); // provider note
        expect(find.text('Aa M'), findsOneWidget);
        expect(find.text('BG on'), findsOneWidget);

        await tester.tap(find.text('Aa M'));
        await tester.pump();
        expect(find.text('Aa L'), findsOneWidget);

        await tester.tap(find.text('BG on'));
        await tester.pump();
        expect(find.text('BG off'), findsOneWidget);

        await tester.tap(find.text('Movie 2024 BluRay'));
        await tester.pump();
        await tester.tap(find.text('Apply'));
        await tester.pumpAndSettle();

        expect(selection?.subtitleId, 't1');
        expect(selection?.subtitleScale, 1.25);
        expect(selection?.subtitleBg, isFalse);
      },
    );

    testWidgets('empty list shows the looking-for-subtitles status', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () => PlayerAudioSubtitlesDialog.show(
                  context,
                  audioOptions: const [],
                  initialAudioId: 'en',
                  subtitleOptions: const [],
                  initialSubtitleId: null,
                  onPause: () {},
                  onResume: () {},
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      // No status listenable -> the empty status row still renders its text.
      expect(find.textContaining('No subtitles found'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
    });
  });

  group('inflateSubtitleBytes', () {
    test('plain text passes through untouched', () {
      final raw = Uint8List.fromList(
        utf8.encode('1\n00:00:01,000 --> 00:00:02,000\nHi\n'),
      );
      expect(inflateSubtitleBytes(raw), raw);
    });

    test('gzip payload inflates', () {
      final gz = Uint8List.fromList(
        gzip.encode(utf8.encode('1\n00:00:01,000 --> 00:00:02,000\nHi\n')),
      );
      expect(utf8.decode(inflateSubtitleBytes(gz)), contains('Hi'));
    });

    test('zip payload picks the .srt entry over other files', () {
      final archive = Archive()
        ..addFile(ArchiveFile('readme.txt', 4, utf8.encode('junk')))
        ..addFile(
          ArchiveFile(
            'movie.en.srt',
            44,
            utf8.encode('1\n00:00:01,000 --> 00:00:02,000\nZipped\n'),
          ),
        );
      final zip = Uint8List.fromList(ZipEncoder().encode(archive));
      expect(utf8.decode(inflateSubtitleBytes(zip)), contains('Zipped'));
    });
  });

  group('TvSubtitleOverlay styling', () {
    testWidgets(
      'font size scales clamp(15, 2.1vw, 26) * scale; bg off removes box',
      (tester) async {
        final notifier = ValueNotifier<String>('Hello');
        addTearDown(notifier.dispose);
        await tester.pumpWidget(
          MaterialApp(
            home: Stack(
              children: [
                TvSubtitleOverlay(
                  textListenable: notifier,
                  scale: 1.25,
                  background: false,
                ),
              ],
            ),
          ),
        );
        await tester.pump();
        final text = tester.widget<Text>(find.text('Hello'));
        // Default test surface is 800 logical px wide: 800*0.021=16.8, *1.25=21.
        expect(text.style?.fontSize, closeTo(21.0, 0.01));
        final container = tester.widget<Container>(
          find.ancestor(
            of: find.text('Hello'),
            matching: find.byType(Container),
          ),
        );
        final decoration = container.decoration as BoxDecoration;
        expect(decoration.color, Colors.transparent);
      },
    );
  });
}
