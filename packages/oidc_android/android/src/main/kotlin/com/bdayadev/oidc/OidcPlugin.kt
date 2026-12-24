package com.bdayadev.oidc

import android.app.Activity
import android.app.Application
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import androidx.activity.ComponentActivity
import androidx.activity.result.ActivityResultLauncher
import androidx.browser.auth.AuthTabIntent
import androidx.browser.customtabs.CustomTabColorSchemeParams
import androidx.browser.customtabs.CustomTabsCallback
import androidx.browser.customtabs.CustomTabsClient
import androidx.browser.customtabs.CustomTabsIntent
import androidx.browser.customtabs.CustomTabsServiceConnection
import androidx.browser.customtabs.CustomTabsSession
import androidx.browser.customtabs.EngagementSignalsCallback
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.PluginRegistry

/**
 * First-party Android implementation of the oidc browser primitive.
 *
 * Opens the authorization / end-session URL (already fully built by Dart
 * `oidc_core`, including PKCE/state/nonce) and returns the captured redirect
 * URI string back to Dart, which parses it. No OIDC logic lives here.
 *
 * Redirect capture is dual-path because [AuthTabIntent] performs no capability
 * detection: `launch()` only sets extras on an Intent, and `Builder.build()`
 * attaches a null EXTRA_SESSION so browsers without Auth Tab support treat it
 * as an ordinary Custom Tab.
 *
 *  1. Auth Tab (Chrome 137+): the redirect returns through the Activity Result
 *     API, which survives process death. Preferred when available.
 *  2. [OidcRedirectActivity]: every other browser degrades to a plain Custom
 *     Tab, which navigates to the redirect rather than intercepting it. The
 *     plugin-owned intent-filter catches that navigation. Without it the
 *     redirect resolves to no app at all.
 *
 * Whichever path fires first wins; [finishPending] resolves the Dart callback
 * exactly once.
 *
 * Path 2 requires the consuming app to declare its redirect scheme via the
 * `oidcRedirectScheme` manifest placeholder. Path 1 additionally requires a
 * [ComponentActivity] host such as `FlutterFragmentActivity`; on a plain
 * `FlutterActivity` the plugin opens a Custom Tab directly and relies on
 * path 2.
 *
 * The Dart<->native transport is the Pigeon-generated [OidcAndroidHostApi]
 * (compiler-enforced method/argument types) plus a Pigeon event channel
 * ([StreamNativeEventsStreamHandler]) for observability events.
 */
