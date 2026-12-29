package com.bdayadev.oidc.example;

import android.content.Context;
import androidx.test.platform.io.PlatformTestStorage;
import androidx.test.platform.io.PlatformTestStorageRegistry;
import java.io.File;
import java.io.FileInputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;

/**
 * Copies the E2E harness's event files (integration_test/e2e_events/) out of
 * the app's sandbox into androidx.test's TestStorage.
 *
 * <p>The Dart side writes {@code oidc_e2e/events-<proc>.jsonl} under
 * {@code Directory.systemTemp}, which is inside the app's data directory. The
 * orchestrator runs every Dart test in a fresh process and, with
 * {@code clearPackageData}, wipes that directory between tests, so each test's
 * file is copied here as soon as the test ends. With
 * {@code useTestStorageService}, TestStorage writes to the test services
 * package's storage, which clearPackageData does not touch, and Gradle pulls
 * it into {@code build/app/outputs/connected_android_test_additional_output/}.
 *
 * <p>A copy that fails throws, so that events don't go missing with nothing
 * pointing here. A test process that dies before its copy loses that test's
 * file: fix that before a check depends on these files.
 */
final class E2eEventsExport {
    private E2eEventsExport() {}

    static final String DIR = "oidc_e2e";

    static void copyToTestStorage(Context context) throws IOException {
        PlatformTestStorage storage = PlatformTestStorageRegistry.getInstance();
        // Directory.systemTemp maps to one of these, depending on the engine.
        File[] roots = {context.getCacheDir(), context.getCodeCacheDir()};
        for (File root : roots) {
            File dir = new File(root, DIR);
            File[] files = dir.listFiles();
            if (files == null) {
                continue;
            }
            for (File file : files) {
                if (!file.isFile() || !file.getName().endsWith(".jsonl")) {
                    continue;
                }
                try (InputStream in = new FileInputStream(file);
                        OutputStream out = storage.openOutputFile(DIR + "/" + file.getName())) {
                    byte[] buffer = new byte[8192];
                    int n;
                    while ((n = in.read(buffer)) != -1) {
                        out.write(buffer, 0, n);
                    }
                }
            }
        }
    }
}
