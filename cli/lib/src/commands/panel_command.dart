import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../panel/idroid_panel_server.dart';
import '../panel/relay_dex.dart';
import 'command.dart';

/// Opens a direct iOS-only simulator window streamed straight from `ikernel`
/// port `27042` (zero Android UI).
///
/// By default on Android, pushes a tiny 9 KB on-device `MaclessRelay` DEX to
/// `/data/local/tmp` and runs it via `app_process` so 11.85 MB RGBA frames are
/// hardware-JPEG-compressed on the phone (~50 KB) before crossing USB (~200x
/// less bandwidth), while touch/keyboard events travel on a separate `IDNP=1`
/// socket for <2 ms input latency.
final class PanelCommand implements MaclessCommand {
  static const String _remoteRelayDex = '/data/local/tmp/macless-relay.dex';
  static const int _defaultRelayPort = 27045;

  @override
  String get name => 'panel';

  @override
  String get summary =>
      'Open a fast direct iOS-only display window from iDroid port 27042 (no Android UI).';

  @override
  String get usage =>
      'macless panel [-d <adb-serial>] [--web] [--port <8742>] '
      '[--panel-port <27042>] [--relay-port <27045>] [--raw] [--host <ip>] [--no-open]';

  @override
  Future<int> run(MaclessContext ctx, List<String> args) async {
    final c = ctx.console;
    final parsed = ParsedArgs.parse(
      args,
      valueOptions: {
        '-d',
        '--device',
        '--port',
        '--panel-port',
        '--relay-port',
        '--host',
      },
    );

    final webPort = int.tryParse(parsed.option('--port') ?? '') ?? 8742;
    final panelPort =
        int.tryParse(parsed.option('--panel-port') ?? '') ?? 27042;
    final relayPort =
        int.tryParse(parsed.option('--relay-port') ?? '') ?? _defaultRelayPort;
    final forceRaw = parsed.hasFlag('--raw');
    final useWeb = parsed.hasFlag('--web');
    final explicitHost = parsed.option('--host');
    final panelHost = explicitHost ?? '127.0.0.1';

    Process? relayProc;
    int? activeRelayPort;

    if (explicitHost == null) {
      if (await ctx.idroid.adbPath() == null) {
        c.fail('adb not found on PATH.');
        return 1;
      }
      final devices = await ctx.idroid.listDevices();
      final requestedSerial = parsed.option('-d') ?? parsed.option('--device');
      final target = requestedSerial != null
          ? devices.where((d) => d.serial == requestedSerial).firstOrNull
          : devices.where((d) => d.isReady).firstOrNull ?? devices.firstOrNull;

      if (target == null) {
        c.fail('No Android iDroid host connected. Run `macless devices` first.');
        return 1;
      }
      if (!target.idroidInstalled) {
        c.fail(
          'iDroid (${ctx.manifest.idroid.androidPackage}) is not installed on '
          '${target.model} [${target.serial}].',
        );
        return 1;
      }

      c.step(
        'Forwarding iDroid panel port (tcp:$panelPort -> tcp:27042) '
        'on ${target.model} [${target.serial}]...',
      );
      final forwarded = await ctx.idroid.forwardTcpPort(
        serial: target.serial,
        port: 27042,
        localPort: panelPort,
      );
      if (!forwarded) {
        c.fail('adb forward tcp:$panelPort tcp:27042 failed.');
        return 1;
      }

      if (!forceRaw) {
        relayProc = await _startOnDeviceRelay(
          ctx,
          serial: target.serial,
          relayPort: relayPort,
        );
        if (relayProc != null) {
          final fwdRelay = await ctx.idroid.forwardTcpPort(
            serial: target.serial,
            port: relayPort,
            localPort: relayPort,
          );
          if (fwdRelay) {
            activeRelayPort = relayPort;
            c.ok('On-device Turbo JPEG relay active on port $relayPort');
          } else {
            relayProc.kill();
            relayProc = null;
            c.warn('Could not forward relay port; falling back to raw 27042.');
          }
        } else {
          c.warn('Turbo relay unavailable; falling back to direct raw 27042.');
        }
      }
    }

    // On Windows, prefer the native Win32/Direct2D Simulator window (`macless-sim.exe`)
    // unless `--web` is explicitly requested.
    if (Platform.isWindows && !useWeb) {
      final simExe = _findNativeSimulatorExe();
      if (simExe != null) {
        final simArgs = <String>[
          '--host',
          panelHost,
          '--panel-port',
          '$panelPort',
          if (activeRelayPort != null) ...[
            '--relay-port',
            '$activeRelayPort',
          ] else
            '--raw',
        ];
        c.ok('Launching native Macless Simulator window ($simExe)...');
        // Launch via `cmd /c start /wait ""` so Windows ShellExecute opens the
        // window visibly on the interactive desktop even when run from a
        // background/non-interactive runner, while still waiting until closed.
        final simProc = await Process.start('cmd', [
          '/c',
          'start',
          '/wait',
          '',
          simExe,
          ...simArgs,
        ]);
        final sigIntSub = ProcessSignal.sigint.watch().listen((_) {
          simProc.kill();
        });
        final code = await simProc.exitCode;
        await sigIntSub.cancel();
        relayProc?.kill();
        return code;
      }
      c.warn('macless-sim.exe not found next to macless.exe; falling back to web UI.');
    }

    final server = IDroidPanelServer(
      panelHost: panelHost,
      panelPort: panelPort,
      relayPort: activeRelayPort,
      webPort: webPort,
      onLog: c.info,
    );
    final url = await server.start();
    c.ok('Direct iDroid panel ready at $url');
    c.dim('Press Ctrl+C to stop.');

    if (!parsed.hasFlag('--no-open')) {
      await _openPanelWindow(url);
    }

    final completer = Completer<void>();
    StreamSubscription<ProcessSignal>? sigIntSub;
    sigIntSub = ProcessSignal.sigint.watch().listen((_) {
      if (!completer.isCompleted) completer.complete();
    });

    await completer.future;
    await sigIntSub.cancel();
    await server.close();
    relayProc?.kill();
    return 0;
  }

