/// Flutter side of the display refresh-rate and window brightness channel
/// (`tmovies/display`).
///
/// Kotlin side: `MainActivity.kt` — `setHighRefreshRate` pins the window to
/// the display's fastest mode (`preferredDisplayModeId` +
/// `preferredRefreshRate` + `setFrameRateCategory(HIGH)`) when enabled, and
/// releases it when disabled. Everything degrades gracefully: a missing
/// plugin (tests, desktop) resolves to the system's default, so the phone
/// behaviour can never be lost by a platform hiccup.
library;

import 'package:flutter/services.dart';

import '../shared/logger.dart';

class DisplayChannel {
  DisplayChannel._();

  static const MethodChannel _channel = MethodChannel('tmovies/display');

  /// What the display can do right now. Null when the channel is missing.
  static Future<({double? maxRate, double? currentRate})> displayInfo() async {
    try {
      final map = await _channel.invokeMapMethod<String, dynamic>(
        'displayInfo',
      );
      return (
        maxRate: (map?['maxRate'] as num?)?.toDouble(),
        currentRate: (map?['currentRate'] as num?)?.toDouble(),
      );
    } catch (_) {
      return (maxRate: null, currentRate: null);
    }
  }

  /// Ask the window to prefer the fastest display mode (or release it).
  /// Returns the rate the window is now targeting, when the platform says.
  static Future<double?> setHighRefreshRate(bool enabled) async {
    try {
      final map = await _channel.invokeMapMethod<String, dynamic>(
        'setHighRefreshRate',
        {'enabled': enabled},
      );
      final rate = (map?['rate'] as num?)?.toDouble();
      log('display: highRefresh=$enabled applied rate=$rate');
      return rate;
    } on MissingPluginException {
      return null;
    } catch (e) {
      log('display: setHighRefreshRate failed: $e');
      return null;
    }
  }

  static int _videoHolders = 0;

  /// Pins the panel to a 120 Hz mode while native video is on screen.
  ///
  /// 24p on a 60 Hz panel uses 3:2 pulldown (33/50 ms frame holds), which reads
  /// as judder during slow pans; 120 Hz gives an exact 5:5 cadence. Reference
  /// counted so a player handoff does not release the mode under the new player.
  static Future<void> holdVideoRefresh() async {
    _videoHolders++;
    if (_videoHolders > 1) return;
    try {
      await _channel.invokeMethod<void>('setVideoRefreshRate');
      log('display: video refresh pinned (120Hz target)');
    } on MissingPluginException {
      // Tests / desktop: no channel.
    } catch (e) {
      log('display: setVideoRefreshRate failed: $e');
    }
  }

  /// Releases the 120 Hz video pin and restores the user's UI preference.
  static Future<void> releaseVideoRefresh({required bool highRefreshUi}) async {
    if (_videoHolders > 0) _videoHolders--;
    if (_videoHolders > 0) return;
    try {
      if (highRefreshUi) {
        await setHighRefreshRate(true);
      } else {
        await _channel.invokeMethod<void>('restoreVideoRefreshRate');
        log('display: video refresh released');
      }
    } on MissingPluginException {
      // Tests / desktop: no channel.
    } catch (e) {
      log('display: restoreVideoRefreshRate failed: $e');
    }
  }

  /// Switches the activity window between HDR and default color modes.
  /// Required for a direct MediaCodec surface: without it the compositor can
  /// treat PQ/2020 buffers as SDR and the picture looks washed out.
  static Future<void> setHdrColorMode(bool enabled) async {
    try {
      await _channel.invokeMethod<void>('setHdrColorMode', {
        'enabled': enabled,
      });
      log('display: hdrColorMode=$enabled');
    } on MissingPluginException {
      // Tests / desktop: no channel.
    } catch (e) {
      log('display: setHdrColorMode failed: $e');
    }
  }

  /// Reads the current window brightness (0.0 .. 1.0). Defaults to 0.5 on
  /// desktop/tests or if the channel is unavailable.
  static Future<double> getBrightness() async {
    try {
      final val = await _channel.invokeMethod<num>('getBrightness');
      return (val?.toDouble() ?? 0.5).clamp(0.01, 1.0);
    } catch (_) {
      return 0.5;
    }
  }

  /// Sets the window brightness (0.01 .. 1.0).
  static Future<void> setBrightness(double brightness) async {
    try {
      await _channel.invokeMethod<void>('setBrightness', {
        'brightness': brightness.clamp(0.01, 1.0),
      });
    } catch (_) {}
  }
}
