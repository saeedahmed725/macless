import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../core/process_runner.dart';

/// Metadata for a connected Android device hosting iDroid.
final class AndroidIDroidDevice {
  const AndroidIDroidDevice({
    required this.serial,
    required this.model,
    required this.abi,
    required this.kernelVersion,
    required this.ramGb,
    required this.idroidInstalled,
  });

  final String serial;
  final String model;
  final String abi;
  final String kernelVersion;
  final double ramGb;
  final bool idroidInstalled;

  bool get isArm64 => abi.startsWith('arm64');
  bool get hasEnoughRam => ramGb >= 7.0;
  bool get isReady => isArm64 && idroidInstalled;
  bool get isWireless =>
      serial.contains('_adb-tls-connect') || serial.contains(':');
}

/// Adapter around `adb`, `dev.idroid.panel` (tiann/iDroid), and `scrcpy`.
///
/// Works out of the box with the official unmodified `iDroid` APK by pushing
/// the unsigned `.ipa` to `/sdcard/Download/` and invoking the exported
/// `dev.idroid.panel/.InstallActivity` via a MediaStore `content://` URI.
final class IDroidAndroidAdapter {
  const IDroidAndroidAdapter(
    this._runner, {
    this.packageName = 'dev.idroid.panel',
  });

  final ProcessRunner _runner;
  final String packageName;

  Future<String?> adbPath() => _runner.which('adb');
  Future<String?> scrcpyPath() => _runner.which('scrcpy');

  /// Lists connected Android devices with ARM64/kernel/RAM/iDroid checks.
  Future<List<AndroidIDroidDevice>> listDevices() async {
    final res = await _runner.run('adb', ['devices', '-l']);
    if (!res.ok) return const [];

    final devices = <AndroidIDroidDevice>[];
    for (final rawLine in res.stdout.split(RegExp(r'\r?\n'))) {
      final line = rawLine.trim();
      if (line.isEmpty || line.startsWith('List of devices')) continue;
      final parts = line.split(RegExp(r'\s+'));
      if (parts.length < 2 || parts[1] != 'device') continue;

      final serial = parts[0];
      final modelMatch = RegExp(r'model:(\S+)').firstMatch(line);
      final model = modelMatch?.group(1) ?? 'Android';

      final abiRes = await _runner.run(
        'adb',
        ['-s', serial, 'shell', 'getprop', 'ro.product.cpu.abi'],
      );
      final kernelRes = await _runner.run(
        'adb',
        ['-s', serial, 'shell', 'uname', '-r'],
      );
      final memRes = await _runner.run(
        'adb',
        ['-s', serial, 'shell', 'grep', 'MemTotal', '/proc/meminfo'],
      );
      final pkgRes = await _runner.run(
        'adb',
        ['-s', serial, 'shell', 'pm', 'path', packageName],
      );

      final memKbMatch = RegExp(r'(\d+)').firstMatch(memRes.stdout);
      final memKb = int.tryParse(memKbMatch?.group(1) ?? '0') ?? 0;

      devices.add(
        AndroidIDroidDevice(
          serial: serial,
          model: model,
          abi: abiRes.stdout.trim(),
          kernelVersion: kernelRes.stdout.trim(),
          ramGb: memKb / (1024 * 1024),
          idroidInstalled: pkgRes.ok && pkgRes.stdout.contains('package:'),
        ),
      );
    }
    // Prefer direct USB connections over wireless ADB when both are present.
    devices.sort((a, b) {
      if (a.isWireless != b.isWireless) return a.isWireless ? 1 : -1;
      return a.serial.compareTo(b.serial);
    });
    return devices;
  }

  /// Sanitizes a local `.ipa` filename into a shell-safe remote filename.
  static String sanitizeRemoteFileName(String localIpaPath) {
    final base = localIpaPath.split(RegExp(r'[/\\]')).last;
    final safe = base.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    return safe.startsWith('macless-') ? safe : 'macless-$safe';
  }

  /// Extracts a `content://media/external/file/<id>` URI matching [remotePath]
  /// from `adb shell content query --uri content://media/external/file` output.
  static String? extractMediaStoreContentUri(
    String queryOutput,
    String remotePath,
  ) {
    final fileName = remotePath.split('/').last;
    final rowPattern = RegExp(r'_id=(\d+),\s*_data=(.+)$');
    String? fallbackUri;
    for (final rawLine in queryOutput.split(RegExp(r'\r?\n'))) {
      final match = rowPattern.firstMatch(rawLine.trim());
      if (match == null) continue;
      final id = match.group(1)!;
      final dataPath = match.group(2)!.trim();
      if (dataPath == remotePath) {
        return 'content://media/external/file/$id';
      }
      if (dataPath.endsWith('/Download/$fileName')) {
        fallbackUri = 'content://media/external/file/$id';
      }
    }
    return fallbackUri;
  }

  /// Parses listening loopback TCP ports (`127.0.0.1:<port>` or `[::1]:<port>`)
  /// from `ss -tlun` output on the Android device.
  static Set<int> parseLoopbackListeningPorts(String ssOutput) {
    final ports = <int>{};
    final pattern = RegExp(r'(?:127\.0\.0\.1|\[::1\]):(\d+)\b');
    for (final rawLine in ssOutput.split(RegExp(r'\r?\n'))) {
      if (!rawLine.contains('LISTEN')) continue;
      final match = pattern.firstMatch(rawLine);
      if (match != null) {
        final port = int.tryParse(match.group(1)!);
        if (port != null && port > 0) ports.add(port);
      }
    }
    return ports;
  }

