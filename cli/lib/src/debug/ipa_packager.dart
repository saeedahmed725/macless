import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Minimal zero-dependency `.ipa` (ZIP) writer with POSIX Unix permission bits.
///
/// Writes `Payload/<appName>.app/...` entries with `0100755` permissions on Mach-O
/// executables/dylibs and `0100644` on regular assets so `.ipa` archives built on
/// Windows preserve executable bits cleanly for iOS and `iDroid`.
final class IpaPackager {
  static final Uint32List _crcTable = _buildCrcTable();
  static final ZLibCodec _rawDeflate = ZLibCodec(level: 1, raw: true);

  /// Packages [appDir] (e.g. `build/xcross-ios/my_app.app`) into [outputIpaPath].
  static Future<void> packageAppBundle({
    required Directory appDir,
    required String outputIpaPath,
    String executableName = 'Runner',
  }) async {
    final appBaseName = _basename(appDir.path);
    final rootPrefix = appDir.path.endsWith(Platform.pathSeparator)
        ? appDir.path
        : '${appDir.path}${Platform.pathSeparator}';

    final files = <File>[];
    await for (final entity in appDir.list(recursive: true, followLinks: true)) {
      if (entity is File) files.add(entity);
    }
    files.sort((a, b) => a.path.compareTo(b.path));

    final outFile = File(outputIpaPath);
    await outFile.parent.create(recursive: true);
    final sink = outFile.openWrite();

    final centralRecords = <_CentralEntry>[];
    var offset = 0;

    try {
      for (final file in files) {
        final rel = file.path
            .substring(rootPrefix.length)
            .replaceAll(r'\', '/');
        final entryName = 'Payload/$appBaseName/$rel';
        final nameBytes = Uint8List.fromList(utf8.encode(entryName));
        final raw = await file.readAsBytes();
        final crc = crc32(raw);

        Uint8List payload = raw;
        var method = 0; // STORE
        if (raw.length >= 64 && !_isPrecompressed(rel)) {
          final compressed = Uint8List.fromList(_rawDeflate.encode(raw));
          if (compressed.length < raw.length) {
            payload = compressed;
            method = 8; // DEFLATE
          }
        }

        final isExec = _isMachOExecutable(rel, raw, executableName);
        final unixMode = isExec ? 0x81ED : 0x81A4; // 0100755 : 0100644

        // Local file header (30 bytes + nameBytes)
        final lfh = ByteData(30);
        lfh.setUint32(0, 0x04034B50, Endian.little);
        lfh.setUint16(4, 20, Endian.little); // version needed: 2.0
        lfh.setUint16(6, 0x0800, Endian.little); // UTF-8 flag
        lfh.setUint16(8, method, Endian.little);
        lfh.setUint16(10, 0, Endian.little); // mod time
        lfh.setUint16(12, 0x5821, Endian.little); // mod date
        lfh.setUint32(14, crc, Endian.little);
        lfh.setUint32(18, payload.length, Endian.little);
        lfh.setUint32(22, raw.length, Endian.little);
        lfh.setUint16(26, nameBytes.length, Endian.little);
        lfh.setUint16(28, 0, Endian.little);

        sink.add(lfh.buffer.asUint8List());
        sink.add(nameBytes);
        sink.add(payload);

        centralRecords.add(
          _CentralEntry(
            nameBytes: nameBytes,
            method: method,
            crc: crc,
            compressedSize: payload.length,
            uncompressedSize: raw.length,
            localHeaderOffset: offset,
            externalAttr: unixMode << 16,
          ),
        );

        offset += 30 + nameBytes.length + payload.length;
      }

      final cdStart = offset;
      var cdSize = 0;
      for (final rec in centralRecords) {
        final cdh = ByteData(46);
        cdh.setUint32(0, 0x02014B50, Endian.little);
        cdh.setUint16(4, (3 << 8) | 20, Endian.little); // Unix + ZIP 2.0
        cdh.setUint16(6, 20, Endian.little);
        cdh.setUint16(8, 0x0800, Endian.little); // UTF-8
        cdh.setUint16(10, rec.method, Endian.little);
        cdh.setUint16(12, 0, Endian.little);
        cdh.setUint16(14, 0x5821, Endian.little);
        cdh.setUint32(16, rec.crc, Endian.little);
        cdh.setUint32(20, rec.compressedSize, Endian.little);
        cdh.setUint32(24, rec.uncompressedSize, Endian.little);
        cdh.setUint16(28, rec.nameBytes.length, Endian.little);
        cdh.setUint16(30, 0, Endian.little);
        cdh.setUint16(32, 0, Endian.little);
        cdh.setUint16(34, 0, Endian.little);
        cdh.setUint16(36, 0, Endian.little);
        cdh.setUint32(38, rec.externalAttr, Endian.little);
        cdh.setUint32(42, rec.localHeaderOffset, Endian.little);

        sink.add(cdh.buffer.asUint8List());
        sink.add(rec.nameBytes);
        cdSize += 46 + rec.nameBytes.length;
      }

      // End of central directory record (22 bytes)
      final eocd = ByteData(22);
      eocd.setUint32(0, 0x06054B50, Endian.little);
      eocd.setUint16(4, 0, Endian.little);
      eocd.setUint16(6, 0, Endian.little);
      eocd.setUint16(8, centralRecords.length, Endian.little);
      eocd.setUint16(10, centralRecords.length, Endian.little);
      eocd.setUint32(12, cdSize, Endian.little);
      eocd.setUint32(16, cdStart, Endian.little);
      eocd.setUint16(20, 0, Endian.little);
      sink.add(eocd.buffer.asUint8List());

      await sink.flush();
    } finally {
      await sink.close();
    }
  }

  /// Computes standard IEEE 802.3 CRC-32.
  static int crc32(Uint8List data) {
    var c = 0xFFFFFFFF;
    for (var i = 0; i < data.length; i++) {
      c = _crcTable[(c ^ data[i]) & 0xFF] ^ (c >>> 8);
    }
    return (c ^ 0xFFFFFFFF) & 0xFFFFFFFF;
  }

  static Uint32List _buildCrcTable() {
    final table = Uint32List(256);
    for (var i = 0; i < 256; i++) {
      var c = i;
      for (var k = 0; k < 8; k++) {
        c = (c & 1) != 0 ? (0xEDB88320 ^ (c >>> 1)) : (c >>> 1);
      }
      table[i] = c;
    }
    return table;
  }

  static bool _isPrecompressed(String rel) {
    final lower = rel.toLowerCase();
    return lower.endsWith('.png') ||
        lower.endsWith('.jpg') ||
        lower.endsWith('.jpeg') ||
        lower.endsWith('.webp') ||
        lower.endsWith('.zip') ||
        lower.endsWith('.gz');
  }

  static bool _isMachOExecutable(
    String rel,
    Uint8List bytes,
    String executableName,
  ) {
    if (rel == executableName || rel.endsWith('.dylib')) return true;
    if (bytes.length >= 4) {
      final magic = ByteData.sublistView(bytes).getUint32(0, Endian.little);
      if (magic == 0xFEEDFACF || magic == 0xBEBAFECA || magic == 0xCAFEBABE) {
        return true;
      }
    }
    return false;
  }

  static String _basename(String path) {
    final trimmed = path.replaceAll(RegExp(r'[\\/]+$'), '');
    final idx = trimmed.lastIndexOf(RegExp(r'[\\/]'));
    return idx >= 0 ? trimmed.substring(idx + 1) : trimmed;
  }
}

final class _CentralEntry {
  const _CentralEntry({
    required this.nameBytes,
    required this.method,
    required this.crc,
    required this.compressedSize,
    required this.uncompressedSize,
    required this.localHeaderOffset,
    required this.externalAttr,
  });

  final Uint8List nameBytes;
  final int method;
  final int crc;
  final int compressedSize;
  final int uncompressedSize;
  final int localHeaderOffset;
  final int externalAttr;
}
