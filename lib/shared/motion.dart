/// Shared motion tokens, route transitions, and micro-interaction widgets for
/// both Android TV and mobile.
///
/// Every primitive checks [AppMotion.isReduced] (`MediaQuery.disableAnimations`)
/// so the user's "Reduced animations" setting (and system accessibility) zeroes
/// transitions immediately without leaving animations or focus timers running.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

class AppMotion {
  AppMotion._();

  static const Duration micro = Duration(milliseconds: 110);
  static const Duration fast = Duration(milliseconds: 160);
  static const Duration medium = Duration(milliseconds: 220);
  static const Duration page = Duration(milliseconds: 260);

  static const Curve enter = Curves.easeOutCubic;
  static const Curve exit = Curves.easeInCubic;
  static const Curve standard = Curves.fastEaseInToSlowEaseOut;

  static bool isReduced(BuildContext context) =>
      MediaQuery.maybeDisableAnimationsOf(context) ?? false;

  static Duration of(BuildContext context, Duration normal) =>
      isReduced(context) ? Duration.zero : normal;
}

/// Tactile pointer press-down scale for mobile cards, posters, and buttons.
/// Uses a raw [Listener] so child [InkWell] / [GestureDetector] taps are
/// untouched.
class TactileScale extends StatefulWidget {
  const TactileScale({
    super.key,
    required this.child,
    this.pressedScale = 0.96,
  });

  final Widget child;
  final double pressedScale;

  @override
  State<TactileScale> createState() => _TactileScaleState();
}

class _TactileScaleState extends State<TactileScale> {
  bool _pressed = false;

  void _setPressed(bool value) {
    if (_pressed == value) return;
    setState(() => _pressed = value);
  }

  @override
  Widget build(BuildContext context) {
    final reduced = AppMotion.isReduced(context);
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: reduced ? null : (_) => _setPressed(true),
      onPointerUp: (_) => _setPressed(false),
      onPointerCancel: (_) => _setPressed(false),
      child: AnimatedScale(
        scale: _pressed && !reduced ? widget.pressedScale : 1.0,
        duration: AppMotion.of(context, AppMotion.micro),
        curve: AppMotion.enter,
        child: widget.child,
      ),
    );
  }
}

/// One-shot fade + gentle upward glide when a section enters the tree.
/// Automatically skips animation when reduced motion is enabled.
class MotionEntrance extends StatefulWidget {
  const MotionEntrance({
    super.key,
    required this.child,
    this.duration = AppMotion.medium,
    this.delay = Duration.zero,
    this.offset = const Offset(0, 0.04),
  });

  final Widget child;
  final Duration duration;
  final Duration delay;
  final Offset offset;

  @override
  State<MotionEntrance> createState() => _MotionEntranceState();
}

class _MotionEntranceState extends State<MotionEntrance>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: widget.duration,
  );
  late final Animation<double> _opacity = CurvedAnimation(
    parent: _controller,
    curve: AppMotion.enter,
  );
  late final Animation<Offset> _slide = Tween<Offset>(
    begin: widget.offset,
    end: Offset.zero,
  ).animate(_opacity);

  bool _started = false;
  Timer? _delayTimer;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    if (AppMotion.isReduced(context)) {
      _controller.value = 1.0;
      return;
    }
    final clampedMs = widget.delay.inMilliseconds.clamp(0, 180);
    if (clampedMs == 0) {
      _controller.forward();
    } else {
      _delayTimer = Timer(Duration(milliseconds: clampedMs), () {
        if (mounted) _controller.forward();
      });
    }
  }

  @override
  void dispose() {
    _delayTimer?.cancel();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (AppMotion.isReduced(context) || _controller.isCompleted) {
      return widget.child;
    }
    return FadeTransition(
      opacity: _opacity,
      child: SlideTransition(
        position: _slide,
        child: widget.child,
      ),
    );
  }
}

/// Smooth fade + directional slide switcher for TV sub-views, Settings panes,
/// and Hero info. Excludes outgoing views from focus and pointer hit testing so
/// D-pad traversal never latches onto a departing widget.
class CrossSlideSwitcher extends StatelessWidget {
  const CrossSlideSwitcher({
    super.key,
    required this.child,
    this.duration = const Duration(milliseconds: 180),
    this.slideOffset = const Offset(0.02, 0),
    this.expand = false,
  });