  /// Pushes the embedded 9 KB `MaclessRelay` DEX to `/data/local/tmp` and runs
  /// it under Android's `app_process` so RGBA -> JPEG compression runs natively
  /// on the phone's ARM64 SoC before crossing USB.
  Future<Process?> _startOnDeviceRelay(
    MaclessContext ctx, {
    required String serial,
    required int relayPort,
  }) async {
    final c = ctx.console;
    final tmpDir = Directory.systemTemp.createTempSync('macless_relay_');
    final localDex = File('${tmpDir.path}${Platform.pathSeparator}macless-relay.dex');
    try {
      localDex.writeAsBytesSync(maclessRelayDexBytes(), flush: true);
      final push = await ctx.runner.run(
        'adb',
        ['-s', serial, 'push', localDex.path, _remoteRelayDex],
      );
      if (!push.ok) {
        c.warn('adb push relay DEX failed: ${push.stderr.trim()}');
        return null;
      }
    } finally {
      try {
        tmpDir.deleteSync(recursive: true);
      } catch (_) {}
    }

    // Stop any previous relay instance holding the same port.
    await ctx.runner.run(
      'adb',
      ['-s', serial, 'shell', 'pkill', '-f', 'MaclessRelay'],
    );

    final proc = await ctx.runner.start(
      'adb',
      [
        '-s',
        serial,
        'shell',
        'CLASSPATH=$_remoteRelayDex',
        'app_process',
        '/',
        'MaclessRelay',
        '$relayPort',
        '27042',
      ],
    );

    final ready = Completer<bool>();
    final sub = proc.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((line) {
      if (!ready.isCompleted && line.contains('MACLESS_RELAY_READY')) {
        ready.complete(true);
      }
    });
    final errSub = proc.stderr
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((line) {
      if (!ready.isCompleted && line.contains('MACLESS_RELAY_ERR')) {
        c.warn(line.trim());
        ready.complete(false);
      }
    });
    unawaited(
      proc.exitCode.then((_) {
        if (!ready.isCompleted) ready.complete(false);
      }),
    );

    final ok = await ready.future.timeout(
      const Duration(seconds: 6),
      onTimeout: () => false,
    );
    await sub.cancel();
    await errSub.cancel();
    if (!ok) {
      proc.kill();
      return null;
    }
    return proc;
  }

  /// Resolves `macless-sim.exe` adjacent to `macless.exe` (or in `cli/`).
  String? _findNativeSimulatorExe() {
    final exeDir = File(Platform.resolvedExecutable).parent.path;
    final candidates = <String>[
      '$exeDir${Platform.pathSeparator}macless-sim.exe',
      '${Directory.current.path}${Platform.pathSeparator}macless-sim.exe',
      '${Directory.current.path}${Platform.pathSeparator}cli${Platform.pathSeparator}macless-sim.exe',
    ];
    for (final path in candidates) {
      if (File(path).existsSync()) return path;
    }
    return null;
  }

  /// Launches the panel in a standalone chromeless app window when Chrome or
  /// Edge is available, falling back to the system default browser.
  Future<void> _openPanelWindow(Uri url) async {
    final urlStr = url.toString();
    if (Platform.isWindows) {
      final browserCandidates = <String>[
        r'C:\Program Files\Google\Chrome\Application\chrome.exe',
        r'C:\Program Files (x86)\Google\Chrome\Application\chrome.exe',
        r'C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe',
        r'C:\Program Files\Microsoft\Edge\Application\msedge.exe',
      ];
      for (final browser in browserCandidates) {
        if (File(browser).existsSync()) {
          await Process.run('cmd', [
            '/c',
            'start',
            '',
            browser,
            '--app=$urlStr',
            '--new-window',
            '--window-size=470,960',
          ]);
          return;
        }
      }
      await Process.run('cmd', ['/c', 'start', '', urlStr]);
    } else if (Platform.isMacOS) {
      await Process.start('open', [urlStr], mode: ProcessStartMode.detached);
    } else {
      await Process.start('xdg-open', [urlStr], mode: ProcessStartMode.detached);
    }
  }
}
