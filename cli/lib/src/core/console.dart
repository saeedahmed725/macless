import 'dart:io';

/// Minimal ANSI console helper that degrades cleanly when stdout is not a TTY.
final class Console {
  Console({bool? useColor}) : _color = useColor ?? stdout.hasTerminal;

  final bool _color;

  String _wrap(String code, String text) =>
      _color ? '\x1B[${code}m$text\x1B[0m' : text;

  void title(String text) => stdout.writeln('\n${_wrap('1;36', text)}');
  void step(String text) => stdout.writeln('${_wrap('1;34', '==>')} $text');
  void ok(String text) => stdout.writeln('  ${_wrap('32', '[OK]')} $text');
  void warn(String text) => stdout.writeln('  ${_wrap('33', '[WARN]')} $text');
  void fail(String text) => stderr.writeln('  ${_wrap('31', '[FAIL]')} $text');
  void info(String text) => stdout.writeln('  $text');
  void dim(String text) => stdout.writeln('  ${_wrap('90', text)}');
}
