/// Credits & More Info view launched from `TvDetailsScreen` — redesigned to
/// match the pure-black 2-pane typographic Netflix TV layout (zero actor
/// headshots).
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/theme.dart';
import '../../app/tv_theme.dart';
import '../../data/models/tmdb_models.dart';
import '../../shared/tv_widgets.dart';

class _CreditSection {
  const _CreditSection({
    required this.id,
    required this.label,
    this.lines = const [],
    this.isMaturity = false,
  });

  final String id;
  final String label;
  final List<String> lines;
  final bool isMaturity;
}

class TvCreditsOverlay extends StatefulWidget {
  const TvCreditsOverlay({
    super.key,
    required this.itemId,
    required this.itemType,
    required this.detail,
    this.credits,
    required this.onBack,
  });

  final int itemId;
  final String itemType;
  final MovieDetailResponse detail;
  final CreditsResponse? credits;
  final VoidCallback onBack;

  @override
  State<TvCreditsOverlay> createState() => _TvCreditsOverlayState();
}

class _TvCreditsOverlayState extends State<TvCreditsOverlay> {
  final ScrollController _rightScroll = ScrollController();
  final FocusNode _rightPaneNode = FocusNode(debugLabel: 'credits:right_pane');
  final Map<String, FocusNode> _menuNodes = {};
  final Map<String, GlobalKey> _sectionKeys = {};
  String? _activeSectionId;

  List<_CreditSection> get _sections => _buildSections();

  FocusNode _menuNode(String id) => _menuNodes.putIfAbsent(
        id,
        () => FocusNode(debugLabel: 'credits:sec:$id'),
      );

  GlobalKey _sectionKey(String id) =>
      _sectionKeys.putIfAbsent(id, () => GlobalKey());

  @override
  void dispose() {
    _rightScroll.dispose();
    _rightPaneNode.dispose();
    for (final n in _menuNodes.values) {
      n.dispose();
    }
    super.dispose();
  }

  List<_CreditSection> _buildSections() {
    final d = widget.detail;
    final c = widget.credits;
    final isTv = widget.itemType == 'tv';
    final out = <_CreditSection>[];

    // 1. Creator (TV) or Director (Movie)
    if (isTv) {
      final creators = d.createdBy
              ?.map((e) => e.name.trim())
              .where((s) => s.isNotEmpty)
              .toList() ??
          const <String>[];
      if (creators.isNotEmpty) {
        out.add(_CreditSection(
          id: 'creator',
          label: 'Creator',
          lines: creators,
        ));
      }
    } else {
      final directors = c?.crew
              .where((m) => m.job.toLowerCase() == 'director')
              .map((m) => m.name.trim())
              .where((s) => s.isNotEmpty)
              .toSet()
              .toList() ??
          const <String>[];
      if (directors.isNotEmpty) {
        out.add(_CreditSection(
          id: 'director',
          label: 'Director',
          lines: directors,
        ));
      }
    }

    // 2. Writer
    final writers = c?.crew
            .where((m) {
              final dept = (m.department ?? '').toLowerCase();
              final job = m.job.toLowerCase();
              return dept == 'writing' ||
                  job.contains('writer') ||
                  job.contains('screenplay') ||
                  job == 'story';
            })
            .map((m) => m.name.trim())
            .where((s) => s.isNotEmpty)
            .toSet()
            .take(8)
            .toList() ??
        const <String>[];
    if (writers.isNotEmpty) {
      out.add(_CreditSection(
        id: 'writer',
        label: 'Writer',
        lines: writers,
      ));
    }

    // 3. Cast (pure text, zero images)
    final cast = c?.cast
            .map((m) => m.name.trim())
            .where((s) => s.isNotEmpty)
            .take(20)
            .toList() ??
        const <String>[];
    if (cast.isNotEmpty) {
      out.add(_CreditSection(
        id: 'cast',
        label: 'Cast',
        lines: cast,
      ));
    }

    // 4. Genres
    final genreNames = d.genres
            ?.map((g) => g.name.trim())
            .where((s) => s.isNotEmpty)
            .toList() ??
        const <String>[];
    final genresOrKeywords = genreNames.isNotEmpty
        ? genreNames
        : (d.keywords ?? const <String>[]);
    if (genresOrKeywords.isNotEmpty) {
      out.add(_CreditSection(
        id: 'genres',
        label: 'Genres',
        lines: genresOrKeywords,
      ));
    }

    // 5. Maturity Rating
    final cert = d.certification.trim();
    final hasCert = cert.isNotEmpty && cert != 'NR';
    if (hasCert || d.ratingDescriptors.isNotEmpty) {
      out.add(const _CreditSection(
        id: 'maturity',
        label: 'Maturity Rating',
        isMaturity: true,
      ));
    }

    return out;
  }

