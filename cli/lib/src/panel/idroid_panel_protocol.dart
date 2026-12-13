import 'dart:typed_data';

/// Wire protocol magic constants for `tiann/iDroid`'s `ikernel` panel link
/// (TCP `127.0.0.1:27042`, little-endian).
abstract final class IDroidPanelMagic {
  /// `'IDFB'` — Framebuffer packet: header `[magic, width, height, seq]`
  /// followed by `width * height * 4` raw RGBA8888 bytes.
  static const int frame = 0x42464449;

  /// `'IDPW'` — Display power state: `[magic, on, refreshHz, reserved]`.
  static const int power = 0x57504449;

  /// `'IDSR'` — Motion sensor rate hint: `[magic, rate, enabled, reserved]`.
  static const int sensorRate = 0x52534449;

  /// `'IDTC'` — Touch input (client -> server): `[magic, finger, phase, x, y]`.
  static const int touch = 0x43544449;

  /// `'IDKY'` — HID key/button input (client -> server):
  /// `[magic, usagePage, usage, down, reserved]`.
  static const int key = 0x594B4449;

  /// `'IDNP'` — Suppress GPU-host pictures on this socket so it acts as a
  /// zero-latency input-only channel: `[magic, 1, 0, 0, 0]`.
  static const int noPictures = 0x504E4449;

  /// `'IDCR'` — Digital Crown / wheel event (client -> server).
  static const int wheel = 0x52434449;

  /// `'IDAU'` — Audio stream header on port `27043`.
  static const int audio = 0x55414449;
}

/// Wire protocol magic constants for Macless's on-device Turbo JPEG relay
/// (`relay/MaclessRelay.java`) and browser WebSocket binary frame tags.
abstract final class MaclessRelayMagic {
  /// `'MJPG'` — Compressed JPEG frame: `[magic, width, height, jpegByteLen]`.
  static const int jpeg = 0x47504A4D;

  /// `'MPWR'` — Relayed power update: `[magic, on, refreshHz, 0]`.
  static const int power = 0x5257504D;

  /// `'MCFG'` — Host -> relay config (12 bytes): `[magic, scaleDiv, quality]`.
  static const int config = 0x4746434D;

  /// `'RGBA'` — Browser WebSocket tag for raw RGBA8888 fallback frames.
  static const int wsRgba = 0x41424752;
}

/// Standard HID Consumer Page (`0x0C`) usages accepted by `ikernel`.
abstract final class IDroidConsumerKey {
  static const int usagePage = 0x0C;
  static const int power = 0x30;
  static const int home = 0x40;
  static const int volumeUp = 0xE9;
  static const int volumeDown = 0xEA;
}

/// Touch phase constants for `IDTC` packets.
abstract final class IDroidTouchPhase {
  static const int down = 0;
  static const int move = 1;
  static const int up = 2;
  static const int cancel = 3;
}

/// Base class for decoded messages arriving from `ikernel` or `MaclessRelay`.
sealed class IDroidPanelEvent {
  const IDroidPanelEvent();
}

/// Display power/refresh-rate status update (`IDPW` / `MPWR`).
final class IDroidPowerEvent extends IDroidPanelEvent {
  const IDroidPowerEvent({required this.on, required this.refreshHz});

  final bool on;
  final int refreshHz;
}

/// Complete raw RGBA8888 framebuffer (`IDFB`).
final class IDroidFrameEvent extends IDroidPanelEvent {
  const IDroidFrameEvent({
    required this.width,
    required this.height,
    required this.seq,
    required this.rgba,
  });

  final int width;
  final int height;
  final int seq;
  final Uint8List rgba;
}

/// Hardware-compressed JPEG framebuffer (`MJPG` from on-device `MaclessRelay`).
final class IDroidJpegFrameEvent extends IDroidPanelEvent {
  const IDroidJpegFrameEvent({
    required this.width,
    required this.height,
    required this.seq,
    required this.jpeg,
  });

  final int width;
  final int height;
  final int seq;
  final Uint8List jpeg;
}

/// Incremental, allocation-efficient decoder for `ikernel`'s `27042` TCP stream.
final class IDroidPanelDecoder {
  static const int _headerSize = 16;
  static const int _maxDimension = 8192;

  final Uint8List _headerBuf = Uint8List(_headerSize);
  int _headerOffset = 0;

  Uint8List? _frameBuf;
  int _frameOffset = 0;
  int _frameWidth = 0;
  int _frameHeight = 0;
  int _frameSeq = 0;

