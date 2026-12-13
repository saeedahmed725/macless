import 'command.dart';

final class MirrorCommand implements MaclessCommand {
  @override
  String get name => 'mirror';

  @override
  String get summary => 'Mirror the Android iDroid display to your desktop via scrcpy.';

  @override
  String get usage => 'macless mirror [-d <adb-serial>]';

  @override
  Future<int> run(MaclessContext ctx, List<String> args) async {
    final parsed = ParsedArgs.parse(args, valueOptions: {'-d', '--device'});
    if (await ctx.idroid.scrcpyPath() == null) {
      ctx.console.fail('scrcpy not found on PATH. Install scrcpy first.');
      return 1;
    }
    final devices = await ctx.idroid.listDevices();
    final serial = parsed.option('-d') ??
        parsed.option('--device') ??
        devices.where((d) => d.isReady).firstOrNull?.serial ??
        devices.firstOrNull?.serial;

    if (serial == null) {
      ctx.console.fail('No ADB device connected.');
      return 1;
    }
    ctx.console.step('Launching scrcpy mirror for $serial...');
    return ctx.runner.runInteractive('scrcpy', [
      '-s',
      serial,
      '--window-title',
      'Macless (iDroid)',
    ]);
  }
}
