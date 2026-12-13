import '../adapters/flutter_attach_adapter.dart';
import '../adapters/idroid_android_adapter.dart';
import '../adapters/xcross_adapter.dart';
import '../core/console.dart';
import '../core/process_runner.dart';
import '../core/upstream_manifest.dart';
import '../debug/debug_shim_injector.dart';

/// Shared dependency container passed to every CLI command.
final class MaclessContext {
  MaclessContext({
    ProcessRunner? runner,
    Console? console,
    UpstreamManifest? manifest,
  })  : runner = runner ?? const ProcessRunner(),
        console = console ?? Console(),
        manifest = manifest ??
            UpstreamManifest.loadFromHierarchy() ??
            UpstreamManifest.defaults {
    xcross = XcrossAdapter(this.runner);
    idroid = IDroidAndroidAdapter(
      this.runner,
      packageName: this.manifest.idroid.androidPackage ?? 'dev.idroid.panel',
    );
    flutter = FlutterAttachAdapter(this.runner);
    debugShim = DebugShimInjector(this.runner);
  }

  final ProcessRunner runner;
  final Console console;
  final UpstreamManifest manifest;
  late final XcrossAdapter xcross;
  late final IDroidAndroidAdapter idroid;
  late final FlutterAttachAdapter flutter;
  late final DebugShimInjector debugShim;
}

/// Minimal zero-dependency CLI flag parser.
final class ParsedArgs {
  const ParsedArgs({
    required this.flags,
    required this.options,
    required this.multiOptions,
    required this.positional,
  });

  final Set<String> flags;
  final Map<String, String> options;
  final Map<String, List<String>> multiOptions;
  final List<String> positional;

  bool hasFlag(String name) => flags.contains(name);
  String? option(String name) => options[name];
  List<String> multi(String name) => multiOptions[name] ?? const [];

  static ParsedArgs parse(
    List<String> args, {
    Set<String> valueOptions = const {},
    Set<String> multiValueOptions = const {},
  }) {
    final flags = <String>{};
    final options = <String, String>{};
    final multi = <String, List<String>>{};
    final positional = <String>[];

    for (var i = 0; i < args.length; i++) {
      final arg = args[i];
      if (!arg.startsWith('-')) {
        positional.add(arg);
        continue;
      }
      final eq = arg.indexOf('=');
      if (eq > 0) {
        final key = arg.substring(0, eq);
        final value = arg.substring(eq + 1);
        if (multiValueOptions.contains(key)) {
          (multi[key] ??= []).add(value);
        } else {
          options[key] = value;
        }
        continue;
      }
      if (multiValueOptions.contains(arg) && i + 1 < args.length) {
        (multi[arg] ??= []).add(args[++i]);
      } else if (valueOptions.contains(arg) && i + 1 < args.length) {
        options[arg] = args[++i];
      } else {
        flags.add(arg);
      }
    }
    return ParsedArgs(
      flags: flags,
      options: options,
      multiOptions: multi,
      positional: positional,
    );
  }
}

/// Zero-dependency `firstOrNull` extension for Dart 3 iterables.
extension IterableFirstOrNull<T> on Iterable<T> {
  T? get firstOrNull => isEmpty ? null : first;
}

abstract interface class MaclessCommand {
  String get name;
  String get summary;
  String get usage;
  Future<int> run(MaclessContext ctx, List<String> args);
}
