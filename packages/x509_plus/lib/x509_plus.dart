// Copyright (c) 2020, Rik Bellens. All rights reserved. Use of this source code
// is governed by a BSD-style license that can be found in the LICENSE file.

/// Parses and encodes X.509 certificates, certification requests and PEM
/// files.
///
/// Read a PEM file with [parsePem], which yields [X509Certificate],
/// [CertificationRequest] or key objects, and write a public key back with
/// [toPem].
///
/// This is the entrypoint that matches the package name. The original
/// `x509.dart` entrypoint exports the same API.
library;

export 'x509.dart';
