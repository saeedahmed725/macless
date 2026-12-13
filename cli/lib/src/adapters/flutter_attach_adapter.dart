import '../core/process_runner.dart';

/// Attaches the host `flutter` tool to a running Flutter Debug app inside iDroid
/// over a forwarded Dart VM Service URI, giving full `r` (Hot Reload), `R` (Hot
/// Restart), and DevTools support directly on Windows/Linux.
final class FlutterAttachAdapter {
  const FlutterAttachAdapter(this._runner);

  final ProcessRunner _runner;

  Future<String?> flutterPath() => _runner.which('flutter');

  Future<String?> version() async {
    final res = await _runner.run('flutter', ['--version', '--machine']);
    if (res.ok && res.stdout.trim().isNotEmpty) {
      final match = RegExp(r'"frameworkVersion"\s*:\s*"([^"]+)"')
          .firstMatch(res.stdout);
      if (match != null) return match.group(1);
    }
    final plain = await _runner.run('flutter', ['--version']);
    if (!plain.ok) return null;
    return plain.stdout.split(RegExp(r'\r?\n')).first.trim();
  }

  Future<int> attach({
    required String projectRoot,
    required Uri debugUri,
    String? target,
    String? deviceId,
  }) {
    return _runner.runInteractive(
      'flutter',
      [
        'attach',
        '--debug-uri',
        debugUri.toString(),
        if (deviceId != null) ...['--device-id', deviceId],
        if (target != null) ...['-t', target],
      ],
      workingDirectory: projectRoot,
    );
  }
}
