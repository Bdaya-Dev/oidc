package com.bdayadev.oidc.example;

import androidx.annotation.NonNull;
import io.flutter.embedding.android.FlutterFragmentActivity;
import io.flutter.embedding.engine.FlutterEngine;
import io.flutter.embedding.engine.plugins.FlutterPlugin;

/**
 * Registers {@code flutter_secure_storage}, which this example has as a dev
 * dependency for its integration tests.
 *
 * <p>Patrol runs {@code flutter build apk --config-only} before it builds the
 * test APK. That writes the plugin registrant of a release build, which leaves
 * out dev dependencies, although the debug build still contains their code. An
 * app that lists the plugin under {@code dependencies} needs none of this.
 */
public class MainActivity extends FlutterFragmentActivity {
    private static final String SECURE_STORAGE =
            "com.it_nomads.fluttersecurestorage.FlutterSecureStoragePlugin";

    @Override
    public void configureFlutterEngine(@NonNull FlutterEngine flutterEngine) {
        super.configureFlutterEngine(flutterEngine);
        try {
            Class<? extends FlutterPlugin> plugin =
                    Class.forName(SECURE_STORAGE).asSubclass(FlutterPlugin.class);
            if (!flutterEngine.getPlugins().has(plugin)) {
                flutterEngine.getPlugins().add(plugin.getDeclaredConstructor().newInstance());
            }
        } catch (ClassNotFoundException releaseBuild) {
            // A release build has no dev dependencies.
        } catch (ReflectiveOperationException e) {
            throw new IllegalStateException(e);
        }
    }
}
