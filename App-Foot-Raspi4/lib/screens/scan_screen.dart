import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/camera_status.dart';
import '../models/foot_analysis.dart';
import '../services/app_preferences.dart';
import '../services/pi_camera_api.dart';
import '../theme/app_theme.dart';
import '../widgets/mjpeg_view.dart';
import '../widgets/status_pill.dart';
import 'result_screen.dart';
import 'settings_screen.dart';

enum PhotoSlot { ledOn, ledOff }

extension PhotoSlotText on PhotoSlot {
  String get label => this == PhotoSlot.ledOff ? 'LED off' : 'LED on';
  String get hint => this == PhotoSlot.ledOff
      ? 'Optional backup: same position, LED switched off'
      : 'Foot on the glass, LED switched on';
}

/// Capture the LED-on photo (and optionally an LED-off photo) and send it for
/// analysis. The Pi cuts out the LED-coloured area of the LED-on photo; the
/// LED-off photo is only used when that is not possible (e.g. a white LED).
class ScanScreen extends StatefulWidget {
  final PiCameraApi api;
  final CameraStatus initialStatus;
  final VoidCallback onChangePi;

  /// Polls `GET /api/status` for the status badge; tests turn it off.
  final bool pollStatus;

  /// Shows the MJPEG live view when the screen opens.
  final bool startLive;

  const ScanScreen({
    super.key,
    required this.api,
    required this.initialStatus,
    required this.onChangePi,
    this.pollStatus = true,
    this.startLive = true,
  });

  @override
  State<ScanScreen> createState() => _ScanScreenState();
}

class _ScanScreenState extends State<ScanScreen> {
  late CameraStatus _status = widget.initialStatus;
  late bool _live = widget.startLive;
  final _photos = <PhotoSlot, FootPhoto>{};
  final _ageController = TextEditingController();
  PhotoSlot? _capturing;
  bool _analyzing = false;
  bool _statusFailed = false;
  String _message =
      'Place the foot on the glass, switch the LED on, then capture LED on.';
  String? _error;
  Timer? _poll;

  bool get _busy => _capturing != null || _analyzing;

  @override
  void initState() {
    super.initState();
    AppPreferences.getAge().then((age) {
      if (mounted && _ageController.text.isEmpty) {
        _ageController.text = '$age';
      }
    });
    if (widget.pollStatus) {
      _poll = Timer.periodic(const Duration(seconds: 5), (_) => _refresh());
    }
  }

  @override
  void dispose() {
    _poll?.cancel();
    _ageController.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    try {
      final status = await widget.api.getStatus();
      if (mounted) {
        setState(() {
          _status = status;
          _statusFailed = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _statusFailed = true);
    }
  }

  Future<void> _capture(PhotoSlot slot) async {
    setState(() {
      _capturing = slot;
      _error = null;
      _message = 'Capturing the ${slot.label} photo…';
    });
    try {
      final frames = await AppPreferences.getCaptureFrames();
      final photo = await widget.api.capturePhoto(frames: frames);
      if (!mounted) return;
      setState(() {
        _photos[slot] = photo;
        _message = switch (slot) {
          PhotoSlot.ledOn =>
            'LED-on photo captured. Tap Analyse footprint, or also capture '
                'LED off (backup) without moving the foot.',
          PhotoSlot.ledOff when _photos.containsKey(PhotoSlot.ledOn) =>
            'LED-off photo captured. It is only used if the LED colour alone '
                'cannot be separated. Tap Analyse footprint.',
          PhotoSlot.ledOff =>
            'LED-off photo captured. Switch the LED on without moving the foot, '
                'then capture LED on.',
        };
      });
      HapticFeedback.lightImpact();
    } on PiCameraException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _capturing = null);
    }
  }

  int? _readAge() {
    final age = int.tryParse(_ageController.text.trim());
    if (age == null || age < _status.minAge || age > _status.maxAge) {
      return null;
    }
    return age;
  }

