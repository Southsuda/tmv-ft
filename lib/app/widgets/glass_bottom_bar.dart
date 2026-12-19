import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class GlassNavItem {
  const GlassNavItem({
    required this.icon,
    required this.selectedIcon,
    required this.label,
    this.avatar,
  });

  final IconData icon;
  final IconData selectedIcon;
  final String label;

  /// Replaces the icon when set: the User tab shows the active profile's avatar
  /// (the coloured tile with its initial) instead of a generic person glyph.
  final Widget? avatar;
}

/// Floating frosted-glass navigation bar, ported from HushGram's GlassTabBar.
///
/// * a four-tab pill floating 16 dp from the left edge, capped at 420 dp wide;
/// * a separate circular Search button pinned 16 dp from the right edge that
///   never moves or changes size;
/// * real-time GPU blur (`20 dp`), a tinted fill and a hairline rim;
/// * a sliding highlight capsule behind the active tab (`280 ms`, easeOutCubic);
/// * **scroll collapse**: [collapse] runs 0→1 and the pill's right edge
///   retracts onto the active tab, which becomes a circle while the other
///   icons fade out and stop taking touches. The search circle is untouched.
class GlassBottomBar extends StatelessWidget {
  const GlassBottomBar({
    super.key,
    required this.selectedIndex,
    required this.isSearchSelected,
    required this.onTabSelected,
    required this.onSearchTap,
    required this.items,
    required this.collapse,
    this.haptics = true,
  });

  final int selectedIndex; // 0..3 or -1
  final bool isSearchSelected;
  final ValueChanged<int> onTabSelected;
  final VoidCallback onSearchTap;
  final List<GlassNavItem> items;

  /// 0 = expanded pill, 1 = collapsed onto the active tab.
  final Animation<double> collapse;

  /// Tap feedback. A user choice (`Settings → Interface → Navigation haptics`),
  /// not a hard-coded nicety: the click is felt on every tab change.
  final bool haptics;

  static const double _barHeight = 56.0;
  static const double _blurSigma = 22.0;
  static const double _innerMargin = 4.0;
  static const double _highlightInset = 4.0;
  static const double _itemWidth = 64.0;
  static const double _side = 16.0;
  static const double _maxWidth = 420.0;
  static const int _slideMs = 280;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final bottomPadding = media.padding.bottom;
    final totalWidth =
        (media.size.width - _side * 2).clamp(240.0, _maxWidth).toDouble();
    final expandedPill = totalWidth - _barHeight - 10;

