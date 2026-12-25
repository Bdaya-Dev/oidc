import 'package:flutter_test/flutter_test.dart';

import '../tool/coverage_canary.dart';

/// One lcov record for [path] with a single line that ran [hits] times.
String _record(String path, int hits) =>
    'SF:$path\nDA:1,$hits\nend_of_record\n';

const _facade = 'packages/oidc_core/lib/src/endpoints/facade.dart';
const _store = 'packages/oidc_default_store/lib/src/oidc_default_store.dart';

void main() {
  test('passes when a sign-in left hits in both files', () {
    final report =
        _record('/home/runner/work/oidc/oidc/$_facade', 3) +
        _record('/home/runner/work/oidc/oidc/$_store', 1);

    expect(filesWithoutHits(report), isEmpty);
  });

  test('names the files that are listed with no hit line', () {
    // What Android and iOS reported while every test longer than 15 seconds
    // lost its coverage: the files are listed, and nothing in them ran.
    final report = _record(_facade, 0) + _record(_store, 0);

    expect(filesWithoutHits(report), requiredFiles);
  });

  test('names a file that is missing from the report', () {
    expect(filesWithoutHits(_record(_facade, 2)), [requiredFiles.last]);
  });

  test('reads Windows and package-relative paths', () {
    final report =
        _record(r'D:\a\oidc\oidc\' + _facade.replaceAll('/', r'\'), 1) +
        _record('../../oidc_default_store/lib/src/oidc_default_store.dart', 1);

    expect(filesWithoutHits(report), isEmpty);
  });

  test('a file with the same name in another package does not count', () {
    final report =
        _record('packages/oidc/lib/src/facade.dart', 5) + _record(_store, 1);

    expect(filesWithoutHits(report), [requiredFiles.first]);
  });
}