  /// Pushes an unsigned `.ipa` to the Android device and triggers iDroid's
  /// exported `InstallActivity` via MediaStore `content://` URI.
  Future<({bool ok, String message})> installIpa({
    required String serial,
    required String localIpaPath,
  }) async {
    final fileName = sanitizeRemoteFileName(localIpaPath);
    // MediaStore indexes internal storage under `/storage/emulated/0/...`,
    // not the `/sdcard/...` symlink.
    final remotePath = '/storage/emulated/0/Download/$fileName';

    final push = await _runner.run(
      'adb',
      ['-s', serial, 'push', localIpaPath, remotePath],
    );
    if (!push.ok) {
      return (ok: false, message: 'adb push failed: ${push.stderr.trim()}');
    }

    // Trigger Android 10+ synchronous MediaProvider scan first (Android 13-15+
    // ignores the legacy MEDIA_SCANNER_SCAN_FILE broadcast).
    await _runner.run('adb', [
      '-s',
      serial,
      'shell',
      'content',
      'call',
      '--uri',
      'content://media',
      '--method',
      'scan_file',
      '--arg',
      remotePath,
    ]);

    // Legacy fallback for Android 7-9 devices.
    await _runner.run('adb', [
      '-s',
      serial,
      'shell',
      'am',
      'broadcast',
      '-a',
      'android.intent.action.MEDIA_SCANNER_SCAN_FILE',
      '-d',
      'file://$remotePath',
    ]);

    String? contentUri;
    for (var attempt = 0; attempt < 5; attempt++) {
      // Query without SQL `--where` quotes so Windows `cmd.exe` and Android
      // `/system/bin/sh` never strip or mangle single quotes.
      final query = await _runner.run('adb', [
        '-s',
        serial,
        'shell',
        'content',
        'query',
        '--uri',
        'content://media/external/file',
        '--projection',
        '_id:_data',
      ]);
      contentUri = extractMediaStoreContentUri(query.stdout, remotePath);
      if (contentUri != null) break;
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }

    if (contentUri == null) {
      return (
        ok: false,
        message: 'Pushed to $remotePath, but MediaStore did not index it yet. '
            'Open $remotePath in the Android Files app and share it to iDroid.',
      );
    }

    final launch = await _runner.run('adb', [
      '-s',
      serial,
      'shell',
      'am',
      'start',
      '-a',
      'android.intent.action.VIEW',
      '-d',
      contentUri,
      '-t',
      'application/octet-stream',
      '-n',
      '$packageName/.InstallActivity',
      '--grant-read-uri-permission',
    ]);
    if (!launch.ok) {
      return (
        ok: false,
        message: 'Failed to launch iDroid InstallActivity: ${launch.stderr.trim()}',
      );
    }

    return (
      ok: true,
      message: 'Handed $fileName ($contentUri) to iDroid installer.',
    );
  }

  /// Forwards a guest loopback TCP port (e.g. Dart VM Service or iDroid panel
  /// port `27042`) to localhost.
  ///
  /// Because `ikernel/bsd_net.cpp` restricts listening sockets to `lo`
  /// (127.0.0.1 / ::1), `adb forward` reaches them directly with zero patches.
  Future<bool> forwardTcpPort({
    required String serial,
    required int port,
    int? localPort,
  }) async {
    final hostPort = localPort ?? port;
    final res = await _runner.run(
      'adb',
      ['-s', serial, 'forward', 'tcp:$hostPort', 'tcp:$port'],
    );
    return res.ok;
  }

  /// Lists currently listening loopback TCP ports on the Android device.
  Future<Set<int>> listListeningLoopbackPorts({required String serial}) async {
    final res = await _runner.run('adb', ['-s', serial, 'shell', 'ss', '-tlun']);
    if (!res.ok) return const {};
    return parseLoopbackListeningPorts(res.stdout);
  }

  /// Watches `adb logcat` for Flutter's Dart VM Service URI.
  Future<({Uri uri, int port})?> waitForVmServiceUri({
    required String serial,
    Duration timeout = const Duration(seconds: 45),
  }) async {
    final proc = await _runner.start(
      'adb',
      ['-s', serial, 'logcat', '-v', 'brief'],
    );
    final regex = RegExp(
      r'http://(?:127\.0\.0\.1|localhost|\[::1\]):(\d+)/[^\s\)]+',
    );
    final completer = Completer<({Uri uri, int port})?>();

    final sub = proc.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((line) {
      if (completer.isCompleted) return;
      if (!line.contains('Dart VM') &&
          !line.contains('Observatory') &&
          !line.contains('flutter')) {
        return;
      }
      final match = regex.firstMatch(line);
      if (match != null) {
        final rawUri = match.group(0)!;
        final port = int.tryParse(match.group(1)!) ?? 0;
        if (port > 0) {
          completer.complete((uri: Uri.parse(rawUri), port: port));
        }
      }
    });

    final timer = Timer(timeout, () {
      if (!completer.isCompleted) completer.complete(null);
    });

    final found = await completer.future;
    timer.cancel();
    await sub.cancel();
    proc.kill();
    return found;
  }

  /// Streams iDroid / Flutter logs interactively.
  Future<int> streamLogs({required String serial}) {
    return _runner.runInteractive(
      'adb',
      ['-s', serial, 'logcat', '-v', 'time', 'iDroid:*', 'ikernel:*', 'flutter:*', '*:S'],
    );
  }

  /// Opens a desktop window mirroring the Android phone's iDroid display.
  Future<Process?> startMirror({required String serial}) async {
    if (await scrcpyPath() == null) return null;
    return _runner.start('scrcpy', [
      '-s',
      serial,
      '--window-title',
      'Macless (iDroid)',
    ]);
  }
}