  /// Feeds raw TCP bytes and returns all complete events parsed from them.
  List<IDroidPanelEvent> addChunk(Uint8List chunk) {
    final events = <IDroidPanelEvent>[];
    var offset = 0;

    while (offset < chunk.length) {
      if (_frameBuf != null) {
        final target = _frameBuf!;
        final remaining = target.length - _frameOffset;
        final available = chunk.length - offset;
        final toCopy = remaining < available ? remaining : available;
        target.setRange(_frameOffset, _frameOffset + toCopy, chunk, offset);
        _frameOffset += toCopy;
        offset += toCopy;

        if (_frameOffset == target.length) {
          events.add(
            IDroidFrameEvent(
              width: _frameWidth,
              height: _frameHeight,
              seq: _frameSeq,
              rgba: target,
            ),
          );
          _frameBuf = null;
          _frameOffset = 0;
        }
        continue;
      }

      final remainingHeader = _headerSize - _headerOffset;
      final available = chunk.length - offset;
      final toCopy = remainingHeader < available ? remainingHeader : available;
      _headerBuf.setRange(_headerOffset, _headerOffset + toCopy, chunk, offset);
      _headerOffset += toCopy;
      offset += toCopy;

      if (_headerOffset < _headerSize) continue;
      _headerOffset = 0;

      final bd = ByteData.sublistView(_headerBuf);
      final magic = bd.getUint32(0, Endian.little);
      final a = bd.getUint32(4, Endian.little);
      final b = bd.getUint32(8, Endian.little);
      final c = bd.getUint32(12, Endian.little);

      if (magic == IDroidPanelMagic.sensorRate) {
        continue;
      } else if (magic == IDroidPanelMagic.power) {
        events.add(IDroidPowerEvent(on: a != 0, refreshHz: b));
      } else if (magic == IDroidPanelMagic.frame) {
        if (a == 0 || b == 0 || a > _maxDimension || b > _maxDimension) {
          throw FormatException('Invalid IDFB dimensions: ${a}x$b');
        }
        final byteCount = a * b * 4;
        _frameWidth = a;
        _frameHeight = b;
        _frameSeq = c;
        _frameBuf = Uint8List(byteCount);
        _frameOffset = 0;
      } else {
        throw FormatException(
          'Unexpected iDroid panel magic: 0x${magic.toRadixString(16)}',
        );
      }
    }

    return events;
  }

  /// Resets decoder state after a socket reconnect.
  void reset() {
    _headerOffset = 0;
    _frameBuf = null;
    _frameOffset = 0;
  }
}

/// Incremental decoder for `MaclessRelay`'s compressed JPEG stream (`27045`).
final class MaclessRelayDecoder {
  static const int _headerSize = 16;
  static const int _maxDimension = 8192;
  static const int _maxJpegBytes = 32 * 1024 * 1024;

  final Uint8List _headerBuf = Uint8List(_headerSize);
  int _headerOffset = 0;

  Uint8List? _jpegBuf;
  int _jpegOffset = 0;
  int _frameWidth = 0;
  int _frameHeight = 0;
  int _seqCounter = 0;

  List<IDroidPanelEvent> addChunk(Uint8List chunk) {
    final events = <IDroidPanelEvent>[];
    var offset = 0;

    while (offset < chunk.length) {
      if (_jpegBuf != null) {
        final target = _jpegBuf!;
        final remaining = target.length - _jpegOffset;
        final available = chunk.length - offset;
        final toCopy = remaining < available ? remaining : available;
        target.setRange(_jpegOffset, _jpegOffset + toCopy, chunk, offset);
        _jpegOffset += toCopy;
        offset += toCopy;

        if (_jpegOffset == target.length) {
          events.add(
            IDroidJpegFrameEvent(
              width: _frameWidth,
              height: _frameHeight,
              seq: ++_seqCounter,
              jpeg: target,
            ),
          );
          _jpegBuf = null;
          _jpegOffset = 0;
        }
        continue;
      }

      final remainingHeader = _headerSize - _headerOffset;
      final available = chunk.length - offset;
      final toCopy = remainingHeader < available ? remainingHeader : available;
      _headerBuf.setRange(_headerOffset, _headerOffset + toCopy, chunk, offset);
      _headerOffset += toCopy;
      offset += toCopy;

      if (_headerOffset < _headerSize) continue;
      _headerOffset = 0;

      final bd = ByteData.sublistView(_headerBuf);
      final magic = bd.getUint32(0, Endian.little);
      final a = bd.getUint32(4, Endian.little);
      final b = bd.getUint32(8, Endian.little);
      final c = bd.getUint32(12, Endian.little);

      if (magic == MaclessRelayMagic.power) {
        events.add(IDroidPowerEvent(on: a != 0, refreshHz: b));
      } else if (magic == MaclessRelayMagic.jpeg) {
        if (a == 0 ||
            b == 0 ||
            a > _maxDimension ||
            b > _maxDimension ||
            c == 0 ||
            c > _maxJpegBytes) {
          throw FormatException('Invalid MJPG header: ${a}x$b len=$c');
        }
        _frameWidth = a;
        _frameHeight = b;
        _jpegBuf = Uint8List(c);
        _jpegOffset = 0;
      } else {
        throw FormatException(
          'Unexpected MaclessRelay magic: 0x${magic.toRadixString(16)}',
        );
      }
    }

    return events;
  }

  void reset() {
    _headerOffset = 0;
    _jpegBuf = null;
    _jpegOffset = 0;
  }
}

