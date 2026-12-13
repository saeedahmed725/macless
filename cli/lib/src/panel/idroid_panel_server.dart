import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'idroid_panel_protocol.dart';
import 'panel_html.dart';

final class _PanelClient {
  _PanelClient(this.socket);

  final WebSocket socket;
  bool awaitingAck = true;
  bool halfScale = true;
  int lastSentSeq = -1;
}

/// Pure-Dart HTTP + WebSocket bridge for `ikernel`'s native `27042` panel link.
///
/// Dual-channel low-latency architecture:
/// - **Video channel:** connects to on-device `MaclessRelay` (`relayPort`,
///   hardware-compressed ~50 KB JPEG frames) when available, or falls back to
///   direct raw `IDFB` frames from `panelHost:panelPort`.
/// - **Input channel:** dedicated TCP socket to `panelHost:panelPort` with
///   `IDNP=1` (`noPictures`) so touches, swipes, and HID keys fly straight into
///   `ikernel` with <2 ms latency and never queue behind video frames.
final class IDroidPanelServer {
  IDroidPanelServer({
    required this.panelHost,
    required this.panelPort,
    this.relayPort,
    this.webHost = '127.0.0.1',
    this.webPort = 8742,
    this.onLog,
  });

  final String panelHost;
  final int panelPort;

  /// When non-null, video frames are streamed from on-device `MaclessRelay`
  /// on `127.0.0.1:<relayPort>` as compressed JPEG (~200x less USB traffic).
  final int? relayPort;

  final String webHost;
  final int webPort;
  final void Function(String message)? onLog;

  HttpServer? _httpServer;
  Socket? _videoSocket;
  Socket? _inputSocket;
  bool _stopped = false;
  bool _videoConnected = false;

  final _rawDecoder = IDroidPanelDecoder();
  final _relayDecoder = MaclessRelayDecoder();
  final _clients = <_PanelClient>{};

  IDroidFrameEvent? _latestRawFrame;
  IDroidJpegFrameEvent? _latestJpegFrame;
  Uint8List? _cachedJpegPayload;
  int _cachedJpegSeq = -1;
  Uint8List? _cachedFullRawPayload;
  Uint8List? _cachedHalfRawPayload;
  int _cachedFullRawSeq = -1;
  int _cachedHalfRawSeq = -1;
  IDroidPowerEvent? _latestPower;

  int _relayScaleDiv = 2;
  int _relayQuality = 78;

  bool get isTurboRelay => relayPort != null;
  Uri get url => Uri.parse('http://$webHost:${_httpServer?.port ?? webPort}');

  /// Starts the local web server and connects video + dedicated input channels.
  Future<Uri> start() async {
    try {
      _httpServer = await HttpServer.bind(webHost, webPort);
    } on SocketException {
      _httpServer = await HttpServer.bind(webHost, 0);
    }
    _httpServer!.listen(_handleHttpRequest);
    unawaited(_inputConnectLoop());
    unawaited(_videoConnectLoop());
    return url;
  }

  /// Stops the server and closes all active sockets.
  Future<void> close() async {
    _stopped = true;
    for (final s in [_videoSocket, _inputSocket]) {
      try {
        s?.destroy();
      } catch (_) {}
    }
    _videoSocket = null;
    _inputSocket = null;
    for (final client in _clients.toList()) {
      try {
        await client.socket.close();
      } catch (_) {}
    }
    _clients.clear();
    await _httpServer?.close(force: true);
    _httpServer = null;
  }

  /// Dedicated input-only socket to `ikernel` (`IDNP=1`) for <2 ms touch/key latency.
  Future<void> _inputConnectLoop() async {
    while (!_stopped) {
      Socket? socket;
      try {
        socket = await Socket.connect(
          panelHost,
          panelPort,
          timeout: const Duration(seconds: 3),
        );
        socket.setOption(SocketOption.tcpNoDelay, true);
        // Tell ikernel never to push display frames on this input-only socket.
        socket.add(encodeNoPicturesPacket(noPictures: true));
        _inputSocket = socket;

        final done = Completer<void>();
        socket.listen(
          (_) {
            // Discard any IDPW/IDSR control messages on the input socket.
          },
          onError: (_) {
            if (!done.isCompleted) done.complete();
          },
          onDone: () {
            if (!done.isCompleted) done.complete();
          },
          cancelOnError: true,
        );
        await done.future;
      } catch (_) {
        // Reconnect silently while iDroid boots/restarts.
      } finally {
        if (identical(_inputSocket, socket)) _inputSocket = null;
        try {
          socket?.destroy();
        } catch (_) {}
      }
      if (!_stopped) {
        await Future<void>.delayed(const Duration(milliseconds: 1000));
      }
    }
  }