    return SafeArea(
      top: false,
      left: false,
      right: false,
      child: Padding(
        padding: EdgeInsets.only(
          left: _side,
          right: _side,
          bottom: bottomPadding > 0 ? 8 : 12,
        ),
        child: Align(
          alignment: Alignment.bottomLeft,
          child: AnimatedBuilder(
            animation: collapse,
            builder: (context, _) {
              final t = collapse.value.clamp(0.0, 1.0);
              final pillWidth = lerpDouble(expandedPill, _barHeight, t)!;
              return SizedBox(
                width: totalWidth,
                height: _barHeight,
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    // Pill grows/retracts from its left edge; Search never moves.
                    Positioned(
                      left: 0,
                      top: 0,
                      bottom: 0,
                      width: pillWidth,
                      child: _pill(pillWidth, t),
                    ),
                    Positioned(
                      right: 0,
                      top: 0,
                      bottom: 0,
                      width: _barHeight,
                      child: _searchCircle(),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _glass({required Widget child, BorderRadius? radius}) {
    return ClipRRect(
      borderRadius: radius ?? BorderRadius.circular(_barHeight / 2),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: _blurSigma, sigmaY: _blurSigma),
        child: child,
      ),
    );
  }

  Widget _pill(double width, double t) {
    final count = items.length;
    final collapsed = t >= 1.0;
    final centre = _barHeight / 2;

    return Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned.fill(
          child: _glass(
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: const Color(0xCC1E1E22),
                borderRadius: BorderRadius.circular(_barHeight / 2),
                border: Border.all(
                  color: Colors.white.withValues(alpha: 0.15),
                  width: 1.0,
                ),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.45),
                    blurRadius: 20,
                    offset: const Offset(0, 8),
                  ),
                ],
              ),
            ),
          ),
        ),
        LayoutBuilder(
          builder: (context, constraints) {
            if (count == 0) return const SizedBox.shrink();
            final slot = constraints.maxWidth / count;
            // On the Search destination no tab is "active" (the separate
            // search circle carries that state), which faded every icon to
            // nothing when the pill collapsed — an empty circle. Collapse
            // onto Home instead, so the dead pill always shows a home
            // button (and tapping it really goes home).
            final selected = isSearchSelected
                ? 0
                : (selectedIndex >= 0 && selectedIndex < count
                    ? selectedIndex
                    : -1);

            // Expanded: the capsule fills the active tab's slot. Collapsed: it
            // is the circle the pill has become.
            final capWidth = lerpDouble(slot - _innerMargin * 2,
                _barHeight - _highlightInset * 2, t)!;
            final capLeft = lerpDouble(
                selected * slot + _innerMargin, centre - capWidth / 2, t)!;

            return Stack(
              clipBehavior: Clip.none,
              children: [
                if (selected >= 0)
                  if (t == 0)
                    // Expanded: ease the capsule between slots on a tab change.
                    AnimatedPositioned(
                      duration: const Duration(milliseconds: _slideMs),
                      curve: Curves.easeOutCubic,
                      left: selected * slot + _innerMargin,
                      top: _highlightInset,
                      bottom: _highlightInset,
                      width: slot - _innerMargin * 2,
                      child: _capsule(slot - _innerMargin * 2),
                    )
                  else
                    // Collapsing: follow the spring exactly instead of easing
                    // toward a target that moves every frame.
                    Positioned(
                      left: capLeft,
                      top: _highlightInset,
                      bottom: _highlightInset,
                      width: capWidth,
                      child: _capsule(capWidth),
                    ),
                for (var i = 0; i < count; i++)
                  _tab(
                    i,
                    slot,
                    t,
                    centre,
                    isSelected: i == selected,
                    collapsed: collapsed,
                  ),
              ],
            );
          },
        ),
      ],
    );
  }

  Widget _capsule(double width) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(width / 2),
        border: Border.all(
          color: Colors.white.withValues(alpha: 0.08),
          width: 0.8,
        ),
      ),
    );
  }

  Widget _tab(
    int i,
    double slot,
    double t,
    double centre, {
    required bool isSelected,
    required bool collapsed,
  }) {
    final item = items[i];
    final itemW = math.min(_itemWidth, math.max(40.0, slot - 2));
    final left = lerpDouble(i * slot + slot / 2, centre, t)! - itemW / 2;
    final alpha = isSelected ? 1.0 : 1.0 - t;
    final labelAlpha = (1.0 - t * 2.5).clamp(0.0, 1.0);

    return Positioned(
      left: left,
      top: 0,
      bottom: 0,
      width: itemW,
      child: IgnorePointer(
        ignoring: collapsed && !isSelected,
        child: Opacity(
          opacity: alpha,
          child: InkWell(
            borderRadius: BorderRadius.circular(_barHeight / 2),
            splashColor: Colors.transparent,
            highlightColor: Colors.transparent,
            onTap: () {
              if (i != selectedIndex || isSearchSelected) {
                if (haptics) HapticFeedback.selectionClick();
                onTabSelected(i);
              }
            },
            child: Semantics(
              label: item.label,
              button: true,
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  AnimatedScale(
                    duration: const Duration(milliseconds: 200),
                    scale: isSelected ? 1.05 : 0.96,
                    child: SizedBox(
                      width: 24,
                      height: 24,
                      child: Center(
                        child: item.avatar ??
                            Icon(
                              isSelected ? item.selectedIcon : item.icon,
                              color: isSelected
                                  ? Colors.white
                                  : const Color(0xFF9E9E9E),
                              size: 22,
                            ),
                      ),
                    ),
                  ),
                  if (t <= 0.4) ...[
                    const SizedBox(height: 2),
                    Opacity(
                      opacity: labelAlpha,
                      child: Text(
                        item.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 10,
                          height: 1.0,
                          fontWeight:
                              isSelected ? FontWeight.w600 : FontWeight.w500,
                          color: isSelected
                              ? Colors.white
                              : const Color(0xFF9E9E9E),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _searchCircle() {
    return ClipOval(
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: _blurSigma, sigmaY: _blurSigma),
        child: Material(
          color: isSearchSelected
              ? Colors.white.withValues(alpha: 0.20)
              : const Color(0xCC1E1E22),
          shape: CircleBorder(
            side: BorderSide(
              color: isSearchSelected
                  ? Colors.white.withValues(alpha: 0.28)
                  : Colors.white.withValues(alpha: 0.15),
              width: 1.0,
            ),
          ),
          child: InkWell(
            customBorder: const CircleBorder(),
            splashColor: Colors.transparent,
            highlightColor: Colors.transparent,
            onTap: () {
              if (haptics) HapticFeedback.selectionClick();
              onSearchTap();
            },
            child: const Center(
              child: Icon(
                Icons.search_rounded,
                color: Colors.white,
                size: 22,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
