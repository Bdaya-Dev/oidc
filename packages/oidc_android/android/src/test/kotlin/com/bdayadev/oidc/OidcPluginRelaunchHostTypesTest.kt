package com.bdayadev.oidc

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Looper
import androidx.activity.ComponentActivity
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.PluginRegistry
import org.junit.After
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
 * Cancelling a flow relaunches the host to pop the browser. The resume that
 * relaunch causes is not a closed tab, but Android can silently block the
 * relaunch, and then the next resume IS one. The plugin has to tell the two
 * apart on every kind of host, without swallowing a real close.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33])
class OidcPluginRelaunchHostTypesTest {
    @get:Rule
    val process = FreshProcess()

    private val plugin = OidcPlugin()

    @After
    fun tearDown() {
        plugin.cancel()
        nextHostPlugin = null
    }

    /** `useAuthTab: never`, so every host type takes the Custom Tab path. */
    private fun start(): MutableList<Result<String?>> {
        val results = mutableListOf<Result<String?>>()
        plugin.signIn(
            "https://op.example.com/authorize?client_id=c&state=s",
            "com.example.app://callback",
            "com.example.app",
            mapOf("useAuthTab" to "never"),
        ) { results.add(it) }
        return results
    }

    private fun code(r: Result<String?>) = (r.exceptionOrNull() as? FlutterError)?.code

