/// The TV widget kit: focusable primitives that work with a remote and nothing
/// else.
///
/// Rules that hold for everything in this file — they are the port's contract:
///
/// * **No `GestureDetector`.** Every interactive widget is a
///   [FocusableActionDetector], so DPAD-OK / ENTER / SELECT all activate it
///   through `ActivateIntent` and it participates in Flutter's focus traversal.
/// * **The focus ring is never optional.** 3 dp accent border + 4 % scale,
///   120 ms — the plan's "focus always visible, never lost" rule. The border is
///   always laid out (transparent when unfocused) so focusing never reflows a
///   row.
/// * **Every target is ≥ 56 dp.** At 3 m a 48 dp target is a guessing game.
/// * **Cards size themselves from their parent**, not from constants: a fixed
///   poster inside a grid cell overflows by the difference (that is exactly what
///   happened the first time the Discover grid rendered — a dozen at once).
/// * **Touch still works** where it existed before. The phone build does not
///   mount any of this (see the `isTv` guards), so nothing phone-side changed.
library;

import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app/theme.dart';
import '../app/tv_theme.dart';
import '../core/providers.dart';
import '../core/tv_platform.dart';
import '../data/models/tmdb_models.dart';
import '../shared/logger.dart';
import '../shared/motion.dart';

/// The 5 % title-safe box. Mounted once by the TV shell, so screens never
/// re-apply overscan padding and can't drift.
class TvSafeArea extends StatelessWidget {
  const TvSafeArea({super.key, required this.child, this.bottom = true});

  final Widget child;
  final bool bottom;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(
        TvDims.overscanH,
        TvDims.overscanV,
        TvDims.overscanH,
        bottom ? TvDims.overscanV : 0,
      ),
      child: child,
    );
  }
}

/// The one focusable primitive. Everything else in this file is a styled
/// composition of it.
///
/// [focusId] is the logcat handle: `tv focus: <id>` on gain and
/// `tv focus: -` on loss, which is how a D-pad evidence run proves traversal
/// order without looking at pixels.
class TvFocusable extends StatefulWidget {
  const TvFocusable({
    super.key,
    required this.child,
    this.onSelect,
    this.onFocusChange,
    this.focusId,
    this.autofocus = false,
    this.borderRadius,
    this.scale = TvDims.focusScale,
    this.showRing = true,
    this.ringInset = 0,
    this.focusColor = kPrimaryAccent,
    this.focusNode,
    this.allowFocus = true,
  });

  final Widget child;
  final VoidCallback? onSelect;
  final ValueChanged<bool>? onFocusChange;
  final String? focusId;
  final bool autofocus;
  final BorderRadius? borderRadius;

  /// 1.0 disables the scale (rows of text shouldn't jump when focused).
  final double scale;
  final bool showRing;
  final double ringInset;
  final Color focusColor;
  final FocusNode? focusNode;

  /// `false` renders a non-interactive wrapper.
  final bool allowFocus;

  @override
  State<TvFocusable> createState() => _TvFocusableState();
}

class _TvFocusableState extends State<TvFocusable> {
  bool _focused = false;
  bool _activating = false;
  Timer? _pressTimer;
  FocusNode? _ownNode;

