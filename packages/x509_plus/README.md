# x509_plus

[![Test and Code Coverage](https://github.com/Bdaya-Dev/oidc/actions/workflows/tests.yaml/badge.svg?branch=main)](https://github.com/Bdaya-Dev/oidc/actions/workflows/tests.yaml?query=branch%3Amain)

A Dart library for parsing and working with X.509 certificates and certification requests.

`x509_plus` is a maintained fork of [`x509`](https://pub.dev/packages/x509) by Rik Bellens, kept in the [Bdaya-Dev/oidc](https://github.com/Bdaya-Dev/oidc/tree/main/packages/x509_plus) monorepo because [`jose_plus`](https://pub.dev/packages/jose_plus), and through it [`oidc`](https://pub.dev/packages/oidc), depend on it. The original BSD license and copyright notice are kept in [LICENSE](LICENSE). Thank you to the original author for the library this builds on.

If you are building an app that signs users in with OpenID Connect, depend on `oidc` instead. You don't need this package directly.

## Install

```sh
dart pub add x509_plus
```

Then import it:

```dart
import 'package:x509_plus/x509.dart';
```

`package:x509_plus/x509_plus.dart` exports the same API.

## Usage

`parsePem` returns every object it finds in the PEM text:

```dart
import 'dart:io';

import 'package:x509_plus/x509.dart';

void main() {
  final objects = parsePem(File('cert.pem').readAsStringSync());

  for (final object in objects) {
    print(object);
  }
}
```

See [example/main.dart](example/main.dart) for parsing a certification request.

## Issues

File bugs and feature requests on the [oidc issue tracker](https://github.com/Bdaya-Dev/oidc/issues). If a bug is in the original package too, say so and we will consider sending a fix upstream.
