package com.bdayadev.oidc.store

import io.flutter.embedding.engine.plugins.FlutterPlugin

/** Gives the Dart side of the token storage its [Keystore]. */
class OidcDefaultStorePlugin : FlutterPlugin {
    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        AndroidKeystoreApi.setUp(binding.binaryMessenger, Keystore(binding.applicationContext))
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        AndroidKeystoreApi.setUp(binding.binaryMessenger, null)
    }
}