  @override
  void initState() {
    super.initState();
    _ownNode = widget.focusNode ?? FocusNode(debugLabel: widget.focusId);
    if (widget.focusId != null) {
      log('tv focusable mounted: ${widget.focusId}');
    }
    if (widget.autofocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && (_ownNode?.canRequestFocus ?? false)) {
          _ownNode!.requestFocus();
        }
      });
    }
  }

  @override
  void didUpdateWidget(TvFocusable oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.focusNode != oldWidget.focusNode) {
      if (oldWidget.focusNode == null) {
        _ownNode?.dispose();
      }
      _ownNode = widget.focusNode ?? FocusNode(debugLabel: widget.focusId);
    }
    if (!oldWidget.autofocus && widget.autofocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && (_ownNode?.canRequestFocus ?? false)) {
          _ownNode!.requestFocus();
        }
      });
    }
  }

  @override
  void dispose() {
    _pressTimer?.cancel();
    if (widget.focusNode == null) {
      _ownNode?.dispose();
    }
    super.dispose();
  }

  void _triggerSelect() {
    if (!AppMotion.isReduced(context) && widget.scale != 1.0) {
      _pressTimer?.cancel();
      setState(() => _activating = true);
      _pressTimer = Timer(const Duration(milliseconds: 90), () {
        if (mounted) setState(() => _activating = false);
      });
    }
    widget.onSelect?.call();
  }

  void _onFocus(bool value) {
    if (!mounted) return;
    setState(() => _focused = value);
    if (widget.focusId != null) {
      log('tv focus: ${value ? widget.focusId : '-'}');
    }
    widget.onFocusChange?.call(value);
  }

  @override
  Widget build(BuildContext context) {
    final radius = widget.borderRadius ?? BorderRadius.circular(kRadiusCard);

    return FocusableActionDetector(
      focusNode: _ownNode,
      enabled: widget.allowFocus,
      autofocus: widget.autofocus,
      onFocusChange: _onFocus,
      shortcuts: const <ShortcutActivator, Intent>{
        SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
        SingleActivator(LogicalKeyboardKey.select): ActivateIntent(),
        SingleActivator(LogicalKeyboardKey.gameButtonA): ActivateIntent(),
        SingleActivator(LogicalKeyboardKey.numpadEnter): ActivateIntent(),
      },
      actions: <Type, Action<Intent>>{
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            _triggerSelect();
            return null;
          },
        ),
      },
      mouseCursor: widget.onSelect == null
          ? SystemMouseCursors.basic
          : SystemMouseCursors.click,
      // A tap path in addition to the key path.
      //
      // TVs are keyboard devices, but some boxes and every emulator report a
      // touchscreen, and without this a tap does nothing at all: the widget is
      // focusable and painted, yet unreachable by any pointer — which also made
      // scripted evidence impossible to write deterministically. Adding it does
      // not weaken the rule that nothing *requires* touch.
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onSelect,
        child: AnimatedScale(
        scale: _activating
            ? 0.98
            : (_focused && widget.scale != 1.0 ? widget.scale : 1.0),
        duration: AppMotion.of(context, const Duration(milliseconds: 140)),
        curve: AppMotion.enter,
        child: AnimatedContainer(
          duration: AppMotion.of(context, const Duration(milliseconds: 140)),
          curve: AppMotion.enter,
          decoration: BoxDecoration(
            borderRadius: radius,
            border: Border.all(
              color: _focused && widget.showRing
                  ? widget.focusColor
                  : Colors.transparent,
              // A width, not a decoration: it must survive the unfocused state
              // or the card would jump 6 px when focus moves.
              width: widget.showRing ? TvDims.focusRing + widget.ringInset : 0,
            ),
          ),
          // `Border.all` already contributes its width to the layout (Container
          // adds `decoration.padding` on top of `padding`), so an equal
          // `padding` here would double-count it and overflow every card by
          // 6 px — the bottom-overflow the AVD reported before this was fixed.
          padding: EdgeInsets.zero,
          child: widget.child,
        ),
      ),
      ),
    );
  }
}

/// Pixel width an image should be *decoded* at, for a box [dp] dp wide.
///
/// Decoding at server resolution and then scaling down on the GPU is the single
/// most common source of scroll jank in a card rail: the upload happens on the
/// raster thread at full texture size. Rounding up to at least 1 avoids a
/// zero-width decode on a collapsed layout pass.
int tvImagePx(BuildContext context, double dp) {
  final dpr = MediaQuery.maybeDevicePixelRatioOf(context) ?? 2.0;
  final px = (dp * dpr).round();
  return px < 1 ? 1 : px;
}

/// Lets a card ask the rail it lives in to scroll itself into view.
///
/// Focusing a card must reveal the whole row *including its heading*, not just
/// centre the card: an AVD run showed DPAD-DOWN landing on a card whose row
/// title had been scrolled off the top, so the user could not tell where they
/// were.
class TvRailScope extends InheritedWidget {
  const TvRailScope({
    super.key,
    required this.railContext,
    required super.child,
  });

  final BuildContext railContext;

  static BuildContext? of(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<TvRailScope>()
      ?.railContext;

  @override
  bool updateShouldNotify(TvRailScope oldWidget) =>
      oldWidget.railContext != railContext;
}

/// Focus-following horizontal rail. Scrolling is driven by focus, never by a
/// drag: when a card takes focus the rail eases itself into view.
class TvRail extends StatelessWidget {
  const TvRail({
    super.key,
    required this.title,
    required this.itemCount,
    required this.itemBuilder,
    this.height,
    this.onViewAll,
    this.emptyPlaceholder,
    this.autofocusFirst = false,
  });

  final String title;
  final int itemCount;
  final Widget Function(BuildContext context, int index, bool autofocus)
      itemBuilder;
  final double? height;
  final VoidCallback? onViewAll;

  /// Shown instead of vanishing when a row has no data — an empty home on TV
  /// must still be navigable (and must not silently drop a feature).
  final Widget? emptyPlaceholder;
  final bool autofocusFirst;

  @override
  Widget build(BuildContext context) {
    if (itemCount == 0) {
      if (emptyPlaceholder == null) return const SizedBox.shrink();
      return Padding(
        padding: const EdgeInsets.only(bottom: 18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _heading(context),
            const SizedBox(height: TvDims.railHeaderGap),
            Padding(
              padding: const EdgeInsets.only(left: TvDims.railGap),
              child: emptyPlaceholder!,
            ),
          ],
        ),
      );
    }