    private fun idleFor(millis: Long) =
        shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMillis(millis))

    /** The host relaunch the plugin sent; the browser launches before it are skipped. */
    private fun relaunchIntent(host: Activity): Intent {
        var intent = shadowOf(host).nextStartedActivity
        while (intent != null && !intent.getBooleanExtra("com.bdayadev.oidc.dismiss", false)) {
            intent = shadowOf(host).nextStartedActivity
        }
        return assertNotNull(intent, "the plugin must have relaunched the host")
    }

    private fun <T : Activity> flutterHost(type: Class<T>): ActivityController<T> {
        nextHostPlugin = plugin
        return Robolectric.buildActivity(type).setup().also { idleFor(0) }
    }

    /** Attaches the plugin to a host the app embeds Flutter in by itself. */
    private fun <T : Activity> embeddedHost(
        type: Class<T>,
        onListener: (PluginRegistry.NewIntentListener) -> Unit = {},
    ): ActivityController<T> {
        val host = Robolectric.buildActivity(type).setup()
        val binding = mock(ActivityPluginBinding::class.java)
        `when`(binding.activity).thenReturn(host.get())
        doAnswer { onListener(it.getArgument(0)) }.`when`(binding).addOnNewIntentListener(any())
        plugin.onAttachedToActivity(binding)
        return host
    }

    /**
     * Flow A's tab covers the host, the app cancels A, Android blocks the
     * relaunch, flow B starts, and one second later the user closes the tab.
     */
    private fun <T : Activity> assertBlockedRelaunchHidesNoRealClose(host: ActivityController<T>) {
        val first = start()
        host.pause().stop()
        plugin.cancel()
        assertEquals("USER_CANCELLED", code(first.single()))

        val second = start() // the relaunch never lands
        idleFor(1_000)
        host.restart().start().resume() // the user closes the tab
        idleFor(1_000) // past the minimize grace, in case the tab had a session

        assertEquals(
            listOf("USER_CANCELLED"),
            second.map(::code),
            "closing the tab must end the flow that is waiting for it",
        )
    }

    /**
     * The relaunch lands, however late, and then B's tab covers the host: B must
     * survive the resume in between.
     */
    private fun <T : Activity> assertLateRelaunchKeepsTheNextFlow(host: ActivityController<T>) {
        start()
        host.pause().stop()
        plugin.cancel()
        val second = start()
        idleFor(30_000)
        deliverNewIntent(host.get(), relaunchIntent(host.get()))
        host.restart().start().resume()
        host.pause().stop()
        idleFor(5_000)

        assertTrue(second.isEmpty(), "the relaunch's own resume is not a closed tab")
        assertTrue(OidcPlugin.handleRedirect(Uri.parse("com.example.app://callback?code=b&state=s")))
        assertEquals("com.example.app://callback?code=b&state=s", second.single().getOrNull())
    }

    /**
     * B's tab opens before the relaunch could resume the host. Android then
     * keeps the relaunch until the host resumes, which is when the user closes
     * B's tab.
     */
    private fun <T : Activity> assertHeldRelaunchHidesNoRealClose(host: ActivityController<T>) {
        start()
        host.pause().stop()
        plugin.cancel()
        val second = start()
        idleFor(30_000)
        deliverNewIntent(host.get(), relaunchIntent(host.get()))
        host.restart().start().resume() // the user closes the tab, and the host stays in front
        idleFor(5_000)

        assertEquals(
            listOf("USER_CANCELLED"),
            second.map(::code),
            "closing the tab must end the flow that is waiting for it",
        )
    }

    @Test
    fun `FlutterActivity - a real close soon after a blocked relaunch ends the next flow`() =
        assertBlockedRelaunchHidesNoRealClose(flutterHost(PlainFlutterHost::class.java))

    @Test
    fun `FlutterActivity - a relaunch that lands late keeps the next flow`() =
        assertLateRelaunchKeepsTheNextFlow(flutterHost(PlainFlutterHost::class.java))

    @Test
    fun `FlutterFragmentActivity - a real close soon after a blocked relaunch ends the next flow`() =
        assertBlockedRelaunchHidesNoRealClose(flutterHost(FragmentFlutterHost::class.java))

    @Test
    fun `FlutterFragmentActivity - a relaunch that lands late keeps the next flow`() =
        assertLateRelaunchKeepsTheNextFlow(flutterHost(FragmentFlutterHost::class.java))

    @Test
    fun `add-to-app ComponentActivity - a real close soon after a blocked relaunch ends the next flow`() =
        assertBlockedRelaunchHidesNoRealClose(embeddedHost(AddToAppHost::class.java))

    @Test
    fun `add-to-app ComponentActivity - a relaunch the host never forwards keeps the next flow`() =
        assertLateRelaunchKeepsTheNextFlow(embeddedHost(AddToAppHost::class.java))

    @Test
    fun `FlutterActivity - a relaunch held back by the next tab hides no real close`() =
        assertHeldRelaunchHidesNoRealClose(flutterHost(PlainFlutterHost::class.java))

    @Test
    fun `FlutterFragmentActivity - a relaunch held back by the next tab hides no real close`() =
        assertHeldRelaunchHidesNoRealClose(flutterHost(FragmentFlutterHost::class.java))

    @Test
    fun `add-to-app ComponentActivity - a relaunch held back by the next tab hides no real close`() =
        assertHeldRelaunchHidesNoRealClose(embeddedHost(AddToAppHost::class.java))

    @Test
    fun `plain Activity that forwards intents - a real close soon after a blocked relaunch ends the next flow`() {
        // Nothing about the class says that it forwards onNewIntent; the first
        // intent that arrives proves it.
        lateinit var listener: PluginRegistry.NewIntentListener
        val host = embeddedHost(Activity::class.java) { listener = it }
        listener.onNewIntent(Intent(Intent.ACTION_VIEW, Uri.parse("app://some/deep/link")))

        assertBlockedRelaunchHidesNoRealClose(host)
    }

    @Test
    fun `a host's forwarding is not remembered for the next host`() {
        // Two hosts of one engine: the first forwards intents, the second does
        // not, so on the second the resume a relaunch causes is only
        // recognisable by its timing.
        lateinit var listener: PluginRegistry.NewIntentListener
        embeddedHost(Activity::class.java) { listener = it }
        listener.onNewIntent(Intent(Intent.ACTION_VIEW, Uri.parse("app://some/deep/link")))
        plugin.onDetachedFromActivity()
        val next = embeddedHost(Activity::class.java)

        start()
        next.pause().stop()
        plugin.cancel()
        val second = start()
        idleFor(1_000)
        next.restart().start().resume()

        assertTrue(second.isEmpty(), "the relaunch's resume must not end the next flow")

        next.pause().stop() // the second tab covers the host
        idleFor(5_000)
        assertTrue(second.isEmpty(), "the second tab is open")
    }

    @Test
    fun `a host that forwards nothing - a close soon after the relaunch ends the next flow`() {
        // The plugin can't see what the resume means: the relaunch landed, or the
        // user closed the next tab within a few seconds. Only the second lasts.
        val host = embeddedHost(Activity::class.java)
        start()
        host.pause().stop()
        plugin.cancel()
        val second = start()
        idleFor(1_000)
        host.restart().start().resume()
        idleFor(5_000)

        assertEquals(listOf("USER_CANCELLED"), second.map(::code))
    }

    @Test
    fun `detaching stops listening to the host's own intents`() {
        val host = embeddedHost(AddToAppHost::class.java)
        start()
        host.pause().stop()
        plugin.cancel()
        val relaunch = relaunchIntent(host.get())
        plugin.onDetachedFromActivity()

        val next = embeddedHost(AddToAppHost::class.java)
        val second = start()
        next.pause().stop()

        // The old host still gets its relaunch; it says nothing about the next.
        deliverNewIntent(host.get(), relaunch)
        next.restart().start().resume()

        assertEquals(listOf("USER_CANCELLED"), second.map(::code))
    }
}
