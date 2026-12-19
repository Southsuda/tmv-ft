import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/services/subtitles/subtitle_service.dart';

void main() {
  test(
    'SubtitleService fetches real subtitles from OpenSubtitles for movie',
    () async {
      final service = SubtitleService();
      final subs = await service.fetchSubtitles(
        imdbId: 'tt0111161', // The Shawshank Redemption
        type: 'movie',
      );

      print('Subtitles fetched: ${subs.length}');
      if (subs.isNotEmpty) {
        final first = subs.first;
        print(
          'First subtitle: ${first.language} (${first.lang}) -> ${first.url}',
        );
      }

      expect(subs, isNotEmpty);
      expect(subs.any((s) => s.lang == 'eng' || s.lang == 'en'), isTrue);
    },
  );

  test('SubtitleService fetches subtitles for TV series episode', () async {
    final service = SubtitleService();
    final subs = await service.fetchSubtitles(
      imdbId: 'tt0903747', // Breaking Bad
      type: 'tv',
      season: 1,
      episode: 1,
    );

    print('TV Subtitles fetched: ${subs.length}');
    expect(subs, isNotEmpty);
  });

  test('SubtitleItem normalizes languages correctly', () {
    expect(SubtitleItem.normalizeLang('eng'), 'English');
    expect(SubtitleItem.normalizeLang('spa'), 'Spanish');
    expect(SubtitleItem.normalizeLang('fre'), 'French');
    expect(SubtitleItem.normalizeLang('ara'), 'Arabic');
    expect(SubtitleItem.normalizeLang('ger'), 'German');
  });

  test('SubtitleItem keeps backup copies of one language distinct', () {
    expect(SubtitleItem.normalizeLang('English_2'), 'English (2)');
    expect(SubtitleItem.normalizeLang('English (3)'), 'English (3)');
    expect(SubtitleItem.normalizeLang('English__2_'), 'English (2)');
    expect(SubtitleItem.normalizeLang('en.2'), 'English (2)');
    expect(SubtitleItem.normalizeLang('English 4'), 'English (4)');
  });

  test('computes the OpenSubtitles movie hash', () async {
    final dir = await Directory.systemTemp.createTemp('tmv_sub_hash_');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/sample.bin');
    final bytes = Uint8List(200000);
    for (var i = 0; i < bytes.length; i++) {
      bytes[i] = (i * 37) % 256;
    }
    await file.writeAsBytes(bytes);

    expect(await SubtitleService.movieHash(file), '9f6020dfa0620d40');
  });
}