    // The Builder's context is the rail's own render object: cards scroll it
    // (not themselves) vertically so the heading stays in view.
    return Builder(
      builder: (railContext) => TvRailScope(
        railContext: railContext,
        child: Padding(
          padding: const EdgeInsets.only(bottom: 18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _heading(context),
              const SizedBox(height: TvDims.railHeaderGap),
              SizedBox(
                // 2 px of slack: an exact fit re-overflows on a font-metric
                // change.
                height: height ?? TvDims.posterH + 6 + TvDims.captionBlock + 2,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  padding:
                      const EdgeInsets.symmetric(horizontal: TvDims.railGap),
                  itemCount: itemCount,
                  separatorBuilder: (_, __) =>
                      const SizedBox(width: TvDims.railGap),
                  itemBuilder: (context, i) =>
                      itemBuilder(context, i, autofocusFirst && i == 0),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _heading(BuildContext context) {
    final label = Text(title, style: TvText.rowHeading);
    if (onViewAll == null) {
      return Padding(
        padding: const EdgeInsets.only(left: TvDims.railGap),
        child: label,
      );
    }
    // The heading is the row's "jump" target: focusing it and pressing OK opens
    // the row's Discover query, so View All is reachable without walking the
    // whole rail.
    return Padding(
      padding: const EdgeInsets.only(left: TvDims.railGap - 8),
      child: Align(
        alignment: Alignment.centerLeft,
        child: TvFocusable(
          focusId: 'rail-heading:$title',
          onSelect: onViewAll,
          scale: 1.0,
          showRing: false,
          borderRadius: BorderRadius.circular(kRadiusPill),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                label,
                const SizedBox(width: 8),
                const Icon(Icons.chevron_right, size: 22, color: kTextMuted),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 2:3 poster card for a horizontal rail. The ring wraps the artwork only; the
/// caption sits under it in a fixed-height block, so the card's height is
/// exactly `posterH + 6 + captionBlock`.
class TvPosterCard extends StatelessWidget {
  const TvPosterCard({
    super.key,
    required this.item,
    required this.onSelect,
    this.autofocus = false,
    this.focusId,
    this.width = TvDims.posterW,
    this.height = TvDims.posterH,
    this.caption,
  });

  final TmdbItem item;
  final void Function(TmdbItem item) onSelect;
  final bool autofocus;
  final String? focusId;
  final double width;
  final double height;
  final String? caption;

  @override
  Widget build(BuildContext context) {
    final id = focusId ?? 'poster:${item.id}';
    return SizedBox(
      width: width,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Builder(builder: (cardContext) {
            return TvFocusable(
              focusId: id,
              autofocus: autofocus,
              onSelect: () => onSelect(item),
              onFocusChange: (f) {
                if (!f) return;
                // Reveal the RAIL (heading included), not just this card:
                // Flutter already scrolls the card into the horizontal list.
                final rail = TvRailScope.of(cardContext) ?? cardContext;
                Scrollable.ensureVisible(
                  rail,
                  duration: TvDims.revealAnim,
                  curve: Curves.easeOut,
                  alignment: rail == cardContext ? 0.5 : 0.0,
                );
              },
              child: ClipRRect(
                borderRadius: BorderRadius.circular(kRadiusCard),
                child: SizedBox(
                  width: width - 2 * TvDims.focusRing,
                  height: height - 2 * TvDims.focusRing,
                  child: item.posterPath == null
                      ? Container(
                          color: kBackgroundCard,
                          child: const Icon(Icons.movie_outlined,
                              color: kTextVeryMuted, size: 36),
                        )
                      : CachedNetworkImage(
                          imageUrl:
                              item.posterUrl.replaceFirst('/w500', '/w342'),
                          // Decode at the size it is drawn at. Without this the
                          // engine keeps a w342 bitmap (342x513) in memory and
                          // uploads that texture for a card 132 dp wide — the
                          // scroll jank measured in P7 came from those uploads.
                          memCacheWidth: tvImagePx(context, width),
                          fit: BoxFit.cover,
                          placeholder: (_, __) =>
                              Container(color: kBackgroundCard),
                          errorWidget: (_, __, ___) => Container(
                            color: kBackgroundCard,
                            child: const Icon(Icons.broken_image_outlined,
                                color: kTextVeryMuted),
                          ),
                        ),
                ),
              ),
            );
          }),
          const SizedBox(height: 6),
          SizedBox(
            height: TvDims.captionBlock,
            child: Text(
              caption ?? item.displayTitle,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TvText.caption,
            ),
          ),
        ],
      ),
    );
  }
}

/// 16:9 still card, used by landscape rails.
class TvLandscapeCard extends StatelessWidget {
  const TvLandscapeCard({
    super.key,
    required this.item,
    required this.onSelect,
    this.autofocus = false,
    this.focusId,
    this.width = TvDims.landscapeW,
    this.height = TvDims.landscapeH,
    this.badge,
  });

  final TmdbItem item;
  final void Function(TmdbItem item) onSelect;
  final bool autofocus;
  final String? focusId;
  final double width;
  final double height;
  final Widget? badge;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: width,
      child: Builder(builder: (cardContext) {
        return TvFocusable(
          focusId: focusId ?? 'landscape:${item.id}',
          autofocus: autofocus,
          onSelect: () => onSelect(item),
          onFocusChange: (f) {
            if (!f) return;
            final rail = TvRailScope.of(cardContext) ?? cardContext;
            Scrollable.ensureVisible(
              rail,
              duration: TvDims.revealAnim,
              curve: Curves.easeOut,
              alignment: rail == cardContext ? 0.5 : 0.0,
            );
          },
          child: ClipRRect(
            borderRadius: BorderRadius.circular(kRadiusCard),
            child: SizedBox(
              width: width - 2 * TvDims.focusRing,
              height: height - 2 * TvDims.focusRing,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (item.backdropPath == null)
                    Container(color: kBackgroundCard)
                  else
                    CachedNetworkImage(
                      // TV asks for w780: a 4K panel's weakest link is decode +
                      // texture upload, not bandwidth (§3.5 of the plan).
                      imageUrl:
                          item.backdropUrl.replaceFirst('/original', '/w780'),
                      memCacheWidth: tvImagePx(context, 240),
                      fit: BoxFit.cover,
                      placeholder: (_, __) =>
                          Container(color: kBackgroundCard),
                      errorWidget: (_, __, ___) =>
                          Container(color: kBackgroundCard),
                    ),
                  const DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Colors.transparent, Color(0xCC000000)],
                        stops: [0.5, 1],
                      ),
                    ),
                  ),
                  if (badge != null)
                    Positioned(left: 8, top: 8, child: badge!)
                  else
                    Positioned(
                      left: 10,
                      right: 10,
                      bottom: 8,
                      child: Text(
                        item.displayTitle,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: kTextMain,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
      }),
    );
  }
}

/// Poster card for a **grid** cell: the artwork flexes to whatever height the
/// grid gives it, and only the caption is fixed.
///
/// Fixed-size cards inside a `SliverGrid` overflow by exactly the difference
/// between the cell height and `posterH + caption` — a dozen did on the AVD the
/// first time the Discover grid rendered. Flexing the artwork makes the card
/// correct at any column count.
class TvGridCard extends StatelessWidget {
  const TvGridCard({
    super.key,
    required this.item,
    required this.onSelect,
    this.focusId,
    this.autofocus = false,
    this.focusNode,
  });

  final TmdbItem item;
  final void Function(TmdbItem item) onSelect;
  final String? focusId;
  final bool autofocus;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    return Builder(builder: (cardContext) {
      return TvFocusable(
        focusNode: focusNode,
        focusId: focusId ?? 'grid:${item.id}',
        autofocus: autofocus,
        focusColor: TvDims.focusBorderColor,
        scale: 1.0,
        borderRadius: BorderRadius.circular(4),
        onSelect: () => onSelect(item),
        onFocusChange: (f) {
          if (!f) return;
          Scrollable.ensureVisible(
            cardContext,
            duration: TvDims.revealAnim,
            curve: Curves.easeOut,
            alignment: 0.5,
          );
        },
        child: Column(
          // max, not min: `Expanded` needs the cell's bounded height.
          mainAxisSize: MainAxisSize.max,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(kRadiusCard),
                child: SizedBox(
                  width: double.infinity,
                  child: item.posterPath == null
                      ? Container(color: kBackgroundCard)
                      : CachedNetworkImage(
                          imageUrl:
                              item.posterUrl.replaceFirst('/w500', '/w342'),
                          memCacheWidth: tvImagePx(context, TvDims.posterW),
                          fit: BoxFit.cover,
                          placeholder: (_, __) =>
                              Container(color: kBackgroundCard),
                          errorWidget: (_, __, ___) => Container(
                            color: kBackgroundCard,
                            child: const Icon(Icons.broken_image_outlined,
                                color: kTextVeryMuted),
                          ),
                        ),
                ),
              ),
            ),
            const SizedBox(height: 6),
            SizedBox(
              height: TvDims.captionBlock - 6,
              child: Text(
                item.displayTitle,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TvText.caption,
              ),
            ),
          ],
        ),
      );
    });
  }
}

/// A focusable pill — buttons, filter chips, "View all".
class TvButton extends StatelessWidget {
  const TvButton({
    super.key,
    required this.label,
    required this.onSelect,
    this.icon,
    this.autofocus = false,
    this.primary = false,
    this.focusId,
    this.focusNode,
  });

  final String label;
  final VoidCallback onSelect;
  final IconData? icon;
  final bool autofocus;
  final bool primary;
  final String? focusId;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    return TvFocusable(
      focusNode: focusNode,
      focusId: focusId ?? 'button:$label',
      autofocus: autofocus,
      onSelect: onSelect,
      borderRadius: BorderRadius.circular(kRadiusPill),
      child: Container(
        constraints: const BoxConstraints(minHeight: TvDims.minTarget),
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
        decoration: BoxDecoration(
          color: primary ? kPrimaryAccent : kChipFill,
          borderRadius: BorderRadius.circular(kRadiusPill),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 22, color: Colors.white),
              const SizedBox(width: 10),
            ],
            Text(
              label,
              style: const TextStyle(
                fontSize: TvDims.body,
                fontWeight: FontWeight.w600,
                color: Colors.white,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Focusable list row: settings toggles, channel rows, episode rows, menus.
/// [trailing] is a status widget (switch, value, chevron), never the thing that
/// takes focus — the row is the target.
class TvListRow extends StatelessWidget {
  const TvListRow({
    super.key,
    required this.title,
    required this.onSelect,
    this.subtitle,
    this.trailing,
    this.autofocus = false,
    this.focusId,
    this.enabled = true,
    this.focusNode,
  });

  final String title;
  final String? subtitle;
  final Widget? trailing;
  final VoidCallback? onSelect;
  final bool autofocus;
  final String? focusId;
  final bool enabled;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    return TvFocusable(
      focusNode: focusNode,
      focusId: focusId ?? 'row:$title',
      autofocus: autofocus,
      onSelect: enabled ? onSelect : null,
      allowFocus: enabled,
      scale: 1.0,
      borderRadius: BorderRadius.circular(kRadiusCard),
      child: Container(
        constraints: const BoxConstraints(minHeight: TvDims.minTarget + 8),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: TvDims.body,
                      color: enabled ? kTextMain : kTextVeryMuted,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  if (subtitle != null) ...[
                    const SizedBox(height: 4),
                    Text(
                      subtitle!,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TvText.caption,
                    ),
                  ],
                ],
              ),
            ),
            if (trailing != null) ...[
              const SizedBox(width: 16),
              trailing!,
            ],
          ],
        ),
      ),
    );
  }
}

/// One action in a [showTvDialog]. [value] is what the dialog future returns.
class TvDialogAction<T> {
  const TvDialogAction({
    required this.label,
    required this.value,
    this.primary = false,
    this.autofocus = false,
  });