/// Encodes a 20-byte `IDTC` touch packet (`<3I2f` little-endian).
Uint8List encodeTouchPacket({
  required int phase,
  required double x,
  required double y,
  int finger = 0,
}) {
  final clampedX = x.clamp(0.0, 1.0);
  final clampedY = y.clamp(0.0, 1.0);
  final data = ByteData(20)
    ..setUint32(0, IDroidPanelMagic.touch, Endian.little)
    ..setUint32(4, finger, Endian.little)
    ..setUint32(8, phase, Endian.little)
    ..setFloat32(12, clampedX, Endian.little)
    ..setFloat32(16, clampedY, Endian.little);
  return data.buffer.asUint8List();
}

/// Encodes a 20-byte `IDKY` HID key/button packet (`<5I` little-endian).
Uint8List encodeKeyPacket({
  required int usagePage,
  required int usage,
  required bool down,
}) {
  final data = ByteData(20)
    ..setUint32(0, IDroidPanelMagic.key, Endian.little)
    ..setUint32(4, usagePage, Endian.little)
    ..setUint32(8, usage, Endian.little)
    ..setUint32(12, down ? 1 : 0, Endian.little)
    ..setUint32(16, 0, Endian.little);
  return data.buffer.asUint8List();
}

/// Encodes a 20-byte `IDNP` packet (`<5I` LE) suppressing frames on an
/// input-only panel socket so touches never queue behind frame transfers.
Uint8List encodeNoPicturesPacket({bool noPictures = true}) {
  final data = ByteData(20)
    ..setUint32(0, IDroidPanelMagic.noPictures, Endian.little)
    ..setUint32(4, noPictures ? 1 : 0, Endian.little)
    ..setUint32(8, 0, Endian.little)
    ..setUint32(12, 0, Endian.little)
    ..setUint32(16, 0, Endian.little);
  return data.buffer.asUint8List();
}

/// Encodes a 12-byte `MCFG` config packet for `MaclessRelay`.
Uint8List encodeRelayConfigPacket({
  required int scaleDiv,
  required int quality,
}) {
  final data = ByteData(12)
    ..setUint32(0, MaclessRelayMagic.config, Endian.little)
    ..setUint32(4, scaleDiv <= 1 ? 1 : 2, Endian.little)
    ..setUint32(8, quality.clamp(35, 95), Endian.little);
  return data.buffer.asUint8List();
}

/// Packs a Turbo JPEG frame into the browser WebSocket binary format:
/// 16-byte LE header `['MJPG', width, height, jpegLen]` + JPEG payload.
Uint8List encodeWebSocketJpegFrame(IDroidJpegFrameEvent frame) {
  final out = Uint8List(16 + frame.jpeg.length);
  ByteData.sublistView(out, 0, 16)
    ..setUint32(0, MaclessRelayMagic.jpeg, Endian.little)
    ..setUint32(4, frame.width, Endian.little)
    ..setUint32(8, frame.height, Endian.little)
    ..setUint32(12, frame.jpeg.length, Endian.little);
  out.setRange(16, out.length, frame.jpeg);
  return out;
}

/// Packs a raw RGBA8888 frame into the browser WebSocket binary format:
/// 16-byte LE header `['RGBA', width, height, seq]` + RGBA8888 payload.
Uint8List encodeWebSocketFrame(
  IDroidFrameEvent frame, {
  bool halfScale = false,
}) {
  if (!halfScale || frame.width < 2 || frame.height < 2) {
    final out = Uint8List(16 + frame.rgba.length);
    ByteData.sublistView(out, 0, 16)
      ..setUint32(0, MaclessRelayMagic.wsRgba, Endian.little)
      ..setUint32(4, frame.width, Endian.little)
      ..setUint32(8, frame.height, Endian.little)
      ..setUint32(12, frame.seq, Endian.little);
    out.setRange(16, out.length, frame.rgba);
    return out;
  }

  final dstW = frame.width ~/ 2;
  final dstH = frame.height ~/ 2;
  final srcW = frame.width;
  final src32 = Uint32List.view(
    frame.rgba.buffer,
    frame.rgba.offsetInBytes,
    frame.rgba.lengthInBytes ~/ 4,
  );
  final out = Uint8List(16 + dstW * dstH * 4);
  ByteData.sublistView(out, 0, 16)
    ..setUint32(0, MaclessRelayMagic.wsRgba, Endian.little)
    ..setUint32(4, dstW, Endian.little)
    ..setUint32(8, dstH, Endian.little)
    ..setUint32(12, frame.seq, Endian.little);
  final dst32 = Uint32List.view(out.buffer, 16, dstW * dstH);

  var dstIdx = 0;
  for (var y = 0; y < dstH; y++) {
    final srcRow = (y * 2) * srcW;
    for (var x = 0; x < dstW; x++) {
      dst32[dstIdx++] = src32[srcRow + (x * 2)];
    }
  }
  return out;
}
