import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../services/mjpeg_stream_client.dart';
import '../theme/app_theme.dart';

/// Shows the Pi's `/stream.mjpg` live view. The stream connection lives as
/// long as this widget is in the tree.
class MjpegView extends StatefulWidget {
  final String streamUrl;
  final BoxFit fit;

  const MjpegView({
    super.key,
    required this.streamUrl,
    this.fit = BoxFit.contain,
  });

  @override
  State<MjpegView> createState() => _MjpegViewState();
}

class _MjpegViewState extends State<MjpegView> {
  MjpegStreamClient? _client;
  StreamSubscription<Uint8List>? _frames;
  Uint8List? _frame;
  MjpegStreamState _state = MjpegStreamState.connecting;
  String? _error;

  @override
  void initState() {
    super.initState();
    _start();
  }

  @override
  void didUpdateWidget(covariant MjpegView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.streamUrl != widget.streamUrl) {
      _stop();
      _start();
    }
  }

  void _start() {
    final client = MjpegStreamClient(
      streamUrl: widget.streamUrl,
      onStateChanged: (state, error) {
        if (!mounted) return;
        setState(() {
          _state = state;
          _error = error;
        });
      },
    );
    _frames = client.frameStream.listen((frame) {
      if (mounted) setState(() => _frame = frame);
    });
    _client = client..start();
  }

  void _stop() {
    _frames?.cancel();
    _frames = null;
    _client?.dispose();
    _client = null;
  }

  @override
  void dispose() {
    _stop();
    super.dispose();
  }

  void _retry() {
    _stop();
    setState(() {
      _frame = null;
      _state = MjpegStreamState.connecting;
      _error = null;
    });
    _start();
  }

  @override
  Widget build(BuildContext context) {
    final failed =
        _state == MjpegStreamState.error ||
        (_state == MjpegStreamState.disconnected && _frame == null);
    final waiting =
        !failed &&
        (_frame == null ||
            _state == MjpegStreamState.connecting ||
            _state == MjpegStreamState.reconnecting);

    return ColoredBox(
      color: AppColors.preview,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (_frame != null)
            Image.memory(_frame!, fit: widget.fit, gaplessPlayback: true),
          if (_frame != null && _state == MjpegStreamState.streaming)
            const Positioned(top: 10, left: 10, child: _LiveBadge()),
          if (waiting)
            _Message(
              icon: const SizedBox(
                width: 26,
                height: 26,
                child: CircularProgressIndicator(
                  strokeWidth: 2.5,
                  color: Colors.white,
                ),
              ),
              title: _state == MjpegStreamState.reconnecting
                  ? 'Reconnecting…'
                  : 'Connecting to the live view…',
              detail: _error,
              dim: _frame != null,
            ),
          if (failed)
            _Message(
              icon: const Icon(
                Icons.videocam_off_rounded,
                color: Colors.white70,
                size: 34,
              ),
              title: 'Live view offline',
              detail:
                  _error ??
                  'Check the Wi-Fi and the camera on the Raspberry Pi.',
              action: OutlinedButton.icon(
                onPressed: _retry,
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.white,
                  side: const BorderSide(color: Colors.white38),
                ),
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: const Text('Retry'),
              ),
              dim: true,
            ),
        ],
      ),
    );
  }
}

class _LiveBadge extends StatelessWidget {
  const _LiveBadge();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: const Color(0xE6DC2626),
        borderRadius: BorderRadius.circular(20),
      ),
      child: const Text(
        'LIVE',
        style: TextStyle(
          color: Colors.white,
          fontSize: 11,
          fontWeight: FontWeight.w800,
          letterSpacing: 1.2,
        ),
      ),
    );
  }
}

class _Message extends StatelessWidget {
  final Widget icon;
  final String title;
  final String? detail;
  final Widget? action;
  final bool dim;

  const _Message({
    required this.icon,
    required this.title,
    this.detail,
    this.action,
    this.dim = false,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      color: dim ? Colors.black54 : Colors.transparent,
      padding: const EdgeInsets.all(20),
      alignment: Alignment.center,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          icon,
          const SizedBox(height: 12),
          Text(
            title,
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.w700,
              fontSize: 14,
            ),
          ),
          if (detail != null) ...[
            const SizedBox(height: 6),
            Text(
              detail!,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white70, fontSize: 12),
            ),
          ],
          if (action != null) ...[const SizedBox(height: 14), action!],
        ],
      ),
    );
  }
}
