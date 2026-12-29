package com.bdayadev.oidc

import android.app.Activity
import android.content.ComponentName
import android.net.Uri
import android.os.Bundle
import android.os.Looper
import androidx.activity.ComponentActivity
import androidx.browser.customtabs.CustomTabsCallback
import androidx.browser.customtabs.CustomTabsIntent
import androidx.browser.customtabs.CustomTabsSession
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.PluginRegistry
import org.junit.After
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.mockito.Mockito.any
import org.mockito.Mockito.doAnswer
import org.mockito.Mockito.mock
import org.mockito.Mockito.`when`
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config
import java.time.Duration
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertTrue

/**
 * Sign-ins in a partial Custom Tab, which leaves part of the host visible.
 *
 * Android only pauses a host that is partly covered, and never stops it. So the
 * host reports `pause`, then `resume` once the tab is closed. A resume alone is
 * no proof, though: when Android recreates a covered activity, that activity
 * reports `resume` and `pause` in a row while the tab is still open.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33])
class OidcPluginPartialTabTest {
    @get:Rule
    val process = FreshProcess()

    private lateinit var plugin: OidcPlugin
    private lateinit var host: ActivityController<Activity>
    private lateinit var activity: Activity

    /** The listener the plugin registered for the host's onNewIntent. */
    private var newIntentListener: PluginRegistry.NewIntentListener? = null

    /** The callback of each tab's session, oldest first. */
    private val sessions = mutableListOf<CustomTabsCallback>()

    @Before
    fun setUp() {
        plugin = OidcPlugin()
        host = Robolectric.buildActivity(Activity::class.java).setup()
        activity = host.get()
        plugin.onAttachedToActivity(bindingOf(activity))
        // Chrome opens a partial tab only for a launch with a session.
        plugin.tabSessionFactory = { callback, _ ->
            sessions.add(callback)
            CustomTabsSession.createMockSessionForTesting(ComponentName("pkg", "pkg.Cls"))
        }
    }

    /** The plugin tracks its flow in a static; a pending one must not outlive its test. */
    @After
    fun tearDown() {
        plugin.cancel()
    }

    private fun bindingOf(to: Activity): ActivityPluginBinding {
        val binding = mock(ActivityPluginBinding::class.java)
        `when`(binding.activity).thenReturn(to)
        doAnswer {
            newIntentListener = it.getArgument(0)
            null
        }.`when`(binding).addOnNewIntentListener(any())
        return binding
    }

    private val partial = mapOf("partialCustomTabs" to mapOf("initialHeightPx" to 500))

    private fun signIn(options: Map<String, Any?> = partial): MutableList<Result<String?>> {
        val results = mutableListOf<Result<String?>>()
        plugin.signIn(
            "https://op.example.com/authorize?client_id=c&state=s",
            "com.example.app://callback",
            "com.example.app",
            options,
        ) { results.add(it) }
        return results
    }

    private fun redirect(code: String) =
        OidcPlugin.handleRedirect(Uri.parse("com.example.app://callback?code=$code&state=s"))

    private fun idleFor(ms: Long) = shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMillis(ms))

    /** Longer than the plugin waits for any report after a resume. */
    private fun settle() = idleFor(5_000)

    /** The tab covers the lower part of the host. */
    private fun tabOpens() = host.pause()

    /** The tab is gone, and the host stays in front. */
    private fun tabCloses() = host.resume()

    /**
     * A stopped host comes back behind the tab, which is still open, and reports
     * a resume on the way. Android 9 does this when the tab is in another task.
     */
    private fun returnsBehindTheTab() = host.restart().start().resume().pause()

    /** Hands [to] the relaunch the plugin sent. Android resumes it only when nothing covers it. */
    private fun deliverRelaunch(to: Activity = activity) {
        var intent = shadowOf(to).nextStartedActivity
        while (intent != null && !intent.getBooleanExtra("com.bdayadev.oidc.dismiss", false)) {
            intent = shadowOf(to).nextStartedActivity
        }
        assertNotNull(intent, "the plugin must have relaunched the host")
        newIntentListener!!.onNewIntent(intent)
    }

    /** Moves the plugin to a host that can open an Auth Tab. */
    private fun componentHost(): ActivityController<ComponentActivity> {
        val component = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        plugin.onDetachedFromActivity()
        plugin.onAttachedToActivity(bindingOf(component.get()))
        shadowOf(Looper.getMainLooper()).idle()
        return component
    }

    /** Only an Auth Tab is started for a result. A Custom Tab has the request code -1. */
    private fun assertAuthTabOpened(on: Activity) = assertTrue(
        generateSequence { shadowOf(on).nextStartedActivityForResult }.any { it.requestCode >= 0 },
        "the Auth Tab is open",
    )

    private fun errorOf(results: List<Result<String?>>) = results.single().exceptionOrNull() as? FlutterError

    private fun assertCancelled(results: List<Result<String?>>, message: String) {
        assertEquals(1, results.size, message)
        assertEquals("USER_CANCELLED", errorOf(results)?.code, message)
    }

    // Closing the tab.

    @Test
    fun `closing a partial tab ends the sign-in the way closing a full tab does`() {
        val dart = FakeMessenger()
        plugin.attachToEngine(dart)
        dart.listen()
        fun eventTypes() = dart.events.map { (it as Map<*, *>)["type"] }.also { dart.events.clear() }

        val full = signIn(emptyMap())
        host.pause().stop()
        host.restart().start().resume()
        settle()
        val fullEvents = eventTypes()

        val part = signIn()
        tabOpens()
        tabCloses()
        settle()

        assertCancelled(full, "a full tab was closed")
        assertCancelled(part, "a partial tab was closed")
        assertEquals(errorOf(full)?.message, errorOf(part)?.message)
        assertEquals(listOf<Any?>("opening", "opened", "cancelled"), fullEvents)
        assertEquals(fullEvents, eventTypes())
    }

    @Test
    fun `closing a partial tab that has no session ends the sign-in`() {
        // Another browser may open a partial tab without one.
        plugin.tabSessionFactory = null
        plugin.startBind = { _, _ -> false }
        val results = signIn()
        tabOpens()
        tabCloses()
        settle()

        assertCancelled(results, "the tab was closed")
    }

    @Test
    fun `closing a partial tab ends a sign-out too`() {
        val results = mutableListOf<Result<String?>>()
        plugin.endSession(
            "https://op.example.com/logout",
            "com.example.app://logout",
            "com.example.app",
            partial,
        ) { results.add(it) }
        tabOpens()
        tabCloses()
        settle()

        assertCancelled(results, "the tab was closed")
    }

    @Test
    fun `a tab that only the raw extras ask to leave the host visible counts as partial`() {
        val extras = mapOf(
            CustomTabsIntent.EXTRA_INITIAL_ACTIVITY_WIDTH_PX to 600,
            "androidx.browser.customtabs.extra.INITIAL_ACTIVITY_HEIGHT_IN_PIXEL" to 500,
            "androidx.browser.customtabs.extra.TRANSLUCENT_BACKGROUND" to 0x66000000,
        )
        for (extra in extras) {
            val results = signIn(mapOf("rawIntentExtras" to mapOf(extra.toPair())))
            tabOpens()
            tabCloses()
            settle()

            assertCancelled(results, extra.key)
        }
    }

    @Test
    fun `a browser that opens a full tab instead still ends the sign-in when it is closed`() {
        val results = signIn()
        host.pause().stop()
        host.restart().start().resume()
        settle()

        assertCancelled(results, "the tab was closed")
    }

    @Test
    fun `closing a partial tab ends a sign-in that started while the host was paused`() {
        // For example behind a dialog of another app. The tab then covers a
        // host that is paused already, so it causes no pause of its own.
        host.pause()
        val results = signIn()
        settle()
        assertTrue(results.isEmpty(), "the tab is open")

        tabCloses()
        settle()

        assertCancelled(results, "the tab was closed")
    }

    // The tab is still open.

    @Test
    fun `resizing a partial tab or tapping the app behind it keeps the sign-in`() {
        val results = signIn()
        tabOpens()

        val tab = sessions.last()
        tab.onActivityResized(900, 1080, Bundle())
        tab.onActivityLayout(0, 0, 1080, 1920, CustomTabsCallback.ACTIVITY_LAYOUT_STATE_BOTTOM_SHEET_MAXIMIZED, Bundle())
        // A tap on the host can give its window the focus. It stays paused.
        host.windowFocusChanged(true)
        activity.onUserInteraction()
        settle()

        assertTrue(results.isEmpty(), "the tab is still open")
        assertTrue(redirect("c"), "and its redirect still answers the sign-in")
    }

    @Test
    fun `a host that comes back behind its partial tab keeps the sign-in`() {
        // The user opened another app, or turned the screen off, and returned.
        val results = signIn()
        tabOpens()
        host.stop()

        returnsBehindTheTab()
        settle()
        assertTrue(results.isEmpty(), "the tab is still open")

        tabCloses()
        settle()
        assertCancelled(results, "now the tab was closed")
    }

    @Test
    fun `a host that comes back behind a partial tab without a session keeps the sign-in`() {
        plugin.tabSessionFactory = null
        plugin.startBind = { _, _ -> false }
        val results = signIn()
        tabOpens()
        host.stop()

        returnsBehindTheTab()
        settle()
        assertTrue(results.isEmpty(), "the tab is still open")

        tabCloses()
        settle()
        assertCancelled(results, "now the tab was closed")
    }

    @Test
    fun `a host that comes back behind its partial tab without a resume keeps the sign-in`() {
        val results = signIn()
        tabOpens()
        host.stop()

        host.restart().start() // Android does no more when the tab is in the same task
        settle()
        assertTrue(results.isEmpty(), "the tab is still open")

        tabCloses()
        settle()
        assertCancelled(results, "now the tab was closed")
    }

    @Test
    fun `a dialog over the partial tab keeps the sign-in`() {
        // It covers the tab, so the host reports nothing at all, or stops when
        // the dialog fills the screen.
        val results = signIn()
        tabOpens()
        host.stop()
        returnsBehindTheTab()
        host.stop()
        returnsBehindTheTab()
        settle()

        assertTrue(results.isEmpty(), "the tab is still open")
    }

    @Test
    fun `a host that Android recreates behind its partial tab keeps the sign-in`() {
        val results = signIn()
        tabOpens()

        // The user turned the device, and the host does not handle that itself.
        host.stop()
        plugin.onDetachedFromActivityForConfigChanges()
        host.destroy()
        val next = Robolectric.buildActivity(Activity::class.java).create()
        plugin.onReattachedToActivityForConfigChanges(bindingOf(next.get()))
        next.start().resume().pause()
        settle()
        assertTrue(results.isEmpty(), "the tab is still open")

        next.resume()
        settle()
        assertCancelled(results, "now the tab was closed")
    }

    @Test
    fun `a minimized partial tab keeps the sign-in`() {
        val results = signIn()
        tabOpens()

        host.resume() // the tab floats over the host now
        sessions.last().onMinimized(Bundle())
        settle()
        assertTrue(results.isEmpty(), "the tab is still open")

        sessions.last().onUnminimized(Bundle())
        tabOpens()
        tabCloses()
        settle()
        assertCancelled(results, "now the tab was closed")
    }

    // The redirect.

    @Test
    fun `a redirect that arrives as the partial tab closes wins`() {
        val results = signIn()
        tabOpens()
        tabCloses()

        assertTrue(redirect("c"))
        settle()

        assertEquals("com.example.app://callback?code=c&state=s", results.single().getOrNull())
    }

    @Test
    fun `a redirect screen that opens as the partial tab closes wins`() {
        // The tab is gone, but the redirect screen covers the host at once. On
        // a slow device it takes a while to hand over the redirect.
        val results = signIn()
        tabOpens()
        tabCloses()
        host.pause()
        settle()
        assertTrue(results.isEmpty(), "the host is not in front")

        assertTrue(redirect("c"))
        deliverRelaunch()
        host.resume()
        settle()

        assertEquals("com.example.app://callback?code=c&state=s", results.single().getOrNull())
    }

    // The relaunch that dismisses the tab of an earlier sign-in.

    @Test
    fun `a relaunch that lands behind the next partial tab does not hide its close`() {
        // The next tab covers the host before Android could resume it, so the
        // relaunch reaches the host without a resume.
        val first = signIn()
        tabOpens()
        plugin.cancel()
        assertEquals(1, first.size)

        val second = signIn()
        deliverRelaunch()
        settle()
        assertTrue(second.isEmpty(), "the second tab is open")

        tabCloses()
        settle()
        assertCancelled(second, "the second tab was closed")
    }

    @Test
    fun `a relaunch that resumes the host before the next partial tab covers it ends nothing`() {
        val first = signIn()
        tabOpens()
        plugin.cancel()
        assertEquals(1, first.size)

        val second = signIn()
        deliverRelaunch()
        host.resume()
        tabOpens()
        settle()
        assertTrue(second.isEmpty(), "the second tab is open")

        tabCloses()
        settle()
        assertCancelled(second, "the second tab was closed")
    }

    @Test
    fun `a relaunch the plugin cannot see does not hide the close of the next partial tab`() {
        // A host that does not forward its new intents. Its first resume soon
        // after a relaunch counts as that relaunch, but not behind a partial tab.
        val first = signIn()
        tabOpens()
        plugin.cancel()
        assertEquals(1, first.size)

        val second = signIn()
        idleFor(2_000)
        tabCloses()
        settle()

        assertCancelled(second, "the second tab was closed")
    }

    @Test
    fun `a relaunch held back by a partial tab after a full one does not hide its close`() {
        val first = signIn(emptyMap())
        host.pause().stop()
        plugin.cancel()
        assertEquals(1, first.size)

        val second = signIn()
        host.restart().start() // the full tab is gone, and the partial one shows the host
        settle()
        assertTrue(second.isEmpty(), "the partial tab is open")

        deliverRelaunch()
        tabCloses()
        settle()
        assertCancelled(second, "the partial tab was closed")
    }

    // Everything else stays as it is.

    @Test
    fun `a partial tab leaves nothing behind for the next full tab`() {
        val first = signIn()
        tabOpens()
        assertTrue(redirect("a"))
        assertEquals(1, first.size)
        deliverRelaunch()
        host.resume()

        val second = signIn(emptyMap())
        host.pause()
        host.resume()
        settle()

        assertTrue(second.isEmpty(), "a pause is no sign of a closed full tab")
    }

    @Test
    fun `a partial tab leaves nothing behind for the next Auth Tab`() {
        val component = componentHost()
        val first = signIn(partial + ("useAuthTab" to "never"))
        component.pause()
        assertTrue(redirect("a"))
        assertEquals(1, first.size)
        deliverRelaunch(component.get())
        component.resume()

        val second = signIn(emptyMap())
        assertAuthTabOpened(component.get())
        component.pause()
        component.resume()
        settle()

        assertTrue(second.isEmpty(), "a pause is no sign of a closed Auth Tab")
    }

    @Test
    fun `partial tab options without a height leave the tab full`() {
        val results = signIn(mapOf("partialCustomTabs" to mapOf("toolbarCornerRadiusDp" to 8)))
        host.pause()
        host.resume()
        settle()

        assertTrue(results.isEmpty(), "a pause is no sign of a closed full tab")
    }

    @Test
    fun `an Auth Tab ignores the partial tab options`() {
        // It never opens partially, and it reports its own result.
        val component = componentHost()
        val results = signIn()
        assertAuthTabOpened(component.get())

        component.pause()
        component.resume()
        settle()

        assertTrue(results.isEmpty(), "a pause is no sign of a closed Auth Tab")
    }
}
