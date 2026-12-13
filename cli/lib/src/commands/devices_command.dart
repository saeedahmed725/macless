import 'command.dart';

final class DevicesCommand implements MaclessCommand {
  @override
  String get name => 'devices';

  @override
  String get summary => 'List connected Android devices eligible to host iDroid.';

  @override
  String get usage => 'macless devices';

  @override
  Future<int> run(MaclessContext ctx, List<String> args) async {
    final c = ctx.console;
    if (await ctx.idroid.adbPath() == null) {
      c.fail('adb not found on PATH.');
      return 1;
    }

    final devices = await ctx.idroid.listDevices();
    if (devices.isEmpty) {
      c.warn('No ADB devices detected. Connect an ARM64 Android phone via USB.');
      return 0;
    }

    c.title('Connected Android / iDroid Devices');
    for (final d in devices) {
      final status = d.isReady
          ? 'READY'
          : !d.isArm64
              ? 'UNSUPPORTED-ARCH (${d.abi})'
              : 'INSTALL-IDROID';
      final ram = d.ramGb.toStringAsFixed(1);
      final line =
          '${d.serial.padRight(20)} ${d.model.padRight(18)} '
          '${d.abi.padRight(10)} ${ram}GB  kernel=${d.kernelVersion}  [$status]';
      if (d.isReady) {
        c.ok(line);
      } else {
        c.warn(line);
      }
    }
    return 0;
  }
}
