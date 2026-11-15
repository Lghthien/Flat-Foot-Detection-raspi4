import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

enum MjpegStreamState {
  connecting,
  streaming,
  reconnecting,
  disconnected,
  error,
}

class MjpegStreamClient {
  final String streamUrl;
  final void Function(MjpegStreamState state, String? error)? onStateChanged;

  HttpClient? _httpClient;
  StreamSubscription<List<int>>? _streamSubscription;
  Timer? _reconnectTimer;
  final StreamController<Uint8List> _frameController =
      StreamController<Uint8List>.broadcast();

  bool _isDisposed = false;
  bool _shouldRun = false;
  int _reconnectCount = 0;
  static const int maxReconnectAttempts = 5;

  Stream<Uint8List> get frameStream => _frameController.stream;

  MjpegStreamClient({required this.streamUrl, this.onStateChanged});

  void start() {
    if (_isDisposed) return;
    _shouldRun = true;
    _reconnectCount = 0;
    _connect();
  }

  void stop({bool notify = true}) {
    _shouldRun = false;
    _cleanupConnection();
    if (notify) {
      _notifyState(MjpegStreamState.disconnected);
    }
  }

  void dispose() {
    _isDisposed = true;
    stop(notify: false);
    _frameController.close();
  }

  void _notifyState(MjpegStreamState state, [String? error]) {
    if (!_isDisposed && onStateChanged != null) {
      onStateChanged!(state, error);
    }
  }

  Future<void> _connect() async {
    if (!_shouldRun || _isDisposed) return;

    _cleanupConnection();
    _notifyState(
      _reconnectCount == 0
          ? MjpegStreamState.connecting
          : MjpegStreamState.reconnecting,
    );

    try {
      _httpClient = HttpClient()
        ..connectionTimeout = const Duration(seconds: 5);

      final uri = Uri.parse(streamUrl);
      final request = await _httpClient!.getUrl(uri);
      request.headers.set(
        HttpHeaders.acceptHeader,
        'multipart/x-mixed-replace',
      );

      final response = await request.close();
      if (response.statusCode != 200) {
        throw HttpException(
          'Stream returned status ${response.statusCode}',
          uri: uri,
        );
      }

      _reconnectCount = 0;
      _notifyState(MjpegStreamState.streaming);

      final buffer = <int>[];
      const int soi1 = 0xFF;
      const int soi2 = 0xD8;
      const int eoi1 = 0xFF;
      const int eoi2 = 0xD9;

      _streamSubscription = response.listen(
        (chunk) {
          if (!_shouldRun || _isDisposed) return;
          buffer.addAll(chunk);

          while (true) {
            final startIdx = _findSequence(buffer, soi1, soi2);
            if (startIdx == -1) {
              if (buffer.length > 512 * 1024) {
                // Buffer overflow protection: keep only recent slice
                buffer.removeRange(0, buffer.length - 1024);
              }
              break;
            }

            final endIdx = _findSequence(buffer, eoi1, eoi2, startIdx + 2);
            if (endIdx == -1) {
              // Wait for more data if image is incomplete
              if (startIdx > 0) {
                buffer.removeRange(0, startIdx);
              }
              break;
            }

            final frameBytes = Uint8List.fromList(
              buffer.sublist(startIdx, endIdx + 2),
            );
            buffer.removeRange(0, endIdx + 2);

            if (!_frameController.isClosed) {
              _frameController.add(frameBytes);
            }
          }
        },
        onError: (err) {
          _handleDisconnect('Stream error: $err');
        },
        onDone: () {
          _handleDisconnect('Stream disconnected by server');
        },
        cancelOnError: true,
      );
    } catch (e) {
      _handleDisconnect('Connection failed: $e');
    }
  }

  int _findSequence(List<int> data, int b1, int b2, [int startIndex = 0]) {
    for (int i = startIndex; i < data.length - 1; i++) {
      if (data[i] == b1 && data[i + 1] == b2) {
        return i;
      }
    }
    return -1;
  }

  void _cleanupConnection() {
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _streamSubscription?.cancel();
    _streamSubscription = null;
    _httpClient?.close(force: true);
    _httpClient = null;
  }

  void _handleDisconnect(String reason) {
    _cleanupConnection();
    if (!_shouldRun || _isDisposed) return;

    if (_reconnectCount < maxReconnectAttempts) {
      _reconnectCount++;
      _notifyState(
        MjpegStreamState.reconnecting,
        '$reason. Retrying ($_reconnectCount/$maxReconnectAttempts)...',
      );
      final delaySeconds = (_reconnectCount * 1.5).toInt();
      _reconnectTimer = Timer(Duration(seconds: delaySeconds), () {
        if (_shouldRun && !_isDisposed) {
          _connect();
        }
      });
    } else {
      _notifyState(MjpegStreamState.error, '$reason. Tap retry to reconnect.');
    }
  }
}
