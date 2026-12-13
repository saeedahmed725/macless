import 'dart:convert';
import 'dart:io';

/// Verified upstream metadata loaded from `upstream.json`.
final class UpstreamInfo {
  const UpstreamInfo({
    required this.name,
    required this.repo,
    required this.url,
    required this.license,
    required this.verifiedCommit,
    required this.verifiedDate,
    this.minVersion,
    this.minRelease,
    this.androidPackage,
    this.dockerImage,
    this.patches = const [],
  });

  final String name;
  final String repo;
  final String url;
  final String license;
  final String verifiedCommit;
  final String verifiedDate;
  final String? minVersion;
  final String? minRelease;
  final String? androidPackage;
  final String? dockerImage;
  final List<String> patches;

  factory UpstreamInfo.fromJson(String name, Map<String, dynamic> json) {
    return UpstreamInfo(
      name: name,
      repo: json['repo'] as String? ?? '',
      url: json['url'] as String? ?? '',
      license: json['license'] as String? ?? '',
      verifiedCommit: json['verifiedCommit'] as String? ?? '',
      verifiedDate: json['verifiedDate'] as String? ?? '',
      minVersion: json['minVersion'] as String?,
      minRelease: json['minRelease'] as String?,
      androidPackage: json['androidPackage'] as String?,
      dockerImage: json['dockerImage'] as String?,
      patches: (json['patches'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .toList(),
    );
  }
}

final class UpstreamManifest {
  const UpstreamManifest({
    required this.xcross,
    required this.idroid,
    this.sourcePath,
  });

  final UpstreamInfo xcross;
  final UpstreamInfo idroid;
  final String? sourcePath;

  /// Searches current directory and parent directories for `upstream.json`.
  static UpstreamManifest? loadFromHierarchy([Directory? start]) {
    var dir = (start ?? Directory.current).absolute;
    for (var i = 0; i < 6; i++) {
      final file = File('${dir.path}${Platform.pathSeparator}upstream.json');
      if (file.existsSync()) {
        final raw = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
        final upstreams = raw['upstreams'] as Map<String, dynamic>? ?? {};
        return UpstreamManifest(
          xcross: UpstreamInfo.fromJson(
            'xcross',
            upstreams['xcross'] as Map<String, dynamic>? ?? {},
          ),
          idroid: UpstreamInfo.fromJson(
            'idroid',
            upstreams['idroid'] as Map<String, dynamic>? ?? {},
          ),
          sourcePath: file.path,
        );
      }
      final parent = dir.parent;
      if (parent.path == dir.path) break;
      dir = parent;
    }
    return null;
  }

  /// Fallback embedded defaults when `macless` is run outside its repo checkout.
  static const UpstreamManifest defaults = UpstreamManifest(
    xcross: UpstreamInfo(
      name: 'xcross',
      repo: 'arxdeus/xcross',
      url: 'https://github.com/arxdeus/xcross',
      license: 'AGPL-3.0-only',
      verifiedCommit: 'fd0fecbe0809145ef80888692f9a4224600fb333',
      verifiedDate: '2026-12-13',
      minVersion: '2.0.3',
    ),
    idroid: UpstreamInfo(
      name: 'idroid',
      repo: 'tiann/iDroid',
      url: 'https://github.com/tiann/iDroid',
      license: 'GPL-3.0-or-later',
      verifiedCommit: '1400566154c8f3b552c21284d4f996056ca09db2',
      verifiedDate: '2026-12-13',
      minRelease: 'v0.6',
      androidPackage: 'dev.idroid.panel',
      dockerImage: 'ghcr.io/tiann/idroid:latest',
    ),
  );
}