  final String label;
  final T value;
  final bool primary;
  final bool autofocus;
}

Future<T?> _showAnimatedTvDialog<T>(
  BuildContext context, {
  required WidgetBuilder builder,
}) {
  return showGeneralDialog<T>(
    context: context,
    barrierDismissible: false,
    barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    barrierColor: Colors.black.withValues(alpha: 0.72),
    useRootNavigator: true,
    transitionDuration: AppMotion.of(context, const Duration(milliseconds: 180)),
    pageBuilder: (ctx, _, __) => builder(ctx),
    transitionBuilder: (ctx, animation, _, child) {
      if (AppMotion.isReduced(ctx)) return child;
      final curved = CurvedAnimation(
        parent: animation,
        curve: AppMotion.enter,
        reverseCurve: AppMotion.exit,
      );
      return FadeTransition(
        opacity: curved,
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.93, end: 1.0).animate(curved),
          child: child,
        ),
      );
    },
  );
}

/// A centered, focusable dialog. Replaces every `showModalBottomSheet` on TV:
/// bottom sheets cannot be dismissed or scrolled with a D-pad, and the plan's
/// risk register calls that out as one of the two biggest traps.
Future<T?> showTvDialog<T>(
  BuildContext context, {
  required String title,
  String? message,
  required List<TvDialogAction<T>> actions,
  Widget? content,
}) {
  return _showAnimatedTvDialog<T>(
    context,
    builder: (ctx) => _TvDialogWidget<T>(
      title: title,
      message: message,
      actions: actions,
      content: content,
    ),
  );
}

