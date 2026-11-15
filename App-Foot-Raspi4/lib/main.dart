import 'package:flutter/material.dart';

import 'models/camera_status.dart';
import 'screens/connect_screen.dart';
import 'screens/scan_screen.dart';
import 'services/app_preferences.dart';
import 'services/pi_camera_api.dart';
import 'theme/app_theme.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const FootScanApp());
}

class FootScanApp extends StatelessWidget {
  final PiCameraApi? initialApi;
  final CameraStatus? initialStatus;

  const FootScanApp({super.key, this.initialApi, this.initialStatus});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Pi FootScan',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light,
      home: AppShell(initialApi: initialApi, initialStatus: initialStatus),
    );
  }
}

/// Shows the connect screen until a FootScan Pi answers, then the scan screen.
class AppShell extends StatefulWidget {
  final PiCameraApi? initialApi;
  final CameraStatus? initialStatus;

  const AppShell({super.key, this.initialApi, this.initialStatus});

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  PiCameraApi? _api;
  CameraStatus? _status;
  bool _starting = true;

  @override
  void initState() {
    super.initState();
    if (widget.initialApi != null && widget.initialStatus != null) {
      _api = widget.initialApi;
      _status = widget.initialStatus;
      _starting = false;
    } else {
      _autoConnect();
    }
  }

  Future<void> _autoConnect() async {
    final url = await AppPreferences.getBaseUrl();
    try {
      final api = PiCameraApi(url);
      await api.initialize();
      final status = await api.getStatus();
      if (!mounted) return;
      setState(() {
        if (status.ok && status.supportsAnalysis) {
          _api = api;
          _status = status;
        }
        _starting = false;
      });
    } catch (_) {
      if (mounted) setState(() => _starting = false);
    }
  }

  void _connected(PiCameraApi api, CameraStatus status) {
    setState(() {
      _api = api;
      _status = status;
    });
  }

  void _disconnect() {
    setState(() {
      _api = null;
      _status = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_starting) {
      return const Scaffold(
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              CircularProgressIndicator(),
              SizedBox(height: 16),
              Text('Connecting to the Raspberry Pi…'),
            ],
          ),
        ),
      );
    }
    final api = _api;
    final status = _status;
    if (api == null || status == null) {
      return ConnectScreen(onConnected: _connected);
    }
    return ScanScreen(
      key: ValueKey(api.baseUrl),
      api: api,
      initialStatus: status,
      onChangePi: _disconnect,
    );
  }
}
