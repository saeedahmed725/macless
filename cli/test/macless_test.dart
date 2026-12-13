import 'dart:io';

import 'package:macless/macless.dart';

void _expect(bool condition, String message) {
  if (!condition) {
    stderr.writeln('TEST FAILED: $message');
    exit(1);
  }
}

void main() {
  // 1. Test zero-dependency CLI flag parser.
  final parsed = ParsedArgs.parse(
    [
      '--release',
      '-d',
      'ABC123',
      '-D',
      'ENV=dev',
      '-D=API=local',
      '--flavor=staging',
      'extra',
    ],
    valueOptions: {'-d', '--flavor'},
    multiValueOptions: {'-D'},
  );
  _expect(parsed.hasFlag('--release'), '--release flag parsed');
  _expect(parsed.option('-d') == 'ABC123', '-d value parsed');
  _expect(parsed.option('--flavor') == 'staging', '--flavor=staging parsed');
  _expect(
    parsed.multi('-D').length == 2 &&
        parsed.multi('-D')[0] == 'ENV=dev' &&
        parsed.multi('-D')[1] == 'API=local',
    '-D multi-values parsed',
  );
  _expect(parsed.positional.single == 'extra', 'positional argument parsed');

  // 2. Test loading upstream.json from repository hierarchy.
  final manifest = UpstreamManifest.loadFromHierarchy();
  _expect(manifest != null, 'upstream.json found in hierarchy');
  _expect(manifest!.xcross.repo == 'arxdeus/xcross', 'xcross repo verified');
  _expect(manifest.idroid.repo == 'tiann/iDroid', 'idroid repo verified');
  _expect(manifest.idroid.patches.length == 2, '2 iDroid patches registered');

  // 3. Test Flutter pubspec app name resolution.
  final tmp = Directory.systemTemp.createTempSync('macless_test_');
  try {
    File('${tmp.path}${Platform.pathSeparator}pubspec.yaml')
        .writeAsStringSync('name: my_counter_app\nversion: 1.0.0+1\n');
    final appName = XcrossAdapter.readFlutterAppName(tmp.path);
    _expect(appName == 'my_counter_app', 'pubspec name parsed');
  } finally {
    tmp.deleteSync(recursive: true);
  }

  stdout.writeln('All Macless tests passed!');
}
