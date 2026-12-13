import 'dart:io';

import 'package:macless/macless.dart';

const String _version = '0.1.0';

Future<void> main(List<String> arguments) async {
  final ctx = MaclessContext();
  final commands = <MaclessCommand>[
    DoctorCommand(),
    DevicesCommand(),
    BuildCommand(),
    RunCommand(),
    LogsCommand(),
    MirrorCommand(),
    PanelCommand(),
    UpdateCommand(),
  ];

  if (arguments.isEmpty ||
      arguments.first == '-h' ||
      arguments.first == '--help') {
    _printHelp(commands);
    exit(0);
  }
  if (arguments.first == '-v' || arguments.first == '--version') {
    stdout.writeln('macless $_version');
    exit(0);
  }

  final name = arguments.first;
  final command = commands.where((c) => c.name == name).firstOrNull;
  if (command == null) {
    stderr.writeln('Unknown command: "$name"\n');
    _printHelp(commands);
    exit(64);
  }

  final rest = arguments.sublist(1);
  if (rest.contains('-h') || rest.contains('--help')) {
    stdout.writeln('${command.summary}\n\nUsage:\n  ${command.usage}');
    exit(0);
  }

  final code = await command.run(ctx, rest);
  exit(code);
}

void _printHelp(List<MaclessCommand> commands) {
  stdout.writeln('''
Macless v$_version — Build, install, and hot-reload Flutter iOS apps without a Mac or iPhone.
Orchestrates arxdeus/xcross (native Windows/Linux .ipa builds) + tiann/iDroid (ARM64 iOS runtime).

Usage:
  macless <command> [options]

Commands:''');
  for (final c in commands) {
    stdout.writeln('  ${c.name.padRight(12)} ${c.summary}');
  }
  stdout.writeln('\nRun `macless <command> --help` for command options.');
}