class OidcPlugin :
    FlutterPlugin,
    ActivityAware,
    OidcAndroidHostApi {

    private var binding: ActivityPluginBinding? = null
    private var activity: Activity? = null

    private var pendingCallback: ((Result<String?>) -> Unit)? = null
    private var expectedRedirect: Uri? = null
    private var redirectHandled = false
    // Set when the host stops (the browser covers it, or the app went to
    // the background); read and cleared by [hostWatch] at its next resume.
    private var hostLeft = false

    // Set when our own [dismissBrowser] relaunch reaches the host through
    // onNewIntent, which precedes the resume it causes; consumed by that resume.
    // Nothing is reset when the relaunch is requested, so a relaunch the system
    // silently blocks (Android 10+ background starts) never arrives here and
    // leaves [hostLeft] set: a later real resume still ends the flow it should.
    private var relaunchSeen = false

    // True while the browser reports (through [customTabsCallbackFor]) that the
    // Custom Tab is minimized to a floating window (Chrome 124+). The tab is
    // then still open although the host is in front, so it is not a closed tab
    // (#510). Cleared when the flow ends or the tab is expanded.
    private var tabMinimized = false

    /**
     * The callback for the session of one launch. [owner] is the flow that
     * launch belongs to: a report from the tab of an earlier flow (one left
     * floating after its flow ended) names a different flow and changes nothing.
     */
    internal fun customTabsCallbackFor(owner: String?) = object : CustomTabsCallback() {
        override fun onMinimized(extras: Bundle) {
            if (pendingCallback != null && flowId == owner) tabMinimized = true
        }

        override fun onUnminimized(extras: Bundle) {
            if (flowId == owner) tabMinimized = false
        }
    }

    // Closing a minimized tab from its floating window reports nothing else.
    // Chrome sends this when the session ends, but only to users who allow
    // usage reporting, so it narrows the gap rather than closing it.
    internal fun engagementCallbackFor(owner: String?) = object : EngagementSignalsCallback {
        override fun onSessionEnded(didUserInteract: Boolean, extras: Bundle) {
            // Delivered on a binder thread; the flow state and the Pigeon reply
            // belong to the main thread, and a second reply would throw.
            mainHandler.post {
                if (pendingCallback != null && flowId == owner && tabMinimized) finishWithCancel()
            }
        }
    }

    // Opens the Custom Tabs session of one launch; null when no browser offers
    // the service, or before it has connected. Each plain Custom Tab launch
    // opens its own session, so a report can be tied to the flow whose tab sent
    // it. With no factory the tab is launched without a session and a minimize
    // is indistinguishable from a return. Bound lazily by the first plain Custom
    // Tab launch: apps that never sign in, and Auth Tab hosts, never start the
    // browser's service. Also the seam tests use to capture each launch's
    // callbacks.
    internal var tabSessionFactory: (
        (CustomTabsCallback, EngagementSignalsCallback) -> CustomTabsSession?
    )? = null
    private var tabsConnection: CustomTabsServiceConnection? = null
    private var launchWhenBound: (() -> Unit)? = null

    // Whether the tab of the flow in flight was launched with a session. A
    // session that connects after the launch does not cover that tab, so it
    // cannot report its minimize; the resume then has nothing to wait for.
    private var tabHasSession = false

    // Counts host resumes, so a grace check only acts for the resume that
    // scheduled it.
    private var resumeGeneration = 0

    // Starts the service bind; false when it did not start. A seam so tests can
    // drive the connection without a browser.
    internal var startBind: (Activity, CustomTabsServiceConnection) -> Boolean =
        { host, connection ->
            val pkg = CustomTabsClient.getPackageName(host, null)
            pkg != null && CustomTabsClient.bindCustomTabsService(host, pkg, connection)
        }

    private val newIntentListener = PluginRegistry.NewIntentListener { intent ->
        if (intent.getBooleanExtra(EXTRA_DISMISS, false)) relaunchSeen = true
        // Only observed, never consumed: other plugins and the app still see it.
        false
    }

    // The flow id of every Auth Tab launched whose Activity Result has not been
    // delivered yet, oldest first. A dismissed tab still reports RESULT_CANCELED
    // later, possibly after the next flow started; its result must not end that
    // flow. Results are matched to launches in order, one per tab, which holds
    // while tabs close in the order they were opened. An id is only queued once
    // its launch has returned.
    private val authTabFlowIds = ArrayDeque<String?>()
    private val mainHandler = Handler(Looper.getMainLooper())

    // Pigeon event sink for observability events; non-null while Dart listens.
    private var eventSink: PigeonEventSink<Map<String, Any?>>? = null
    private val eventHandler = object : StreamNativeEventsStreamHandler() {
        override fun onListen(p0: Any?, sink: PigeonEventSink<Map<String, Any?>>) {
            eventSink = sink
        }

        override fun onCancel(p0: Any?) {
            eventSink = null
        }
    }
    private var flowId: String? = null
    private var flowCounter = 0

    // Auth Tab redirect-capture launcher; non-null only when the host Activity
    // is a ComponentActivity (e.g. FlutterFragmentActivity). Required for the
    // `useAuthTab: force` path.
    private var authLauncher: ActivityResultLauncher<Intent>? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) =
        attachToEngine(binding.binaryMessenger)

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) =
        detachFromEngine(binding.binaryMessenger)

    internal fun attachToEngine(messenger: BinaryMessenger) {
        // Pigeon host API (replaces the hand-rolled MethodChannel). The channel
        // names live in the generated OidcNative.g.kt / oidc_native.g.dart.
        OidcAndroidHostApi.setUp(messenger, this)
        // Observability event channel.
        StreamNativeEventsStreamHandler.register(messenger, eventHandler)
    }

    internal fun detachFromEngine(messenger: BinaryMessenger) {
        // The Dart side awaiting the reply goes with the engine. End the flow
        // the way [cancel] does (USER_CANCELLED, which Dart reads as "no
        // result") rather than leaving it pending, so a redirect that arrives
        // later cannot be consumed by this detached instance. The flow id check
        // in every timer then also stops them from touching a later flow.
        finishWithCancel()
        OidcAndroidHostApi.setUp(messenger, null)
        eventSink = null
        // Usually the host is already detached; this makes it certain, and
        // drops the lifecycle callbacks, the new-intent listener and the
        // Custom Tabs binding this instance registered.
        detachActivity()
        hostLeft = false
        relaunchSeen = false
        resumeGeneration++
        if (activeInstance === this) activeInstance = null
    }

    /** Emits an observability event to Dart on the main thread. */
    private fun emit(type: String, extra: Map<String, Any?> = emptyMap()) {
        val sink = eventSink ?: return
        val event = HashMap<String, Any?>()
        event.putAll(extra)
        // The envelope goes last, so no payload key can overwrite it.
        event["type"] = type
        event["flowId"] = flowId
        event["timestampMs"] = System.currentTimeMillis()
        mainHandler.post { sink.success(event) }
    }

    // region ActivityAware — we only need the Activity to launch the Custom Tab
    // and to observe its lifecycle for cancellation; the redirect itself is
    // captured by OidcRedirectActivity, not by an Activity intent-filter.
    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        this.binding = binding
        this.activity = binding.activity
        binding.activity.application.unregisterActivityLifecycleCallbacks(hostWatch)
        binding.activity.application.registerActivityLifecycleCallbacks(hostWatch)
        binding.removeOnNewIntentListener(newIntentListener)
        binding.addOnNewIntentListener(newIntentListener)
        registerAuthTabLauncher(binding.activity)
    }

    /** Starts binding the Custom Tabs service. False when nothing was started. */
    private fun bindCustomTabsSession(host: Activity): Boolean {
        if (tabsConnection != null) return true
        val connection = object : CustomTabsServiceConnection() {
            override fun onCustomTabsServiceConnected(
                name: android.content.ComponentName,
                client: CustomTabsClient,
            ) = onTabsClient(client)

            override fun onServiceDisconnected(name: android.content.ComponentName?) {
                tabSessionFactory = null
            }
        }
        val started = try {
            startBind(host, connection)
        } catch (_: RuntimeException) {
            false
        }
        if (!started) {
            // Release the connection whatever the return value says.
            try {
                host.unbindService(connection)
            } catch (_: RuntimeException) {
            }
            return false
        }
        tabsConnection = connection
        return true
    }

    private fun onTabsClient(client: CustomTabsClient) = onTabsConnected { callback, engagement ->
        client.newSession(callback)?.also { session ->
            try {
                session.setEngagementSignalsCallback({ it.run() }, engagement, Bundle.EMPTY)
            } catch (_: RuntimeException) {
                // Older browsers lack the API; the grace window still applies.
            } catch (_: android.os.RemoteException) {
            }
        }
    }

    internal fun onTabsConnected(
        factory: ((CustomTabsCallback, EngagementSignalsCallback) -> CustomTabsSession?)?,
    ) {
        tabSessionFactory = factory
        launchWhenBound?.invoke()
    }

    private fun unbindCustomTabsSession() {
        val connection = tabsConnection
        tabsConnection = null
        tabSessionFactory = null
        launchWhenBound = null
        if (connection != null) {
            try {
                activity?.unbindService(connection)
            } catch (_: RuntimeException) {
            }
        }
    }

    /**
     * Ends a pending flow as cancelled when its host comes back to the front
     * after it was stopped. A Custom Tab closed without a redirect reports
     * nothing else on a host without an Activity Result launcher (#506). A
     * redirect or an Auth Tab result arrives before that resume and has
     * already resolved the flow, so it wins. A host that only paused was never
     * stopped, so nothing covered it and its resume ends nothing.
     *
     * A resume after a stop is not always a closed tab: Chrome 124+ can
     * minimize the tab into a floating window, which resumes the host while the
     * tab stays open. When the tab was launched with a session, the cancel
     * waits [MINIMIZE_GRACE_MS] for that tab's minimize report and is dropped
     * if it arrives; a tab without a session cancels at once.
     */
    private val hostWatch = object : Application.ActivityLifecycleCallbacks {
        override fun onActivityStopped(a: Activity) {
            if (a !== activity) return
            hostLeft = true
            // A relaunch that arrived while the host was already in front gets
            // no resume; it must not swallow a later one.
            relaunchSeen = false
        }

        override fun onActivityResumed(a: Activity) {
            if (a !== activity) return
            if (relaunchSeen) {
                // Our own relaunch landed: the browser is gone and nothing
                // was cancelled by the user.
                relaunchSeen = false
                hostLeft = false
                return
            }
            if (!hostLeft) return
            hostLeft = false
            // A minimized tab is still open, floating over the host: the user
            // has not closed it, so the flow stays alive for its redirect.
            if (tabMinimized) return
            if (!tabHasSession) {
                // No session on this tab means no minimize report can ever arrive.
                finishWithCancel()
                return
            }
            // Entering picture-in-picture is two-phase: the system resumes the
            // host first, and Chrome reports onMinimized only after the window
            // change, across a binder (#510). Give the report time to arrive.
            val expected = flowId
            val generation = ++resumeGeneration
            mainHandler.postDelayed({
                if (pendingCallback != null && flowId == expected &&
                    generation == resumeGeneration && !tabMinimized && !hostLeft
                ) {
                    finishWithCancel()
                }
            }, MINIMIZE_GRACE_MS)
        }

        override fun onActivityCreated(a: Activity, state: Bundle?) = Unit
        override fun onActivityStarted(a: Activity) = Unit
        override fun onActivityPaused(a: Activity) = Unit
        override fun onActivitySaveInstanceState(a: Activity, state: Bundle) = Unit
        override fun onActivityDestroyed(a: Activity) = Unit
    }

    /**
     * Registers an Auth Tab result launcher when the host is a
     * [ComponentActivity] (e.g. `FlutterFragmentActivity`). Uses the
     * key-based `activityResultRegistry` so it can be registered after the
     * Activity is resumed (a plugin can't register in `onCreate`). Stays null
     * for a plain `FlutterActivity`, in which case the `useAuthTab: force`
     * path falls back to Custom Tabs.
     */
    private fun registerAuthTabLauncher(host: Activity) {
        authLauncher?.unregister()
        authLauncher = (host as? ComponentActivity)?.activityResultRegistry?.register(
            "com.bdayadev.oidc.authtab",
            AuthTabIntent.AuthenticateUserResultContract(),
        ) { result -> handleAuthResult(result) }
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) =
        onAttachedToActivity(binding)

    override fun onDetachedFromActivityForConfigChanges() = detachActivity()

    override fun onDetachedFromActivity() = detachActivity()

    private fun detachActivity() {
        unbindCustomTabsSession()
        authLauncher?.unregister()
        authLauncher = null
        activity?.application?.unregisterActivityLifecycleCallbacks(hostWatch)
        binding?.removeOnNewIntentListener(newIntentListener)
        binding = null
        activity = null
    }
    // endregion

    // region OidcAndroidHostApi — both flows are identical natively: open a URL
    // and capture the redirect. Pigeon guarantees `url` is non-null.
    override fun authorize(
        url: String,
        redirectUri: String?,
        callbackScheme: String?,
        options: Map<String, Any?>,
        callback: (Result<String?>) -> Unit,
    ) = startFlow(url, redirectUri, options, callback)

    override fun endSession(
        url: String,
        redirectUri: String?,
        callbackScheme: String?,
        options: Map<String, Any?>,
        callback: (Result<String?>) -> Unit,
    ) = startFlow(url, redirectUri, options, callback)

    override fun cancel() {
        val hadFlow = pendingCallback != null
        finishWithCancel()
        if (hadFlow) {
            // Nobody closed the browser, so close it here, the way a redirect
            // does. Without this the tab keeps covering the app, the app never
            // resumes, and the next queued flow waits for the user to close a
            // tab they no longer care about.
            //
            // The relaunch resumes the host; that resume is ours, not a closed
            // tab, so it must not cancel a flow started before it lands.
            dismissBrowser()
        }
    }
    // endregion

    private fun startFlow(
        url: String,
        redirectUri: String?,
        options: Map<String, Any?>,
        callback: (Result<String?>) -> Unit,
    ) {
        val host = activity
        if (host == null) {
            callback(
                Result.failure(
                    FlutterError("NO_ACTIVITY", "Plugin is not attached to an Activity", null),
                ),
            )
            return
        }
        // Safety net: Dart's OidcInteractiveFlowCoordinator never sends a
        // second call while one is pending. If one arrives anyway (another
        // engine, a direct host-API caller), the newest wins, and the old call
        // fails with SUPERSEDED rather than a USER_CANCELLED that would read
        // as "the user closed the browser".
        finishWithError(
            "SUPERSEDED",
            "A newer native flow replaced this one",
            "cancelled",
        )

        pendingCallback = callback
        expectedRedirect = redirectUri?.let(Uri::parse)
        redirectHandled = false
        tabHasSession = false
        flowId = (++flowCounter).toString()
        // Must be set before the browser opens so OidcRedirectActivity can
        // reach this instance.
        activeInstance = this

        val ephemeral = options["ephemeralBrowsing"] as? Boolean == true
        emit("opening")

        // Auth Tab where the host supports it; the same intent degrades to a
        // plain Custom Tab elsewhere, where OidcRedirectActivity completes the
        // flow instead. A plain FlutterActivity has no ActivityResultLauncher,
        // so open a Custom Tab directly and rely on the intent-filter.
        //
        // `useAuthTab` overrides that default: `never` pins the Custom Tabs +
        // intent-filter path even on a ComponentActivity host, and `force`
        // refuses to silently downgrade when Auth Tab is unavailable.
        val launcher = authLauncher
        when (options["useAuthTab"] as? String ?: "auto") {
            "never" -> launchCustomTabWhenReady(host, url, ephemeral, options)
            "force" -> {
                if (launcher == null) {
                    finishPending(
                        Result.failure(
                            FlutterError(
                                "NO_COMPONENT_ACTIVITY",
                                "useAuthTab: force requires a ComponentActivity host " +
                                    "(e.g. FlutterFragmentActivity) to receive the Auth Tab " +
                                    "result. Use OidcAuthTabMode.auto to allow the Custom Tabs " +
                                    "fallback.",
                                null,
                            ),
                        ),
                    )
                    return
                }
                launchAuthTab(launcher, url, ephemeral, options)
            }
            else -> if (launcher != null) {
                launchAuthTab(launcher, url, ephemeral, options)
            } else {
                launchCustomTabWhenReady(host, url, ephemeral, options)
            }
        }
        scheduleFlowTimeout(options)
    }

    /**
     * Opens an Auth Tab. This is the DEFAULT path whenever the host is a
     * [ComponentActivity] (e.g. `FlutterFragmentActivity`, which this plugin's
     * own docs recommend) and the browser supports it.
     *
     * [AuthTabIntent.Builder] exposes only a fraction of what
     * [CustomTabsIntent.Builder] does: there is no title visibility, URL-bar
     * hiding, share state, close-button position, partial-height sizing, or
     * arbitrary Intent extras on this API. Those options are Custom Tabs only.
     *
     * They used to be dropped in silence here, which meant the same option an
     * app set worked on a plain `FlutterActivity` and did nothing on a
     * `FlutterFragmentActivity` -- looking random rather than path-dependent.
     * Anything unsupported is now reported through the observability channel as
     * `optionIgnoredOnAuthTab`, one event per option, so the loss is visible.
     */
    private fun launchAuthTab(
        launcher: ActivityResultLauncher<Intent>,
        url: String,
        ephemeral: Boolean,
        options: Map<String, Any?>,
    ) {
        reportOptionsUnsupportedByAuthTab(options)
        val authTab = AuthTabIntent.Builder()
            .setEphemeralBrowsingEnabled(ephemeral)
            .build()
        val redirect = expectedRedirect
        val host = redirect?.host
        try {
            if (redirect?.scheme.equals("https", ignoreCase = true) && host != null) {
                // https / App-Links variant.
                authTab.launch(launcher, Uri.parse(url), host, redirect?.path ?: "/")
            } else {
                authTab.launch(launcher, Uri.parse(url), redirect?.scheme ?: "")
            }
        } catch (e: RuntimeException) {
            // No tab opened, so no result will ever come for this flow: do not
            // queue its id (it would sit in front of every later result), and
            // end the call exactly once.
            emit("failed", mapOf("error" to mapOf("kind" to "startFailed")))
            finishPending(
                Result.failure(
                    FlutterError(
                        "START_FAILED",
                        "The Auth Tab could not be launched: ${e.message}",
                        null,
                    ),
                ),
            )
            return
        }
        authTabFlowIds.addLast(flowId)
        // Bounds the memory of a tab that never reports; it does not realign
        // the queue, which assumes one result per launched tab.
        while (authTabFlowIds.size > MAX_TRACKED_AUTH_TABS) authTabFlowIds.removeFirst()
        emit(
            "opened",
            mapOf(
                "sessionType" to if (ephemeral) "ephemeral" else "standard",
                "captureMode" to "authTab",
            ),
        )
    }

    /**
     * Custom Tabs options that [AuthTabIntent.Builder] has no equivalent for.
     *
     * Kept as data rather than scattered `if`s so the set is greppable and so a
     * new option added to `OidcNativeOptionsAndroid` is a one-line decision
     * here instead of an invisible omission.
     */
    private val authTabUnsupportedOptions = listOf(
        "showTitle",
        "urlBarHidingEnabled",
        "shareState",
        "closeButtonPosition",
        "colorSchemes",
        "partialCustomTabs",
        "rawIntentExtras",
    )

    /** Emits one `optionIgnoredOnAuthTab` event per option this path drops. */
    private fun reportOptionsUnsupportedByAuthTab(options: Map<String, Any?>) {
        for (name in authTabUnsupportedOptions) {
            val value = options[name] ?: continue
            // Skip values that are merely the model's default, so an app that
            // never touched the option is not warned about it.
            if (value is Boolean && !value) continue
            if (value is Map<*, *> && value.isEmpty()) continue
            if (value is String && value == "browserDefault") continue
            emit("optionIgnoredOnAuthTab", mapOf("option" to name))
        }
    }

    /**
     * Binds the Custom Tabs session on first use and launches once it is
     * ready, so the first tab already has a session. If the
     * browser does not connect within [BIND_WAIT_MS] the tab opens without one.
     */
    private fun launchCustomTabWhenReady(
        host: Activity,
        url: String,
        ephemeral: Boolean,
        options: Map<String, Any?>,
    ) {
        if (tabSessionFactory != null || !bindCustomTabsSession(host)) {
            launchCustomTab(host, url, ephemeral, options)
            return
        }
        val expected = flowId
        var launched = false
        val launch = object : () -> Unit {
            override fun invoke() {
                if (launched) return
                launched = true
                // Another flow may have registered its own hook by now.
                if (launchWhenBound === this) launchWhenBound = null
                if (pendingCallback != null && flowId == expected) {
                    // The host may have changed while the bind was pending.
                    val current = activity
                    if (current == null) {
                        finishPending(
                            Result.failure(
                                FlutterError("NO_ACTIVITY", "Plugin is not attached to an Activity", null),
                            ),
                        )
                    } else {
                        launchCustomTab(current, url, ephemeral, options)
                    }
                }
            }
        }
        launchWhenBound = launch
        mainHandler.postDelayed(launch, BIND_WAIT_MS)
    }

    /**
     * Opens a plain Custom Tab for hosts that are not a [ComponentActivity] and
     * therefore have no [ActivityResultLauncher]. The redirect can only return
     * through [OidcRedirectActivity] on this path.
     */
    private fun launchCustomTab(
        host: Activity,
        url: String,
        ephemeral: Boolean,
        options: Map<String, Any?>,
    ) {
        try {
            val owner = flowId
            val session = tabSessionFactory?.invoke(customTabsCallbackFor(owner), engagementCallbackFor(owner))
            tabHasSession = session != null
            val builder = CustomTabsIntent.Builder(session)
                .setEphemeralBrowsingEnabled(ephemeral)
            applyCustomTabsOptions(builder, options)
            val intent = builder.build()
            applyRawIntentExtras(intent.intent, options)
            intent.launchUrl(host, Uri.parse(url))
        } catch (e: RuntimeException) {
            // A builder rejecting an option, or no browser to start. This can
            // run from a posted task, where a throw would crash the app.
            emit("failed", mapOf("error" to mapOf("kind" to "startFailed")))
            finishPending(
                Result.failure(
                    FlutterError("START_FAILED", "The Custom Tab could not be launched: ${e.message}", null),
                ),
            )
            return
        }
        emit(
            "opened",
            mapOf(
                "sessionType" to if (ephemeral) "ephemeral" else "standard",
                "captureMode" to "customTabsRedirectActivity",
            ),
        )
    }

    /**
     * Delivers a redirect URI captured by the intent-filter. Returns true when
     * the in-flight flow consumed it. Runs on the main thread.
     *
     * Only a redirect matching the flow's own `redirect_uri` is accepted, so an
     * unrelated deep link cannot resolve an in-flight login.
     */
    private fun onRedirect(data: Uri): Boolean {
        if (pendingCallback == null || redirectHandled) return false
        val expected = expectedRedirect ?: return false
        if (!data.scheme.equals(expected.scheme, ignoreCase = true)) return false
        // Custom-scheme redirects may omit a host; match host only when present.
        if (!expected.host.isNullOrEmpty() &&
            !data.host.equals(expected.host, ignoreCase = true)
        ) {
            return false
        }
        redirectHandled = true
        emit(
            "redirectReceived",
            mapOf(
                "scheme" to data.scheme,
                "host" to data.host,
                "hasCode" to (data.getQueryParameter("code") != null),
                "hasState" to (data.getQueryParameter("state") != null),
                "hasError" to (data.getQueryParameter("error") != null),
                "captureMode" to "customTabsRedirectActivity",
            ),
        )
        finishPending(Result.success(data.toString()))
        // The CLEAR_TOP relaunch below resumes the host; that resume is ours,
        // not a closed tab, so it must not cancel a flow started before it lands.
        dismissBrowser()
        return true
    }

    /**
     * Applies the declarative `OidcNativeOptionsAndroid` fields to the builder.
     *
     * Every option here is public, documented API. Each was previously
     * serialized across the Pigeon boundary and dropped, so the Dart side
     * round-tripped a value that changed nothing.
     *
     * Unset (`null`) leaves the browser default; the model's own defaults are
     * chosen to match those, so a caller who sets nothing gets the same Intent
     * as before.
     */
    private fun applyCustomTabsOptions(
        builder: CustomTabsIntent.Builder,
        options: Map<String, Any?>,
    ) {
        (options["showTitle"] as? Boolean)?.let(builder::setShowTitle)
        (options["urlBarHidingEnabled"] as? Boolean)?.let(builder::setUrlBarHidingEnabled)

        when (options["shareState"] as? String) {
            "on" -> builder.setShareState(CustomTabsIntent.SHARE_STATE_ON)
            "off" -> builder.setShareState(CustomTabsIntent.SHARE_STATE_OFF)
            // browserDefault, or absent: leave SHARE_STATE_DEFAULT.
            else -> Unit
        }

        when (options["closeButtonPosition"] as? String) {
            "start" -> builder.setCloseButtonPosition(
                CustomTabsIntent.CLOSE_BUTTON_POSITION_START,
            )
            "end" -> builder.setCloseButtonPosition(
                CustomTabsIntent.CLOSE_BUTTON_POSITION_END,
            )
            else -> Unit
        }

        applyColorSchemes(builder, options["colorSchemes"] as? Map<*, *>)
        applyPartialCustomTabs(builder, options["partialCustomTabs"] as? Map<*, *>)
    }

    /** Maps `OidcCustomTabsColorSchemes` onto the builder. Colors are ARGB ints. */
    private fun applyColorSchemes(builder: CustomTabsIntent.Builder, schemes: Map<*, *>?) {
        if (schemes == null) return
        when (schemes["colorScheme"] as? String) {
            "light" -> builder.setColorScheme(CustomTabsIntent.COLOR_SCHEME_LIGHT)
            "dark" -> builder.setColorScheme(CustomTabsIntent.COLOR_SCHEME_DARK)
            "system" -> builder.setColorScheme(CustomTabsIntent.COLOR_SCHEME_SYSTEM)
            else -> Unit
        }
        colorParams(schemes["defaultParams"] as? Map<*, *>)?.let(
            builder::setDefaultColorSchemeParams,
        )
        colorParams(schemes["lightParams"] as? Map<*, *>)?.let {
            builder.setColorSchemeParams(CustomTabsIntent.COLOR_SCHEME_LIGHT, it)
        }
        colorParams(schemes["darkParams"] as? Map<*, *>)?.let {
            builder.setColorSchemeParams(CustomTabsIntent.COLOR_SCHEME_DARK, it)
        }
    }

    /** Builds `CustomTabColorSchemeParams`, or null when no color was supplied. */
    private fun colorParams(src: Map<*, *>?): CustomTabColorSchemeParams? {
        if (src == null) return null
        val params = CustomTabColorSchemeParams.Builder()
        var any = false
        (src["toolbarColor"] as? Number)?.let { params.setToolbarColor(it.toInt()); any = true }
        (src["secondaryToolbarColor"] as? Number)?.let {
            params.setSecondaryToolbarColor(it.toInt()); any = true
        }
        (src["navigationBarColor"] as? Number)?.let {
            params.setNavigationBarColor(it.toInt()); any = true
        }
        (src["navigationBarDividerColor"] as? Number)?.let {
            params.setNavigationBarDividerColor(it.toInt()); any = true
        }
        return if (any) params.build() else null
    }

    /**
     * Maps `OidcPartialCustomTabs` onto the builder.
     *
     * `setInitialActivityHeightPx` throws on a non-positive height, so a
     * caller's zero or negative value is dropped rather than crashing the flow.
     */
    private fun applyPartialCustomTabs(
        builder: CustomTabsIntent.Builder,
        partial: Map<*, *>?,
    ) {
        if (partial == null) return
        val height = (partial["initialHeightPx"] as? Number)?.toInt()
        if (height != null && height > 0) {
            val behavior = when (partial["resizeBehavior"] as? String) {
                "adjustable" -> CustomTabsIntent.ACTIVITY_HEIGHT_ADJUSTABLE
                "fixed" -> CustomTabsIntent.ACTIVITY_HEIGHT_FIXED
                else -> CustomTabsIntent.ACTIVITY_HEIGHT_DEFAULT
            }
            builder.setInitialActivityHeightPx(height, behavior)
        }
        (partial["toolbarCornerRadiusDp"] as? Number)?.let {
            builder.setToolbarCornerRadiusDp(it.toInt())
        }
        (partial["backgroundInteractionEnabled"] as? Boolean)?.let(
            builder::setBackgroundInteractionEnabled,
        )
    }

    /**
     * Forwards `rawIntentExtras` verbatim onto the built Intent.
     *
     * The Dart API restricts these to serializable primitives / List / Map, so
     * anything the Pigeon codec delivered is already a supported extra type.
     * Applied after `build()`, which means a raw extra whose key collides with
     * a builder-managed one REPLACES it -- `putExtra` overwrites. The original
     * comment here claimed the opposite. Last-write-wins is the intended
     * behaviour (a caller asking for a raw extra should get it), but it is an
     * override, not a guard.
     */
    private fun applyRawIntentExtras(intent: Intent, options: Map<String, Any?>) {
        val extras = options["rawIntentExtras"] as? Map<*, *> ?: return
        for ((key, value) in extras) {
            val name = key as? String ?: continue
            when (value) {
                null -> Unit
                is String -> intent.putExtra(name, value)
                is Boolean -> intent.putExtra(name, value)
                is Int -> intent.putExtra(name, value)
                is Long -> intent.putExtra(name, value)
                is Double -> intent.putExtra(name, value)
                is ArrayList<*> -> intent.putExtra(name, value)
                // A Kotlin Map is not itself Serializable, so it cannot go
                // through putExtra directly; HashMap is. Pigeon only delivers
                // primitives inside, so the copy is safe to serialize.
                //
                // This branch was missing while the doc comment above already
                // claimed Map support, and the raw-extras test covered only
                // String/Bool/Int -- so a documented type was dropped and
                // everything stayed green. Caught in review, not by the suite.
                is Map<*, *> -> intent.putExtra(name, HashMap(value))
                else -> emit(
                    "rawIntentExtraSkipped",
                    // Not "type": emit() merges this map over the event's own "type".
                    mapOf("key" to name, "valueType" to value.javaClass.simpleName),
                )
            }
        }
    }

    /**
     * Brings the host Activity back to the front, popping the browser with it.
     *
     * `CustomTabsIntent.launchUrl` starts the browser with no
     * `FLAG_ACTIVITY_NEW_TASK`, so the Custom Tab lives in the host app's OWN
     * task: host -> CustomTab -> OidcRedirectActivity. Finishing the transparent
     * receiver pops only itself and leaves the user looking at the browser, which
     * they then have to close by hand.
     *
     * `CLEAR_TOP` pops everything above the host, taking the Custom Tab with it.
     * `SINGLE_TOP` delivers to the existing instance through `onNewIntent`
     * instead of recreating it, so the Flutter engine and its widget state
     * survive.
     *
     * The intent-filter path needs this after a redirect, and [cancel] uses it on
     * both paths: an Auth Tab that the app ends itself is popped the same way,
     * and its late RESULT_CANCELED finds no pending flow ([handleAuthResult]).
     * Auth Tab closes its own tab when it returns an Activity Result.
     */
    private fun dismissBrowser() {
        val host = activity ?: return
        try {
            host.startActivity(
                Intent(host, host.javaClass)
                    // Tells [newIntentListener] this is our own relaunch.
                    .putExtra(EXTRA_DISMISS, true)
                    .addFlags(
                        Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP,
                    ),
            )
        } catch (_: RuntimeException) {
            // The system may refuse to start the host from the background. The
            // flow is already resolved; the tab stays until the user leaves it.
        }
    }

    /** Handles the Auth Tab [AuthTabIntent.AuthResult] on the main thread. */
    private fun handleAuthResult(authResult: AuthTabIntent.AuthResult) {
        // Each tab reports once, in launch order. A result that belongs to an
        // earlier flow (a tab we dismissed, or one an intent-filter redirect
        // already resolved) is not this flow's. With nothing recorded (a result
        // redelivered after the plugin was re-created) it is taken as current.
        val owner = authTabFlowIds.removeFirstOrNull()
        if (owner != null && owner != flowId) return
        // The intent-filter path may have already resolved this flow; the tab
        // then reports RESULT_CANCELED as it closes. Never override a success.
        if (pendingCallback == null || redirectHandled) return
        when (authResult.resultCode) {
            AuthTabIntent.RESULT_OK -> {
                val uri = authResult.resultUri
                redirectHandled = true
                if (uri != null) {
                    emit(
                        "redirectReceived",
                        mapOf(
                            "scheme" to uri.scheme,
                            "host" to uri.host,
                            "hasCode" to (uri.getQueryParameter("code") != null),
                            "hasState" to (uri.getQueryParameter("state") != null),
                            "hasError" to (uri.getQueryParameter("error") != null),
                        ),
                    )
                }
                finishPending(Result.success(uri?.toString()))
            }
            AuthTabIntent.RESULT_VERIFICATION_FAILED -> {
                emit("failed", mapOf("error" to mapOf("kind" to "verificationFailed")))
                finishPending(
                    Result.failure(
                        FlutterError("VERIFICATION_FAILED", "App Links verification failed", null),
                    ),
                )
            }
            AuthTabIntent.RESULT_VERIFICATION_TIMED_OUT -> {
                emit("failed", mapOf("error" to mapOf("kind" to "verificationTimedOut")))
                finishPending(
                    Result.failure(
                        FlutterError("VERIFICATION_TIMED_OUT", "App Links verification timed out", null),
                    ),
                )
            }
            else -> {
                // RESULT_CANCELED / RESULT_UNKNOWN_CODE.
                emit("cancelled")
                finishPending(
                    Result.failure(
                        FlutterError("USER_CANCELLED", "The flow was cancelled by the user", null),
                    ),
                )
            }
        }
    }

    private fun cleanup() {
        tabMinimized = false
        pendingCallback = null
        expectedRedirect = null
        if (activeInstance === this) activeInstance = null
    }

    private fun scheduleFlowTimeout(options: Map<String, Any?>) {
        val seconds = (options["flowTimeoutSeconds"] as? Number)?.toLong() ?: return
        if (seconds <= 0) return
        val expectedFlowId = flowId
        mainHandler.postDelayed({
            if (pendingCallback != null && flowId == expectedFlowId) {
                emit("timeout", mapOf("afterSeconds" to seconds))
                // A distinct code, so Dart can tell a timeout from a user
                // closing the browser (USER_CANCELLED -> null).
                finishWithError(
                    "TIMEOUT",
                    "The flow timed out after $seconds seconds",
                    event = null,
                )
            }
        }, seconds * 1000)
    }

    /** Resolves and clears the in-flight callback exactly once. */
    private fun finishPending(result: Result<String?>) {
        val cb = pendingCallback ?: return
        cleanup()
        cb(result)
    }

    private fun finishWithCancel() =
        finishWithError("USER_CANCELLED", "The flow was cancelled by the user", "cancelled")

    /** Fails the pending flow with [code], emitting [event] first when set. */
    private fun finishWithError(code: String, message: String, event: String?) {
        if (pendingCallback == null) return
        if (event != null) emit(event)
        finishPending(Result.failure(FlutterError(code, message, null)))
    }

    companion object {
        // Marks the relaunch intent that [dismissBrowser] sends the host.
        private const val EXTRA_DISMISS = "com.bdayadev.oidc.dismiss"
        private const val MAX_TRACKED_AUTH_TABS = 8

        // How long a host resume waits for a minimize report before it counts
        // as a closed tab. Android enters picture-in-picture in two phases: it
        // resumes the host at once (RootWindowContainer
        // .moveActivityToPinnedRootTask) and applies the PiP mode after the
        // transition (ActivityRecord.scheduleUpdatePictureInPictureModeIfNeeded).
        // Chrome sends onMinimized from that later callback
        // (CustomTabMinimizationManager), and androidx posts it to the main
        // looper after a binder hop. One second covers the animation.
        private const val MINIMIZE_GRACE_MS = 1000L

        // Longest a first Custom Tab launch waits for the service connection.
        private const val BIND_WAIT_MS = 500L

        // The plugin instance currently awaiting a redirect. Set while a flow
        // is in flight so OidcRedirectActivity can deliver the captured URI
        // without needing an Activity/Binding reference.
        @Volatile
        private var activeInstance: OidcPlugin? = null

        /**
         * Delivers a redirect URI captured by [OidcRedirectActivity] to the
         * in-flight flow. Returns true if a flow consumed it. Invoked on the
         * main (UI) thread from the Activity lifecycle.
         */
        @JvmStatic
        fun handleRedirect(data: Uri): Boolean = activeInstance?.onRedirect(data) ?: false
    }
}