  void _scrollToSection(String id) {
    if (_activeSectionId != id) {
      setState(() => _activeSectionId = id);
    }
    final ctx = _sectionKeys[id]?.currentContext;
    if (ctx == null) return;
    Scrollable.ensureVisible(
      ctx,
      duration: TvDims.revealAnim,
      curve: Curves.easeOut,
      alignment: 0.05,
    );
  }

  void _scrollRightBy(double delta) {
    if (!_rightScroll.hasClients) return;
    final pos = _rightScroll.position;
    final next = (pos.pixels + delta).clamp(0.0, pos.maxScrollExtent);
    _rightScroll.animateTo(
      next,
      duration: TvDims.revealAnim,
      curve: Curves.easeOut,
    );
  }

  String _maturityGuidance(String cert) {
    switch (cert.toUpperCase()) {
      case '18+':
      case 'TV-MA':
      case 'R':
      case 'NC-17':
        return 'Recommended for ages 18 and up';
      case '16+':
        return 'Recommended for ages 16 and up';
      case 'PG-13':
      case 'TV-14':
      case '13+':
        return 'Recommended for ages 13 and up';
      case 'PG':
      case 'TV-PG':
        return 'Parental guidance suggested';
      case 'G':
      case 'TV-G':
      case 'TV-Y':
      case 'TV-Y7':
        return 'Suitable for all ages';
      default:
        return cert == 'NR' || cert.isEmpty ? '' : 'Rated $cert';
    }
  }

