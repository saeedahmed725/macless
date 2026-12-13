import 'command.dart';

/// Updates external upstreams without breaking Macless:
/// - Runs `xcross update` directly (upstream stays cleanly decoupled).
/// - Displays verified `tiann/iDroid` release/patch status from `upstream.json`.
final class UpdateCommand implements MaclessCommand {
  @override
  String get name => 'update';

  @override
  String get summary =>
      'Check or update xcross and show iDroid upstream release status.';

  @override
  String get usage => 'macless update [--check]';

  @override
  Future<int> run(MaclessContext ctx, List<String> args) async {
    final c = ctx.console;
    final parsed = ParsedArgs.parse(args);
    final checkOnly = parsed.hasFlag('--check');

    c.title('Updating Macless Upstreams');

    if (await ctx.xcross.executablePath() != null) {
      c.step(checkOnly ? 'Checking xcross updates...' : 'Running `xcross update`...');
      final code = await ctx.xcross.update(checkOnly: checkOnly);
      if (code != 0) {
        c.warn('xcross update exited with code $code.');
      }
    } else {
      c.warn('xcross not installed yet: ${ctx.manifest.xcross.url}');
    }

    c.title('iDroid Upstream Status');
    c.info('Repository: ${ctx.manifest.idroid.url}');
    c.info('Verified commit: ${ctx.manifest.idroid.verifiedCommit}');
    c.info('Min Android APK release: ${ctx.manifest.idroid.minRelease}');
    c.info('Docker image (ARM64): ${ctx.manifest.idroid.dockerImage}');
    if (ctx.manifest.idroid.patches.isNotEmpty) {
      c.info('Optional ikernel patch queue:');
      for (final p in ctx.manifest.idroid.patches) {
        c.dim('  - $p');
      }
      c.dim(
        'Test patches against latest iDroid: '
        './scripts/apply-idroid-patches.sh --check /path/to/iDroid',
      );
    }
    return 0;
  }
}