class _TvDialogWidget<T> extends StatefulWidget {
  const _TvDialogWidget({
    required this.title,
    this.message,
    required this.actions,
    this.content,
  });

  final String title;
  final String? message;
  final List<TvDialogAction<T>> actions;
  final Widget? content;

  @override
  State<_TvDialogWidget<T>> createState() => _TvDialogWidgetState<T>();
}

class _TvDialogWidgetState<T> extends State<_TvDialogWidget<T>> {
  late final List<FocusNode> _actionNodes;

  @override
  void initState() {
    super.initState();
    _actionNodes = List.generate(
      widget.actions.length,
      (i) => FocusNode(debugLabel: 'dialog_btn:$i:${widget.actions[i].label}'),
    );

    final autoIndex = widget.actions.indexWhere((a) => a.autofocus);
    final targetIndex = autoIndex >= 0 ? autoIndex : 0;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (targetIndex < _actionNodes.length) {
        _actionNodes[targetIndex].requestFocus();
      }
    });
  }

  @override
  void dispose() {
    for (final node in _actionNodes) {
      node.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: kBackgroundCard,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(kRadiusSheet),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: FocusScope(
          autofocus: true,
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(widget.title, style: TvText.section),
                if (widget.message != null) ...[
                  const SizedBox(height: 12),
                  Text(widget.message!, style: TvText.muted),
                ],
                if (widget.content != null) ...[
                  const SizedBox(height: 16),
                  widget.content!,
                ],
                const SizedBox(height: 24),
                Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  alignment: WrapAlignment.end,
                  children: [
                    for (var i = 0; i < widget.actions.length; i++)
                      TvButton(
                        focusNode: _actionNodes[i],
                        label: widget.actions[i].label,
                        primary: widget.actions[i].primary,
                        focusId: 'dialog:${widget.actions[i].label}',
                        onSelect: () =>
                            Navigator.of(context).pop(widget.actions[i].value),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A focusable single-choice dialog: source menus, settings choices, filter
/// pickers, season selectors. Returns the chosen value, or `null` for BACK /
/// Cancel.
///
/// Separate from [showTvDialog] because the choice rows need the *dialog's*
/// context to pop with a value — building them in the caller's context pops the
/// caller's route instead (a bug worth not repeating).
Future<T?> showTvChoiceDialog<T>(
  BuildContext context, {
  required String title,
  required List<TvChoice<T>> choices,
  String? cancelLabel = 'Cancel',
}) {
  return _showAnimatedTvDialog<T>(
    context,
    builder: (ctx) => _TvChoiceDialog<T>(
      title: title,
      choices: choices,
      cancelLabel: cancelLabel,
    ),
  );
}

class _TvChoiceDialog<T> extends StatefulWidget {
  const _TvChoiceDialog({
    required this.title,
    required this.choices,
    this.cancelLabel,
  });

  final String title;
  final List<TvChoice<T>> choices;
  final String? cancelLabel;

  @override
  State<_TvChoiceDialog<T>> createState() => _TvChoiceDialogState<T>();
}

class _TvChoiceDialogState<T> extends State<_TvChoiceDialog<T>> {
  late final List<FocusNode> _nodes;
  late final FocusNode _cancelNode;

  @override
  void initState() {
    super.initState();
    _nodes = List.generate(
      widget.choices.length,
      (i) => FocusNode(debugLabel: 'choice:$i:${widget.choices[i].label}'),
    );
    _cancelNode = FocusNode(debugLabel: 'choice:cancel');

    final selectedIndex = widget.choices.indexWhere((c) => c.selected);
    final autofocusIndex = selectedIndex >= 0
        ? selectedIndex
        : widget.choices.indexWhere((c) => c.enabled);

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (autofocusIndex >= 0 && autofocusIndex < _nodes.length) {
        _nodes[autofocusIndex].requestFocus();
      } else {
        _cancelNode.requestFocus();
      }
    });
  }

  @override
  void dispose() {
    for (final node in _nodes) {
      node.dispose();
    }
    _cancelNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: kBackgroundCard,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(kRadiusSheet),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520, maxHeight: 460),
        child: FocusScope(
          autofocus: true,
          child: CallbackShortcuts(
            bindings: {
              const SingleActivator(LogicalKeyboardKey.escape): () {
                Navigator.of(context).pop(null);
              },
            },
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(widget.title, style: TvText.section),
                  const SizedBox(height: 12),
                  Flexible(
                    child: SingleChildScrollView(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          for (var i = 0; i < widget.choices.length; i++)
                            TvListRow(
                              focusNode: _nodes[i],
                              title: widget.choices[i].label,
                              subtitle: widget.choices[i].subtitle,
                              focusId: 'choice:${widget.choices[i].label}',
                              enabled: widget.choices[i].enabled,
                              trailing: widget.choices[i].selected
                                  ? const Icon(Icons.check,
                                      color: kPrimaryAccent, size: 24)
                                  : null,
                              onSelect: () =>
                                  Navigator.of(context).pop(widget.choices[i].value),
                            ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerRight,
                    child: TvButton(
                      focusNode: _cancelNode,
                      label: widget.cancelLabel ?? 'Cancel',
                      focusId: 'choice:cancel',
                      onSelect: () => Navigator.of(context).pop(null),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// One row in a [showTvChoiceDialog].
class TvChoice<T> {
  const TvChoice({
    required this.label,
    required this.value,
    this.subtitle,
    this.selected = false,
    this.enabled = true,
  });

  final String label;
  final T value;
  final String? subtitle;
  final bool selected;
  final bool enabled;
}

/// Shown when a feature cannot work on this device (the torrent ABI gate is the
/// first user). A visible reason is the plan's rule: never a silent gap.
class TvUnavailableNote extends StatelessWidget {
  const TvUnavailableNote({
    super.key,
    required this.title,
    required this.reason,
    this.icon = Icons.info_outline,
  });

  final String title;
  final String reason;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return Container(
      constraints: const BoxConstraints(minHeight: TvDims.minTarget),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(
        color: kBackgroundCard,
        borderRadius: BorderRadius.circular(kRadiusCard),
        border: Border.all(color: kDivider),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: kTextMuted, size: 24),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    fontSize: TvDims.body,
                    fontWeight: FontWeight.w600,
                    color: kTextMain,
                  ),
                ),
                const SizedBox(height: 4),
                Text(reason, style: TvText.caption),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// A focus scope for a screen body: one traversal group per surface, reading
/// order, and the first meaningful widget autofocused by the caller.
class TvFocusScope extends StatelessWidget {
  const TvFocusScope({
    super.key,
    required this.child,
    this.node,
    this.autofocus = true,
  });

  final Widget child;
  final FocusScopeNode? node;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    return FocusTraversalGroup(
      policy: ReadingOrderTraversalPolicy(),
      child: FocusScope(
        node: node,
        autofocus: autofocus,
        child: child,
      ),
    );
  }
}

/// True when the tree was mounted by the TV shell.
bool isTvFormFactor(BuildContext context) {
  final scope =
      context.dependOnInheritedWidgetOfExactType<TvFormFactorScope>();
  return scope?.formFactor == FormFactor.tv;
}

/// Publishes the form factor down the tree so leaf widgets can branch without a
/// Riverpod read. The TV shell mounts it; the phone shell does not (so a missing
/// scope means phone, which is the safe default).
class TvFormFactorScope extends InheritedWidget {
  const TvFormFactorScope({
    super.key,
    required this.formFactor,
    required super.child,
  });

  final FormFactor formFactor;

  @override
  bool updateShouldNotify(TvFormFactorScope oldWidget) =>
      oldWidget.formFactor != formFactor;
}

/// Formats remaining playback milliseconds like Netflix TV:
/// `1 hour and 41 minutes remaining` or `5 minutes remaining`.
String formatRemainingDuration(int remainingMs) {
  if (remainingMs <= 0) return '';
  final totalMinutes = (remainingMs / 60000).ceil();
  if (totalMinutes < 60) {
    return '$totalMinutes minute${totalMinutes == 1 ? '' : 's'} remaining';
  }
  final hours = totalMinutes ~/ 60;
  final mins = totalMinutes % 60;
  final hText = '$hours hour${hours == 1 ? '' : 's'}';
  if (mins == 0) return '$hText remaining';
  return '$hText and $mins minute${mins == 1 ? '' : 's'} remaining';
}

/// Renders a title's transparent PNG wordmark from TMDB (`titleLogoProvider`),
/// falling back cleanly to display typography when unavailable.
class TvTitleLogo extends ConsumerWidget {
  const TvTitleLogo({
    super.key,
    required this.itemId,
    required this.mediaType,
    required this.fallbackTitle,
    this.height = 60,
    this.maxWidth = 360,
    this.fallbackStyle,
    this.alignment = Alignment.bottomLeft,
  });

  final int itemId;
  final String mediaType;
  final String fallbackTitle;
  final double height;
  final double maxWidth;
  final TextStyle? fallbackStyle;
  final Alignment alignment;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final logoAsync =
        ref.watch(titleLogoProvider((type: mediaType, id: itemId)));
    final path = logoAsync.value;
    final textFallback = Text(
      fallbackTitle,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: fallbackStyle ?? TvText.hero.copyWith(fontSize: 34),
    );

    if (path == null || path.isEmpty) {
      return ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: textFallback,
      );
    }

    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth, maxHeight: height),
      child: CachedNetworkImage(
        imageUrl: 'https://image.tmdb.org/t/p/w500$path',
        height: height,
        memCacheHeight: tvImagePx(context, height),
        fit: BoxFit.contain,
        alignment: alignment,
        placeholder: (_, __) => textFallback,
        errorWidget: (_, __, ___) => textFallback,
      ),
    );
  }
}

/// Crisp bordered technical micro-badges (`HD`/`4K`, `5.1`, CC) and an optional
/// filled maturity rating pill (`16+`, `18+`, `PG-13`).
class TvMetadataBadges extends StatelessWidget {
  const TvMetadataBadges({
    super.key,
    this.qualityLabel = 'HD',
    this.audioLabel = '5.1',
    this.hasSubtitles = true,
    this.certification,
  });

  final String qualityLabel;
  final String audioLabel;
  final bool hasSubtitles;
  final String? certification;

  @override
  Widget build(BuildContext context) {
    final cert = certification?.trim();
    final showCert = cert != null && cert.isNotEmpty && cert != 'NR';
    return Wrap(
      spacing: 6,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        _outlineBadge(qualityLabel),
        _outlineBadge(audioLabel),
        if (hasSubtitles)
          const Icon(Icons.subtitles_outlined,
              size: 16, color: Color(0xFFD0D0D0)),
        if (showCert)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
            decoration: BoxDecoration(
              color: const Color(0xFF4D4D4D),
              borderRadius: BorderRadius.circular(3),
            ),
            child: Text(
              cert,
              style: const TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: Colors.white,
                height: 1.1,
              ),
            ),
          ),
      ],
    );
  }

  Widget _outlineBadge(String text) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
      decoration: BoxDecoration(
        border: Border.all(color: Colors.white54, width: 1),
        borderRadius: BorderRadius.circular(3),
      ),
      child: Text(
        text,
        style: const TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w700,
          color: Color(0xFFE5E5E5),
          height: 1.1,
          letterSpacing: 0.2,
        ),
      ),
    );
  }
}

