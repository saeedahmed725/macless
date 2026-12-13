import 'dart:io';

import '../adapters/xcross_adapter.dart';
import '../debug/debug_shim_injector.dart';
import 'command.dart';

final class BuildCommand implements MaclessCommand {
  @override
  String get name => 'build';

  @override
  String get summary =>
      'Build an unsigned arm64 iOS .ipa natively via xcross (no Mac required).';

  @override
  String get usage =>
      'macless build [--debug|--profile|--release] [--flavor <name>] '
      '[-t <lib/main.dart>] [-D KEY=VAL] [--vm-port <8888>] [--no-shim]';

  @override
  Future<int> run(MaclessContext ctx, List<String> args) async {
    final parsed = ParsedArgs.parse(
      args,
      valueOptions: {'-t', '--target', '--flavor', '--project', '--vm-port'},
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

    if (await ctx.xcross.executablePath() == null) {
      ctx.console.fail(
        'xcross is required for Macless local builds. '
        'Install from ${ctx.manifest.xcross.url}',
      );
      return 1;
    }

    ctx.console.step(
      'Building unsigned iOS ${mode.name} .ipa via xcross in $projectRoot',
    );
    final res = await ctx.xcross.buildFlutterIpa(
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

    if (res.exitCode != 0) {
      ctx.console.fail('xcross build failed (exit ${res.exitCode}).');
      return res.exitCode;
    }

    if (useDebugShim && res.outputPath != null) {
      final appDir = Directory(res.outputPath!);
      final ipaPath = appDir.path.replaceFirst(RegExp(r'\.app$'), '.ipa');
      ctx.console.step(
        'Injecting iDroid Debug JIT & Hot Reload shim (port $vmPort)...',
      );
      final shim = await ctx.debugShim.injectAndPackage(
        appDir: appDir,
        outputIpaPath: ipaPath,
        vmServicePort: vmPort,
      );
      if (!shim.ok || shim.ipaPath == null) {
        ctx.console.fail(shim.message);
        return 1;
      }
      ctx.console.ok(shim.message);
      return 0;
    }

    if (res.outputPath != null) {
      ctx.console.ok('Unsigned IPA ready: ${res.outputPath}');
    } else {
      ctx.console.warn(
        'Build succeeded, but could not locate build/xcross-ios/<app>.ipa automatically.',
      );
    }
    return 0;
  }
}
