import 'package:flutter/physics.dart';
import 'package:flutter/widgets.dart';

/// Scroll-driven collapse for the glass bottom bar.
///
/// Ported from HushGram's `GlassScrollHide` + `GlassTabBar.shrink`:
///
/// * a vertical drag must travel [distance] (24 dp) before it flips, and as far
///   back before it flips again, so a jittery finger cannot make the bar
///   flicker;
/// * the flip itself is a spring (stiffness 350, damping 30), settling in about
///   300 ms;
/// * anything that changes context — a tab tap, a route push, reaching the top
///   of a list — restores the pill at once.
///
/// The value is `0` expanded, `1` collapsed to the active tab's circle.
class BarCollapseController {
  BarCollapseController({
    required TickerProvider vsync,
    this.distance = 24.0,
  }) : _anim = AnimationController(vsync: vsync, duration: _duration);

  static const Duration _duration = Duration(milliseconds: 300);
  static const SpringDescription _spring =
      SpringDescription(mass: 1, stiffness: 350, damping: 30);

  final AnimationController _anim;
  final double distance;

  /// How far the current drag has travelled toward the opposite state.
  double _travel = 0;

  Animation<double> get value => _anim;
  double get expanded => _anim.value;
  bool get isCollapsed => _anim.value > 0.5;

  /// Feed a vertical finger movement in logical pixels: negative is a swipe up
  /// (the list scrolls down, so the bar collapses), positive is a swipe down.
  void nudge(double fingerDy) {
    if (fingerDy == 0) return;
    if ((fingerDy < 0 && _anim.value >= 1) ||
        (fingerDy > 0 && _anim.value <= 0)) {
      _travel = 0;
      return;
    }
    _travel += fingerDy;
    if (_travel <= -distance) {
      _travel = -distance;
      _settle(1);
    } else if (_travel >= distance) {
      _travel = distance;
      _settle(0);
    }
  }

  void _settle(double target) {
    _travel = 0;
    _anim.animateWith(
      SpringSimulation(_spring, _anim.value, target, _anim.velocity),
    );
  }

  /// Restore the pill now — used on a tab change, a route push and when a list
  /// that hid it is back at its top.
  void expandNow() {
    _travel = 0;
    if (_anim.value == 0) return;
    _anim.animateTo(
      0,
      duration: _duration,
      curve: Curves.easeOutCubic,
    );
  }

  void dispose() => _anim.dispose();
}
