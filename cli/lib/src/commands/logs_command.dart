import 'command.dart';

final class LogsCommand implements MaclessCommand {
  @override
  String get name => 'logs';

  @override
  String get summary => 'Stream live iDroid, ikernel, and Flutter logs over ADB.';

  @override
  String get usage => 'macless logs [-d <adb-serial>]';

  @override
  Future<int> run(MaclessContext ctx, List<String> args) async {
    final parsed = ParsedArgs.parse(args, valueOptions: {'-d', '--device'});
    final devices = await ctx.idroid.listDevices();
    final serial = parsed.option('-d') ??
        parsed.option('--device') ??
        devices.where((d) => d.isReady).firstOrNull?.serial ??
        devices.firstOrNull?.serial;

    if (serial == null) {
      ctx.console.fail('No ADB device connected.');
      return 1;
    }
    ctx.console.step('Streaming iDroid/Flutter logs from $serial (Ctrl+C to stop)...');
    return ctx.idroid.streamLogs(serial: serial);
  }
}
