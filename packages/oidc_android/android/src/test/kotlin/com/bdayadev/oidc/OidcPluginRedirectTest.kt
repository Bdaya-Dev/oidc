package com.bdayadev.oidc

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Looper
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.PluginRegistry
import org.junit.After
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.mockito.Mockito.mock
import org.mockito.Mockito.`when`
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.android.controller.ActivityController
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import java.time.Duration
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

/**
 * Native redirect-capture tests for [OidcPlugin].
 *
 * These cover what the Dart suite structurally cannot: it mocks the Pigeon
 * channel and returns a canned redirect URI, so it asserts nothing about the
 * native side's ability to capture one.
 *
 * The scenario here is a browser without Auth Tab support, where [AuthTabIntent]
 * degrades to a plain Custom Tab, no Activity Result is delivered, and the flow
 * can only complete through [OidcRedirectActivity].
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33])
class OidcPluginRedirectTest {
    @get:Rule
    val process = FreshProcess()

    private lateinit var plugin: OidcPlugin
    private lateinit var host: ActivityController<Activity>
    private lateinit var activity: Activity
    private lateinit var activityBinding: ActivityPluginBinding

    /** The listener the plugin registered for the host's onNewIntent. */
    private var newIntentListener: PluginRegistry.NewIntentListener? = null

    /** A non-ComponentActivity host, which is the Custom Tab path. */
    @Before
    fun setUp() {
        plugin = OidcPlugin()
        host = Robolectric.buildActivity(Activity::class.java).setup()
        activity = host.get()
        val binding = mock(ActivityPluginBinding::class.java)
        `when`(binding.activity).thenReturn(activity)
        org.mockito.Mockito.doAnswer {
            newIntentListener = it.getArgument(0)
            null
        }.`when`(binding).addOnNewIntentListener(org.mockito.Mockito.any())
        activityBinding = binding
        plugin.onAttachedToActivity(binding)
    }

    /** The plugin tracks its flow in a static; a pending one must not outlive its test. */
    @After
    fun tearDown() {
        plugin.cancel()
    }

    /**
     * Delivers the host relaunch that [OidcPlugin] sent, the way Android does:
     * through onNewIntent, which comes before the resume it causes. Everything
     * queued before it (the browser launches) is skipped.
     */
    private fun deliverRelaunch() {
        var intent = shadowOf(activity).nextStartedActivity
        while (intent != null && !intent.getBooleanExtra("com.bdayadev.oidc.dismiss", false)) {
            intent = shadowOf(activity).nextStartedActivity
        }
        assertNotNull(intent, "the plugin must have relaunched the host")
        newIntentListener!!.onNewIntent(intent)
    }

    /**
     * The next flow's tab covers the host right after the relaunch resumed it,
     * and stays open for longer than the plugin waits after a resume.
     */
    private fun nextTabCoversHost() {
        host.pause().stop()
        idleFor(5_000)
    }

    private fun startAuthorize(
        redirectUri: String = "com.example.app://callback",
    ): MutableList<Result<String?>> {
        val results = mutableListOf<Result<String?>>()
        plugin.signIn(
            "https://op.example.com/authorize?client_id=c&state=s",
            redirectUri,
            Uri.parse(redirectUri).scheme,
            emptyMap(),
        ) { results.add(it) }
        return results
    }

    @Test
    fun `intent-filter redirect completes a flow on a browser without Auth Tab`() {
        val results = startAuthorize()
        assertTrue(results.isEmpty(), "flow must stay pending until the redirect arrives")

        val consumed = OidcPlugin.handleRedirect(
            Uri.parse("com.example.app://callback?code=code-1&state=s"),
        )

        assertTrue(consumed, "the in-flight flow must consume its own redirect")
        assertEquals(1, results.size)
        assertEquals(
            "com.example.app://callback?code=code-1&state=s",
            results.single().getOrNull(),
        )
    }

    @Test
    fun `consuming the redirect brings the host forward and clears the Custom Tab`() {
        // CustomTabsIntent.launchUrl starts the browser with no
        // FLAG_ACTIVITY_NEW_TASK, so it sits in the host app's OWN task:
        //   host -> CustomTab -> OidcRedirectActivity
        // Finishing the transparent receiver pops only itself and leaves the
        // user looking at the browser, which they then have to close by hand.
        // Consuming the redirect must therefore re-launch the host with
        // CLEAR_TOP, which pops the Custom Tab off the task with it.
        startAuthorize()
        // Drain the browser Intent that starting the flow queued, so the
        // assertion below reads the redirect's own re-launch and not that.
        assertNotNull(shadowOf(activity).nextStartedActivity, "sanity: the browser was launched")

        assertTrue(OidcPlugin.handleRedirect(Uri.parse("com.example.app://callback?code=c&state=s")))

        val started = shadowOf(activity).nextStartedActivity
        assertNotNull(started, "the host must be re-launched to clear the browser above it")
        assertEquals(activity.javaClass.name, started.component?.className)
        assertTrue(
            started.flags and Intent.FLAG_ACTIVITY_CLEAR_TOP != 0,
            "FLAG_ACTIVITY_CLEAR_TOP is what pops the Custom Tab off the task",
        )
        assertTrue(
            started.flags and Intent.FLAG_ACTIVITY_SINGLE_TOP != 0,
            "SINGLE_TOP delivers to the existing host via onNewIntent instead of recreating it",
        )
    }

    @Test
    fun `a redirect for a different scheme is not consumed`() {
        val results = startAuthorize()

        val consumed = OidcPlugin.handleRedirect(Uri.parse("com.other.app://callback?code=x&state=s"))

        assertFalse(consumed, "an unrelated deep link must not resolve this flow")
        assertTrue(results.isEmpty(), "the flow must still be pending")
    }

    @Test
    fun `a redirect with no flow in flight is not consumed`() {
        assertFalse(OidcPlugin.handleRedirect(Uri.parse("com.example.app://callback?code=x&state=s")))
    }

    @Test
    fun `a host mismatch is rejected when the expected redirect declares one`() {
        val results = startAuthorize(redirectUri = "com.example.app://callback")

        // Same scheme, different host, so not this flow's redirect.
        val consumed = OidcPlugin.handleRedirect(
            Uri.parse("com.example.app://somewhere-else?code=x"),
        )

        assertFalse(consumed)
        assertTrue(results.isEmpty())
    }

    @Test
    fun `the redirect resolves the Dart callback exactly once`() {
        val results = startAuthorize()
        val redirect = Uri.parse("com.example.app://callback?code=code-1&state=s")

        assertTrue(OidcPlugin.handleRedirect(redirect))
        // A second delivery, whether onNewIntent re-entry or the Custom Tab
        // reporting RESULT_CANCELED as it closes, must not resolve the callback
        // again or overwrite the success.
        assertFalse(OidcPlugin.handleRedirect(redirect))

        assertEquals(1, results.size)
        assertTrue(results.single().isSuccess)
    }

    @Test
    fun `a second native call ends the first with SUPERSEDED, not USER_CANCELLED`() {
        // Dart never sends a second call while one is pending (its
        // OidcInteractiveFlowCoordinator queues flows). This is the safety net
        // for anything else: the old call must be resolved, not leaked, and
        // with a code Dart does not mistake for the user closing the browser.
        val first = startAuthorize()
        val second = startAuthorize()

        assertEquals(1, first.size, "the superseded flow must be resolved, not leaked")
        assertEquals("SUPERSEDED", (first.single().exceptionOrNull() as? FlutterError)?.code)
        assertTrue(second.isEmpty())

        assertTrue(
            OidcPlugin.handleRedirect(Uri.parse("com.example.app://callback?code=code-2&state=s")),
        )
        assertEquals("com.example.app://callback?code=code-2&state=s", second.single().getOrNull())
    }

    @Test
    fun `flowTimeoutSeconds expiry ends the flow with TIMEOUT, not USER_CANCELLED`() {
        val results = mutableListOf<Result<String?>>()
        plugin.signIn(
            "https://op.example.com/authorize?client_id=c&state=s",
            "com.example.app://callback",
            "com.example.app",
            mapOf("flowTimeoutSeconds" to 2),
        ) { results.add(it) }

        shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMillis(1900))
        assertTrue(results.isEmpty(), "not yet")
        shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMillis(200))

        assertEquals(1, results.size)
        assertEquals("TIMEOUT", (results.single().exceptionOrNull() as? FlutterError)?.code)
        assertFalse(
            OidcPlugin.handleRedirect(Uri.parse("com.example.app://callback?code=late&state=s")),
            "a timed-out flow no longer consumes its redirect",
        )
    }

    @Test
    fun `cancel brings the host forward and clears the Custom Tab`() {
        // Nobody closed the browser, so cancel must: otherwise the tab keeps
        // covering the app and the next queued flow waits for the user to
        // close a tab they no longer care about.
        val results = startAuthorize()
        assertNotNull(shadowOf(activity).nextStartedActivity, "sanity: the browser was launched")
        host.pause().stop() // the Custom Tab covers the host

        plugin.cancel()

        assertEquals("USER_CANCELLED", (results.single().exceptionOrNull() as? FlutterError)?.code)
        val started = shadowOf(activity).nextStartedActivity
        assertNotNull(started, "the host must be re-launched to clear the browser above it")
        assertEquals(activity.javaClass.name, started.component?.className)
        assertTrue(started.flags and Intent.FLAG_ACTIVITY_CLEAR_TOP != 0)
        assertTrue(started.flags and Intent.FLAG_ACTIVITY_SINGLE_TOP != 0)
    }

    @Test
    fun `the resume that cancel causes neither cancels nor repeats anything`() {
        val results = startAuthorize()
        host.pause().stop()

        plugin.cancel()
        deliverRelaunch()
        host.restart().start().resume() // the relaunch lands

        assertEquals(1, results.size, "the cancelled call resolves exactly once")
    }

    @Test
    fun `a flow started before cancel's relaunch lands is not cancelled`() {
        // The queued flow starts once the app is resumed. Even if it starts
        // before the relaunch's resume reaches the plugin, that resume is
        // ours, not a closed tab, so it must not cancel the new flow.
        val first = startAuthorize()
        host.pause().stop()
        plugin.cancel()
        assertEquals("USER_CANCELLED", (first.single().exceptionOrNull() as? FlutterError)?.code)

        val second = startAuthorize()
        deliverRelaunch()
        host.restart().start().resume() // the relaunch lands
        nextTabCoversHost()

        assertTrue(second.isEmpty(), "the next flow must survive the cancel's resume")
        assertTrue(OidcPlugin.handleRedirect(Uri.parse("com.example.app://callback?code=b&state=s")))
        assertEquals("com.example.app://callback?code=b&state=s", second.single().getOrNull())
    }

    @Test
    fun `a relaunch the system blocks leaves the next flow cancellable by a closed tab`() {
        // Android 10+ can silently drop the host relaunch when the app is in
        // the background. No resume follows, so nothing may have cleared the
        // "host was left" state: closing the stale tab later must still end
        // the flow that started after the cancel.
        val first = startAuthorize()
        host.pause().stop() // the Custom Tab covers the host
        plugin.cancel()
        assertEquals("USER_CANCELLED", (first.single().exceptionOrNull() as? FlutterError)?.code)

        val second = startAuthorize() // the relaunch never lands
        // Past the window in which a resume may still be our own relaunch (a
        // host that does not forward onNewIntent), so this is a real close.
        shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMillis(5_001))
        host.restart().start().resume() // the user closes the stale tab

        assertEquals(1, second.size, "the new flow must end once its host is back")
        assertEquals("USER_CANCELLED", (second.single().exceptionOrNull() as? FlutterError)?.code)
    }

    @Test
    fun `a relaunch that resumes late does not cancel the next flow`() {
        // On a slow device the relaunch can reach the host long after the next
        // flow started. Its resume is still ours, whatever the delay, as long as
        // the next tab then covers the host.
        val first = startAuthorize()
        host.pause().stop()
        plugin.cancel()
        assertEquals("USER_CANCELLED", (first.single().exceptionOrNull() as? FlutterError)?.code)

        val second = startAuthorize()
        shadowOf(Looper.getMainLooper()).idleFor(Duration.ofSeconds(30))
        deliverRelaunch()
        host.restart().start().resume()
        nextTabCoversHost()

        assertTrue(second.isEmpty(), "the late relaunch's resume must not end the next flow")
        assertTrue(OidcPlugin.handleRedirect(Uri.parse("com.example.app://callback?code=b&state=s")))
        assertEquals("com.example.app://callback?code=b&state=s", second.single().getOrNull())
    }

    @Test
    fun `a relaunch delivered while the host is in front swallows no later resume`() {
        // No resume follows a relaunch to a host that never stopped. It must
        // not be remembered, or the next real close of a tab goes unnoticed.
        val first = startAuthorize()
        plugin.cancel() // host never stopped
        deliverRelaunch()
        assertEquals(1, first.size)

        val second = startAuthorize()
        host.pause().stop() // the next tab covers the host
        host.restart().start().resume() // the user closes it

        assertEquals("USER_CANCELLED", (second.single().exceptionOrNull() as? FlutterError)?.code)
    }

    // A host that does not forward onNewIntent to the engine (a FlutterFragment
    // in an add-to-app activity) never lets the plugin see its own relaunch, so
    // the resume it causes must be recognised by time instead: a heuristic that
    // covers a short window after the relaunch was requested and nothing else.

    @Test
    fun `a resume just inside the relaunch window is our own relaunch`() {
        val first = startAuthorize()
        host.pause().stop()
        plugin.cancel()
        assertEquals(1, first.size)
        val second = startAuthorize()

        // onNewIntent is never delivered to the plugin.
        shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMillis(4_999))
        host.restart().start().resume()
        nextTabCoversHost()

        assertTrue(second.isEmpty(), "the relaunch's resume must not end the next flow")
    }

    @Test
    fun `a resume just after the relaunch window is a real close`() {
        val first = startAuthorize()
        host.pause().stop()
        plugin.cancel()
        assertEquals(1, first.size)
        val second = startAuthorize()

        shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMillis(5_001))
        host.restart().start().resume()

        assertEquals("USER_CANCELLED", (second.single().exceptionOrNull() as? FlutterError)?.code)
    }

    @Test
    fun `a relaunch window set by flow A does not swallow flow B's real close`() {
        val first = startAuthorize()
        plugin.cancel() // the host never stopped, so no resume will follow
        assertEquals(1, first.size)

        val second = startAuthorize()
        host.pause().stop() // B's tab covers the host
        shadowOf(Looper.getMainLooper()).idleFor(Duration.ofSeconds(1)) // still inside A's window
        host.restart().start().resume() // the user closes B's tab

        assertEquals("USER_CANCELLED", (second.single().exceptionOrNull() as? FlutterError)?.code)
    }

    @Test
    fun `a host that was left on a previous activity does not end a flow on the next one`() {
        val first = startAuthorize()
        host.pause().stop() // the old host is covered: hostLeft is now set
        plugin.cancel()
        assertEquals(1, first.size)
        plugin.onDetachedFromActivity()

        val next = Robolectric.buildActivity(Activity::class.java).setup()
        val binding = mock(ActivityPluginBinding::class.java)
        `when`(binding.activity).thenReturn(next.get())
        plugin.onAttachedToActivity(binding)
        val second = startAuthorize()
        next.pause().resume() // a pause and resume with no stop is no closed tab

        assertTrue(second.isEmpty(), "state from the previous activity must not leak in")
    }

    @Test
    fun `cancel with no flow in flight relaunches nothing`() {
        plugin.cancel()

        assertNull(shadowOf(activity).nextStartedActivity)
    }

    @Test
    fun `cancel still ends the flow with USER_CANCELLED`() {
        val results = startAuthorize()
        plugin.cancel()
        assertEquals("USER_CANCELLED", (results.single().exceptionOrNull() as? FlutterError)?.code)
    }

    @Test
    fun `a flow with no redirect_uri cannot be resolved by an arbitrary deep link`() {
        val results = mutableListOf<Result<String?>>()
        plugin.signIn(
            "https://op.example.com/authorize",
            null,
            null,
            emptyMap(),
        ) { results.add(it) }

        assertFalse(OidcPlugin.handleRedirect(Uri.parse("com.example.app://callback?code=x&state=s")))
        assertTrue(results.isEmpty())
    }

    @Test
    fun `a plain Activity host still opens a browser instead of failing`() {
        // A non-ComponentActivity host has no ActivityResultLauncher, so the
        // plugin must open a Custom Tab rather than reject the flow.
        val results = startAuthorize()

        val launched = org.robolectric.Shadows.shadowOf(activity).nextStartedActivity
        assertNull(results.firstOrNull(), "must not fail fast on a non-ComponentActivity")
        assertTrue(launched != null, "a browser Intent must have been launched")
        assertEquals(
            "https://op.example.com/authorize?client_id=c&state=s",
            launched!!.data.toString(),
        )
    }

    @Test
    fun `endSession is captured through the same fallback path`() {
        val results = mutableListOf<Result<String?>>()
        plugin.endSession(
            "https://op.example.com/logout",
            "com.example.app://logout",
            "com.example.app",
            emptyMap(),
        ) { results.add(it) }

        assertTrue(
            OidcPlugin.handleRedirect(Uri.parse("com.example.app://logout?state=logout-state")),
        )
        assertEquals(
            "com.example.app://logout?state=logout-state",
            results.single().getOrNull(),
        )
    }

    @Test
    fun `a Custom Tab closed without a redirect ends the flow once the host is back`() {
        // The Custom Tab sits above the host in its task. Closing it returns
        // to the host with neither a redirect nor an Activity Result; the
        // host's resume is the only sign the browser is gone (#506).
        val results = startAuthorize()

        host.pause().stop() // the Custom Tab covers the host
        host.restart().start().resume() // the user closed it

        assertEquals(1, results.size, "the flow must end once its host is back without a redirect")
        assertEquals("USER_CANCELLED", (results.single().exceptionOrNull() as? FlutterError)?.code)
    }

    @Test
    fun `a redirect handled before the host resumes is not cancelled`() {
        // Consuming the redirect re-launches the host with CLEAR_TOP, which
        // resumes it; that resume must not turn the success into a cancel.
        val results = startAuthorize()
        host.pause().stop()

        assertTrue(OidcPlugin.handleRedirect(Uri.parse("com.example.app://callback?code=c&state=s")))
        deliverRelaunch()
        host.restart().start().resume()

        assertEquals(1, results.size)
        assertEquals("com.example.app://callback?code=c&state=s", results.single().getOrNull())
    }

    @Test
    fun `a flow started before the dismissal relaunch lands is not cancelled`() {
        // Flow A's redirect re-launches the host, but Dart can start flow B
        // before that relaunch resumes the host. The resume is ours, not a
        // closed tab, so it must not cancel B, and B's redirect must land.
        val first = startAuthorize()
        host.pause().stop() // A's tab covers the host
        assertTrue(OidcPlugin.handleRedirect(Uri.parse("com.example.app://callback?code=a&state=s")))
        assertEquals("com.example.app://callback?code=a&state=s", first.single().getOrNull())

        val second = startAuthorize() // before the relaunch resumes the host
        deliverRelaunch()
        host.restart().start().resume() // the relaunch lands
        nextTabCoversHost()

        assertTrue(second.isEmpty(), "flow B must survive the dismissal resume")
        assertTrue(
            OidcPlugin.handleRedirect(Uri.parse("com.example.app://callback?code=b&state=s")),
        )
        assertEquals("com.example.app://callback?code=b&state=s", second.single().getOrNull())
    }

    @Test
    fun `a flow started while the host is stopped ends once the host is back`() {
        // The app was sent to the background before the flow started (for
        // example while a request ran), so the host stops first and never
        // pauses again while the flow is pending.
        host.pause().stop()
        val results = startAuthorize()

        host.restart().start().resume()

        assertEquals(1, results.size, "the flow must end once its host is back without a redirect")
        assertEquals("USER_CANCELLED", (results.single().exceptionOrNull() as? FlutterError)?.code)
    }

    @Test
    fun `a host that only pauses keeps its flow`() {
        // A host that only pauses was never stopped, so no browser covers it
        // and its resume says nothing about a closed tab.
        val results = startAuthorize()

        host.pause()
        host.resume()

        assertTrue(results.isEmpty(), "the flow must stay pending while its browser is open")
    }

    // Chrome 124+ can minimize an ordinary Custom Tab into a floating window,
    // which leaves the host in front while the tab is still open (#510). The
    // browser says so through CustomTabsCallback.onMinimized, but only after
    // the host has resumed: picture-in-picture is entered in two phases, and
    // the report crosses a binder. So a resume waits for the report when a
    // Custom Tabs session is bound.

    /** The callbacks one Custom Tab launch registered on its own session. */
    private class Launch(
        val callback: androidx.browser.customtabs.CustomTabsCallback,
        val engagement: androidx.browser.customtabs.EngagementSignalsCallback,
    )

    private val launches = mutableListOf<Launch>()

    private fun connectClient() = plugin.onTabsConnected(sessionFactory())

    private fun bindSession() {
        plugin.tabSessionFactory = sessionFactory()
    }

    private fun sessionFactory(): (
        androidx.browser.customtabs.CustomTabsCallback,
        androidx.browser.customtabs.EngagementSignalsCallback,
    ) -> androidx.browser.customtabs.CustomTabsSession? = { callback, engagement ->
        launches.add(Launch(callback, engagement))
        mockSession()
    }

    private fun idleFor(ms: Long) =
        shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMillis(ms))

    private fun minimize(launch: Launch = launches.last()) =
        launch.callback.onMinimized(android.os.Bundle())

    private fun sessionEnded(launch: Launch = launches.last()) =
        launch.engagement.onSessionEnded(false, android.os.Bundle())

    private fun cancelledCode(r: Result<String?>) = (r.exceptionOrNull() as? FlutterError)?.code

    @Test
    fun `a minimize reported after the host resumes keeps the flow alive`() {
        bindSession()
        val results = startAuthorize()
        host.pause().stop() // the Custom Tab covers the host

        host.restart().start().resume() // PiP phase one: the host resumes first
        assertTrue(results.isEmpty(), "the flow waits for the report")
        idleFor(300)
        minimize() // PiP phase two: Chrome reports it
        idleFor(5000)

        assertTrue(results.isEmpty(), "a minimized tab is still open, not closed")
    }

    @Test
    fun `a redirect finished in the minimized tab still reaches the flow`() {
        bindSession()
        val results = startAuthorize()
        host.pause().stop()
        host.restart().start().resume()
        minimize()
        idleFor(5000)

        assertTrue(OidcPlugin.handleRedirect(Uri.parse("com.example.app://callback?code=c&state=s")))

        assertEquals("com.example.app://callback?code=c&state=s", results.single().getOrNull())
    }

    @Test
    fun `a closed tab ends the flow once the grace window passes`() {
        bindSession()
        val results = startAuthorize()
        host.pause().stop()
        host.restart().start().resume() // closed, and no minimize report follows

        idleFor(500)
        assertTrue(results.isEmpty(), "still inside the window")
        idleFor(1000)

        assertEquals(1, results.size)
        assertEquals("USER_CANCELLED", cancelledCode(results.single()))
    }

    @Test
    fun `a redirect inside the grace window wins over the closed-tab check`() {
        bindSession()
        val results = startAuthorize()
        host.pause().stop()
        assertTrue(OidcPlugin.handleRedirect(Uri.parse("com.example.app://callback?code=c&state=s")))
        deliverRelaunch()
        host.restart().start().resume()
        idleFor(5000)

        assertEquals("com.example.app://callback?code=c&state=s", results.single().getOrNull())
    }

    @Test
    fun `a flow started inside the grace window is not cancelled by the old check`() {
        bindSession()
        val first = startAuthorize()
        host.pause().stop()
        host.restart().start().resume() // schedules the check for the first flow
        OidcPlugin.handleRedirect(Uri.parse("com.example.app://callback?code=a&state=s"))
        assertEquals(1, first.size)

        val second = startAuthorize()
        idleFor(5000)

        assertTrue(second.isEmpty(), "the old flow's check must not end the new flow")
    }

    @Test
    fun `closing the tab after it was expanded again still ends the flow`() {
        bindSession()
        val results = startAuthorize()
        host.pause().stop()
        host.restart().start().resume()
        minimize()
        idleFor(5000)

        launches.last().callback.onUnminimized(android.os.Bundle())
        host.pause().stop() // the expanded tab covers the host again
        host.restart().start().resume() // the user closed it
        idleFor(5000)

        assertEquals("USER_CANCELLED", cancelledCode(results.single()))
    }

    @Test
    fun `a minimize report after its flow ended does not outlive the next flow`() {
        bindSession()
        startAuthorize()
        val stale = launches.last()
        plugin.cancel()
        deliverRelaunch()
        minimize(stale)
        val results = startAuthorize()
        host.pause().stop()
        host.restart().start().resume()
        idleFor(5000)

        assertEquals("USER_CANCELLED", cancelledCode(results.single()))
    }

    @Test
    fun `a minimize reported by an earlier flow's tab does not keep the next flow alive`() {
        bindSession()
        startAuthorize()
        val stale = launches.last() // flow A's tab, left floating
        plugin.cancel()
        deliverRelaunch()
        val results = startAuthorize() // flow B
        host.pause().stop()
        host.restart().start().resume() // B's tab was closed

        minimize(stale) // A's floating tab reports during B's grace window
        idleFor(5000)

        assertEquals(1, results.size, "B's closed tab must still end B")
        assertEquals(
            "USER_CANCELLED",
            cancelledCode(results.single()),
            "a report from A's tab says nothing about B's tab",
        )
    }

    @Test
    fun `a session end reported by an earlier flow's tab does not end the next flow`() {
        bindSession()
        startAuthorize()
        val stale = launches.last()
        plugin.cancel()
        deliverRelaunch()
        val results = startAuthorize() // flow B
        host.pause().stop()
        host.restart().start().resume()
        minimize() // B's own tab is minimized

        sessionEnded(stale) // A's floating tab is closed from its window
        idleFor(5000)

        assertTrue(results.isEmpty(), "A's tab closing must not end B")
    }

    @Test
    fun `an unminimize reported by an earlier flow's tab does not clear the next flow's minimize`() {
        bindSession()
        startAuthorize()
        val stale = launches.last() // flow A's tab
        plugin.cancel()
        deliverRelaunch()
        val results = startAuthorize() // flow B
        host.pause().stop()
        host.restart().start().resume() // B's tab went to a floating window
        minimize() // B's own report

        stale.callback.onUnminimized(android.os.Bundle()) // A's tab expands
        idleFor(5000)

        assertTrue(results.isEmpty(), "A's tab expanding says nothing about B's tab")
    }

    @Test
    fun `each Custom Tab launch opens its own session`() {
        bindSession()
        startAuthorize()
        plugin.cancel()
        deliverRelaunch()
        startAuthorize()

        assertEquals(2, launches.size)
        assertTrue(launches[0].callback !== launches[1].callback)
        assertTrue(launches[0].engagement !== launches[1].engagement)
    }

    @Test
    fun `a flow that ended while minimized does not shield the next flow`() {
        bindSession()
        val first = startAuthorize()
        host.pause().stop()
        host.restart().start().resume()
        minimize()
        plugin.cancel() // the app ends the flow itself
        assertEquals(1, first.size)
        deliverRelaunch()

        val second = startAuthorize()
        host.pause().stop()
        host.restart().start().resume() // closed, not minimized
        idleFor(5000)

        assertEquals("USER_CANCELLED", cancelledCode(second.single()))
    }

    @Test
    fun `closing a minimized tab from its floating window ends the flow when Chrome reports it`() {
        bindSession()
        val results = startAuthorize()
        host.pause().stop()
        host.restart().start().resume()
        minimize()

        sessionEnded()
        idleFor(0)

        assertEquals("USER_CANCELLED", cancelledCode(results.single()))
    }

    @Test
    fun `a session end without a minimize does not end the flow`() {
        bindSession()
        val results = startAuthorize()

        sessionEnded()
        idleFor(0)

        assertTrue(results.isEmpty())
    }

    private fun startWith(options: Map<String, Any?>): MutableList<Result<String?>> {
        val results = mutableListOf<Result<String?>>()
        plugin.signIn(
            "https://op.example.com/authorize?client_id=c&state=s",
            "com.example.app://callback",
            "com.example.app",
            options,
        ) { results.add(it) }
        return results
    }

    private fun mockSession() = androidx.browser.customtabs.CustomTabsSession
        .createMockSessionForTesting(android.content.ComponentName("pkg", "pkg.Cls"))

    @Test
    fun `a session end reported off the main thread ends the flow on the main thread once`() {
        bindSession()
        val results = startAuthorize()
        host.pause().stop()
        host.restart().start().resume()
        minimize()

        // Chrome delivers this on a binder thread.
        val worker = Thread {
            sessionEnded()
            sessionEnded()
        }
        worker.start()
        worker.join()
        assertTrue(results.isEmpty(), "the flow must not be touched from the binder thread")
        idleFor(0)

        assertEquals(1, results.size, "the Dart reply is sent once")
        assertEquals("USER_CANCELLED", cancelledCode(results.single()))
    }

    @Test
    fun `a Custom Tab option the builder rejects ends the flow with START_FAILED`() {
        val results = startWith(
            mapOf("partialCustomTabs" to mapOf("toolbarCornerRadiusDp" to 99)),
        )

        assertEquals("START_FAILED", cancelledCode(results.single()))
    }

    @Test
    fun `a builder failure in the deferred launch ends the flow instead of crashing`() {
        var connection: androidx.browser.customtabs.CustomTabsServiceConnection? = null
        plugin.startBind = { _, c -> connection = c; true }
        val results = startWith(
            mapOf("partialCustomTabs" to mapOf("toolbarCornerRadiusDp" to 99)),
        )
        assertTrue(results.isEmpty(), "the launch waits for the connection")

        connectClient()

        assertEquals("START_FAILED", cancelledCode(results.single()))
        assertNotNull(connection)
    }

    @Test
    fun `the first Custom Tab opens as soon as the service connects`() {
        plugin.startBind = { _, _ -> true }
        startAuthorize()
        assertNull(shadowOf(activity).nextStartedActivity, "waiting for the connection")

        connectClient()

        assertNotNull(shadowOf(activity).nextStartedActivity, "the tab opens on connect")
        assertNotNull(plugin.tabSessionFactory)
    }

    @Test
    fun `the first Custom Tab opens without a session when the service never connects`() {
        plugin.startBind = { _, _ -> true }
        val results = startAuthorize()
        idleFor(400)
        assertNull(shadowOf(activity).nextStartedActivity, "still inside the wait")

        idleFor(200)

        assertNotNull(shadowOf(activity).nextStartedActivity, "the wait is bounded")
        assertNull(plugin.tabSessionFactory)
        assertTrue(results.isEmpty())
    }

    @Test
    fun `the first Custom Tab opens at once when the bind does not start`() {
        plugin.startBind = { _, _ -> false }

        startAuthorize()

        assertNotNull(shadowOf(activity).nextStartedActivity)
        assertNull(plugin.tabSessionFactory)
    }

    @Test
    fun `a flow replaced while the bind is pending does not open the old tab`() {
        plugin.startBind = { _, _ -> true }
        val first = startAuthorize()
        plugin.cancel()
        assertEquals(1, first.size)

        connectClient()

        var browser: Intent? = shadowOf(activity).nextStartedActivity
        while (browser != null && browser.action != Intent.ACTION_VIEW) {
            browser = shadowOf(activity).nextStartedActivity // skip the dismiss relaunch
        }
        assertNull(browser, "the cancelled flow opens no browser")
    }

    @Test
    fun `a host stopped again inside the grace window is not cancelled by the old check`() {
        bindSession()
        val results = startAuthorize()
        host.pause().stop()
        host.restart().start().resume() // schedules the check
        idleFor(300)
        host.pause().stop() // a browser covers the host again

        idleFor(5000)

        assertTrue(results.isEmpty(), "the later resume decides, not the old check")
    }

    private fun browserLaunched(): Boolean {
        var intent: Intent? = shadowOf(activity).nextStartedActivity
        while (intent != null) {
            if (intent.action == Intent.ACTION_VIEW) return true
            intent = shadowOf(activity).nextStartedActivity
        }
        return false
    }

    @Test
    fun `a session that connects after the tab opened does not delay a closed-tab cancel`() {
        plugin.startBind = { _, _ -> true }
        val results = startAuthorize()
        idleFor(600) // the wait ran out: the tab opened without a session
        connectClient() // connects too late to cover that tab

        host.pause().stop()
        host.restart().start().resume() // the user closed the tab

        assertEquals(
            "USER_CANCELLED",
            cancelledCode(results.single()),
            "no report can come from a tab without a session, so no grace wait",
        )
    }

    @Test
    fun `an earlier grace check does not cancel during a later resume's window`() {
        bindSession()
        val results = startAuthorize()
        host.pause().stop()
        host.restart().start().resume() // check 1 due at 1000
        idleFor(600)
        host.pause().stop()
        host.restart().start().resume() // check 2 due at 1600

        idleFor(500) // 1100: check 1 fires inside resume 2's window
        assertTrue(results.isEmpty(), "check 1 belongs to the earlier resume")
        minimize() // the report for resume 2 arrives in its window
        idleFor(5000)

        assertTrue(results.isEmpty(), "the minimized tab is still open")
    }

    // Android hands a new intent to a stopped activity only just before that
    // activity resumes. When the next tab opens before our relaunch could resume
    // the host, the relaunch waits until the user closes that tab.

    @Test
    fun `a relaunch held back by the next tab does not hide its close`() {
        for (hasSession in listOf(false, true)) for (redirected in listOf(false, true)) {
            val case = "session: $hasSession, first flow redirected: $redirected"
            plugin.tabSessionFactory = if (hasSession) sessionFactory() else null
            val first = startAuthorize()
            host.pause().stop()
            if (redirected) {
                assertTrue(OidcPlugin.handleRedirect(Uri.parse("com.example.app://callback?code=a&state=s")), case)
            } else {
                plugin.cancel()
            }
            assertEquals(1, first.size, case)

            val second = startAuthorize()
            idleFor(5000)
            assertTrue(second.isEmpty(), "$case: the second tab is open")
            deliverRelaunch()
            host.restart().start().resume() // the user closed the second tab
            idleFor(5000)

            assertEquals(listOf<String?>("USER_CANCELLED"), second.map(::cancelledCode), case)
        }
    }

    @Test
    fun `a relaunch that lands before the next tab covers the host does not end its flow`() {
        for (hasSession in listOf(false, true)) {
            val case = "session: $hasSession"
            plugin.tabSessionFactory = if (hasSession) sessionFactory() else null
            startAuthorize()
            host.pause().stop()
            plugin.cancel()
            val second = startAuthorize()
            deliverRelaunch()
            host.restart().start().resume() // the relaunch lands
            host.pause() // the second tab covers the host
            idleFor(5000)
            assertTrue(second.isEmpty(), "$case: the second tab is opening")
            host.stop()
            idleFor(5000)
            assertTrue(second.isEmpty(), "$case: the second tab is open")

            host.restart().start().resume() // the user closed it
            idleFor(5000)
            assertEquals(listOf<String?>("USER_CANCELLED"), second.map(::cancelledCode), case)
        }
    }

    @Test
    fun `a relaunch that lands before the next tab opens says nothing about that tab`() {
        plugin.startBind = { _, _ -> true }
        startAuthorize()
        idleFor(600) // the browser never connects, so the tab opens without a session
        host.pause().stop()
        plugin.cancel()
        val second = startAuthorize()
        deliverRelaunch()
        host.restart().start().resume()

        idleFor(600) // the second tab opens
        assertTrue(browserLaunched())
        host.pause() // it covers the host, which stops once the page is drawn
        idleFor(5000)
        assertTrue(second.isEmpty(), "the second tab is open")

        host.resume() // for example after a dialog of the system
        idleFor(5000)
        assertTrue(second.isEmpty(), "a pause is no sign of a closed full tab")
    }

    @Test
    fun `a dialog right after the close does not hide it`() {
        startAuthorize()
        host.pause().stop()
        plugin.cancel()
        val second = startAuthorize()
        deliverRelaunch()
        host.restart().start().resume() // the user closed the second tab
        host.pause() // a dialog of the system
        idleFor(5000)
        assertTrue(second.isEmpty(), "the host is not in front")

        host.resume()
        idleFor(5000)

        assertEquals(listOf<String?>("USER_CANCELLED"), second.map(::cancelledCode))
    }

    @Test
    fun `a bind timer from an earlier flow does not drop the next flow's hook`() {
        plugin.startBind = { _, _ -> true }
        val first = startAuthorize()
        idleFor(300)
        plugin.cancel()
        assertEquals(1, first.size)
        startAuthorize() // flow B waits for the connection until 800
        idleFor(250) // 550: flow A's timer fires
        browserLaunched() // drop the dismiss relaunch and anything earlier

        connectClient() // the connection arrives for B

        assertTrue(browserLaunched(), "B's hook must still be registered")
    }

    // The Flutter engine can go away while a sign-in is pending (a host that
    // tears its engine down, a hot restart of the embedding). The Dart side that
    // awaits the reply is gone with it, so the flow must end, and a redirect
    // that arrives afterwards must not be consumed by the detached plugin.

    private fun engineBinding(): BinaryMessenger = mock(BinaryMessenger::class.java)

    @Test
    fun `detaching the engine ends the pending flow once and stops capturing redirects`() {
        val engine = engineBinding()
        plugin.attachToEngine(engine)
        val results = startAuthorize()
        assertTrue(results.isEmpty())

        plugin.detachFromEngine(engine)

        assertEquals(1, results.size, "the pending call must be answered when the engine goes")
        assertEquals("USER_CANCELLED", cancelledCode(results.single()))
        assertFalse(
            OidcPlugin.handleRedirect(Uri.parse("com.example.app://callback?code=c&state=s")),
            "a redirect after detach must not reach the detached plugin",
        )
        assertEquals(1, results.size, "the late redirect must not answer the call again")
    }

    @Test
    fun `a flow started after the engine is re-attached completes normally`() {
        val engine = engineBinding()
        plugin.attachToEngine(engine)
        val first = startAuthorize()
        plugin.detachFromEngine(engine)
        assertEquals(1, first.size)

        plugin.attachToEngine(engine)
        plugin.onAttachedToActivity(activityBinding)
        val second = startAuthorize()
        assertTrue(second.isEmpty())

        assertTrue(OidcPlugin.handleRedirect(Uri.parse("com.example.app://callback?code=c&state=s")))
        assertEquals(
            "com.example.app://callback?code=c&state=s",
            second.single().getOrNull(),
        )
        assertEquals(1, first.size, "the first flow stays answered once")
    }

    @Test
    fun `a detached plugin refuses to start a flow and watches no host`() {
        val engine = engineBinding()
        plugin.attachToEngine(engine)
        plugin.detachFromEngine(engine)

        val results = startAuthorize()

        assertEquals(1, results.size, "a detached plugin answers the call at once")
        assertEquals("NO_ACTIVITY", cancelledCode(results.single()))
    }

    @Test
    fun `a timeout armed before the engine detached does not end the next flow`() {
        val engine = engineBinding()
        plugin.attachToEngine(engine)
        val first = startWith(mapOf("flowTimeoutSeconds" to 30))
        plugin.detachFromEngine(engine)
        assertEquals(1, first.size)

        plugin.attachToEngine(engine)
        plugin.onAttachedToActivity(activityBinding)
        val second = startAuthorize()
        idleFor(31_000)

        assertTrue(second.isEmpty(), "the old flow's timer must not end the new flow")
        assertEquals(1, first.size)
    }

    @Test
    fun `detaching an idle plugin does not clear another plugin's active flow`() {
        val engine = engineBinding()
        plugin.attachToEngine(engine)
        val other = OidcPlugin()
        other.onAttachedToActivity(activityBinding)
        val results = mutableListOf<Result<String?>>()
        other.signIn(
            "https://op.example.com/authorize?client_id=c&state=s",
            "com.example.app://callback",
            "com.example.app",
            emptyMap(),
        ) { results.add(it) }
        try {
            plugin.detachFromEngine(engine) // this plugin has no flow

            assertTrue(OidcPlugin.handleRedirect(Uri.parse("com.example.app://callback?code=c&state=s")))
            assertEquals("com.example.app://callback?code=c&state=s", results.single().getOrNull())
        } finally {
            other.onDetachedFromActivity()
        }
    }
}
