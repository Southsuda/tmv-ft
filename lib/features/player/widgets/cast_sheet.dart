import 'dart:async';

import 'package:flutter/material.dart';

import '../../../app/theme.dart';
import '../../../core/media/subtitle_parser.dart';
import '../../../services/cast/cast_service.dart';

/// Landscape-friendly Cast picker and remote-control modal for the player.
class CastSheet extends StatefulWidget {
  const CastSheet({
    super.key,
    required this.castService,
    required this.sourceUrl,
    required this.title,
    this.subtitle,
    this.posterUrl,
    this.localFilePath,
    this.headers = const {},
    this.subtitleCues = const [],
    this.currentPosition = Duration.zero,
    this.onCastStarted,
    this.onCastStopped,
  });

  final CastService castService;
  final String sourceUrl;
  final String title;
  final String? subtitle;
  final String? posterUrl;
  final String? localFilePath;
  final Map<String, String> headers;
  final List<SubtitleCue> subtitleCues;
  final Duration currentPosition;
  final VoidCallback? onCastStarted;
  final ValueChanged<Duration>? onCastStopped;

  static Future<void> show(
    BuildContext context, {
    required CastService castService,
    required String sourceUrl,
    required String title,
    String? subtitle,
    String? posterUrl,
    String? localFilePath,
    Map<String, String> headers = const {},
    List<SubtitleCue> subtitleCues = const [],
    Duration currentPosition = Duration.zero,
    VoidCallback? onCastStarted,
    ValueChanged<Duration>? onCastStopped,
  }) {
    return showDialog<void>(
      context: context,
      barrierColor: Colors.black54,
      builder: (_) => Dialog(
        backgroundColor: const Color(0xFF1A1A1D),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420, maxHeight: 420),
          child: CastSheet(
            castService: castService,
            sourceUrl: sourceUrl,
            title: title,
            subtitle: subtitle,
            posterUrl: posterUrl,
            localFilePath: localFilePath,
            headers: headers,
            subtitleCues: subtitleCues,
            currentPosition: currentPosition,
            onCastStarted: onCastStarted,
            onCastStopped: onCastStopped,
          ),
        ),
      ),
    );
  }

  @override
  State<CastSheet> createState() => _CastSheetState();
}

class _CastSheetState extends State<CastSheet> {
  String? _connectingId;
  String? _error;
  Timer? _statusTimer;

  @override
  void initState() {
    super.initState();
    widget.castService.addListener(_onCastChanged);
    if (!widget.castService.isConnected) {
      unawaited(widget.castService.startDiscovery());
    } else {
      _startStatusPolling();
    }
  }

  @override
  void dispose() {
    _statusTimer?.cancel();
    widget.castService.removeListener(_onCastChanged);
    unawaited(widget.castService.stopDiscovery());
    super.dispose();
  }

  void _onCastChanged() {
    if (!mounted) return;
    if (widget.castService.isConnected) {
      _startStatusPolling();
    } else {
      _statusTimer?.cancel();
    }
    setState(() {});
  }

  void _startStatusPolling() {
    _statusTimer ??= Timer.periodic(const Duration(seconds: 1), (_) {
      unawaited(widget.castService.refreshStatus());
    });
  }

