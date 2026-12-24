@TestOn('vm')
library;

import 'dart:io';

import 'package:test/test.dart';
import 'package:yaml/yaml.dart';

/// The repository root: the closest parent whose pubspec declares a workspace.
Directory _root() {
  var dir = Directory.current.absolute;
  while (true) {
    final pubspec = File('${dir.path}/pubspec.yaml');
    if (pubspec.existsSync() && _yaml(pubspec)['workspace'] != null) return dir;
    if (dir.parent.path == dir.path) {
      throw StateError('No workspace pubspec above ${Directory.current.path}');
    }
    dir = dir.parent;
  }
}

YamlMap _yaml(File file) => loadYaml(file.readAsStringSync()) as YamlMap;

void main() {
  // `dart test --platform chrome` exits 79 in a package whose test files are
  // all VM-only, which fails the main-branch browser sweep.
  test('every package in the browser sweep has a test a browser can run', () {
    final root = _root();
    final pubspec = _yaml(File('${root.path}/pubspec.yaml'));
    final melos = pubspec['melos'] as YamlMap;
    final scripts = melos['scripts'] as YamlMap;
    final script = scripts['test:web:single'] as YamlMap;
    final filters = script['packageFilters'] as YamlMap;
    final ignored = (filters['ignore'] as YamlList).cast<String>();

    final swept = <String>[];
    final vmOnly = <String>[];
    for (final entry in (pubspec['workspace'] as YamlList).cast<String>()) {
      final package = _yaml(File('${root.path}/$entry/pubspec.yaml'));
      final name = package['name'] as String;
      final dependencies = package['dependencies'] as YamlMap?;
      final tests = Directory('${root.path}/$entry/test');
      if ((dependencies?.containsKey('flutter') ?? false) ||
          ignored.contains(name) ||
          !tests.existsSync()) {
        continue;
      }
      swept.add(name);
      final runsInBrowser = tests
          .listSync(recursive: true)
          .whereType<File>()
          .where((file) => file.path.endsWith('_test.dart'))
          .any((file) => !file.readAsStringSync().contains("@TestOn('vm')"));
      if (!runsInBrowser) vmOnly.add(name);
    }

    expect(swept, contains('oidc_core'));
    expect(vmOnly, isEmpty);
  });
}
