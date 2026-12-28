// Copyright (c) 2020, Rik Bellens. All rights reserved. Use of this source code
// is governed by a BSD-style license that can be found in the LICENSE file.

/// Parses and encodes X.509 certificates, certification requests and PEM
/// files.
///
/// New code can import `package:x509_plus/x509_plus.dart`, which exports the
/// same API. This entrypoint keeps the original `x509` package's import path
/// working.
library;

export 'src/x509_base.dart';
