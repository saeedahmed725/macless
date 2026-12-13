import 'dart:io';

import '../core/process_runner.dart';

enum BuildMode { debug, profile, release }

/// Adapter around the external `xcross` CLI (arxdeus/xcross).
///
/// By invoking `xcross` as an external subprocess rather than forking its
/// codebase, Macless automatically inherits every upstream xcross update
/// (`xcross update`) with zero merge conflicts.
final class XcrossAdapter {
  const XcrossAdapter(this._runner);

  final ProcessRunner _runner;

  Future<String?> executablePath() => _runner.which('xcross');

  Future<String?> version() async {
    final res = await _runner.run('xcross', ['--version']);
    if (!res.ok) return null;
    return res.stdout.trim();
  }

  Future<int> update({bool checkOnly = false}) {
    return _runner.runInteractive(
      'xcross',
      ['update', if (checkOnly) '--check'],
    );
  }

  Future<int> doctor({required String projectRoot}) {
    return _runner.runInteractive(
      'xcross',
      ['flutter', 'doctor'],
      workingDirectory: projectRoot,
    );
  }

  /// Builds an **unsigned** arm64 iOS `.ipa` (or `.app`) natively on Windows/Linux.
  ///
  /// iDroid's `idroid-installd` ad-hoc signs unsigned Mach-O binaries on install,
  /// so no Apple ID or provisioning profile is needed for local development.
  Future<({int exitCode, String? outputPath})> buildFlutterIpa({
    required String projectRoot,
    BuildMode mode = BuildMode.debug,
    String? target,
    String? flavor,
    List<String> dartDefines = const [],
    bool ipa = true,
  }) async {
    final args = <String>[
      'flutter',
      'build',
      '--target-platform',
      'iphone',
      switch (mode) {
        BuildMode.debug => '--debug',
        BuildMode.profile => '--profile',
        BuildMode.release => '--release',
      },
      if (ipa) '--ipa',
      if (target != null) ...['-t', target],
      if (flavor != null) ...['--flavor', flavor],
      for (final def in dartDefines) ...['-D', def],
    ];

    final code = await _runner.runInteractive(
      'xcross',
      args,
      workingDirectory: projectRoot,
    );
    if (code != 0) return (exitCode: code, outputPath: null);

    final appName = readFlutterAppName(projectRoot);
    final ext = ipa ? '.ipa' : '.app';
    final sep = Platform.pathSeparator;
    final expected =
        '$projectRoot${sep}build${sep}xcross-ios$sep$appName$ext';
    final exists = ipa
        ? File(expected).existsSync()
        : Directory(expected).existsSync();
    return (exitCode: 0, outputPath: exists ? expected : null);
  }

  /// Reads the `name:` field from a Flutter project's `pubspec.yaml`.
  static String readFlutterAppName(String projectRoot) {
    final file = File('$projectRoot${Platform.pathSeparator}pubspec.yaml');
    if (!file.existsSync()) return 'Runner';
    for (final line in file.readAsLinesSync()) {
      final match = RegExp(r'^\s*name\s*:\s*([A-Za-z0-9_]+)').firstMatch(line);
      if (match != null) return match.group(1)!;
    }
    return 'Runner';
  }
}
