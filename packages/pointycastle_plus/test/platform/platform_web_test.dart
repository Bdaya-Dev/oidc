@TestOn('browser')
library;

import 'package:pointycastle_plus/src/platform_check/platform_check.dart';
import 'package:test/test.dart';

// dart2js represents every number as a JS double, so `1` and `1.0` are the
// same object and integers are limited to 53 bits. dart2wasm has real 64-bit
// ints, like the VM. (pointycastle_plus fork: upstream's test assumed dart2js.)
const bool _jsNumbers = identical(1, 1.0);

void main() {
  test('is not native', () {
    expect(Platform.instance.platform, equals('web'));
    expect(Platform.instance.isNative, equals(false));
    expect(Platform.instance.fullWidthInteger, equals(!_jsNumbers));
  });

  test('width assertion', () {
    if (_jsNumbers) {
      expect(() => {Platform.instance.assertFullWidthInteger()},
          throwsA(TypeMatcher<PlatformException>()));
    } else {
      expect(() => Platform.instance.assertFullWidthInteger(), returnsNormally);
    }
  });
}