  Future<void> _analyze() async {
    final off = _photos[PhotoSlot.ledOff];
    final on = _photos[PhotoSlot.ledOn];
    if (on == null) return;
    final age = _readAge();
    if (age == null) {
      setState(
        () => _error =
            'Enter an age between ${_status.minAge} and ${_status.maxAge} years.',
      );
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _analyzing = true;
      _error = null;
    });
    try {
      await AppPreferences.setAge(age);
      final result = await widget.api.analyze(ledOff: off, ledOn: on, age: age);
      if (!mounted) return;
      setState(() => _analyzing = false);
      final action = await _pushWithoutLive<RetakeAction>(
        MaterialPageRoute(
          builder: (_) => ResultScreen(
            api: widget.api,
            ledOff: off,
            ledOn: on,
            initialResult: result,
          ),
        ),
      );
      if (!mounted) return;
      if (action == RetakeAction.retakeBoth) {
        setState(() {
          _photos.clear();
          _message =
              'Retaking the photos. Switch the LED on, then capture LED on.';
        });
      } else if (action == RetakeAction.keepPhotos) {
        setState(
          () => _message =
              'The photos are kept. Recapture the one that went wrong, then analyse again.',
        );
      }
    } on PiCameraException catch (e) {
      if (mounted) {
        setState(() {
          _error = e.noFootprint
              ? '${e.message}\n\nTip: check that the LED is on and the foot is pressed on the glass, '
                    'then recapture LED on. With a white LED, also capture LED off.'
              : e.message;
        });
      }
    } finally {
      if (mounted) setState(() => _analyzing = false);
    }
  }

  /// Stops the live view while another screen is open, so the MJPEG stream
  /// does not keep running in the background.
  Future<T?> _pushWithoutLive<T>(Route<T> route) async {
    final wasLive = _live;
    setState(() => _live = false);
    final result = await Navigator.of(context).push(route);
    if (mounted) setState(() => _live = wasLive);
    return result;
  }

  Future<void> _openSettings() async {
    final changePi = await _pushWithoutLive<bool>(
      MaterialPageRoute(
        builder: (_) => SettingsScreen(
          api: widget.api,
          status: _status,
          onStatusChanged: (status) {
            if (mounted) {
              setState(() => _status = _status.mergeCameraState(status));
            }
          },
        ),
      ),
    );
    if (changePi == true) widget.onChangePi();
  }

  @override
  Widget build(BuildContext context) {
    final cameraReady = _status.ok && !_statusFailed;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Pi FootScan'),
        actions: [
          Center(
            child: StatusPill(
              isConnected: cameraReady,
              label: cameraReady
                  ? 'Camera ready'
                  : (_statusFailed ? 'Pi offline' : 'Camera not ready'),
            ),
          ),
          IconButton(
            tooltip: 'Settings',
            onPressed: _openSettings,
            icon: const Icon(Icons.settings_outlined),
          ),
        ],
      ),
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final wide = constraints.maxWidth >= 720;
            final preview = _previewCard();
            final controls = Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _slots(),
                const SizedBox(height: 14),
                _analyzeCard(),
                const SizedBox(height: 14),
                const _GuideCard(),
              ],
            );
            return ListView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 28),
              children: [
                if (wide)
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: preview),
                      const SizedBox(width: 16),
                      Expanded(child: controls),
                    ],
                  )
                else ...[
                  preview,
                  const SizedBox(height: 14),
                  controls,
                ],
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _previewCard() {
    final lastPhoto = _photos[PhotoSlot.ledOn] ?? _photos[PhotoSlot.ledOff];
    return Card(
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AspectRatio(
            aspectRatio: 4 / 3,
            child: _live
                ? MjpegView(streamUrl: widget.api.streamUrl)
                : ColoredBox(
                    color: AppColors.preview,
                    child: lastPhoto != null
                        ? Image.memory(lastPhoto.bytes, fit: BoxFit.contain)
                        : const Center(
                            child: Text(
                              'Live view is off',
                              style: TextStyle(color: Colors.white70),
                            ),
                          ),
                  ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 12,
                  runSpacing: 6,
                  children: [
                    OutlinedButton.icon(
                      onPressed: () => setState(() => _live = !_live),
                      icon: Icon(
                        _live
                            ? Icons.videocam_off_outlined
                            : Icons.videocam_outlined,
                        size: 18,
                      ),
                      label: Text(_live ? 'Stop live view' : 'Start live view'),
                    ),
                    if (_status.width > 0)
                      Text(
                        '${_status.resolution} · ${_status.fps.toStringAsFixed(0)} fps',
                        style: const TextStyle(
                          color: AppColors.muted,
                          fontSize: 12,
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                Text(
                  _message,
                  style: const TextStyle(
                    color: AppColors.muted,
                    fontSize: 13,
                    height: 1.4,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _slots() {
    final on = _slotCard(PhotoSlot.ledOn, 1);
    final off = _slotCard(PhotoSlot.ledOff, 2);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(child: on),
        const SizedBox(width: 12),
        Expanded(child: off),
      ],
    );
  }

  Widget _slotCard(PhotoSlot slot, int number) {
    final photo = _photos[slot];
    // LED on is required (highlighted until captured); LED off is optional.
    final isNext = slot == PhotoSlot.ledOn && photo == null;
    final capturing = _capturing == slot;
    final label = '${photo == null ? 'Capture' : 'Recapture'} ${slot.label}';
    final icon = capturing
        ? const SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(strokeWidth: 2),
          )
        : const Icon(Icons.camera_alt_outlined, size: 18);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                CircleAvatar(
                  radius: 12,
                  backgroundColor: AppColors.ink,
                  child: Text(
                    '$number',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  slot.label,
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              slot.hint,
              style: const TextStyle(color: AppColors.muted, fontSize: 11),
            ),
            const SizedBox(height: 10),
            ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: AspectRatio(
                aspectRatio: 4 / 3,
                child: photo != null
                    ? Image.memory(photo.bytes, fit: BoxFit.cover)
                    : Container(
                        color: AppColors.surfaceAlt,
                        alignment: Alignment.center,
                        child: const Icon(
                          Icons.image_outlined,
                          color: AppColors.line,
                          size: 36,
                        ),
                      ),
              ),
            ),
            const SizedBox(height: 10),
            if (isNext)
              FilledButton.icon(
                onPressed: _busy ? null : () => _capture(slot),
                icon: icon,
                label: Text(label, overflow: TextOverflow.ellipsis),
              )
            else
              OutlinedButton.icon(
                onPressed: _busy ? null : () => _capture(slot),
                icon: icon,
                label: Text(label, overflow: TextOverflow.ellipsis),
              ),
          ],
        ),
      ),
    );
  }

  Widget _analyzeCard() {
    final ready = _photos.containsKey(PhotoSlot.ledOn);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 110,
                  child: TextField(
                    controller: _ageController,
                    keyboardType: TextInputType.number,
                    inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                    decoration: const InputDecoration(
                      labelText: 'Age',
                      suffixText: 'yrs',
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: SizedBox(
                    height: 56,
                    child: FilledButton.icon(
                      onPressed: ready && !_busy ? _analyze : null,
                      icon: _analyzing
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Icon(Icons.analytics_outlined),
                      label: Text(
                        _analyzing ? 'Analysing…' : 'Analyse footprint',
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            const Text(
              'The age selects the reference range for the Arch Index.',
              style: TextStyle(color: AppColors.muted, fontSize: 12),
            ),
            if (_photos.isNotEmpty && !_busy)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  onPressed: () => setState(() {
                    _photos.clear();
                    _error = null;
                    _message =
                        'Photos cleared. Switch the LED on, then capture LED on.';
                  }),
                  child: const Text('Clear photos'),
                ),
              ),
            if (_error != null) ...[
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: AppColors.dangerBg,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  _error!,
                  style: const TextStyle(
                    color: AppColors.danger,
                    fontSize: 13,
                    height: 1.4,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _GuideCard extends StatelessWidget {
  const _GuideCard();

  @override
  Widget build(BuildContext context) {
    const steps = [
      (
        'Foot on the glass, LED on',
        'Stand naturally with your weight on the measured foot. Only the parts '
            'touching the glass should glow in the LED colour (any colour).',
      ),
      (
        'Optional: LED off, don\'t move',
        'A second photo with the LED off is a backup; it is needed for a white LED.',
      ),
      ('Whole foot in frame', 'Leave a margin around the heel and toes.'),
    ];
    return Card(
      color: AppColors.surfaceAlt,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'How to take a good photo',
              style: TextStyle(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 10),
            for (final (index, step) in steps.indexed)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    CircleAvatar(
                      radius: 11,
                      backgroundColor: AppColors.mint,
                      child: Text(
                        '${index + 1}',
                        style: const TextStyle(
                          color: AppColors.green,
                          fontSize: 11,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text.rich(
                        TextSpan(
                          children: [
                            TextSpan(
                              text: '${step.$1}\n',
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                                color: AppColors.ink,
                              ),
                            ),
                            TextSpan(text: step.$2),
                          ],
                        ),
                        style: const TextStyle(
                          color: AppColors.muted,
                          fontSize: 12,
                          height: 1.4,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}
