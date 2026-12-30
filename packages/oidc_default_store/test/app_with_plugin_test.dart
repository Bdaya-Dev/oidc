@TestOn('vm')
library;

import 'package:flutter_test/flutter_test.dart';

import 'support/no_tests.dart'
    if (dart.library.io) 'app_with_plugin_vm.dart'
    as vm;

void main() => vm.main();