  Future<void> _videoConnectLoop() async {
    final targetHost = isTurboRelay ? '127.0.0.1' : panelHost;
    final targetPort = relayPort ?? panelPort;
    var loggedConnect = false;

    while (!_stopped) {
      Socket? socket;
      try {
        socket = await Socket.connect(
          targetHost,
          targetPort,
          timeout: const Duration(seconds: 3),
        );
        socket.setOption(SocketOption.tcpNoDelay, true);
        _videoSocket = socket;
        _videoConnected = true;
        _rawDecoder.reset();
        _relayDecoder.reset();

        if (isTurboRelay) {
          socket.add(
            encodeRelayConfigPacket(
              scaleDiv: _relayScaleDiv,
              quality: _relayQuality,
            ),
          );
        }
        if (!loggedConnect) {
          onLog?.call(
            isTurboRelay
                ? 'Connected to Turbo JPEG relay at $targetHost:$targetPort '
                    '(+ dedicated input socket on $panelHost:$panelPort)'
                : 'Connected to raw iDroid panel link at $targetHost:$targetPort',
          );
          loggedConnect = true;
        }
        _broadcastJson({
          't': 'status',
          'connected': true,
          'turbo': isTurboRelay,
        });

        final done = Completer<void>();
        socket.listen(
          _onVideoData,
          onError: (Object err) {
            onLog?.call('Video link error: $err');
            if (!done.isCompleted) done.complete();
          },
          onDone: () {
            if (!done.isCompleted) done.complete();
          },
          cancelOnError: true,
        );
        await done.future;
      } catch (_) {
        loggedConnect = false;
        if (!_stopped) {
          _broadcastJson({
            't': 'status',
            'connected': false,
            'turbo': isTurboRelay,
            'message': 'Waiting for iDroid ($targetHost:$targetPort)...',
          });
        }
      } finally {
        _videoConnected = false;
        if (identical(_videoSocket, socket)) _videoSocket = null;
        try {
          socket?.destroy();
        } catch (_) {}
      }

      if (!_stopped) {
        await Future<void>.delayed(const Duration(milliseconds: 1000));
      }
    }
  }

  void _onVideoData(Uint8List chunk) {
    final List<IDroidPanelEvent> events;
    try {
      events = isTurboRelay
          ? _relayDecoder.addChunk(chunk)
          : _rawDecoder.addChunk(chunk);
    } on FormatException catch (e) {
      onLog?.call('Panel protocol desync: $e — reconnecting...');
      _videoSocket?.destroy();
      return;
    }

    for (final event in events) {
      switch (event) {
        case IDroidPowerEvent():
          _latestPower = event;
          _broadcastJson({
            't': 'power',
            'on': event.on,
            'hz': event.refreshHz,
          });
        case IDroidJpegFrameEvent():
          final isFirst = _latestJpegFrame == null ||
              _latestJpegFrame!.width != event.width ||
              _latestJpegFrame!.height != event.height;
          _latestJpegFrame = event;
          _cachedJpegPayload = null;
          _cachedJpegSeq = -1;
          if (isFirst) {
            final kb = (event.jpeg.length / 1024).toStringAsFixed(1);
            onLog?.call(
              'Turbo JPEG stream active: ${event.width}x${event.height} '
              '(~${kb} KB/frame)',
            );
          }
          _flushFramesToReadyClients();
        case IDroidFrameEvent():
          final isFirst = _latestRawFrame == null ||
              _latestRawFrame!.width != event.width ||
              _latestRawFrame!.height != event.height;
          _latestRawFrame = event;
          _cachedFullRawPayload = null;
          _cachedHalfRawPayload = null;
          _cachedFullRawSeq = -1;
          _cachedHalfRawSeq = -1;
          if (isFirst) {
            onLog?.call(
              'Receiving raw iDroid framebuffer: ${event.width}x${event.height} '
              '(seq #${event.seq})',
            );
          }
          _flushFramesToReadyClients();
      }
    }
  }

