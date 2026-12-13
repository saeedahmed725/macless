import 'dart:io';

import '../adapters/xcross_adapter.dart';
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
      '[-t <lib/main.dart>] [-D KEY=VAL]';

  @override
  Future<int> run(MaclessContext ctx, List<String> args) async {
    final parsed = ParsedArgs.parse(
      args,
      valueOptions: {'-t', '--target', '--flavor', '--project'},
      multiValueOptions: {'-D', '--dart-define'},
    );

    final mode = parsed.hasFlag('--release')
        ? BuildMode.release
        : parsed.hasFlag('--profile')
            ? BuildMode.profile
            : BuildMode.debug;
    final projectRoot = parsed.option('--project') ?? Directory.current.path;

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
      ipa: true,
    );

    if (res.exitCode != 0) {
      ctx.console.fail('xcross build failed (exit ${res.exitCode}).');
      return res.exitCode;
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
