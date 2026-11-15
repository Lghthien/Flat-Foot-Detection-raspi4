import 'package:flutter/material.dart';

import '../models/camera_status.dart';
import '../services/app_preferences.dart';
import '../services/pi_camera_api.dart';
import '../theme/app_theme.dart';

/// Pops with `true` when the user wants to connect to a different Pi.
class SettingsScreen extends StatefulWidget {
  final PiCameraApi api;
  final CameraStatus status;
  final ValueChanged<CameraStatus> onStatusChanged;

  const SettingsScreen({
    super.key,
    required this.api,
    required this.status,
    required this.onStatusChanged,
  });

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late CameraOrientation _orientation = widget.status.orientation;
  bool _saving = false;
  int? _frames; // null = Pi default
  bool _framesLoaded = false;

  @override
  void initState() {
    super.initState();
    AppPreferences.getCaptureFrames().then((frames) {
      if (mounted) {
        setState(() {
          _frames = frames;
          _framesLoaded = true;
        });
      }
    });
  }

  Future<void> _change(Map<String, Object> patch) async {
    setState(() => _saving = true);
    try {
      final status = await widget.api.updateSettings(patch);
      if (!mounted) return;
      setState(() => _orientation = status.orientation);
      widget.onStatusChanged(status);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Camera ${status.orientation.describe()}.')),
      );
    } on PiCameraException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final defaultFrames = widget.status.defaultCaptureFrames;
    final frames = _frames ?? defaultFrames;
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 28),
          children: [
            _Section(
              title: 'Raspberry Pi',
              children: [
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.memory_rounded),
                  title: Text(widget.api.baseUrl),
                  subtitle: Text(
                    widget.status.ok
                        ? 'Camera ${widget.status.resolution} · API v${widget.status.apiVersion}'
                        : 'Camera not ready',
                  ),
                ),
                OutlinedButton.icon(
                  onPressed: () => Navigator.of(context).pop(true),
                  icon: const Icon(Icons.swap_horiz_rounded),
                  label: const Text('Connect to another Pi'),
                ),
              ],
            ),
            const SizedBox(height: 14),
            _Section(
              title: 'Image orientation',
              subtitle:
                  'Applied on the Pi to the live view and to every photo. Set it once so '
                  'the foot appears upright; keep it unchanged between the two photos.',
              children: [
                Text(
                  'Current: ${_orientation.describe()}',
                  style: const TextStyle(color: AppColors.muted, fontSize: 13),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    OutlinedButton.icon(
                      onPressed: _saving
                          ? null
                          : () =>
                                _change({'rotate': _orientation.nextRotation}),
                      icon: const Icon(Icons.rotate_90_degrees_cw_outlined),
                      label: const Text('Rotate 90°'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _saving
                          ? null
                          : () => _change({'flip_h': !_orientation.flipH}),
                      icon: const Icon(Icons.flip_rounded),
                      label: const Text('Mirror'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _saving
                          ? null
                          : () => _change({'flip_v': !_orientation.flipV}),
                      icon: const Icon(Icons.flip_rounded),
                      label: const Text('Flip'),
                    ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 14),
            _Section(
              title: 'Photo noise reduction',
              subtitle:
                  'Each photo is the per-pixel median of several camera frames. More frames '
                  'give a cleaner photo but the foot must stay still longer.',
              children: [
                if (_framesLoaded) ...[
                  Row(
                    children: [
                      Expanded(
                        child: Slider(
                          value: frames.toDouble(),
                          min: 1,
                          max: 15,
                          divisions: 14,
                          label: '$frames',
                          onChanged: (value) =>
                              setState(() => _frames = value.round()),
                          onChangeEnd: (value) =>
                              AppPreferences.setCaptureFrames(value.round()),
                        ),
                      ),
                      SizedBox(
                        width: 72,
                        child: Text(
                          '$frames frame${frames == 1 ? '' : 's'}',
                          textAlign: TextAlign.end,
                        ),
                      ),
                    ],
                  ),
                  if (_frames != null)
                    TextButton(
                      onPressed: () {
                        setState(() => _frames = null);
                        AppPreferences.setCaptureFrames(null);
                      },
                      child: Text('Use the Pi default ($defaultFrames)'),
                    ),
                ],
              ],
            ),
            const SizedBox(height: 14),
            const _Section(
              title: 'About',
              children: [
                Text(
                  'Pi FootScan captures an LED-off and an LED-on photo of the foot on the glass. '
                  'The Raspberry Pi finds the contact area of the sole, splits it into heel, '
                  'midfoot and forefoot, and computes the Arch Index (midfoot ÷ total). '
                  'Adults: below 0.21 high arch, 0.21–0.26 normal, above 0.26 flat foot; '
                  'ages 4–18 use an age reference ±5%.\n\n'
                  'Photos are not stored on the Pi. The Pi has no login, so use it only on a '
                  'private network. The result is a screening aid, not a diagnosis.',
                  style: TextStyle(
                    color: AppColors.muted,
                    fontSize: 13,
                    height: 1.5,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _Section extends StatelessWidget {
  final String title;
  final String? subtitle;
  final List<Widget> children;

  const _Section({required this.title, this.subtitle, required this.children});

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              title,
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
            ),
            if (subtitle != null) ...[
              const SizedBox(height: 4),
              Text(
                subtitle!,
                style: const TextStyle(
                  color: AppColors.muted,
                  fontSize: 12,
                  height: 1.4,
                ),
              ),
            ],
            const SizedBox(height: 12),
            ...children,
          ],
        ),
      ),
    );
  }
}