  Future<void> _handleHttpRequest(HttpRequest req) async {
    if (req.uri.path == '/ws' && WebSocketTransformer.isUpgradeRequest(req)) {
      // Disable permessage-deflate: frames are already JPEG-compressed or raw
      // localhost RGBA; zlib adds CPU latency with zero benefit.
      final ws = await WebSocketTransformer.upgrade(
        req,
        compression: CompressionOptions.compressionOff,
      );
      _attachClient(ws);
      return;
    }

    if (req.uri.path == '/' || req.uri.path == '/index.html') {
      req.response
        ..statusCode = HttpStatus.ok
        ..headers.contentType = ContentType.html
        ..headers.set('Cache-Control', 'no-store')
        ..write(kPanelHtml);
      await req.response.close();
      return;
    }

    req.response.statusCode = HttpStatus.notFound;
    await req.response.close();
  }

  void _attachClient(WebSocket ws) {
    final client = _PanelClient(ws);
    _clients.add(client);
    onLog?.call('Panel viewer connected (${_clients.length} active)');

    _sendJson(client, {
      't': 'status',
      'connected': _videoConnected,
      'turbo': isTurboRelay,
      if (!_videoConnected)
        'message': 'Waiting for iDroid ($panelHost:$panelPort)...',
    });
    if (_latestPower != null) {
      _sendJson(client, {
        't': 'power',
        'on': _latestPower!.on,
        'hz': _latestPower!.refreshHz,
      });
    }

    ws.listen(
      (dynamic raw) {
        if (raw is! String) return;
        _handleClientMessage(client, raw);
      },
      onDone: () => _clients.remove(client),
      onError: (_) => _clients.remove(client),
      cancelOnError: true,
    );
  }

  void _handleClientMessage(_PanelClient client, String raw) {
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (_) {
      return;
    }
    if (decoded is! Map<String, dynamic>) return;

    switch (decoded['t']) {
      case 'ack':
        client.awaitingAck = false;
        _trySendLatestFrame(client);
      case 'config':
        final half = decoded['halfScale'];
        if (half is bool) {
          final changed = half != client.halfScale;
          client.halfScale = half;
          if (isTurboRelay) {
            final newScale = half ? 2 : 1;
            final newQuality = half ? 76 : 84;
            if (newScale != _relayScaleDiv || newQuality != _relayQuality) {
              _relayScaleDiv = newScale;
              _relayQuality = newQuality;
              try {
                _videoSocket?.add(
                  encodeRelayConfigPacket(
                    scaleDiv: _relayScaleDiv,
                    quality: _relayQuality,
                  ),
                );
              } catch (_) {}
            }
          } else if (changed) {
            client.lastSentSeq = -1;
            _trySendLatestFrame(client);
          }
        }
      case 'touch':
        final phase = (decoded['phase'] as num?)?.toInt();
        final x = (decoded['x'] as num?)?.toDouble();
        final y = (decoded['y'] as num?)?.toDouble();
        final finger = (decoded['finger'] as num?)?.toInt() ?? 0;
        if (phase != null && x != null && y != null) {
          _writeInput(encodeTouchPacket(phase: phase, x: x, y: y, finger: finger));
        }
      case 'swipe':
        final x1 = (decoded['x1'] as num?)?.toDouble();
        final y1 = (decoded['y1'] as num?)?.toDouble();
        final x2 = (decoded['x2'] as num?)?.toDouble();
        final y2 = (decoded['y2'] as num?)?.toDouble();
        final ms = (decoded['ms'] as num?)?.toInt() ?? 220;
        if (x1 != null && y1 != null && x2 != null && y2 != null) {
          unawaited(_performSwipe(x1, y1, x2, y2, ms.clamp(40, 2000)));
        }
      case 'key':
        final name = decoded['name'] as String?;
        final usage = switch (name) {
          'power' => IDroidConsumerKey.power,
          'volup' => IDroidConsumerKey.volumeUp,
          'voldown' => IDroidConsumerKey.volumeDown,
          'home' => IDroidConsumerKey.home,
          _ => null,
        };
        if (usage != null) {
          unawaited(_tapConsumerKey(usage));
        }
      case 'hid':
        final page = (decoded['page'] as num?)?.toInt();
        final usage = (decoded['usage'] as num?)?.toInt();
        final down = decoded['down'] as bool?;
        if (page != null && usage != null && down != null) {
          _writeInput(
            encodeKeyPacket(usagePage: page, usage: usage, down: down),
          );
        }
    }
  }

