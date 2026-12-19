/// The 10-foot design system: a scale layer **on top of** `app/theme.dart`.
///
/// Nothing here redefines a colour — the palette stays in `app/theme.dart` so
/// the phone and the TV can never drift apart. This file only holds the
/// television-specific numbers: a bigger type ramp, bigger targets, a visible
/// focus ring, and the overscan box.
///
/// Measured canvas (verified on `Television_1080p_64`): 1920×1080 at density
/// 320 = **960×540 dp**. That is *wide and short* — barely wider than a phone
/// in landscape and much shorter than one in portrait — so layouts are
/// re-thought rather than scaled.
library;

import 'package:flutter/material.dart';

import 'theme.dart';

class TvDims {
  TvDims._();

  // ── The title-safe box ────────────────────────────────────────────────────
  // 5 % of 960×540, which is what the plan's compliance checklist asks for and
  // more than the ~3.5 % most panels lose. Applied once by `TvSafeArea`.
  static const double overscanH = 48;
  static const double overscanV = 27;

  // ── Type ramp (phone → TV) ────────────────────────────────────────────────
  static const double body = 18; // phone 14
  static const double bodySmall = 15;
  static const double sectionTitle = 24; // phone 20
  static const double heroTitle = 40; // phone 26
  static const double caption = 14;

  // ── Cards ─────────────────────────────────────────────────────────────────
  // 6 posters at 960 dp minus the rail and the overscan: 132 + 16 gap.
  /// Full-bleed hero width on the 960 dp canvas; also the decode width for the
  /// hero image (see `tvImagePx`).
  static const double heroW = 960;

  static const double posterW = 132;
  static const double posterH = 198;
  static const double landscapeW = 240;
  static const double landscapeH = 135;
  static const double railGap = 16;
  static const double railHeaderGap = 10;

  /// Fixed height for the caption block under a card. Pinned rather than
  /// intrinsic: two 14 sp lines vary by a pixel or two with font metrics, and a
  /// 2 px overflow paints Flutter's yellow stripes across a television. Card
  /// height is therefore always `posterH + 6 + captionBlock` = 244.
  static const double captionBlock = 40;

  // ── Redesigned Netflix-TV proportions (960×540 dp canvas) ─────────────────
  static const double homePosterW = 112;
  static const double homePosterH = 168;
  static const double homeRailGap = 8;
  static const double homeHeroHeight = 272;
  static const double homeContentLeft = 68;
  static const double thumbW = 224;
  static const double thumbH = 126;
  static const double railCollapsedW = 56;
  static const double railExpandedW = 240;
  static const double railScrimW = 480;
  static const Color focusBorderColor = Colors.white;

  // ── Focus ─────────────────────────────────────────────────────────────────
  /// 3 dp accent border, always visible: the plan's "never lost, never on a
  /// non-actionable node" rule depends on the ring being impossible to miss at
  /// 3 m.
  static const double focusRing = 3;
  static const double focusScale = 1.04;
  static const Duration focusAnim = Duration(milliseconds: 120);

  /// Every focusable target. WCAG 2.5.5 asks 44; the TV guideline asks 56.
  static const double minTarget = 56;

  // ── Motion ────────────────────────────────────────────────────────────────
  static const Duration revealAnim = Duration(milliseconds: 160);

  // ── Shell ─────────────────────────────────────────────────────────────────
  static const double railWidth = 88;
  static const double railWidthExpanded = 200;
  static const double railItemHeight = 64;
}

/// Text styles for the TV. Display face for anything ≥24 sp (Apple's optical
/// split, matching the phone's `SFProDisplay` usage).
class TvText {
  TvText._();

  static const TextStyle bodyStyle = TextStyle(
    fontSize: TvDims.body,
    color: kTextMain,
    height: 1.35,
  );

  static const TextStyle muted = TextStyle(
    fontSize: TvDims.body,
    color: kTextMuted,
    height: 1.35,
  );

  static const TextStyle caption = TextStyle(
    fontSize: TvDims.caption,
    color: kTextMuted,
    height: 1.25,
  );

  static const TextStyle section = TextStyle(
    fontFamily: 'SFProDisplay',
    fontSize: TvDims.sectionTitle,
    fontWeight: FontWeight.w700,
    color: kTextMain,
    letterSpacing: -0.3,
  );

  static const TextStyle hero = TextStyle(
    fontFamily: 'SFProDisplay',
    fontSize: TvDims.heroTitle,
    fontWeight: FontWeight.w800,
    color: kTextMain,
    letterSpacing: -0.8,
    height: 1.1,
  );

  static const TextStyle rowHeading = TextStyle(
    fontFamily: 'SFProDisplay',
    fontSize: 22,
    fontWeight: FontWeight.w600,
    color: kTextMain,
  );

  // ── Redesigned 10-foot Netflix-style hierarchy ──────────────────────────
  static const TextStyle heroMeta = TextStyle(
    fontSize: 13,
    fontWeight: FontWeight.w500,
    color: Color(0xFFD9D9D9),
    height: 1.2,
  );

  static const TextStyle heroSynopsis = TextStyle(
    fontSize: 14.5,
    color: Color(0xFFE8E8E8),
    height: 1.32,
  );

  static const TextStyle rowTitle = TextStyle(
    fontFamily: 'SFProDisplay',
    fontSize: 16,
    fontWeight: FontWeight.w600,
    color: kTextMain,
    letterSpacing: -0.1,
  );

  static const TextStyle actionLabel = TextStyle(
    fontSize: 15,
    fontWeight: FontWeight.w500,
    color: Color(0xFFD4D4D4),
  );

  static const TextStyle episodeTitle = TextStyle(
    fontFamily: 'SFProDisplay',
    fontSize: 15.5,
    fontWeight: FontWeight.w700,
    color: kTextMain,
    height: 1.2,
  );
}

/// A one-line description of the TV scale, used by the P1 selftest log so an
/// evidence run can prove which ramp is live.
String tvRampLabel() =>
    'body ${TvDims.body.toInt()}sp / section ${TvDims.sectionTitle.toInt()}sp / '
    'hero ${TvDims.heroTitle.toInt()}sp / poster '
    '${TvDims.posterW.toInt()}x${TvDims.posterH.toInt()}';
