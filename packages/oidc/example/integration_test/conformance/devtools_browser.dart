// Shared by every platform's harness. The macOS-only guards that need
// oidc_darwin live in macos_browser_guard.dart.
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;

/// A `launchUrl` for the macOS loopback flow that opens each URL in the
/// CI-owned headless browser behind [devtools] (`PUT /json/new?<url>` on its
/// DevTools HTTP endpoint) instead of the default browser.
///
/// Tabs whose flow is long over are closed so a plan of ~50 logins doesn't
/// keep ~50 pages alive; the newest [keepTabs] stay open, which covers the
/// lifecycle suite's concurrent flows.
Future<bool> Function(Uri url) devtoolsLauncher(
  Uri devtools, {
  @visibleForTesting Dio? dio,
  int keepTabs = 8,
}) {
  final client =
      dio ??
      Dio(
        BaseOptions(
          baseUrl: devtools.toString(),
          connectTimeout: const Duration(seconds: 10),
          receiveTimeout: const Duration(seconds: 10),
        ),
      );
  final openTabs = <String>[];
  return (url) async {
    final res = await client.put<Map<String, dynamic>>(
      '/json/new?${Uri.encodeComponent(url.toString())}',
    );
    final id = res.data?['id'];
    if (id is String) {
      openTabs.add(id);
    }
    while (openTabs.length > keepTabs) {
      final old = openTabs.removeAt(0);
      try {
        await client.get<void>('/json/close/$old');
      } on DioException {
        // Already gone; nothing to close.
      }
    }
    return true;
  };
}
