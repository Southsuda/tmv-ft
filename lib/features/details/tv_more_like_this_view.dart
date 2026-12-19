/// 2-pane More Like This & Collection browser matching `morelikethis.jpg`.
/// Left pane: origin Title Logo + metadata + section selector (`More like this`
/// / `Collection`).
/// Right pane: vertical list of 16:9 backdrop cards (3 dp white focus ring) +
/// title, year/rating/type metadata, and 3-line overview.
library;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/theme.dart';
import '../../app/tv_theme.dart';
import '../../data/models/tmdb_models.dart';
import '../../shared/tv_widgets.dart';

class TvMoreLikeThisView extends StatefulWidget {
  const TvMoreLikeThisView({
    super.key,
    required this.itemId,
    required this.itemType,
    required this.detail,
    required this.recommendations,
    this.collection,
    required this.onSelectItem,
    required this.onBack,
  });

  final int itemId;
  final String itemType;
  final MovieDetailResponse detail;
  final List<TmdbItem> recommendations;
  final CollectionResponse? collection;
  final void Function(TmdbItem item) onSelectItem;
  final VoidCallback onBack;

  @override
  State<TvMoreLikeThisView> createState() => _TvMoreLikeThisViewState();
}

class _TvMoreLikeThisViewState extends State<TvMoreLikeThisView> {
  int _sectionIndex = 0; // 0 = More like this, 1 = Collection
  final FocusNode _moreBtnNode = FocusNode(debugLabel: 'mlt:section:more');
  final FocusNode _colBtnNode = FocusNode(debugLabel: 'mlt:section:col');
  final FocusNode _firstItemNode = FocusNode(debugLabel: 'mlt:first_item');

  bool get _hasCollection => widget.collection?.parts.isNotEmpty ?? false;

  List<TmdbItem> get _activeItems =>
      (_sectionIndex == 1 && _hasCollection)
          ? widget.collection!.parts
          : widget.recommendations;

  @override
  void dispose() {
    _moreBtnNode.dispose();
    _colBtnNode.dispose();
    _firstItemNode.dispose();
    super.dispose();
  }

  void _focusLeftPane() {
    (_sectionIndex == 1 && _hasCollection ? _colBtnNode : _moreBtnNode)
        .requestFocus();
  }

  void _focusRightPane() {
    if (_activeItems.isNotEmpty) {
      _firstItemNode.requestFocus();
    }
  }

