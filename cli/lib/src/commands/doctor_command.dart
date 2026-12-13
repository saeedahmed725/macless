import 'command.dart';

/// Verifies every host tool, connected Android iDroid host, and upstream pin.
final class DoctorCommand implements MaclessCommand {
  @override
  String get name => 'doctor';

  @override
  String get summary =>
      'Check Flutter, xcross, ADB, scrcpy, and connected Android iDroid devices.';

  @override
  String get usage => 'macless doctor';

  @override
  Future<int> run(MaclessContext ctx, List<String> args) async {
    final c = ctx.console;
    var ok = true;

    c.title('Macless Doctor — Host Toolchain');

    final flutterPath = await ctx.flutter.flutterPath();
    if (flutterPath != null) {
      final ver = await ctx.flutter.version() ?? 'detected';
      c.ok('Flutter: $ver ($flutterPath)');
    } else {
      c.fail('Flutter not found on PATH.');
      ok = false;
    }

    final xcrossPath = await ctx.xcross.executablePath();
    if (xcrossPath != null) {
      final ver = await ctx.xcross.version() ?? 'detected';
      c.ok('xcross: $ver ($xcrossPath)');
    } else {
      c.fail(
        'xcross not found on PATH. Install from ${ctx.manifest.xcross.url} '
        '(min v${ctx.manifest.xcross.minVersion}).',
      );
      ok = false;
    }

    final adbPath = await ctx.idroid.adbPath();
    if (adbPath != null) {
      c.ok('ADB: $adbPath');
    } else {
      c.fail('ADB not found on PATH (install Android platform-tools).');
      ok = false;
    }

    final scrcpyPath = await ctx.idroid.scrcpyPath();
    if (scrcpyPath != null) {
      c.ok('scrcpy (optional screen mirror): $scrcpyPath');
    } else {
      c.warn('scrcpy not found (optional: install for desktop iDroid mirroring).');
    }

    c.title('Connected iDroid Hosts (Android ARM64)');
    if (adbPath != null) {
      final devices = await ctx.idroid.listDevices();
      if (devices.isEmpty) {
        c.warn('No Android devices connected via ADB.');
      } else {
        for (final d in devices) {
          final ram = d.ramGb.toStringAsFixed(1);
          if (d.isReady) {
            c.ok(
              '${d.model} [${d.serial}] — ${d.abi}, kernel ${d.kernelVersion}, '
              '${ram}GB RAM, iDroid installed',
            );
          } else {
            c.warn(
              '${d.model} [${d.serial}] — ${d.abi}, kernel ${d.kernelVersion}, '
              '${ram}GB RAM, iDroid=${d.idroidInstalled ? "installed" : "MISSING"}',
            );
          }
        }
      }
    }

    String shortSha(String s) => s.length >= 8 ? s.substring(0, 8) : s;

    c.title('Upstream Compatibility Pins');
    c.info(
      'xcross (${ctx.manifest.xcross.repo}): '
      '${shortSha(ctx.manifest.xcross.verifiedCommit)} '
      '(${ctx.manifest.xcross.verifiedDate})',
    );
    c.info(
      'iDroid (${ctx.manifest.idroid.repo}): '
      '${shortSha(ctx.manifest.idroid.verifiedCommit)} '
      '(${ctx.manifest.idroid.verifiedDate})',
    );
    if (ctx.manifest.sourcePath != null) {
      c.dim('Manifest: ${ctx.manifest.sourcePath}');
    }

    return ok ? 0 : 1;
  }
}
