import 'dart:io';

import '../adapters/xcross_adapter.dart';
import '../debug/debug_shim_injector.dart';
import 'command.dart';

/// End-to-end Macless workflow:
/// 1. Build unsigned arm64 `.ipa` locally via `xcross` (no Mac, no Apple ID).
///    For `--debug`, injects `libMaclessDebugShim.dylib` so Dart JIT & Hot Reload
///    run on stock unmodified `iDroid` with deterministic VM Service port `8888`.
/// 2. Push `.ipa` over ADB to the connected Android phone hosting `iDroid`.
/// 3. Optionally open `scrcpy` screen mirror on desktop.
/// 4. For `--debug`: `adb forward`, wait for Dart VM Service HTTP `/getVM`, and
///    run `flutter attach` for live Hot Reload (`r`) and Hot Restart (`R`).
final class RunCommand implements MaclessCommand {
  @override
  String get name => 'run';

  @override
  String get summary =>
      'Build with xcross, install to iDroid over ADB, and attach live Hot Reload.';

  @override
  String get usage =>
      'macless run [--debug|--profile|--release] [-d <adb-serial>] '
      '[--vm-port <8888>] [--no-shim] [--mirror] [--no-attach] '
      '[--skip-build --ipa <path>]';

  @override
  Future<int> run(MaclessContext ctx, List<String> args) async {
    final c = ctx.console;
    final parsed = ParsedArgs.parse(
      args,
      valueOptions: {
        '-d',
        '--device',
        '-t',
        '--target',
        '--flavor',
        '--project',
        '--ipa',
        '--debug-uri',
        '--vm-port',
      },
      multiValueOptions: {'-D', '--dart-define'},
    );

    final mode = parsed.hasFlag('--release')
        ? BuildMode.release
        : parsed.hasFlag('--profile')
            ? BuildMode.profile
            : BuildMode.debug;
    final projectRoot = parsed.option('--project') ?? Directory.current.path;
    final vmPort = int.tryParse(parsed.option('--vm-port') ?? '') ??
        DebugShimInjector.defaultVmServicePort;
    final useDebugShim = mode == BuildMode.debug && !parsed.hasFlag('--no-shim');

    // 1. Resolve target Android/iDroid device.
    final devices = await ctx.idroid.listDevices();
    final requestedSerial = parsed.option('-d') ?? parsed.option('--device');
    final target = requestedSerial != null
        ? devices.where((d) => d.serial == requestedSerial).firstOrNull
        : devices.where((d) => d.isReady).firstOrNull ?? devices.firstOrNull;

    if (target == null) {
      c.fail('No Android iDroid host connected. Run `macless devices` first.');
      return 1;
    }
    if (!target.isArm64) {
      c.fail('Device ${target.serial} (${target.abi}) is not ARM64.');
      return 1;
    }
    if (!target.idroidInstalled) {
      c.fail(
        'iDroid (${ctx.manifest.idroid.androidPackage}) is not installed on '
        '${target.model} [${target.serial}].',
      );
      return 1;
    }

    // 2. Build unsigned .ipa with xcross (unless --skip-build).
    final String resolvedIpaPath;
    if (!parsed.hasFlag('--skip-build')) {
      c.step('1/4 Building unsigned iOS ${mode.name} bundle via xcross...');
      final build = await ctx.xcross.buildFlutterIpa(
        projectRoot: projectRoot,
        mode: mode,
        target: parsed.option('-t') ?? parsed.option('--target'),
        flavor: parsed.option('--flavor'),
        dartDefines: [
          ...parsed.multi('-D'),
          ...parsed.multi('--dart-define'),
        ],
        ipa: !useDebugShim,
      );
      final builtPath = build.outputPath;
      if (build.exitCode != 0 || builtPath == null) {
        c.fail('Build failed or output bundle not found.');
        return build.exitCode == 0 ? 1 : build.exitCode;
      }

      if (useDebugShim) {
        final appDir = Directory(builtPath);
        final ipaPath = appDir.path.replaceFirst(RegExp(r'\.app$'), '.ipa');
        c.step(
          'Injecting iDroid Debug JIT & Hot Reload shim (port $vmPort)...',
        );
        final shim = await ctx.debugShim.injectAndPackage(
          appDir: appDir,
          outputIpaPath: ipaPath,
          vmServicePort: vmPort,
        );
        if (!shim.ok || shim.ipaPath == null) {
          c.fail(shim.message);
          return 1;
        }
        resolvedIpaPath = shim.ipaPath!;
        c.ok(shim.message);
      } else {
        resolvedIpaPath = builtPath;
        c.ok('Built $resolvedIpaPath');
      }
    } else {
      final provided = parsed.option('--ipa');
      if (provided == null || !File(provided).existsSync()) {
        c.fail('--skip-build requires --ipa <path-to-ipa>.');
        return 1;
      }
      resolvedIpaPath = provided;
    }

    // 3. Push & trigger iDroid installer over ADB.
    c.step('2/4 Installing IPA onto iDroid (${target.model} [${target.serial}])...');
    final install = await ctx.idroid.installIpa(
      serial: target.serial,
      localIpaPath: resolvedIpaPath,
    );
    if (!install.ok) {
      c.fail(install.message);
      return 1;
    }
    c.ok(install.message);

    // Optional desktop mirroring via scrcpy.
    Process? mirrorProc;
    if (parsed.hasFlag('--mirror')) {
      c.step('Opening iDroid screen mirror via scrcpy...');
      mirrorProc = await ctx.idroid.startMirror(serial: target.serial);
      if (mirrorProc == null) {
        c.warn('scrcpy not found on PATH; continuing without mirror window.');
      }
    }

    // 4. Attach Hot Reload in debug mode.
    if (mode != BuildMode.debug || parsed.hasFlag('--no-attach')) {
      c.ok('Done! Launch the app from the iDroid Home Screen.');
      return 0;
    }

    final manualUri = parsed.option('--debug-uri');
    ({Uri uri, int port})? vmService;

    if (manualUri != null) {
      final parsedUri = Uri.parse(manualUri);
      final port = parsedUri.port > 0 ? parsedUri.port : vmPort;
      await ctx.idroid.forwardTcpPort(serial: target.serial, port: port);
      vmService = (uri: parsedUri, port: port);
    } else if (useDebugShim) {
      final forwarded = await ctx.idroid.forwardTcpPort(
        serial: target.serial,
        port: vmPort,
      );
      if (!forwarded) {
        c.fail('adb forward tcp:$vmPort failed.');
        mirrorProc?.kill();
        return 1;
      }
      c.step('3/4 Waiting for Flutter Dart VM Service on http://127.0.0.1:$vmPort/ ...');
      c.info('Open the newly installed app inside iDroid to start live Hot Reload.');
      final uri = await ctx.debugShim.waitForVmService(port: vmPort);
      if (uri != null) {
        vmService = (uri: uri, port: vmPort);
      }
    } else {
      c.step('3/4 Waiting for Flutter Dart VM Service URI from iDroid logs...');
      c.info('Open the newly installed app inside iDroid to start the debug session.');
      vmService = await ctx.idroid.waitForVmServiceUri(serial: target.serial);
      if (vmService != null) {
        final forwarded = await ctx.idroid.forwardTcpPort(
          serial: target.serial,
          port: vmService.port,
        );
        if (!forwarded) {
          c.fail('adb forward tcp:${vmService.port} failed.');
          mirrorProc?.kill();
          return 1;
        }
      }
    }

    if (vmService == null) {
      c.warn(
        'Timed out waiting for Dart VM Service. Once the app is running, run '
        '`flutter attach --debug-uri=http://127.0.0.1:$vmPort/ --device-id=${target.serial}`.',
      );
      mirrorProc?.kill();
      return 0;
    }

    c.ok('Connected to Dart VM Service at ${vmService.uri}');
    c.step('4/4 Attaching `flutter attach` (press r to Hot Reload, R to Hot Restart)...');
    final attachCode = await ctx.flutter.attach(
      projectRoot: projectRoot,
      debugUri: vmService.uri,
      target: parsed.option('-t') ?? parsed.option('--target'),
      deviceId: target.serial,
    );
    mirrorProc?.kill();
    return attachCode;
  }
}
