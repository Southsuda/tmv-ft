/// The named-channel catalogue — this app's replacement for the Android app's
/// 1.2 MB `assets/tv_database.js`.
///
/// That bundle held 10,113 bolaloca.my channel URLs, was referenced by no
/// Kotlin file, and shipped in the APK as dead weight. Shipping a list of
/// channels is the wrong shape anyway: those URLs rot. Instead the app carries a
/// short list of channels worth *finding*, and resolves each by scanning the
/// live streams of portals it has already verified, then probing the candidates
/// to see which actually serve video.
///
/// So this file holds intent ("find me Sky Sports Main Event"), not URLs. The
/// scanning lives in the controller.
library;

import '../../models/iptv/iptv_models.dart';

class HardcodedChannels {
  const HardcodedChannels._();

  /// Deliberately short. Each entry costs a full scan of every verified portal's
  /// live catalogue, so this is a "worth having" list, not a directory.
  ///
  /// `exclude` earns its place on the generic names: "Finals" alone matches a
  /// dozen unrelated channels across every provider.
  static const List<HardcodedChannel> all = [
    HardcodedChannel(
      id: 'sky-sports-main-event',
      name: 'Sky Sports Main Event',
      keywords: ['sky sports main event', 'skysports main event'],
      exclude: ['+1', 'uhd', '4k'],
    ),
    HardcodedChannel(
      id: 'bt-sport-1',
      name: 'BT Sport 1',
      keywords: ['bt sport 1', 'btsport1', 'bt sport 1 hd'],
      exclude: ['+1', 'uhd'],
    ),
    HardcodedChannel(
      id: 'dazn',
      name: 'DAZN',
      keywords: ['dazn'],
      exclude: ['+1'],
    ),
    HardcodedChannel(
      id: 'premier-sports',
      name: 'Premier Sports',
      keywords: ['premier sports', 'premiersports'],
      exclude: ['+1'],
    ),
    HardcodedChannel(
      id: 'tnt-sports-1',
      name: 'TNT Sports 1',
      keywords: ['tnt sports 1', 'tntsports1'],
      exclude: ['+1'],
    ),
    HardcodedChannel(
      id: 'eurosport-1',
      name: 'Eurosport 1',
      keywords: ['eurosport 1', 'eurosport1'],
      exclude: ['+1'],
    ),
    HardcodedChannel(
      id: 'formula-1',
      name: 'Formula 1',
      keywords: ['formula 1', 'formula one', 'f1 tv', 'sky sports f1'],
      exclude: ['radio'],
    ),
    HardcodedChannel(
      id: 'ucl',
      name: 'Champions League',
      keywords: ['champions league', 'uefa champions', 'ucl'],
      exclude: ['radio', 'radio 2'],
    ),
    HardcodedChannel(
      id: 'bbc-one',
      name: 'BBC One',
      keywords: ['bbc one', 'bbc1'],
      exclude: ['+1', 'uhd'],
    ),
    HardcodedChannel(
      id: 'itv-one',
      name: 'ITV1',
      keywords: ['itv1', 'itv 1'],
      exclude: ['+1', 'uhd'],
    ),
  ];

  static List<HardcodedChannel> get categories =>
      List.unmodifiable(all);

  static HardcodedChannel? byId(String id) {
    for (final c in all) {
      if (c.id == id) return c;
    }
    return null;
  }

  /// Scan [streamNames] for anything matching [channel].
  ///
  /// Takes names rather than streams so callers can reuse it for filtering a
  /// cached result set, which is how a contaminated cache self-heals: a channel
  /// that has since been renamed out of the catalogue stops matching, and the
  /// stale hit drops out on the next load.
  static List<String> matchingNames(
      HardcodedChannel channel, Iterable<String> streamNames) {
    final out = <String>[];
    for (final name in streamNames) {
      if (hardcodedChannelMatches(channel, name)) out.add(name);
    }
    return out;
  }
}