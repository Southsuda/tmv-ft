/// Loads the 1shows mirror list while a 1x1 WebView runs the site's WASM.
///
/// The WebView is local-only: the page is a generated HTML string with the WASM
/// and payload embedded, so this does not navigate to or depend on 1shows.org.
/// The view must exist in the widget tree for the platform WebView to execute,
/// hence the tiny `WebViewWidget` inside the dialog.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../app/theme.dart';
import '../../core/providers.dart';
import '../../data/download/mirror_download_source.dart';

/// Injectable seam so widget tests can return a mirror list without creating a
/// platform WebView.
typedef MirrorListLoader = Future<List<MirrorRelease>?> Function(
  BuildContext context,
  int tmdbId,
  String itemType,
  int? season,
  int? episode,
);

Future<List<MirrorRelease>?> showMirrorLoaderDialog({
  required BuildContext context,
  required int itemId,
  required String itemType,
  int? season,
  int? episode,
}) {
  return showDialog<List<MirrorRelease>>(
    context: context,
    barrierDismissible: false,
    builder: (_) => MirrorLoaderDialog(
      itemId: itemId,
      itemType: itemType,
      season: season,
      episode: episode,
    ),
  );
}

class MirrorLoaderDialog extends ConsumerStatefulWidget {
  const MirrorLoaderDialog({
    super.key,
    required this.itemId,
    required this.itemType,
    this.season,
    this.episode,
  });

  final int itemId;
  final String itemType;
  final int? season;
  final int? episode;

  @override
  ConsumerState<MirrorLoaderDialog> createState() => _MirrorLoaderDialogState();
}

class _MirrorLoaderDialogState extends ConsumerState<MirrorLoaderDialog> {
  WebViewController? _controller;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    final controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(const Color(0x00000000));
    _controller = controller;
    ref.read(makimaDecryptorProvider).attach(controller);
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    if (!mounted) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final releases = await ref.read(mirrorDownloadSourceProvider).list(
            tmdbId: widget.itemId,
            type: widget.itemType,
            season: widget.season,
            episode: widget.episode,
          );
      if (!mounted) return;
      Navigator.of(context).pop(releases);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load mirror sources.';
      });
    }
  }

  @override
  void dispose() {
    ref.read(makimaDecryptorProvider).detach();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    return Dialog(
      backgroundColor: const Color(0xFF1E1E1E),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 22, 24, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (controller != null)
              SizedBox(
                width: 1,
                height: 1,
                child: WebViewWidget(controller: controller),
              ),
            if (_loading) ...[
              const SizedBox(
                width: 26,
                height: 26,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              const SizedBox(height: 16),
              const Text(
                'Preparing mirror sources…',
                style: TextStyle(color: Colors.white, fontSize: 14),
              ),
              const SizedBox(height: 6),
              const Text(
                'Decrypting the source list once for this title.',
                textAlign: TextAlign.center,
                style: TextStyle(color: kTextMuted, fontSize: 11.5),
              ),
              const SizedBox(height: 6),
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text(
                  'Cancel',
                  style: TextStyle(color: Colors.white60),
                ),
              ),
            ] else if (_error != null) ...[
              const Icon(Icons.cloud_off, color: Colors.orangeAccent, size: 28),
              const SizedBox(height: 12),
              Text(
                _error!,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white70, fontSize: 13),
              ),
              const SizedBox(height: 12),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text(
                      'Cancel',
                      style: TextStyle(color: Colors.white60),
                    ),
                  ),
                  FilledButton(
                    style: FilledButton.styleFrom(
                      backgroundColor: kPrimaryAccent,
                    ),
                    onPressed: _load,
                    child: const Text('Retry'),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}
