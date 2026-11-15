import 'package:flutter/material.dart';

import '../models/camera_status.dart';
import '../services/app_preferences.dart';
import '../services/pi_camera_api.dart';
import '../theme/app_theme.dart';

class ConnectScreen extends StatefulWidget {
  final void Function(PiCameraApi api, CameraStatus status) onConnected;

  /// Builds the API client; tests replace it with a mocked one.
  final PiCameraApi Function(String baseUrl) apiFactory;

  const ConnectScreen({
    super.key,
    required this.onConnected,
    this.apiFactory = _defaultApi,
  });

  static PiCameraApi _defaultApi(String baseUrl) => PiCameraApi(baseUrl);

  @override
  State<ConnectScreen> createState() => _ConnectScreenState();
}

class _ConnectScreenState extends State<ConnectScreen> {
  final _urlController = TextEditingController();
  bool _loading = false;
  String? _message;
  bool _messageIsError = false;

  @override
  void initState() {
    super.initState();
    AppPreferences.getBaseUrl().then((url) {
      if (mounted && _urlController.text.isEmpty) _urlController.text = url;
    });
  }

  @override
  void dispose() {
    _urlController.dispose();
    super.dispose();
  }

  void _show(String message, {bool error = true}) {
    setState(() {
      _message = message;
      _messageIsError = error;
    });
  }

  Future<void> _connect() async {
    final raw = _urlController.text.trim();
    if (!AppPreferences.isValidUrl(raw)) {
      _show('Enter the Pi address, for example http://192.168.1.31:8000');
      return;
    }
    final url = AppPreferences.normalizeUrl(raw);
    _urlController.text = url;
    setState(() => _loading = true);
    _show('Connecting to $url…', error: false);

    try {
      final api = widget.apiFactory(url);
      await api.initialize();
      final status = await api.getStatus();
      if (!mounted) return;
      if (!status.supportsAnalysis) {
        _show(
          'This Pi runs an older camera server without foot analysis. '
          'Update the Pi FootScan project on the Raspberry Pi.',
        );
        return;
      }
      await AppPreferences.setBaseUrl(url);
      if (!status.ok) {
        _show(
          'The Pi answered, but the camera is not ready: '
          '${status.error.isNotEmpty ? status.error : 'no frames yet'}. '
          'Check the USB camera and try again.',
        );
        return;
      }
      widget.onConnected(api, status);
    } catch (e) {
      if (mounted) _show('$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Connect to the Pi')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 20, 16, 24),
          children: [
            const _Brand(),
            const SizedBox(height: 22),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(18),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Text(
                      'Raspberry Pi address',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 4),
                    const Text(
                      'The phone and the Pi must be on the same Wi-Fi or hotspot.',
                      style: TextStyle(color: AppColors.muted, fontSize: 13),
                    ),
                    const SizedBox(height: 14),
                    TextField(
                      controller: _urlController,
                      keyboardType: TextInputType.url,
                      autocorrect: false,
                      textInputAction: TextInputAction.go,
                      onSubmitted: (_) => _loading ? null : _connect(),
                      decoration: const InputDecoration(
                        labelText: 'Base URL',
                        hintText: 'http://192.168.1.31:8000',
                        prefixIcon: Icon(Icons.link_rounded),
                      ),
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      children: [
                        for (final preset in const [
                          'http://192.168.1.31:8000',
                          'http://192.168.4.1:8000',
                          'http://raspberrypi.local:8000',
                        ])
                          ActionChip(
                            label: Text(preset.replaceFirst('http://', '')),
                            onPressed: () => _urlController.text = preset,
                          ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    FilledButton.icon(
                      onPressed: _loading ? null : _connect,
                      icon: _loading
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Icon(Icons.wifi_rounded),
                      label: Text(_loading ? 'Connecting…' : 'Connect'),
                    ),
                  ],
                ),
              ),
            ),
            if (_message != null) ...[
              const SizedBox(height: 14),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: _messageIsError ? AppColors.dangerBg : AppColors.mint,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Text(
                  _message!,
                  style: TextStyle(
                    color: _messageIsError
                        ? AppColors.danger
                        : AppColors.greenDark,
                    fontSize: 13,
                    height: 1.4,
                  ),
                ),
              ),
            ],
            const SizedBox(height: 18),
            const Text(
              'The Pi has no login and uses plain HTTP: use it only on a private, '
              'trusted network. Photos stay between this phone and the Pi; '
              'nothing is saved on the Pi.',
              style: TextStyle(
                color: AppColors.muted,
                fontSize: 12,
                height: 1.5,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Brand extends StatelessWidget {
  const _Brand();

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Container(
          width: 48,
          height: 48,
          decoration: BoxDecoration(
            color: AppColors.green,
            borderRadius: BorderRadius.circular(14),
          ),
          child: const Icon(
            Icons.directions_walk_rounded,
            color: Colors.white,
            size: 26,
          ),
        ),
        const SizedBox(width: 14),
        const Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Pi FootScan',
                style: TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.4,
                ),
              ),
              Text(
                'Footprint capture and Arch Index analysis',
                style: TextStyle(color: AppColors.muted, fontSize: 13),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