  Future<void> _tapConsumerKey(int usage) async {
    _writeInput(
      encodeKeyPacket(
        usagePage: IDroidConsumerKey.usagePage,
        usage: usage,
        down: true,
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 60));
    _writeInput(
      encodeKeyPacket(
        usagePage: IDroidConsumerKey.usagePage,
        usage: usage,
        down: false,
      ),
    );
  }

  Future<void> _performSwipe(
    double x1,
    double y1,
    double x2,
    double y2,
    int durationMs,
  ) async {
    final steps = (durationMs ~/ 12).clamp(4, 60);
    final stepDelay = Duration(milliseconds: (durationMs ~/ steps).clamp(4, 50));
    _writeInput(encodeTouchPacket(phase: IDroidTouchPhase.down, x: x1, y: y1));
    for (var k = 1; k <= steps; k++) {
      await Future<void>.delayed(stepDelay);
      final t = k / steps;
      _writeInput(
        encodeTouchPacket(
          phase: IDroidTouchPhase.move,
          x: x1 + (x2 - x1) * t,
          y: y1 + (y2 - y1) * t,
        ),
      );
    }
    _writeInput(encodeTouchPacket(phase: IDroidTouchPhase.up, x: x2, y: y2));
  }

  void _writeInput(Uint8List bytes) {
    // Prefer dedicated zero-latency IDNP input socket; fall back to video socket
    // only in non-relay raw mode.
    final sock = _inputSocket ?? (isTurboRelay ? null : _videoSocket);
    if (sock == null) return;
    try {
      sock.add(bytes);
    } catch (_) {}
  }

  void _flushFramesToReadyClients() {
    for (final client in _clients.toList()) {
      _trySendLatestFrame(client);
    }
  }

  void _trySendLatestFrame(_PanelClient client) {
    if (client.awaitingAck) return;

    if (isTurboRelay) {
      final frame = _latestJpegFrame;
      if (frame == null || client.lastSentSeq == frame.seq) return;
      if (_cachedJpegSeq != frame.seq || _cachedJpegPayload == null) {
        _cachedJpegPayload = encodeWebSocketJpegFrame(frame);
        _cachedJpegSeq = frame.seq;
      }
      _deliverFrame(client, frame.seq, _cachedJpegPayload!);
      return;
    }

    final frame = _latestRawFrame;
    if (frame == null || client.lastSentSeq == frame.seq) return;
    final Uint8List payload;
    if (client.halfScale) {
      if (_cachedHalfRawSeq != frame.seq || _cachedHalfRawPayload == null) {
        _cachedHalfRawPayload = encodeWebSocketFrame(frame, halfScale: true);
        _cachedHalfRawSeq = frame.seq;
      }
      payload = _cachedHalfRawPayload!;
    } else {
      if (_cachedFullRawSeq != frame.seq || _cachedFullRawPayload == null) {
        _cachedFullRawPayload = encodeWebSocketFrame(frame, halfScale: false);
        _cachedFullRawSeq = frame.seq;
      }
      payload = _cachedFullRawPayload!;
    }
    _deliverFrame(client, frame.seq, payload);
  }

  void _deliverFrame(_PanelClient client, int seq, Uint8List payload) {
    try {
      if (client.socket.readyState != WebSocket.open) {
        _clients.remove(client);
        return;
      }
      client.awaitingAck = true;
      client.lastSentSeq = seq;
      client.socket.add(payload);
    } catch (_) {
      _clients.remove(client);
    }
  }

  void _broadcastJson(Map<String, Object?> payload) {
    final encoded = jsonEncode(payload);
    for (final client in _clients.toList()) {
      try {
        client.socket.add(encoded);
      } catch (_) {
        _clients.remove(client);
      }
    }
  }

  void _sendJson(_PanelClient client, Map<String, Object?> payload) {
    try {
      client.socket.add(jsonEncode(payload));
    } catch (_) {
      _clients.remove(client);
    }
  }
}