  @override
  Widget build(BuildContext context) {
    final d = widget.detail;
    final isTv = widget.itemType == 'tv';
    final sections = _sections;
    final activeId = _activeSectionId ??
        (sections.isNotEmpty ? sections.first.id : null);

    final lengthLabel = isTv
        ? '${d.numberOfSeasons ?? (d.seasons?.length ?? 0)} '
            'Season${(d.numberOfSeasons ?? 1) == 1 ? '' : 's'}'
        : d.runtimeDisplay;
    final cert = d.certification.trim();
    final hasCert = cert.isNotEmpty && cert != 'NR';

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) widget.onBack();
      },
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.escape): widget.onBack,
        },
        child: Scaffold(
          backgroundColor: kBackgroundDark,
          body: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // ── Left Pane: Logo, Metadata, Section Menu ─────────────────
              SizedBox(
                width: 286,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(48, 28, 0, 24),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      TvTitleLogo(
                        itemId: widget.itemId,
                        mediaType: widget.itemType,
                        fallbackTitle: d.displayTitle,
                        height: 46,
                        maxWidth: 240,
                        fallbackStyle: TvText.section.copyWith(fontSize: 26),
                      ),
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          if (d.displayYear.isNotEmpty)
                            Text(d.displayYear, style: TvText.heroMeta),
                          if (d.displayYear.isNotEmpty &&
                              lengthLabel.isNotEmpty)
                            const Text('·', style: TvText.heroMeta),
                          if (lengthLabel.isNotEmpty)
                            Text(lengthLabel, style: TvText.heroMeta),
                          if (hasCert) _RatingPill(cert: cert),
                        ],
                      ),
                      const SizedBox(height: 28),
                      if (sections.isEmpty)
                        Text('No credits available', style: TvText.muted)
                      else
                        Expanded(
                          child: CallbackShortcuts(
                            bindings: {
                              const SingleActivator(
                                  LogicalKeyboardKey.arrowRight): () {
                                _rightPaneNode.requestFocus();
                              },
                            },
                            child: ListView.separated(
                              itemCount: sections.length,
                              separatorBuilder: (_, __) =>
                                  const SizedBox(height: 6),
                              itemBuilder: (context, i) {
                                final sec = sections[i];
                                final node = _menuNode(sec.id);
                                return _SectionMenuRow(
                                  focusNode: node,
                                  focusId: 'credits:sec:${sec.id}',
                                  label: sec.label,
                                  autofocus: i == 0,
                                  onFocused: () => _scrollToSection(sec.id),
                                  onSelect: () => _scrollToSection(sec.id),
                                );
                              },
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),

              // ── Right Pane: Continuous Typographic Credits Column ───────
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(44, 28, 48, 24),
                  child: Focus(
                    focusNode: _rightPaneNode,
                    onKeyEvent: (node, event) {
                      if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
                        return KeyEventResult.ignored;
                      }
                      if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
                        _scrollRightBy(120);
                        return KeyEventResult.handled;
                      }
                      if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
                        _scrollRightBy(-120);
                        return KeyEventResult.handled;
                      }
                      if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
                        if (activeId != null) {
                          _menuNode(activeId).requestFocus();
                        }
                        return KeyEventResult.handled;
                      }
                      return KeyEventResult.ignored;
                    },
                    child: sections.isEmpty
                        ? Center(
                            child: Text(
                              'No credit details found for this title.',
                              style: TvText.muted,
                            ),
                          )
                        : SingleChildScrollView(
                            controller: _rightScroll,
                            padding: const EdgeInsets.only(bottom: 240),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                for (var i = 0; i < sections.length; i++) ...[
                                  if (i > 0) const SizedBox(height: 24),
                                  _buildSectionBlock(
                                    sections[i],
                                    cert: cert,
                                    hasCert: hasCert,
                                    descriptors: d.ratingDescriptors,
                                  ),
                                ],
                              ],
                            ),
                          ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSectionBlock(
    _CreditSection section, {
    required String cert,
    required bool hasCert,
    required List<String> descriptors,
  }) {
    final guidance = hasCert ? _maturityGuidance(cert) : '';
    final descriptorLine =
        descriptors.map((s) => s.trim().toLowerCase()).where((s) => s.isNotEmpty).join(', ');

    return KeyedSubtree(
      key: _sectionKey(section.id),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            section.label,
            style: const TextStyle(
              fontFamily: 'SFProDisplay',
              fontSize: 14,
              fontWeight: FontWeight.w700,
              color: Color(0xFFA8A8A8),
            ),
          ),
          const SizedBox(height: 8),
          if (section.isMaturity) ...[
            if (hasCert) ...[
              _RatingPill(cert: cert),
              if (guidance.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  guidance,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: Color(0xFFF2F2F2),
                  ),
                ),
              ],
            ],
            if (descriptorLine.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                descriptorLine,
                style: const TextStyle(
                  fontSize: 14.5,
                  fontWeight: FontWeight.w500,
                  color: Color(0xFFD9D9D9),
                  height: 1.4,
                ),
              ),
            ],
          ] else
            for (final line in section.lines)
              Text(
                line,
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: Color(0xFFF2F2F2),
                  height: 1.48,
                ),
              ),
        ],
      ),
    );
  }
}

class _RatingPill extends StatelessWidget {
  const _RatingPill({required this.cert});

  final String cert;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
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
        ),
      ),
    );
  }
}

class _SectionMenuRow extends StatelessWidget {
  const _SectionMenuRow({
    required this.focusNode,
    required this.focusId,
    required this.label,
    required this.autofocus,
    required this.onFocused,
    required this.onSelect,
  });

  final FocusNode focusNode;
  final String focusId;
  final String label;
  final bool autofocus;
  final VoidCallback onFocused;
  final VoidCallback onSelect;

  @override
  Widget build(BuildContext context) {
    return TvFocusable(
      focusNode: focusNode,
      focusId: focusId,
      autofocus: autofocus,
      showRing: false,
      scale: 1.0,
      borderRadius: BorderRadius.circular(4),
      onFocusChange: (f) {
        if (f) onFocused();
      },
      onSelect: onSelect,
      child: ListenableBuilder(
        listenable: focusNode,
        builder: (context, _) {
          final focused = focusNode.hasFocus;
          return AnimatedContainer(
            duration: TvDims.focusAnim,
            curve: Curves.easeOut,
            height: 40,
            alignment: Alignment.centerLeft,
            padding: const EdgeInsets.symmetric(horizontal: 18),
            decoration: BoxDecoration(
              color: focused ? Colors.white : Colors.transparent,
              borderRadius: BorderRadius.circular(4),
            ),
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 15,
                fontWeight: focused ? FontWeight.w700 : FontWeight.w600,
                color: focused ? Colors.black : const Color(0xFFE5E5E5),
              ),
            ),
          );
        },
      ),
    );
  }
}
