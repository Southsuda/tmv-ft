import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/core/media/subtitle_parser.dart';

void main() {
  group('parseSubtitles - SRT', () {
    test('parses BOM, CRLF, multiline cues, and strips HTML/ASS tags', () {
      const srt = '\uFEFF1\r\n'
          '00:00:01,000 --> 00:00:03,500\r\n'
          '{\\an8}<i>First line</i>\r\n'
          '<b>Second line</b>\r\n\r\n'
          '2\r\n'
          '00:01:05,250 --> 00:01:08,000\r\n'
          'Plain text cue\r\n';

      final cues = parseSubtitles(srt);
      expect(cues, hasLength(2));
      expect(cues[0].startMs, 1000);
      expect(cues[0].endMs, 3500);
      expect(cues[0].text, 'First line\nSecond line');

      expect(cues[1].startMs, 65250);
      expect(cues[1].endMs, 68000);
      expect(cues[1].text, 'Plain text cue');
    });
  });

  group('parseSubtitles - WebVTT', () {
    test('parses WEBVTT with MM:SS.mmm, HH:MM:SS.mmm, and cue settings', () {
      const vtt = 'WEBVTT\n'
          'Kind: captions\n'
          'Language: en\n\n'
          'NOTE comment block\nignore this\n\n'
          '00:10.500 --> 00:12.750 align:start position:10%\n'
          'Short timestamp\n\n'
          'cue-id\n'
          '01:02:03.100 --> 01:02:05.200 line:90%\n'
          '<c.yellow>Long timestamp</c>\n';

      final cues = parseSubtitles(vtt);
      expect(cues, hasLength(2));
      expect(cues[0].startMs, 10500);
      expect(cues[0].endMs, 12750);
      expect(cues[0].text, 'Short timestamp');

      expect(cues[1].startMs, 3723100);
      expect(cues[1].endMs, 3725200);
      expect(cues[1].text, 'Long timestamp');
    });
  });

  group('activeSubtitleText binary search', () {
    const cues = [
      SubtitleCue(startMs: 1000, endMs: 3000, text: 'Cue 1'),
      SubtitleCue(startMs: 2500, endMs: 4500, text: 'Cue 2 (overlap)'),
      SubtitleCue(startMs: 6000, endMs: 8000, text: 'Cue 3'),
    ];

    test('returns empty before first cue, in gaps, after last cue, or negative', () {
      expect(activeSubtitleText(cues, -100), '');
      expect(activeSubtitleText(cues, 999), '');
      expect(activeSubtitleText(cues, 5000), '');
      expect(activeSubtitleText(cues, 8001), '');
      expect(activeSubtitleText(const [], 2000), '');
    });

    test('handles exact boundaries and middle of single cue', () {
      expect(activeSubtitleText(cues, 1000), 'Cue 1');
      expect(activeSubtitleText(cues, 2000), 'Cue 1');
      expect(activeSubtitleText(cues, 3001), 'Cue 2 (overlap)');
      expect(activeSubtitleText(cues, 6000), 'Cue 3');
      expect(activeSubtitleText(cues, 8000), 'Cue 3');
    });

    test('collects overlapping cues in order', () {
      expect(activeSubtitleText(cues, 2500), 'Cue 1\nCue 2 (overlap)');
      expect(activeSubtitleText(cues, 3000), 'Cue 1\nCue 2 (overlap)');
    });
  });
}
