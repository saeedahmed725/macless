import 'dart:convert';
import 'dart:io';

/// Result of a completed subprocess invocation.
final class CommandResult {
  const CommandResult({
    required this.exitCode,
    required this.stdout,
    required this.stderr,
  });

  final int exitCode;
  final String stdout;
  final String stderr;

  bool get ok => exitCode == 0;
}

/// Cross-platform subprocess runner (Windows, Linux, macOS).
final class ProcessRunner {
  const ProcessRunner();

  /// Resolves an executable on PATH using `where` on Windows or `which` on POSIX.
  Future<String?> which(String executable) async {
    final locator = Platform.isWindows ? 'where' : 'which';
    final res = await run(locator, [executable]);
    if (!res.ok) return null;
    final firstLine = res.stdout
        .split(RegExp(r'\r?\n'))
        .map((l) => l.trim())
        .firstWhere((l) => l.isNotEmpty, orElse: () => '');
    return firstLine.isEmpty ? null : firstLine;
  }

  /// Runs a command and captures stdout/stderr as UTF-8.
  Future<CommandResult> run(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
  }) async {
    try {
      final result = await Process.run(
        executable,
        arguments,
        workingDirectory: workingDirectory,
        environment: environment,
        runInShell: Platform.isWindows,
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      );
      return CommandResult(
        exitCode: result.exitCode,
        stdout: result.stdout as String,
        stderr: result.stderr as String,
      );
    } on ProcessException catch (e) {
      return CommandResult(
        exitCode: 127,
        stdout: '',
        stderr: e.message,
      );
    }
  }

  /// Runs a command inheriting the parent terminal (ideal for interactive tools
  /// such as `xcross`, `flutter attach`, or live log streaming).
  Future<int> runInteractive(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
  }) async {
    final process = await Process.start(
      executable,
      arguments,
      workingDirectory: workingDirectory,
      environment: environment,
      runInShell: Platform.isWindows,
      mode: ProcessStartMode.inheritStdio,
    );
    return process.exitCode;
  }

  /// Starts a long-running background/streaming process.
  Future<Process> start(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
  }) {
    return Process.start(
      executable,
      arguments,
      workingDirectory: workingDirectory,
      environment: environment,
      runInShell: Platform.isWindows,
    );
  }
}
