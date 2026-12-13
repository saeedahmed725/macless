import 'dart:convert';
import 'dart:typed_data';

/// Minimal, zero-dependency 64-bit Mach-O `LC_LOAD_DYLIB` injector.
///
/// Appends an `LC_LOAD_DYLIB` command into the unused page-alignment padding
/// between the existing Mach-O load commands and the first section (`__TEXT,__text`)
/// without altering any code offsets, chained fixups, or linked plugin libraries.
final class MachOInjector {
  static const int _mhMagic64 = 0xFEEDFACF;
  static const int _cpuTypeArm64 = 0x0100000C;
  static const int _lcLoadDylib = 0x0000000C;
  static const int _lcLoadWeakDylib = 0x80000018;
  static const int _lcReexportDylib = 0x8000001F;
  static const int _lcSegment64 = 0x00000019;
  static const int _machHeader64Size = 32;
  static const int _dylibCommandFixedSize = 24;

  /// Returns a copy of [machoBytes] with `LC_LOAD_DYLIB` for [dylibPath] appended.
  ///
  /// Idempotent: if [dylibPath] is already referenced by a dylib load command,
  /// returns [machoBytes] unchanged.
  static Uint8List injectLoadDylib(Uint8List machoBytes, String dylibPath) {
    if (machoBytes.length < _machHeader64Size) {
      throw const FormatException('File too small to be a 64-bit Mach-O binary.');
    }

    final view = ByteData.sublistView(machoBytes);
    final magic = view.getUint32(0, Endian.little);
    if (magic != _mhMagic64) {
      throw FormatException(
        'Expected 64-bit little-endian Mach-O (0xFEEDFACF), got 0x${magic.toRadixString(16)}.',
      );
    }

    final cpuType = view.getUint32(4, Endian.little);
    if (cpuType != _cpuTypeArm64) {
      throw FormatException(
        'Expected ARM64 Mach-O (0x0100000C), got 0x${cpuType.toRadixString(16)}.',
      );
    }

    final ncmds = view.getUint32(16, Endian.little);
    final sizeofcmds = view.getUint32(20, Endian.little);
    final cmdsEnd = _machHeader64Size + sizeofcmds;
    if (cmdsEnd > machoBytes.length) {
      throw const FormatException('Mach-O load commands exceed file length.');
    }

    var firstSectionOffset = machoBytes.length;
    var cursor = _machHeader64Size;
    for (var i = 0; i < ncmds; i++) {
      if (cursor + 8 > cmdsEnd) {
        throw const FormatException('Truncated Mach-O load command.');
      }
      final cmd = view.getUint32(cursor, Endian.little);
      final cmdSize = view.getUint32(cursor + 4, Endian.little);
      if (cmdSize < 8 || cursor + cmdSize > cmdsEnd) {
        throw const FormatException('Invalid Mach-O load command size.');
      }

      if (cmd == _lcLoadDylib ||
          cmd == _lcLoadWeakDylib ||
          cmd == _lcReexportDylib) {
        if (cmdSize >= _dylibCommandFixedSize) {
          final nameOff = view.getUint32(cursor + 8, Endian.little);
          if (nameOff >= _dylibCommandFixedSize && nameOff < cmdSize) {
            final existing = _readCString(
              machoBytes,
              cursor + nameOff,
              cursor + cmdSize,
            );
            if (existing == dylibPath) {
              return machoBytes; // Already injected.
            }
          }
        }
      } else if (cmd == _lcSegment64 && cmdSize >= 72) {
        final nsects = view.getUint32(cursor + 64, Endian.little);
        var sectCursor = cursor + 72;
        for (var s = 0; s < nsects && sectCursor + 80 <= cursor + cmdSize; s++) {
          final sectSize = view.getUint64(sectCursor + 40, Endian.little);
          final sectOff = view.getUint32(sectCursor + 48, Endian.little);
          if (sectSize > 0 && sectOff > 0 && sectOff < firstSectionOffset) {
            firstSectionOffset = sectOff;
          }
          sectCursor += 80;
        }
      }

      cursor += cmdSize;
    }

    final pathBytes = utf8.encode(dylibPath);
    final rawSize = _dylibCommandFixedSize + pathBytes.length + 1;
    final alignedCmdSize = (rawSize + 7) & ~7;

    if (cmdsEnd + alignedCmdSize > firstSectionOffset) {
      throw FormatException(
        'Not enough Mach-O header padding for LC_LOAD_DYLIB '
        '(need $alignedCmdSize bytes, have ${firstSectionOffset - cmdsEnd}).',
      );
    }

    final out = Uint8List.fromList(machoBytes);
    final outView = ByteData.sublistView(out);

    // Write new LC_LOAD_DYLIB at cmdsEnd.
    outView.setUint32(cmdsEnd + 0, _lcLoadDylib, Endian.little);
    outView.setUint32(cmdsEnd + 4, alignedCmdSize, Endian.little);
    outView.setUint32(cmdsEnd + 8, _dylibCommandFixedSize, Endian.little);
    outView.setUint32(cmdsEnd + 12, 2, Endian.little); // timestamp
    outView.setUint32(cmdsEnd + 16, 0x00010000, Endian.little); // current_version
    outView.setUint32(cmdsEnd + 20, 0x00010000, Endian.little); // compatibility_version
    out.setRange(
      cmdsEnd + _dylibCommandFixedSize,
      cmdsEnd + _dylibCommandFixedSize + pathBytes.length,
      pathBytes,
    );
    for (var i = cmdsEnd + _dylibCommandFixedSize + pathBytes.length;
        i < cmdsEnd + alignedCmdSize;
        i++) {
      out[i] = 0;
    }

    // Update Mach-O header ncmds and sizeofcmds.
    outView.setUint32(16, ncmds + 1, Endian.little);
    outView.setUint32(20, sizeofcmds + alignedCmdSize, Endian.little);

    return out;
  }

  /// Lists all `LC_LOAD_DYLIB` / `LC_LOAD_WEAK_DYLIB` paths in [machoBytes].
  static List<String> listLoadDylibs(Uint8List machoBytes) {
    if (machoBytes.length < _machHeader64Size) return const [];
    final view = ByteData.sublistView(machoBytes);
    if (view.getUint32(0, Endian.little) != _mhMagic64) return const [];
    final ncmds = view.getUint32(16, Endian.little);
    final sizeofcmds = view.getUint32(20, Endian.little);
    final cmdsEnd = _machHeader64Size + sizeofcmds;
    if (cmdsEnd > machoBytes.length) return const [];

    final result = <String>[];
    var cursor = _machHeader64Size;
    for (var i = 0; i < ncmds && cursor + 8 <= cmdsEnd; i++) {
      final cmd = view.getUint32(cursor, Endian.little);
      final cmdSize = view.getUint32(cursor + 4, Endian.little);
      if (cmdSize < 8 || cursor + cmdSize > cmdsEnd) break;
      if ((cmd == _lcLoadDylib ||
              cmd == _lcLoadWeakDylib ||
              cmd == _lcReexportDylib) &&
          cmdSize >= _dylibCommandFixedSize) {
        final nameOff = view.getUint32(cursor + 8, Endian.little);
        if (nameOff >= _dylibCommandFixedSize && nameOff < cmdSize) {
          result.add(_readCString(machoBytes, cursor + nameOff, cursor + cmdSize));
        }
      }
      cursor += cmdSize;
    }
    return result;
  }

  static String _readCString(Uint8List bytes, int start, int limit) {
    var end = start;
    while (end < limit && bytes[end] != 0) {
      end++;
    }
    return utf8.decode(bytes.sublist(start, end), allowMalformed: true);
  }
}