  @override
  Widget build(BuildContext context) {
    final d = widget.detail;
    final isTv = widget.itemType == 'tv';
    final lengthLabel = isTv
        ? '${d.numberOfSeasons ?? (d.seasons?.length ?? 0)} Seasons'
        : d.runtimeDisplay;
    final cert = d.certification;
    final items = _activeItems;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) widget.onBack();
      },
      child: Scaffold(
        backgroundColor: kBackgroundDark,
        body: Padding(
          padding: const EdgeInsets.fromLTRB(48, 28, 48, 0),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // ── Left Pane ────────────────────────────────────────────────
              SizedBox(
                width: 268,
                child: CallbackShortcuts(
                  bindings: {
                    const SingleActivator(LogicalKeyboardKey.arrowRight):
                        _focusRightPane,
                  },
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      TvTitleLogo(
                        itemId: widget.itemId,
                        mediaType: widget.itemType,
                        fallbackTitle: d.displayTitle,
                        height: 44,
                        maxWidth: 240,
                        fallbackStyle: TvText.section.copyWith(fontSize: 26),
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          if (d.displayYear.isNotEmpty) ...[
                            Text(d.displayYear, style: TvText.heroMeta),
                            const Padding(
                              padding: EdgeInsets.symmetric(horizontal: 8),
                              child: Text('·', style: TvText.heroMeta),
                            ),
                          ],
                          if (lengthLabel.isNotEmpty) ...[
                            Text(lengthLabel, style: TvText.heroMeta),
                            const SizedBox(width: 10),
                          ],
                          if (cert.isNotEmpty && cert != 'NR')
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 6, vertical: 2),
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
                            ),
                        ],
                      ),
                      const SizedBox(height: 24),
                      _SectionPill(
                        focusNode: _moreBtnNode,
                        label: 'More like this',
                        count: widget.recommendations.length,
                        selected: _sectionIndex == 0,
                        autofocus: items.isEmpty,
                        onFocused: () {
                          if (_sectionIndex != 0) {
                            setState(() => _sectionIndex = 0);
                          }
                        },
                        onSelect: () {
                          setState(() => _sectionIndex = 0);
                          _focusRightPane();
                        },
                      ),
                      if (_hasCollection) ...[
                        const SizedBox(height: 8),
                        _SectionPill(
                          focusNode: _colBtnNode,
                          label: 'Collection',
                          count: widget.collection!.parts.length,
                          selected: _sectionIndex == 1,
                          autofocus: false,
                          onFocused: () {
                            if (_sectionIndex != 1) {
                              setState(() => _sectionIndex = 1);
                            }
                          },
                          onSelect: () {
                            setState(() => _sectionIndex = 1);
                            _focusRightPane();
                          },
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 28),

              // ── Right Pane: Recommendation Cards ─────────────────────────
              Expanded(
                child: items.isEmpty
                    ? Center(
                        child: Text(
                          'No similar titles found',
                          style: TvText.muted,
                        ),
                      )
                    : CallbackShortcuts(
                        bindings: {
                          const SingleActivator(LogicalKeyboardKey.arrowLeft):
                              _focusLeftPane,
                        },
                        child: ListView.separated(
                          padding: const EdgeInsets.only(bottom: 32),
                          itemCount: items.length,
                          separatorBuilder: (_, __) =>
                              const SizedBox(height: 16),
                          itemBuilder: (context, i) {
                            final it = items[i];
                            return _SimilarTitleRow(
                              item: it,
                              focusNode: i == 0 ? _firstItemNode : null,
                              autofocus: i == 0,
                              onSelect: () => widget.onSelectItem(it),
                            );
                          },
                        ),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SectionPill extends StatelessWidget {
  const _SectionPill({
    required this.focusNode,
    required this.label,
    required this.count,
    required this.selected,
    required this.autofocus,
    required this.onFocused,
    required this.onSelect,
  });

  final FocusNode focusNode;
  final String label;
  final int count;
  final bool selected;
  final bool autofocus;
  final VoidCallback onFocused;
  final VoidCallback onSelect;

  @override
  Widget build(BuildContext context) {
    return TvFocusable(
      focusNode: focusNode,
      focusId: 'mlt:tab:$label',
      autofocus: autofocus,
      showRing: false,
      scale: 1.0,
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
            height: 44,
            padding: const EdgeInsets.symmetric(horizontal: 18),
            decoration: BoxDecoration(
              color: focused
                  ? Colors.white
                  : (selected ? const Color(0xFF4F464B) : Colors.transparent),
              borderRadius: BorderRadius.circular(4),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: focused ? Colors.black : Colors.white,
                    ),
                  ),
                ),
                Text(
                  '$count',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                    color: focused
                        ? Colors.black87
                        : Colors.white.withValues(alpha: 0.78),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _SimilarTitleRow extends StatelessWidget {
  const _SimilarTitleRow({
    required this.item,
    this.focusNode,
    required this.autofocus,
    required this.onSelect,
  });

  final TmdbItem item;
  final FocusNode? focusNode;
  final bool autofocus;
  final VoidCallback onSelect;

  @override
  Widget build(BuildContext context) {
    final imgPath =
        (item.backdropPath != null && item.backdropPath!.isNotEmpty)
            ? item.backdropPath
            : item.posterPath;
    final imgUrl = imgPath != null && imgPath.isNotEmpty
        ? 'https://image.tmdb.org/t/p/w780$imgPath'
        : null;

    final metaBits = <String>[
      if (item.displayYear.isNotEmpty) item.displayYear,
      item.resolvedMediaType == 'tv' ? 'Series' : 'Movie',
      if (item.voteAverage > 0) '★ ${item.displayRating}',
    ];

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: TvDims.thumbW,
          height: TvDims.thumbH,
          child: Builder(
            builder: (cardContext) => TvFocusable(
              focusNode: focusNode,
              focusId: 'mlt:item:${item.id}',
              autofocus: autofocus,
              focusColor: TvDims.focusBorderColor,
              scale: 1.0,
              borderRadius: BorderRadius.circular(3),
              onSelect: onSelect,
              onFocusChange: (f) {
                if (!f) return;
                Scrollable.ensureVisible(
                  cardContext,
                  duration: TvDims.revealAnim,
                  curve: Curves.easeOut,
                  alignment: 0.25,
                );
              },
              child: ClipRRect(
                borderRadius: BorderRadius.circular(2),
                child: imgUrl == null
                    ? Container(color: kBackgroundCard)
                    : CachedNetworkImage(
                        imageUrl: imgUrl,
                        memCacheWidth: tvImagePx(context, TvDims.thumbW),
                        fit: BoxFit.cover,
                        placeholder: (_, __) =>
                            Container(color: kBackgroundCard),
                        errorWidget: (_, __, ___) =>
                            Container(color: kBackgroundCard),
                      ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 18),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item.displayTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TvText.episodeTitle,
                ),
                if (metaBits.isNotEmpty) ...[
                  const SizedBox(height: 5),
                  Text(
                    metaBits.join('     '),
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w500,
                      color: Color(0xFFD0D0D0),
                    ),
                  ),
                ],
                if ((item.overview ?? '').isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    item.overview!,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 13,
                      color: Color(0xFFCCCCCC),
                      height: 1.32,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}
