/// Tests for the ad-shield verdicts — the rule that decides whether the embed's
/// main frame may navigate somewhere, and the one that must never break
/// playback (sub-frames are allowed unconditionally, handled in the player).
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/core/ad_shield.dart';

void main() {
  group('mainFrameVerdict — allowed', () {
    test('the embed we asked for', () {
      expect(
        AdShield.mainFrameVerdict('https://vidfast.pro/movie/27205?server=Alpha',
            sourceHost: 'vidfast.pro', pageHost: null),
        ShieldVerdict.allow,
      );
    });

    test('the mirror the source redirects to', () {
      expect(
        AdShield.mainFrameVerdict('https://vidfast.vc/movie/27205',
            sourceHost: 'vidfast.pro', pageHost: 'vidfast.pro'),
        ShieldVerdict.allow,
      );
    });

    test('staying on the page we are already on', () {
      expect(
        AdShield.mainFrameVerdict('https://vidfast.vc/tv/1399/2/9',
            sourceHost: 'vidfast.pro', pageHost: 'vidfast.vc'),
        ShieldVerdict.allow,
      );
    });

    test('a subdomain of the current page', () {
      expect(
        AdShield.mainFrameVerdict('https://player.vidfast.vc/x',
            sourceHost: 'vidfast.pro', pageHost: 'vidfast.vc'),
        ShieldVerdict.allow,
      );
    });

    test('vidcore family', () {
      expect(
        AdShield.mainFrameVerdict('https://vidcore.io/movie/27205',
            sourceHost: 'vidcore.net', pageHost: 'vidcore.net'),
        ShieldVerdict.allow,
      );
    });

    test('non-network schemes', () {
      for (final u in ['about:blank', 'data:text/html,<p>x', 'blob:https://x/1']) {
        expect(AdShield.mainFrameVerdict(u, sourceHost: 'vidfast.pro'),
            ShieldVerdict.allow,
            reason: u);
      }
    });
  });

  group('mainFrameVerdict — blocked', () {
    test('the ad pages observed on the device', () {
      expect(
        AdShield.mainFrameVerdict(
            'https://auroracode.lol/ad/29bd17e5ebaabbd9fdcd097766b407?country=ID',
            sourceHost: 'vidfast.pro', pageHost: 'vidfast.vc'),
        ShieldVerdict.block,
      );
      expect(
        AdShield.mainFrameVerdict(
            'https://hx.ragiscafila.rest/cx/MWz_TRDSYA0dfZ0pKXhv0l84wVqt8Lj6',
            sourceHost: 'vidfast.pro', pageHost: 'vidfast.vc'),
        ShieldVerdict.block,
      );
    });

    test('an unrelated player host', () {
      expect(
        AdShield.mainFrameVerdict('https://vidsuper.net/movie/1',
            sourceHost: 'vidfast.pro', pageHost: 'vidfast.vc'),
        ShieldVerdict.block,
      );
    });

    test('a lookalike domain is not treated as the same site', () {
      // "vidfast.pro.evil.com" must not pass the suffix check.
      expect(
        AdShield.mainFrameVerdict('https://vidfast.pro.evil.com/x',
            sourceHost: 'vidfast.pro', pageHost: 'vidfast.vc'),
        ShieldVerdict.block,
      );
    });
  });
}