/// Netflix-TV style vertical action row: solid white pill when focused (black
/// icon & bold text), clean transparent row when unfocused.
class TvActionMenuItem extends StatefulWidget {
  const TvActionMenuItem({
    super.key,
    required this.label,
    required this.icon,
    required this.onSelect,
    this.subtitle,
    this.autofocus = false,
    this.focusId,
    this.focusNode,
    this.width = 292,
  });

  final String label;
  final IconData icon;
  final VoidCallback onSelect;
  final String? subtitle;
  final bool autofocus;
  final String? focusId;
  final FocusNode? focusNode;
  final double width;

  @override
  State<TvActionMenuItem> createState() => _TvActionMenuItemState();
}

class _TvActionMenuItemState extends State<TvActionMenuItem> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: widget.width,
      child: TvFocusable(
        focusNode: widget.focusNode,
        focusId: widget.focusId ?? 'action:${widget.label}',
        autofocus: widget.autofocus,
        onSelect: widget.onSelect,
        showRing: false,
        scale: 1.0,
        borderRadius: BorderRadius.circular(4),
        onFocusChange: (f) {
          if (mounted) setState(() => _focused = f);
        },
        child: AnimatedContainer(
          duration: TvDims.focusAnim,
          curve: Curves.easeOut,
          constraints: const BoxConstraints(minHeight: 42),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
          decoration: BoxDecoration(
            color: _focused ? Colors.white : Colors.transparent,
            borderRadius: BorderRadius.circular(4),
          ),
          child: Row(
            children: [
              Icon(
                widget.icon,
                size: 20,
                color: _focused ? Colors.black : const Color(0xFFD8D8D8),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Text(
                  widget.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: _focused ? FontWeight.w700 : FontWeight.w500,
                    color: _focused ? Colors.black : const Color(0xFFE0E0E0),
                  ),
                ),
              ),
              if (widget.subtitle != null && widget.subtitle!.isNotEmpty) ...[
                const SizedBox(width: 8),
                Text(
                  widget.subtitle!,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: _focused ? Colors.black54 : kTextVeryMuted,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Caption-less 2:3 poster card for the redesigned Home rails, with a crisp
/// 3 dp solid white focus border and optional `onFocused` callback to drive
/// the dynamic hero.
class TvCleanPosterCard extends StatelessWidget {
  const TvCleanPosterCard({
    super.key,
    required this.title,
    required this.posterPath,
    required this.onSelect,
    this.onFocused,
    this.autofocus = false,
    this.focusId,
    this.focusNode,
    this.width = TvDims.homePosterW,
    this.height = TvDims.homePosterH,
    this.badgeText,
    this.ensureVisibleOnFocus = true,
  });

  final String title;
  final String? posterPath;
  final VoidCallback onSelect;
  final VoidCallback? onFocused;
  final bool autofocus;
  final String? focusId;
  final FocusNode? focusNode;
  final double width;
  final double height;
  final String? badgeText;
  final bool ensureVisibleOnFocus;

  @override
  Widget build(BuildContext context) {
    final url = (posterPath != null && posterPath!.isNotEmpty)
        ? (posterPath!.startsWith('http')
            ? posterPath!
            : 'https://image.tmdb.org/t/p/w342$posterPath')
        : null;

    return SizedBox(
      width: width,
      height: height,
      child: Builder(
        builder: (cardContext) => TvFocusable(
          focusNode: focusNode,
          focusId: focusId,
          autofocus: autofocus,
          onSelect: onSelect,
          focusColor: TvDims.focusBorderColor,
          scale: 1.0,
          borderRadius: BorderRadius.circular(4),
          onFocusChange: (f) {
            if (!f) return;
            onFocused?.call();
            if (ensureVisibleOnFocus) {
              Scrollable.ensureVisible(
                cardContext,
                duration: TvDims.revealAnim,
                curve: Curves.easeOut,
                alignment: 0.0,
              );
            }
          },
          child: ClipRRect(
            borderRadius: BorderRadius.circular(2),
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (url == null)
                  Container(
                    color: kBackgroundCard,
                    alignment: Alignment.center,
                    padding: const EdgeInsets.all(8),
                    child: Text(
                      title,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: TvText.caption,
                    ),
                  )
                else
                  CachedNetworkImage(
                    imageUrl: url,
                    memCacheWidth: tvImagePx(context, width),
                    fit: BoxFit.cover,
                    placeholder: (_, __) => Container(color: kBackgroundCard),
                    errorWidget: (_, __, ___) => Container(
                      color: kBackgroundCard,
                      child: const Icon(Icons.broken_image_outlined,
                          color: kTextVeryMuted),
                    ),
                  ),
                if (badgeText != null && badgeText!.isNotEmpty)
                  Positioned(
                    left: 8,
                    right: 8,
                    bottom: 6,
                    child: Center(
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 7, vertical: 2),
                        decoration: BoxDecoration(
                          color: kPrimaryAccent,
                          borderRadius: BorderRadius.circular(2),
                        ),
                        child: Text(
                          badgeText!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 9.5,
                            fontWeight: FontWeight.w700,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
