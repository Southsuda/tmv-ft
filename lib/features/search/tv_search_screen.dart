/// Search, at 10 feet.
///
/// Same controller, same 500 ms debounce, same 2-character minimum, same dedupe
/// (`CatalogSearchController`) — only the surface changes:
///
/// * the field is autofocused so the TV's on-screen (leanback) keyboard opens on
///   entry, and `SEARCH_QUERY` can prefill it for an evidence run;
/// * results are a focusable grid, not a vertical list;
/// * pressing DPAD DOWN or submitting search transitions focus cleanly to the results;
/// * pressing DPAD UP from the results returns focus to the search bar.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/theme.dart';
import '../../app/tv_theme.dart';
import '../../core/providers.dart';
import '../../shared/tv_widgets.dart';
import 'search_controller.dart';

class TvSearchScreen extends ConsumerStatefulWidget {
  const TvSearchScreen({super.key, this.initialQuery});

  final String? initialQuery;

  @override
  ConsumerState<TvSearchScreen> createState() => _TvSearchScreenState();
}

class _TvSearchScreenState extends ConsumerState<TvSearchScreen> {
  late final CatalogSearchController _controller;
  final _text = TextEditingController();
  final _searchNode = FocusNode(debugLabel: 'tv_search:input');
  final _firstResultNode = FocusNode(debugLabel: 'tv_search:first_result');
  bool _pendingFocusResults = false;

  @override
  void initState() {
    super.initState();
    _controller = CatalogSearchController(ref.read(catalogSourceProvider));
    _controller.addListener(_onChange);
    _controller.loadRecommendations();
    final q = widget.initialQuery;
    if (q != null && q.isNotEmpty) {
      _text.text = q;
      _controller.onQueryChanged(q);
    }
  }

  void _onChange() {
    if (!mounted) return;
    setState(() {});
    if (_pendingFocusResults && !_controller.state.isSearching && _controller.state.visible.isNotEmpty) {
      _pendingFocusResults = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _controller.state.visible.isNotEmpty) {
          _firstResultNode.requestFocus();
        }
      });
    }
  }

  void _focusResults() {
    if (_controller.state.visible.isNotEmpty) {
      _firstResultNode.requestFocus();
    } else {
      _pendingFocusResults = true;
    }
  }

  @override
  void dispose() {
    _controller.removeListener(_onChange);
    _controller.disposeController();
    _controller.dispose();
    _text.dispose();
    _searchNode.dispose();
    _firstResultNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = _controller.state;
    final items = s.visible;

    return Scaffold(
      backgroundColor: kBackgroundDark,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Search', style: TvText.section),
          const SizedBox(height: 14),
          // Search Input Bar with TV D-pad escape and focus ring
          Focus(
            onKeyEvent: (node, event) {
              if (event is KeyDownEvent &&
                  event.logicalKey == LogicalKeyboardKey.arrowDown) {
                _focusResults();
                return KeyEventResult.handled;
              }
              return KeyEventResult.ignored;
            },
            child: ListenableBuilder(
              listenable: _searchNode,
              builder: (context, _) {
                final isFocused = _searchNode.hasFocus;
                return Container(
                  height: 60,
                  padding: const EdgeInsets.symmetric(horizontal: 18),
                  decoration: BoxDecoration(
                    color: kBackgroundCard,
                    borderRadius: BorderRadius.circular(kRadiusCard),
                    border: Border.all(
                      color: isFocused ? kPrimaryAccent : const Color(0x33FFFFFF),
                      width: 2,
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.search,
                        color: isFocused ? kPrimaryAccent : kTextMuted,
                        size: 26,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: TextField(
                          focusNode: _searchNode,
                          controller: _text,
                          autofocus: true,
                          textInputAction: TextInputAction.search,
                          style: const TextStyle(
                            fontSize: TvDims.body,
                            color: kTextMain,
                          ),
                          decoration: const InputDecoration(
                            border: InputBorder.none,
                            hintText: 'Search movies and series',
                            hintStyle: TextStyle(color: kTextVeryMuted),
                          ),
                          onChanged: _controller.onQueryChanged,
                          onSubmitted: (q) {
                            _controller.onQueryChanged(q);
                            _focusResults();
                          },
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
          const SizedBox(height: 10),
          if (s.isSearching)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: SizedBox(
                height: 18,
                width: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            )
          else if (s.error != null)
            Text('Search failed: ${s.error}', style: TvText.caption)
          else
            Text(
              s.query.isEmpty
                  ? 'Popular right now'
                  : '${items.length} result${items.length == 1 ? '' : 's'}',
              style: TvText.caption,
            ),
          const SizedBox(height: 10),
          Expanded(
            child: items.isEmpty
                ? Center(
                    child: Text(
                      s.hasSearched ? 'Nothing matched that.' : '',
                      style: TvText.muted,
                    ),
                  )
                : Focus(
                    onKeyEvent: (node, event) {
                      if (event is KeyDownEvent &&
                          event.logicalKey == LogicalKeyboardKey.arrowUp) {
                        final primary = FocusManager.instance.primaryFocus;
                        if (primary != null &&
                            !primary.focusInDirection(TraversalDirection.up)) {
                          _searchNode.requestFocus();
                          return KeyEventResult.handled;
                        }
                      }
                      return KeyEventResult.ignored;
                    },
                    child: GridView.builder(
                      padding: const EdgeInsets.only(bottom: 24),
                      gridDelegate:
                          const SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: 5,
                        mainAxisSpacing: 16,
                        crossAxisSpacing: 16,
                        childAspectRatio: 0.58,
                      ),
                      itemCount: items.length,
                      itemBuilder: (context, i) {
                        final item = items[i];
                        return TvGridCard(
                          focusNode: i == 0 ? _firstResultNode : null,
                          item: item,
                          focusId: 'search:${item.id}',
                          onSelect: (it) =>
                              _open(context, it.id, it.resolvedMediaType),
                        );
                      },
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  void _open(BuildContext context, int id, String type) =>
      context.push('/details/$id/$type');
}