  Future<void> _connect(CastDeviceInfo device) async {
    setState(() {
      _connectingId = device.id;
      _error = null;
    });
    try {
      await widget.castService.castMedia(
        device: device,
        sourceUrl: widget.sourceUrl,
        title: widget.title,
        subtitle: widget.subtitle,
        posterUrl: widget.posterUrl,
        localFilePath: widget.localFilePath,
        headers: widget.headers,
        subtitleCues: widget.subtitleCues,
        startAt: widget.currentPosition,
      );
      widget.onCastStarted?.call();
      if (mounted) {
        setState(() => _connectingId = null);
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _connectingId = null;
          _error = 'Failed to cast: $e';
        });
      }
    }
  }

  Future<void> _stopCasting() async {
    final pos = widget.castService.state.position;
    await widget.castService.stopAndDisconnect();
    widget.onCastStopped?.call(pos);
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final cs = widget.castService;
    final st = cs.state;

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 16, 16),
      child: st.connected ? _buildRemote(st) : _buildPicker(cs),
    );
  }

  Widget _buildPicker(CastService cs) {
    final devices = cs.devices;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Icon(Icons.cast, color: Colors.white, size: 22),
            const SizedBox(width: 10),
            const Expanded(
              child: Text(
                'Cast to device',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            if (cs.scanning)
              const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: Colors.white70,
                ),
              )
            else
              IconButton(
                onPressed: () => unawaited(cs.startDiscovery()),
                icon: const Icon(Icons.refresh, color: Colors.white70, size: 20),
                tooltip: 'Scan again',
              ),
            IconButton(
              onPressed: () => Navigator.of(context).pop(),
              icon: const Icon(Icons.close, color: Colors.white70, size: 20),
            ),
          ],
        ),
        if (_error != null) ...[
          const SizedBox(height: 6),
          Text(
            _error!,
            style: const TextStyle(color: Colors.redAccent, fontSize: 12),
          ),
        ],
        const SizedBox(height: 8),
        Flexible(
          child: devices.isEmpty
              ? Padding(
                  padding: const EdgeInsets.symmetric(vertical: 28),
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          cs.scanning ? Icons.wifi_tethering : Icons.tv_off_outlined,
                          color: Colors.white38,
                          size: 32,
                        ),
                        const SizedBox(height: 10),
                        Text(
                          cs.scanning
                              ? 'Searching for Chromecast & Smart TVs…'
                              : 'No devices found on this Wi-Fi network',
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: Colors.white60, fontSize: 13),
                        ),
                      ],
                    ),
                  ),
                )
              : ListView.separated(
                  shrinkWrap: true,
                  itemCount: devices.length,
                  separatorBuilder: (_, _) =>
                      const Divider(color: Colors.white10, height: 1),
                  itemBuilder: (_, i) {
                    final d = devices[i];
                    final busy = _connectingId == d.id;
                    return ListTile(
                      contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                      leading: Icon(
                        d.protocol == CastProtocol.chromecast
                            ? Icons.cast
                            : Icons.tv,
                        color: Colors.white,
                      ),
                      title: Text(
                        d.name,
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w600,
                          fontSize: 14.5,
                        ),
                      ),
                      subtitle: Text(
                        d.subtitle,
                        style: const TextStyle(
                          color: Colors.white54,
                          fontSize: 12,
                        ),
                      ),
                      trailing: busy
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: kPrimaryAccent,
                              ),
                            )
                          : const Icon(
                              Icons.chevron_right,
                              color: Colors.white38,
                            ),
                      onTap: _connectingId != null ? null : () => _connect(d),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _buildRemote(CastPlaybackState st) {
    final posSec = st.position.inSeconds.toDouble();
    final durSec = st.duration.inSeconds > 0 ? st.duration.inSeconds.toDouble() : 0.0;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Icon(Icons.cast_connected, color: kPrimaryAccent, size: 22),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'Casting to ${st.deviceName}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            IconButton(
              onPressed: () => Navigator.of(context).pop(),
              icon: const Icon(Icons.close, color: Colors.white70, size: 20),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          st.mediaTitle.isNotEmpty ? st.mediaTitle : widget.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(color: Colors.white70, fontSize: 13),
        ),
        const SizedBox(height: 14),
        if (durSec > 0) ...[
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              activeTrackColor: kPrimaryAccent,
              inactiveTrackColor: Colors.white24,
              thumbColor: Colors.white,
              trackHeight: 3,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
            ),
            child: Slider(
              value: posSec.clamp(0.0, durSec),
              max: durSec,
              onChanged: (v) => unawaited(
                widget.castService.seek(Duration(seconds: v.round())),
              ),
            ),
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                _fmt(st.position),
                style: const TextStyle(color: Colors.white60, fontSize: 11),
              ),
              Text(
                _fmt(st.duration),
                style: const TextStyle(color: Colors.white60, fontSize: 11),
              ),
            ],
          ),
          const SizedBox(height: 10),
        ],
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            IconButton(
              onPressed: () => unawaited(
                widget.castService.seek(st.position - const Duration(seconds: 10)),
              ),
              icon: const Icon(Icons.replay_10, color: Colors.white, size: 28),
            ),
            const SizedBox(width: 16),
            IconButton(
              onPressed: () => unawaited(
                st.playing ? widget.castService.pause() : widget.castService.play(),
              ),
              icon: Icon(
                st.playing ? Icons.pause_circle_filled : Icons.play_circle_filled,
                color: Colors.white,
                size: 46,
              ),
            ),
            const SizedBox(width: 16),
            IconButton(
              onPressed: () => unawaited(
                widget.castService.seek(st.position + const Duration(seconds: 10)),
              ),
              icon: const Icon(Icons.forward_10, color: Colors.white, size: 28),
            ),
          ],
        ),
        const SizedBox(height: 12),
        SizedBox(
          width: double.infinity,
          child: OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              foregroundColor: Colors.white,
              side: const BorderSide(color: Colors.white24),
            ),
            onPressed: _stopCasting,
            icon: const Icon(Icons.cast_connected, size: 18),
            label: const Text('Stop Casting'),
          ),
        ),
      ],
    );
  }

  static String _fmt(Duration d) {
    final total = d.inSeconds < 0 ? 0 : d.inSeconds;
    final h = total ~/ 3600;
    final m = (total % 3600) ~/ 60;
    final s = total % 60;
    if (h > 0) {
      return '$h:${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
    }
    return '$m:${s.toString().padLeft(2, '0')}';
  }
}
