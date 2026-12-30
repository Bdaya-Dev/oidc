package com.bdayadev.oidc

import android.app.Activity
import android.app.Application
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import androidx.activity.ComponentActivity
import androidx.activity.result.ActivityResultLauncher
import androidx.activity.result.ActivityResultRegistry
import androidx.browser.auth.AuthTabIntent
import androidx.browser.customtabs.CustomTabColorSchemeParams
import androidx.browser.customtabs.CustomTabsCallback
import androidx.browser.customtabs.CustomTabsClient
import androidx.browser.customtabs.CustomTabsIntent
import androidx.browser.customtabs.CustomTabsServiceConnection
import androidx.browser.customtabs.CustomTabsSession
import androidx.browser.customtabs.EngagementSignalsCallback
import androidx.core.util.Consumer
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.PluginRegistry
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executor
import java.util.concurrent.Executors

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
 *     API, which survives a configuration change. Preferred when available.
 *     Every launch registers its own result key, so a result always reaches
 *     the flow whose tab produced it, in whatever order the tabs close.
 *  2. [OidcRedirectActivity]: every other browser degrades to a plain Custom
 *     Tab, which navigates to the redirect rather than intercepting it. The
 *     plugin-owned intent-filter catches that navigation. Without it the
 *     redirect resolves to no app at all.
 *
 * Whichever path fires first wins; [finishPending] resolves the Dart callback
 * exactly once.
 *
 * If Android kills the process while the browser is open, the flow and the
 * Dart call that waits for it are gone, but the redirect still arrives in the
 * next process, on either path. The [InterruptedSignInStore] lists every
 * sign-in from before its browser opens until it ends, so the next process
 * knows which ones were still open. It keeps their redirects, and only theirs,
 * for Dart to finish the sign-in ([listPendingRedirects]):
 *
 *  1. The restored Activity still knows the request code of the open Auth Tab,
 *     and [adoptInterruptedAuthTabs] registers its key again.
 *  2. [OidcRedirectActivity] is started as always, finds no flow, and hands the
 *     redirect to [keepRedirect], which looks for the sign-in it answers.
 *
 * The same happens when only the engine went away, with the Activity that owns
 * it, and the process lived on.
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
    private var expectedRedirect: ExpectedRedirect? = null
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

    // Counts host stops. A relaunch window belongs to the stop it was opened
    // after: once the host stops again (the next flow's tab covered it), a
    // resume is no longer the one our relaunch causes.
    private var hostStopGeneration = 0

    // Whether the host's new intents reach this plugin, so [relaunchSeen] alone
    // tells our relaunch from a closed tab. Every ComponentActivity reports them
    // itself, and FlutterActivity forwards them to the engine. Any other
    // Activity may or may not forward them; the first one that arrives proves
    // that it does.
    private var hostReportsNewIntents = false

    // The relaunch window: a heuristic for hosts whose new intents this plugin
    // can't see (a plain Activity around a FlutterView or FlutterFragment that
    // does not forward them), where [relaunchSeen] is never set.
    // [dismissBrowser] opens it on such a host only; the first resume within
    // [RELAUNCH_WINDOW_MS] and before the host stops again counts as our own
    // relaunch.
    // [relaunchWindowStop] is null while no window is open.
    private var relaunchWindowStop: Int? = null
    private var relaunchWindowDeadline = 0L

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
            postOwned {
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

    // Whether the Custom Tab of the flow in flight was opened. An Auth Tab does
    // not count: it reports its own end.
    private var customTabOpen = false

    // Whether [hostLeft] says nothing about the tab of the flow in flight, so
    // that any resume of the host can mean that it was closed; see [hostWatch].
    // Android never stops the host behind a tab that leaves it visible
    // ([asksForPartialTab]). A tab that opened before our relaunch landed may
    // cover a host that was stopped already.
    private var anyResumeCanBeClose = false

    // Whether anything covers the host, if only partly.
    private var hostPaused = false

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
        onHostNewIntent(intent)
        // Only observed, never consumed: other plugins and the app still see it.
        false
    }

    // The same intents, straight from a ComponentActivity: an add-to-app host
    // need not forward them to the engine.
    private val componentIntentListener = Consumer<Intent>(::onHostNewIntent)

    private fun onHostNewIntent(intent: Intent) {
        hostReportsNewIntents = true
        if (intent.getBooleanExtra(EXTRA_DISMISS, false)) relaunchSeen = true
    }

    /**
     * One Auth Tab launched under [key] whose Activity Result has not arrived
     * yet. [flowId] is the flow that launched it, or null for a tab that an
     * earlier process or engine left open ([adoptInterruptedAuthTabs]).
     * [launcher] is its registration on the current host's registry; null
     * while no ComponentActivity host is attached.
     */
    private class OpenAuthTab(val key: String, val flowId: String?) {
        var launcher: ActivityResultLauncher<Intent>? = null
    }

    // Every Auth Tab launched whose result has not arrived, oldest first, by
    // its registry key. An Activity Result carries no flow id; the key it was
    // launched under is its only identity, so each launch gets its own key and
    // a result is matched to the flow whose tab produced it. A dismissed tab
    // still reports RESULT_CANCELED later, possibly after the next flow
    // started; its entry names the old flow, so that result ends nothing.
    // Kept across activity and engine detaches: a tab left open still reports
    // and must find its entry. Bounded by [MAX_TRACKED_AUTH_TABS].
    private val openAuthTabs = LinkedHashMap<String, OpenAuthTab>()

    // Tabs whose result arrived, waiting for the registry to forget their key
    // on the next main-loop turn (see [handleAuthResult]).
    private val settledAuthTabs = mutableListOf<OpenAuthTab>()

    // Part of every key, so a key saved by a dead process or registered by
    // another plugin instance on the same Activity never equals one of ours.
    private val keyNonce = UUID.randomUUID().toString()

    private val mainHandler = Handler(Looper.getMainLooper())

    // Every timer and posted task this instance queued on [mainHandler] and
    // that has not run yet, so an engine detach can withdraw exactly these
    // and no other code's messages. Concurrent: the engagement callback posts
    // from a binder thread.
    private val ownedCallbacks: MutableSet<Runnable> = ConcurrentHashMap.newKeySet()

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

    // The key the flow in flight is listed under in the store; null for a flow
    // that is not listed ([openWhenListed]), and while there is none.
    private var listedKey: String? = null

    // For the files of [onStore]; outlives both the engine and the Activity.
    private var appContext: Context? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        appContext = binding.applicationContext
        attachToEngine(binding.binaryMessenger)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) =
        detachFromEngine(binding.binaryMessenger)

    internal fun attachToEngine(messenger: BinaryMessenger) {
        // Pigeon host API (replaces the hand-rolled MethodChannel). The channel
        // names live in the generated OidcNative.g.kt / oidc_native.g.dart.
        OidcAndroidHostApi.setUp(messenger, this)
        // Observability event channel.
        StreamNativeEventsStreamHandler.register(messenger, eventHandler)
        liveInstances.add(this)
    }

    internal fun detachFromEngine(messenger: BinaryMessenger) {
        // The Dart side awaiting the reply goes with the engine. End the flow
        // the way [cancel] does (USER_CANCELLED, which Dart reads as "no
        // result") rather than leaving it pending, so a redirect that arrives
        // later cannot be consumed by this detached instance. The flow id check
        // in every timer then also stops them from touching a later flow.
        //
        // Nobody asked for this end, though: the browser may still be open, and
        // Dart can finish the sign-in from its redirect in the next engine. So
        // the sign-in stays listed as open, as after the death of the process.
        finishWithError(
            "USER_CANCELLED",
            "The Flutter engine was detached",
            "cancelled",
            resumable = true,
        )
        liveInstances.remove(this)
        OidcAndroidHostApi.setUp(messenger, null)
        eventSink = null
        // Usually the host is already detached; this makes it certain, and
        // drops the lifecycle callbacks, the new-intent listener, the Auth Tab
        // registrations and the Custom Tabs binding this instance registered.
        // The open Auth Tabs stay listed: a tab left open still reports, and
        // its result must be recognised as stale if this instance is attached
        // again.
        detachActivity()
        hostLeft = false
        relaunchSeen = false
        closeRelaunchWindow()
        resumeGeneration++
        // Nothing this instance queued runs after the engine is gone. Only its
        // own tasks are withdrawn; events emit() already handed to the sink
        // are not, so none is lost.
        withdrawOwnedCallbacks()
        if (activeInstance === this) activeInstance = null
        // An Auth Tab of this instance can still report to the host it was
        // opened on, where another engine may be running.
        for (other in liveInstances) {
            val host = other.activity
            if (host is ComponentActivity) other.adoptInterruptedAuthTabs(host)
        }
    }

    /**
     * Posts [block] to the main thread after [delayMs], owned by this instance
     * so [withdrawOwnedCallbacks] can remove it. Safe to call from any thread.
     * A task withdrawn while already dequeued still does nothing.
     */
    private fun postOwned(delayMs: Long = 0L, block: () -> Unit): Runnable {
        lateinit var task: Runnable
        task = Runnable { if (ownedCallbacks.remove(task)) block() }
        ownedCallbacks.add(task)
        mainHandler.postDelayed(task, delayMs)
        return task
    }

    private fun withdrawOwnedCallbacks() {
        for (task in ownedCallbacks.toList()) {
            ownedCallbacks.remove(task)
            mainHandler.removeCallbacks(task)
        }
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
        // A new host (a cached engine moving to another activity, or the first
        // attach): what the previous host did says nothing about this one. A
        // configuration change keeps it all instead; see
        // [onReattachedToActivityForConfigChanges].
        hostLeft = false
        relaunchSeen = false
        hostReportsNewIntents = false
        closeRelaunchWindow()
        bindHost(binding)
    }

    private fun bindHost(binding: ActivityPluginBinding) {
        val host = binding.activity
        this.binding = binding
        this.activity = host
        appContext = host.applicationContext
        liveInstances.add(this)
        binding.activity.application.unregisterActivityLifecycleCallbacks(hostWatch)
        binding.activity.application.registerActivityLifecycleCallbacks(hostWatch)
        binding.removeOnNewIntentListener(newIntentListener)
        binding.addOnNewIntentListener(newIntentListener)
        if (host is FlutterActivity) hostReportsNewIntents = true
        if (host is ComponentActivity) {
            hostReportsNewIntents = true
            host.removeOnNewIntentListener(componentIntentListener)
            host.addOnNewIntentListener(componentIntentListener)
            registerOpenAuthTabs(host)
            adoptInterruptedAuthTabs(host)
        }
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
     * stopped, so no full tab covered it and its resume ends nothing.
     *
     * A resume after a stop is not always a closed tab: Chrome 124+ can
     * minimize the tab into a floating window, which resumes the host while the
     * tab stays open. When the tab was launched with a session, the cancel
     * waits [MINIMIZE_GRACE_MS] for that tab's minimize report and is dropped
     * if it arrives; a tab without a session cancels at once.
     *
     * A partial tab pauses the host without stopping it, so any resume can mean
     * that it was closed. It does not have to: Android takes a covered activity
     * that it recreates through `onResume` to `onPause` in one step
     * (TransactionExecutorHelper.getLifecyclePath), with the tab still open. So
     * the cancel always waits here, and is dropped if the host is paused by then.
     * The next resume decides.
     *
     * The same goes for a Custom Tab that opened before our own relaunch landed.
     * Android hands an intent to a stopped activity only just before that
     * activity resumes (ActivityRecord.deliverNewIntentLocked). So the relaunch
     * lands either in passing, before the tab covers the host, or not until the
     * user closes the tab.
     */
    private val hostWatch = object : Application.ActivityLifecycleCallbacks {
        override fun onActivityStopped(a: Activity) {
            if (a !== activity) return
            hostLeft = true
            // A relaunch that arrived while the host was already in front gets
            // no resume; it must not swallow a later one. The same goes for a
            // relaunch window opened before this stop.
            relaunchSeen = false
            hostStopGeneration++
        }

        override fun onActivityResumed(a: Activity) {
            if (a !== activity) return
            hostPaused = false
            // Both signals are consumed by the first resume, whatever it is.
            val ownRelaunch = relaunchSeen || relaunchWindowOpen()
            relaunchSeen = false
            closeRelaunchWindow()
            if (ownRelaunch && !customTabOpen) {
                // Our own relaunch landed: the browser is gone and nothing
                // was cancelled by the user.
                hostLeft = false
                return
            }
            // With a tab opened since, the relaunch can't explain a resume that
            // lasts.
            if (ownRelaunch) anyResumeCanBeClose = true
            if (!hostLeft && !anyResumeCanBeClose) return
            hostLeft = false
            // A minimized tab is still open, floating over the host: the user
            // has not closed it, so the flow stays alive for its redirect.
            if (tabMinimized) return
            if (!tabHasSession && !anyResumeCanBeClose) {
                // No session on this tab means no minimize report can ever arrive.
                finishWithCancel()
                return
            }
            // Entering picture-in-picture is two-phase: the system resumes the
            // host first, and Chrome reports onMinimized only after the window
            // change, across a binder (#510). Give the report time to arrive.
            val expected = flowId
            val generation = ++resumeGeneration
            postOwned(MINIMIZE_GRACE_MS) {
                if (pendingCallback != null && flowId == expected &&
                    generation == resumeGeneration && !tabMinimized && !hostLeft &&
                    !(anyResumeCanBeClose && hostPaused)
                ) {
                    finishWithCancel()
                }
            }
        }

        override fun onActivityPaused(a: Activity) {
            if (a === activity) hostPaused = true
        }

        override fun onActivityCreated(a: Activity, state: Bundle?) = Unit
        override fun onActivityStarted(a: Activity) = Unit
        override fun onActivitySaveInstanceState(a: Activity, state: Bundle) = Unit
        override fun onActivityDestroyed(a: Activity) = Unit
    }

    /**
     * Registers [key]'s result callback on [host]'s `activityResultRegistry`.
     * The key-based overload can be called after the Activity is resumed (a
     * plugin can't register in `onCreate`). A result the registry parked for
     * the key (one that arrived while nothing was registered) is delivered
     * from inside this call.
     */
    private fun registerAuthTabKey(host: ComponentActivity, key: String) =
        host.activityResultRegistry.register(
            key,
            AuthTabIntent.AuthenticateUserResultContract(),
        ) { result -> handleAuthResult(key, result) }

    /**
     * Registers every open Auth Tab's key on a new [ComponentActivity] host.
     * After a configuration change the new Activity's registry is restored
     * with each launched key's request code before the plugin is attached, so
     * a tab opened on the old Activity reports here. Nothing is registered on
     * a plain `FlutterActivity`, where flows take the Custom Tabs path.
     */
    private fun registerOpenAuthTabs(host: ComponentActivity) {
        // A snapshot: registering may deliver a parked result, and
        // [handleAuthResult] then removes that entry from the map.
        for ((key, entry) in openAuthTabs.entries.toList()) {
            entry.launcher?.unregister()
            // Assigned even when the entry settled during the call, so its
            // deferred unregister releases this registration.
            entry.launcher = registerAuthTabKey(host, key)
        }
    }

    /**
     * Takes over the Auth Tabs that an earlier process or engine left behind on
     * [host]. The registry saves the keys and request codes with the Activity,
     * and parks a result that arrives while its key has no callback.
     *
     * A tab whose sign-in the store lists as open was still wanted when its
     * owner went away: it joins [openAuthTabs] without a flow, and its result
     * is kept for Dart. The result may be parked already, or arrive later
     * (Android delivers it just before the Activity resumes, which is after
     * this call, and the user may still be in the tab). Any other key of this
     * plugin belongs to nobody. It is dropped, because a parked result holds
     * the redirect, and the registry would write it into the Activity's saved
     * state again and again.
     */
    private fun adoptInterruptedAuthTabs(host: ComponentActivity) = onStore { store ->
        val wanted = store.openSignIns()
        postOwned {
            if (activity === host) {
                val registry = host.activityResultRegistry
                val live = liveInstances.flatMapTo(mutableSetOf()) { it.openAuthTabs.keys + it.settledKeys() }
                // Without a readable registry, whatever the store lists may be there.
                val left = (savedAuthTabKeys(registry)?.codes?.keys ?: wanted) - live
                for (key in left) {
                    if (key in wanted) {
                        val entry = OpenAuthTab(key, flowId = null)
                        openAuthTabs[key] = entry
                        entry.launcher = registerAuthTabKey(host, key)
                    } else {
                        forgetAuthTabKey(host, key)
                    }
                }
            }
        }
    }

    private fun settledKeys() = settledAuthTabs.map { it.key }

    private class SavedKeys(val codes: Map<String, Int>, val launched: Set<String>)

    /**
     * The keys of this plugin in [registry], or null when they can't be read.
     *
     * The registry has no API that lists its keys or their request codes, but
     * it writes them into the state it saves with the Activity. The names are
     * private to androidx.activity (the same in 1.9 and 1.13), so a version
     * that changes them only costs the cleanup, not the sign-in.
     */
    private fun savedAuthTabKeys(registry: ActivityResultRegistry): SavedKeys? {
        val state = Bundle().also(registry::onSaveInstanceState)
        val keys = state.getStringArrayList("KEY_COMPONENT_ACTIVITY_REGISTERED_KEYS") ?: return null
        val codes = state.getIntegerArrayList("KEY_COMPONENT_ACTIVITY_REGISTERED_RCS") ?: return null
        val launched = state.getStringArrayList("KEY_COMPONENT_ACTIVITY_LAUNCHED_KEYS") ?: return null
        return SavedKeys(
            keys.zip(codes).toMap().filterKeys { it.startsWith(FLOW_KEY_PREFIX) },
            launched.toSet(),
        )
    }

    /**
     * Makes [host]'s registry forget [key]: its callback, its request code and a
     * parked result.
     *
     * `unregister` alone keeps the request code of a key whose launch has not
     * reported to a callback, and with it a place for the result, for as long as
     * the Activity's state lives. So a cancelled result ends the launch first,
     * with a callback that ignores it (and ignores a parked result, which
     * `register` delivers).
     */
    private fun forgetAuthTabKey(host: ComponentActivity, key: String) {
        val registry = host.activityResultRegistry
        val launcher = registry.register(key, AuthTabIntent.AuthenticateUserResultContract()) {}
        val saved = savedAuthTabKeys(registry)
        val code = saved?.codes?.get(key)
        if (code != null && key in saved.launched) {
            registry.dispatchResult(code, Activity.RESULT_CANCELED, null)
        }
        launcher.unregister()
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) =
        bindHost(binding)

    override fun onDetachedFromActivityForConfigChanges() = detachActivity()

    override fun onDetachedFromActivity() = detachActivity()

    private fun detachActivity() {
        unbindCustomTabsSession()
        // Drop the registrations, keep the entries. Unregistering a launched
        // key keeps its request code in the registry, which is saved with the
        // Activity, so the tab's result can still reach the next host.
        for (entry in openAuthTabs.values) {
            entry.launcher?.unregister()
            entry.launcher = null
        }
        for (entry in settledAuthTabs.toList()) releaseSettledAuthTab(entry)
        (activity as? ComponentActivity)?.removeOnNewIntentListener(componentIntentListener)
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
    ) = startFlow(url, redirectUri, options, isSignIn = true, callback)

    override fun endSession(
        url: String,
        redirectUri: String?,
        callbackScheme: String?,
        options: Map<String, Any?>,
        callback: (Result<String?>) -> Unit,
    ) = startFlow(url, redirectUri, options, isSignIn = false, callback)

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

    override fun listPendingRedirects(callback: (Result<Map<String, String>>) -> Unit) {
        // Without a context there is no file, and so nothing to list.
        if (appContext == null) return callback(Result.success(emptyMap()))
        // One trip through both queues before the read. An attach just before
        // this call has queued [adoptInterruptedAuthTabs] on them, which may
        // take a parked redirect out of the registry; it must be in the answer.
        onStore {
            postOwned {
                onStore { store ->
                    val redirects = store.redirects()
                    postOwned { callback(Result.success(redirects)) }
                }
            }
        }
    }

    // A flow that still waits for one of them ends as always: its redirect goes
    // to its caller, and only one that has no flow any more is not kept.
    //
    // Every engine asks on the same [io] thread, so each redirect is in the
    // answer to one of them only. That one uses its code.
    override fun forgetSignIns(states: List<String>, callback: (Result<List<String>>) -> Unit) {
        if (appContext == null) return callback(Result.success(emptyList()))
        onStore { store ->
            val had = store.forget(states.toSet())
            val result: Result<List<String>> = if (had != null) {
                Result.success(had.toList())
            } else {
                Result.failure(FlutterError("STORE_FAILED", "The interrupted sign-ins could not be written", null))
            }
            postOwned { callback(result) }
        }
    }
    // endregion

    /** Runs [block] on [io] with the store of the interrupted sign-ins. */
    private fun onStore(block: (InterruptedSignInStore) -> Unit) {
        val context = appContext ?: return
        // Created over there as well: finding the directory reads the disk.
        io.execute { block(InterruptedSignInStore(context)) }
    }

    private fun startFlow(
        url: String,
        redirectUri: String?,
        options: Map<String, Any?>,
        isSignIn: Boolean,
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
        expectedRedirect = redirectUri?.let {
            ExpectedRedirect(Uri.parse(it), options[STATE_OPTION] as? String, isSignIn)
        }
        redirectHandled = false
        tabHasSession = false
        flowId = (++flowCounter).toString()
        // Must be set before the browser opens so OidcRedirectActivity can
        // reach this instance.
        activeInstance = this

        emit("opening")
        openWhenListed(options) { host -> openBrowser(host, url, options) }
        scheduleFlowTimeout(options)
    }

    /**
     * Lists the sign-in that just started in the store, and then calls [open]
     * with the host.
     *
     * Once the browser covers the host, Android can kill the process at any
     * moment, and a sign-in that is not on the disk by then can't be resumed.
     * The main thread must not wait for the disk (StrictMode's disk-write rule),
     * so the browser does: [open] is posted when the write is done. A disk
     * that takes longer than [STORE_WAIT_MS] does not hold it back any more:
     * signing in matters more than being able to resume it.
     *
     * An Auth Tab also needs the host's saved state, which Android takes when
     * the host stops. It drops a host that dies before that, and the result of
     * the tab then has no receiver, whatever the store lists.
     *
     * Only a sign-in is listed, and only by its `state`. A logout is not
     * resumed, so it opens at once.
     */
    private fun openWhenListed(options: Map<String, Any?>, open: (Activity) -> Unit) {
        val launch = onceForThisFlow(open)
        val expected = expectedRedirect
        val state = expected?.state
        if (state == null || !expected.isSignIn) {
            launch()
            return
        }
        val key = flowKey()
        listedKey = key
        val timeoutMs = flowTimeoutSeconds(options)?.let { it * 1000 }
        onStore {
            it.open(key, expected.redirectUri.toString(), state, timeoutMs)
            postOwned(block = launch)
        }
        postOwned(STORE_WAIT_MS, launch)
    }

    /**
     * Wraps [block] so that it runs once, with the host of that moment (it may
     * have changed meanwhile), and only if the current flow is still pending.
     * Without a host it ends the flow.
     */
    private fun onceForThisFlow(block: (Activity) -> Unit): () -> Unit {
        val expected = flowId
        var done = false
        return {
            if (!done) {
                done = true
                if (pendingCallback != null && flowId == expected) {
                    val host = activity
                    if (host != null) {
                        block(host)
                    } else {
                        finishPending(
                            Result.failure(
                                FlutterError("NO_ACTIVITY", "Plugin is not attached to an Activity", null),
                            ),
                        )
                    }
                }
            }
        }
    }

    /** The key of the flow in flight, unique across plugin instances and processes. */
    private fun flowKey(): String {
        val id = checkNotNull(flowId) { "startFlow sets the flow id before launching" }
        return "$FLOW_KEY_PREFIX.$keyNonce.$id"
    }

    /** Opens the browser for the flow in flight on the path that [host] and [options] allow. */
    private fun openBrowser(host: Activity, url: String, options: Map<String, Any?>) {
        val ephemeral = options["ephemeralBrowsing"] as? Boolean == true
        // Auth Tab where the host supports it; the same intent degrades to a
        // plain Custom Tab elsewhere, where OidcRedirectActivity completes the
        // flow instead. A plain FlutterActivity has no ActivityResultLauncher,
        // so open a Custom Tab directly and rely on the intent-filter.
        //
        // `useAuthTab` overrides that default: `never` pins the Custom Tabs +
        // intent-filter path even on a ComponentActivity host, and `force`
        // refuses to silently downgrade when Auth Tab is unavailable.
        val component = host as? ComponentActivity
        when (options["useAuthTab"] as? String ?: "auto") {
            "never" -> launchCustomTabWhenReady(host, url, ephemeral, options)
            "force" -> {
                if (component == null) {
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
                launchAuthTab(component, url, ephemeral, options)
            }
            else -> if (component != null) {
                launchAuthTab(component, url, ephemeral, options)
            } else {
                launchCustomTabWhenReady(host, url, ephemeral, options)
            }
        }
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
        component: ComponentActivity,
        url: String,
        ephemeral: Boolean,
        options: Map<String, Any?>,
    ) {
        reportOptionsUnsupportedByAuthTab(options)
        val authTab = AuthTabIntent.Builder()
            .setEphemeralBrowsingEnabled(ephemeral)
            .build()
        val redirect = expectedRedirect?.redirectUri
        val host = redirect?.host
        // This flow's own key, registered just before the launch. Listed first,
        // so a result can never find the key without its entry.
        val key = flowKey()
        val entry = OpenAuthTab(key, flowId)
        openAuthTabs[key] = entry
        try {
            val launcher = registerAuthTabKey(component, key)
            entry.launcher = launcher
            if (redirect?.scheme.equals("https", ignoreCase = true) && host != null) {
                // https / App-Links variant.
                authTab.launch(launcher, Uri.parse(url), host, redirect?.path ?: "/")
            } else {
                authTab.launch(launcher, Uri.parse(url), redirect?.scheme ?: "")
            }
        } catch (e: RuntimeException) {
            // No tab opened, so no result will ever come for this flow. Free
            // its key now: the failed launch is no longer in flight, so the
            // registry drops the request code too. Then end the call exactly
            // once.
            openAuthTabs.remove(key)
            entry.launcher?.unregister()
            entry.launcher = null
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
        // Bounds the memory of tabs that never report. The oldest is an
        // earlier flow's (the newest is this one). The registry forgets its
        // key, so a result that comes after all is dropped, not parked. An
        // interrupted sign-in stays listed: its redirect can still arrive
        // through [OidcRedirectActivity].
        val oldest = openAuthTabs.entries.iterator()
        while (openAuthTabs.size > MAX_TRACKED_AUTH_TABS) {
            val evicted = oldest.next().key
            oldest.remove()
            forgetAuthTabKey(component, evicted)
        }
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
        val open = onceForThisFlow { launchCustomTab(it, url, ephemeral, options) }
        val launch = object : () -> Unit {
            override fun invoke() {
                // Another flow may have registered its own hook by now.
                if (launchWhenBound === this) launchWhenBound = null
                open()
            }
        }
        launchWhenBound = launch
        postOwned(BIND_WAIT_MS, launch)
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
            customTabOpen = true
            anyResumeCanBeClose = asksForPartialTab(intent.intent)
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
        val link = RedirectLink(data)
        val mismatch = link.mismatchWith(expected)
        if (mismatch != null) {
            // Not ours: the browser is still open, and so is the flow.
            reportIgnored(mismatch)
            return false
        }
        redirectHandled = true
        reportReceived(data, link, mapOf("captureMode" to "customTabsRedirectActivity"))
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
     * Whether [intent] asks for a tab that leaves the host visible, beside it or
     * through its background. Read from the Intent, because `rawIntentExtras` can
     * ask for one as well.
     *
     * The tab may still open at full height. Chrome uses a translucent activity
     * for every such request (configureIntentForResizableCustomTab), so the host
     * is only paused then too. Another browser may stop it. [hostWatch] handles
     * both.
     */
    private fun asksForPartialTab(intent: Intent) =
        CustomTabsIntent.getInitialActivityHeightPx(intent) > 0 ||
            CustomTabsIntent.getInitialActivityWidthPx(intent) > 0 ||
            intent.getIntExtra(EXTRA_LEGACY_INITIAL_HEIGHT, 0) > 0 ||
            intent.hasExtra(EXTRA_TRANSLUCENT_BACKGROUND)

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
     * and its late RESULT_CANCELED names a flow that already ended
     * ([handleAuthResult]). Auth Tab closes its own tab when it returns an
     * Activity Result.
     *
     * On a host whose new intents this plugin can't see
     * ([hostReportsNewIntents]) this also opens the relaunch window: a heuristic
     * that takes the host's first resume within [RELAUNCH_WINDOW_MS], before it
     * stops again, as ours.
     */
    private fun dismissBrowser() {
        val host = activity ?: return
        try {
            host.startActivity(
                Intent(host, host.javaClass)
                    // Tells [onHostNewIntent] this is our own relaunch.
                    .putExtra(EXTRA_DISMISS, true)
                    .addFlags(
                        Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP,
                    ),
            )
        } catch (_: RuntimeException) {
            // The system may refuse to start the host from the background. The
            // flow is already resolved; the tab stays until the user leaves it.
            return
        }
        if (hostReportsNewIntents) return
        relaunchWindowStop = hostStopGeneration
        relaunchWindowDeadline = SystemClock.uptimeMillis() + RELAUNCH_WINDOW_MS
    }

    /** True while a resume may still be the one [dismissBrowser] caused. */
    private fun relaunchWindowOpen() =
        relaunchWindowStop == hostStopGeneration &&
            SystemClock.uptimeMillis() < relaunchWindowDeadline

    private fun closeRelaunchWindow() {
        relaunchWindowStop = null
    }

    /**
     * Handles the Auth Tab result reported under [key] on the main thread.
     *
     * The key identifies the launch, so the result belongs to the flow that
     * launch opened, whatever order the tabs close in. It ends the flow in
     * flight only when that flow is the key's own; any other result (a tab
     * that was dismissed, superseded, or already resolved by its redirect, or
     * a second report for the same key) is dropped and logged at debug level,
     * without the redirect, which carries the authorization code. The redirect
     * of a tab without a flow is kept for Dart to finish that sign-in.
     *
     * Each result settles its key whatever it carries. The registry is still
     * working with the key when it calls this, so [forgetAuthTabKey] runs on
     * the next main-loop turn.
     */
    private fun handleAuthResult(key: String, authResult: AuthTabIntent.AuthResult) {
        val entry = openAuthTabs.remove(key)
        if (entry == null) {
            dropAuthResult(authResult, "its tab already reported")
            return
        }
        settledAuthTabs.add(entry)
        postOwned { releaseSettledAuthTab(entry) }
        val redirect = authResult.resultUri
        if (entry.flowId == null && authResult.resultCode == AuthTabIntent.RESULT_OK && redirect != null) {
            onStore { store ->
                if (store.answer(key, redirect)) mainHandler.post(::announcePendingRedirect)
            }
            return
        }
        onStore { it.close(key) }
        if (entry.flowId == null) {
            dropAuthResult(authResult, "its sign-in was interrupted and brought no redirect")
            return
        }
        if (entry.flowId != flowId) {
            dropAuthResult(authResult, "it belongs to an earlier sign-in")
            return
        }
        // The intent-filter path may have already resolved this flow; the tab
        // then reports RESULT_CANCELED as it closes. Never override a success.
        if (pendingCallback == null || redirectHandled) {
            dropAuthResult(authResult, "its sign-in already ended")
            return
        }
        when (authResult.resultCode) {
            AuthTabIntent.RESULT_OK -> {
                val uri = authResult.resultUri
                val expected = expectedRedirect
                if (uri != null) {
                    // The tab closed with this link, so no other one follows:
                    // whatever it carries, Dart decides what it means. One that
                    // goes elsewhere is no answer, but the user didn't close
                    // the tab either, which would complete a sign-out.
                    val link = RedirectLink(uri)
                    if (expected != null && !link.goesTo(expected.redirectUri)) {
                        val message = "The Auth Tab returned to an address other than the redirect URI"
                        emit("failed", mapOf("error" to mapOf("kind" to "platformError", "message" to message)))
                        finishPending(Result.failure(FlutterError("OTHER_ADDRESS", message, null)))
                        return
                    }
                    reportReceived(uri, link)
                }
                redirectHandled = true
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

    /** Forgets a settled key, once; a detach may have released it first. */
    private fun releaseSettledAuthTab(entry: OpenAuthTab) {
        if (!settledAuthTabs.remove(entry)) return
        (activity as? ComponentActivity)?.let { forgetAuthTabKey(it, entry.key) }
        entry.launcher = null
    }

    private fun reportReceived(redirect: Uri, link: RedirectLink, extra: Map<String, Any?> = emptyMap()) = emit(
        "redirectReceived",
        mapOf(
            "scheme" to redirect.scheme,
            "host" to redirect.host,
            "hasCode" to link.hasParameter("code"),
            "hasState" to link.hasParameter("state"),
            "hasError" to link.hasParameter("error"),
        ) + extra,
    )

    /**
     * Tells the app that a link was not the answer to the flow in progress,
     * which goes on. So a provider that leaves the `state` out is not mistaken
     * for a user who gave up. Only the reason: a link can carry an
     * authorization code.
     */
    private fun reportIgnored(mismatch: Mismatch) =
        emit("warning", mapOf("code" to "redirectIgnored", "reason" to mismatch.reason))

    // Never logs the result URI: it carries the authorization code.
    private fun dropAuthResult(authResult: AuthTabIntent.AuthResult, reason: String) {
        Log.d(TAG, "Ignored an Auth Tab result (code ${authResult.resultCode}): $reason")
    }

    private fun cleanup() {
        tabMinimized = false
        customTabOpen = false
        anyResumeCanBeClose = false
        pendingCallback = null
        listedKey = null
        expectedRedirect = null
        if (activeInstance === this) activeInstance = null
    }

    private fun flowTimeoutSeconds(options: Map<String, Any?>): Long? =
        (options["flowTimeoutSeconds"] as? Number)?.toLong()?.takeIf { it > 0 }

    private fun scheduleFlowTimeout(options: Map<String, Any?>) {
        val seconds = flowTimeoutSeconds(options) ?: return
        val expectedFlowId = flowId
        postOwned(seconds * 1000) {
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
        }
    }

    /**
     * Resolves and clears the in-flight callback exactly once. Unless the end
     * is [resumable], the app knows about it, so the sign-in is not listed as
     * open any more: a tab it left open must not sign the user in later, in
     * this process or the next.
     */
    private fun finishPending(result: Result<String?>, resumable: Boolean = false) {
        val cb = pendingCallback ?: return
        val key = listedKey
        if (key != null && !resumable) onStore { it.close(key) }
        cleanup()
        cb(result)
    }

    private fun finishWithCancel() =
        finishWithError("USER_CANCELLED", "The flow was cancelled by the user", "cancelled")

    /** Fails the pending flow with [code], emitting [event] first when set. */
    private fun finishWithError(code: String, message: String, event: String?, resumable: Boolean = false) {
        if (pendingCallback == null) return
        if (event != null) emit(event)
        finishPending(Result.failure(FlutterError(code, message, null)), resumable)
    }

    companion object {
        // Marks the relaunch intent that [dismissBrowser] sends the host.
        private const val EXTRA_DISMISS = "com.bdayadev.oidc.dismiss"

        // Two extras that Chrome reads and androidx.browser has no constant for:
        // the older name of the initial height, and a see-through background.
        private const val EXTRA_LEGACY_INITIAL_HEIGHT =
            "androidx.browser.customtabs.extra.INITIAL_ACTIVITY_HEIGHT_IN_PIXEL"
        private const val EXTRA_TRANSLUCENT_BACKGROUND =
            "androidx.browser.customtabs.extra.TRANSLUCENT_BACKGROUND"

        private const val MAX_TRACKED_AUTH_TABS = 8
        private const val TAG = "OidcPlugin"

        // Every flow's key is this prefix, a per-instance nonce and the flow
        // id. An Auth Tab is registered under it. Keep the format stable: the
        // registry saves keys with the Activity's state.
        private const val FLOW_KEY_PREFIX = "com.bdayadev.oidc.authtab"

        // Where Dart puts the `state` of the request in the options of
        // [authorize] and [endSession]. The URL of a sign-in does not always
        // show it (PAR, JAR).
        private const val STATE_OPTION = "state"

        // Longest the browser waits for its sign-in to be listed on the disk.
        private const val STORE_WAIT_MS = 500L

        // How long after [dismissBrowser] the host's first resume still counts
        // as our own relaunch on a host whose new intents are not visible. A
        // heuristic: long enough for a slow device, short enough that a
        // relaunch the system blocked soon stops mattering. It hides a resume
        // from the next flow only until that flow's Custom Tab opens. After
        // that, the end of the flow just waits [MINIMIZE_GRACE_MS]. A stop of
        // the host closes the window earlier.
        private const val RELAUNCH_WINDOW_MS = 5_000L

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

        // Tells Dart that [listPendingRedirects] has something new. A signal to
        // the Dart half of this plugin, not one of the events that apps see.
        private const val PENDING_REDIRECT_EVENT = "pendingRedirect"

        // Every instance with an engine or a host. The Auth Tab keys of the
        // others have no owner any more. Main thread only.
        private val liveInstances = mutableSetOf<OidcPlugin>()

        // One thread for all file access: it keeps the calls in order and off
        // the main thread. A seam for tests.
        internal var io: Executor = Executors.newSingleThreadExecutor()

        /**
         * Takes a [redirect] that [handleRedirect] had no flow for, and keeps it
         * for Dart if it answers a sign-in that was interrupted. Calls [done] on
         * the main thread once the redirect is safely stored or dropped.
         */
        internal fun keepRedirect(context: Context, redirect: Uri, done: () -> Unit) {
            val app = context.applicationContext
            // Listed too, but not interrupted: a call still waits for each.
            val waiting = liveInstances.mapNotNullTo(mutableSetOf()) { it.listedKey }
            io.execute {
                val kept = InterruptedSignInStore(app).answer(redirect, except = waiting)
                Handler(Looper.getMainLooper()).post {
                    if (kept) announcePendingRedirect()
                    done()
                }
            }
        }

        private fun announcePendingRedirect() {
            for (plugin in liveInstances) {
                plugin.eventSink?.success(mapOf("type" to PENDING_REDIRECT_EVENT))
            }
        }

        /** Forgets what a new process would not know. For tests. */
        internal fun resetProcessState() {
            activeInstance = null
            liveInstances.clear()
        }
    }
}
