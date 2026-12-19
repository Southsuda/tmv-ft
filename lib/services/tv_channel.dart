/// The platform half of TV detection, plus the one window flag a TV needs.
///
/// Kotlin side: `MainActivity.kt`, channel `tmovies/tv` — `signals` (UiModeManager
/// + leanback/television features) and `keepScreenOn` (FLAG_KEEP_SCREEN_ON).
///
/// Every call degrades gracefully: a missing plugin (tests, desktop, a build
/// without the channel) resolves to [FormFactor.phone] so the phone behaviour
/// can never be lost by a platform hiccup.
library;

import 'package:flutter/services.dart';

import '../core/config.dart';
import '../core/tv_platform.dart';
import '../core/tv_platform.dart' as tv;
import '../shared/logger.dart';

class TvChannel {
  TvChannel._();

  static const MethodChannel _channel = MethodChannel('tmovies/tv');

  /// Asks Android what it is. Never throws.
  static Future<TvSignals> readSignals() async {
    try {
      final map = await _channel.invokeMapMethod<String, dynamic>('signals');
      if (map == null) return TvSignals.unknown;
      return TvSignals(
        uiModeType: (map['uiModeType'] as num?)?.toInt() ?? 0,
        hasLeanback: map['hasLeanback'] == true,
        hasTelevision: map['hasTelevision'] == true,
      );
    } on MissingPluginException {
      log('tv channel: signals not implemented — assuming phone');
      return TvSignals.unknown;
    } catch (e) {
      log('tv channel: signals failed ($e) — assuming phone');
      return TvSignals.unknown;
    }
  }

  /// Resolves the form factor once and logs the reasoning, so a screenshot run
  /// can prove which layout it got: `form factor: tv`.
  ///
  /// Named `detect…` rather than `resolve…` because the pure
  /// [tv.resolveFormFactor] of the same name would otherwise be shadowed by
  /// this static method inside the class body (a self-call, silently recursive).
  static Future<FormFactor> detectFormFactor() async {
    final signals = await readSignals();
    final factor = tv.resolveFormFactor(
      override: AppConfig.tvUiOverride,
      uiModeType: signals.uiModeType,
      hasLeanback: signals.hasLeanback,
      hasTelevision: signals.hasTelevision,
    );
    log('tv signals: $signals override=${AppConfig.tvUiOverride} '
        '-> form factor: ${factor.label}');
    return factor;
  }

  /// The device's ABIs, primary first. Never throws; empty means "unknown".
  static Future<List<String>> readAbis() async {
    try {
      final map = await _channel.invokeMapMethod<String, dynamic>('abi');
      final abis = (map?['abis'] as List?)?.whereType<String>().toList();
      if (abis != null && abis.isNotEmpty) return abis;
      final primary = map?['primary'] as String?;
      return (primary == null || primary.isEmpty) ? const [] : [primary];
    } on MissingPluginException {
      return const [];
    } catch (e) {
      log('tv channel: abi failed: \$e');
      return const [];
    }
  }

  /// Keeps the panel awake during playback. Android TV dims and then starts the
  /// screensaver on its own idle timer, which would blank a paused title.
  static Future<void> keepScreenOn(bool on) async {
    try {
      await _channel.invokeMethod<void>('keepScreenOn', {'on': on});
    } on MissingPluginException {
      // Phone builds keep the flag through the player's own window handling.
    } catch (e) {
      log('tv channel: keepScreenOn($on) failed: $e');
    }
  }
}