  final Widget child;
  final Duration duration;
  final Offset slideOffset;
  final bool expand;

  @override
  Widget build(BuildContext context) {
    final effectiveDuration = AppMotion.of(context, duration);
    return AnimatedSwitcher(
      duration: effectiveDuration,
      reverseDuration: effectiveDuration,
      switchInCurve: AppMotion.enter,
      switchOutCurve: AppMotion.exit,
      layoutBuilder: (currentChild, previousChildren) => Stack(
        alignment: Alignment.topLeft,
        fit: expand ? StackFit.expand : StackFit.passthrough,
        children: [
          ...previousChildren,
          ?currentChild,
        ],
      ),
      transitionBuilder: (child, animation) {
        if (effectiveDuration == Duration.zero) return child;
        final isOutgoing = animation.status == AnimationStatus.reverse;
        final shifted = SlideTransition(
          position: Tween<Offset>(
            begin: isOutgoing ? -slideOffset : slideOffset,
            end: Offset.zero,
          ).animate(animation),
          child: FadeTransition(
            opacity: animation,
            child: child,
          ),
        );
        if (!isOutgoing) return shifted;
        return ExcludeFocus(
          excluding: true,
          child: IgnorePointer(
            ignoring: true,
            child: shifted,
          ),
        );
      },
      child: child,
    );
  }
}

/// Fast crossfade + subtle vertical drift for ShellRoute tab switches.
CustomTransitionPage<void> tabTransitionPage({
  required LocalKey key,
  required Widget child,
}) {
  return CustomTransitionPage<void>(
    key: key,
    child: child,
    transitionDuration: AppMotion.fast,
    reverseTransitionDuration: AppMotion.fast,
    transitionsBuilder: (context, animation, secondaryAnimation, child) {
      if (AppMotion.isReduced(context)) return child;
      final curved = CurvedAnimation(
        parent: animation,
        curve: AppMotion.enter,
        reverseCurve: AppMotion.exit,
      );
      return FadeTransition(
        opacity: curved,
        child: SlideTransition(
          position: Tween<Offset>(
            begin: const Offset(0, 0.015),
            end: Offset.zero,
          ).animate(curved),
          child: child,
        ),
      );
    },
  );
}

/// Smooth zoom-fade entrance for pushed screens (Details, Settings, Profiles).
CustomTransitionPage<void> cinematicZoomPage({
  required LocalKey key,
  required Widget child,
}) {
  return CustomTransitionPage<void>(
    key: key,
    child: child,
    transitionDuration: const Duration(milliseconds: 240),
    reverseTransitionDuration: const Duration(milliseconds: 200),
    transitionsBuilder: (context, animation, secondaryAnimation, child) {
      if (AppMotion.isReduced(context)) return child;
      final curved = CurvedAnimation(
        parent: animation,
        curve: AppMotion.standard,
        reverseCurve: AppMotion.exit,
      );
      return FadeTransition(
        opacity: curved,
        child: SlideTransition(
          position: Tween<Offset>(
            begin: const Offset(0, 0.02),
            end: Offset.zero,
          ).animate(curved),
          child: ScaleTransition(
            scale: Tween<double>(begin: 0.97, end: 1.0).animate(curved),
            child: child,
          ),
        ),
      );
    },
  );
}

/// Theater-style dark curtain entrance for launching the video player.
CustomTransitionPage<void> playerCurtainPage({
  required LocalKey key,
  required Widget child,
}) {
  return CustomTransitionPage<void>(
    key: key,
    child: child,
    opaque: true,
    transitionDuration: AppMotion.page,
    reverseTransitionDuration: AppMotion.medium,
    transitionsBuilder: (context, animation, secondaryAnimation, child) {
      if (AppMotion.isReduced(context)) return child;
      final curved = CurvedAnimation(
        parent: animation,
        curve: AppMotion.enter,
        reverseCurve: AppMotion.exit,
      );
      return ColoredBox(
        color: Colors.black,
        child: FadeTransition(
          opacity: curved,
          child: ScaleTransition(
            scale: Tween<double>(begin: 1.03, end: 1.0).animate(curved),
            child: child,
          ),
        ),
      );
    },
  );
}
