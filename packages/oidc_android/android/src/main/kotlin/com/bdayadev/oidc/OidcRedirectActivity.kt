package com.bdayadev.oidc

import android.app.Activity
import android.content.Intent
import android.os.Bundle

/**
 * Transparent receiver for the OAuth/OIDC redirect.
 *
 * Declared in this package's `AndroidManifest.xml` with an `<intent-filter>`
 * whose `<data android:scheme="${oidcRedirectScheme}"/>` is driven by a single
 * manifest placeholder the consuming app sets in its `app/build.gradle`.
 *
 * This is the fallback capture path. Auth Tab returns the redirect through the
 * Activity Result API and never reaches here. Browsers without Auth Tab support
 * degrade to a plain Custom Tab, which navigates to the redirect rather than
 * intercepting it; without this receiver that navigation resolves to no app.
 *
 * The activity keeps the app's default task affinity, and deliberately does not
 * set `taskAffinity=""` or `singleTask`: a custom-scheme redirect resolved to an
 * activity with the app's affinity brings the existing task to the foreground,
 * so finishing this transparent activity returns the user to the host
 * `FlutterActivity`.
 *
 * The redirect is delivered in memory. When Android killed the app's process
 * while the browser was open, this activity starts a new process in which no
 * flow is waiting. If the redirect answers a sign-in that was still open, it is
 * then stored, and Dart finishes that sign-in when the app runs again
 * ([OidcPlugin.keepRedirect]). Any other redirect is dropped.
 */
class OidcRedirectActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        deliver(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        deliver(intent)
    }

    private fun deliver(intent: Intent?) {
        val redirect = intent?.data
        if (redirect == null || OidcPlugin.handleRedirect(redirect)) {
            finish()
        } else {
            // Stays in front until the redirect is stored, so the process can't
            // be killed for its memory before that.
            OidcPlugin.keepRedirect(this, redirect, ::finish)
        }
    }
}
