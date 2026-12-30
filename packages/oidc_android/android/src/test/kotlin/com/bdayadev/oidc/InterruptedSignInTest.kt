package com.bdayadev.oidc

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.os.Looper
import android.util.Base64
import androidx.activity.ComponentActivity
import androidx.test.core.app.ApplicationProvider
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import org.json.JSONObject
import org.junit.After
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.mockito.Mockito.mock
import org.mockito.Mockito.`when`
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowLog
import java.io.File
import java.time.Duration
import java.util.concurrent.Executor
import kotlin.test.assertContains
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

private const val REDIRECT = "com.example.app://callback?code=secret&state=s"

/** Pins the Custom Tabs path, which every host type takes without Auth Tab. */
private val customTab = mapOf("useAuthTab" to "never")

/**
 * Android can kill the app's process while the user signs in in the browser.
 * The redirect then reaches the next process, on the Auth Tab path as an
 * Activity Result of the restored host and on the Custom Tabs path as a start of
 * [OidcRedirectActivity], and must be kept until Dart has finished the sign-in.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33])
class InterruptedSignInTest {
    @get:Rule
    val process = FreshProcess()

    private val messenger = FakeMessenger()
    private var plugin = OidcPlugin()
    private var host = Robolectric.buildActivity(ComponentActivity::class.java)

    @Before
    fun setUp() {
        host.setup()
        plugin.attachToEngine(messenger)
        attach(plugin, host.get())
    }

    @After
    fun tearDown() {
        nextHostPlugin = null
    }

    private fun attach(target: OidcPlugin, to: Activity) {
        val binding = mock(ActivityPluginBinding::class.java)
        `when`(binding.activity).thenReturn(to)
        target.onAttachedToActivity(binding)
    }

    private fun start(
        options: Map<String, Any?> = emptyMap(),
        state: String = "s",
        on: OidcPlugin = plugin,
    ) = mutableListOf<Result<String?>>().also { results ->
        on.authorize(
            "https://op.example.com/authorize?client_id=c&state=$state",
            "com.example.app://callback",
            "com.example.app",
            options + ("state" to state),
        ) { results.add(it) }
        idle()
    }

    private fun redirectOf(state: String) = "com.example.app://callback?code=secret&state=$state"

    private fun launchedCode() = shadowOf(host.get()).nextStartedActivityForResult.requestCode

    private fun idle(millis: Long = 0) = shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMillis(millis))

    /** Everything Android keeps of the task when it kills the process: the saved state. */
    private fun killProcess(): Bundle {
        val state = Bundle()
        host.pause().stop().saveInstanceState(state)
        OidcPlugin.resetProcessState()
        plugin = OidcPlugin()
        return state
    }

    /** Recreates the host up to the point where Android delivers Activity Results. */
    private fun <T : ComponentActivity> restore(type: Class<T>, state: Bundle): ActivityController<T> =
        Robolectric.buildActivity(type).create(state).start().restoreInstanceState(state).postCreate(state)

    private fun deliver(to: ComponentActivity, code: Int, resultCode: Int, uri: String? = null) =
        to.activityResultRegistry.dispatchResult(
            code,
            resultCode,
            uri?.let { Intent().setData(Uri.parse(it)) },
        )

    /** The redirects Dart gets from the host API, each listed under its own state. */
    private fun pending(of: OidcPlugin = plugin): List<String> {
        var redirects: Map<String, String>? = null
        of.listPendingRedirects { redirects = it.getOrThrow() }
        idle()
        return checkNotNull(redirects) { "the call must be answered" }.values.toList()
    }

    /** What Dart asks for once it uses a redirect, and at a sign-out. */
    private fun forget(vararg states: String, on: OidcPlugin = plugin): Result<List<String>> {
        var answer: Result<List<String>>? = null
        on.forgetSignIns(states.toList()) { answer = it }
        idle()
        return checkNotNull(answer) { "the call must be answered" }
    }

    private fun stored(): JSONObject {
        val file = file()
        return if (file.exists()) JSONObject(file.readText()) else JSONObject()
    }

    private fun file(): File {
        val app = ApplicationProvider.getApplicationContext<android.app.Application>()
        return File(app.noBackupFilesDir, InterruptedSignInStore.FILE_NAME)
    }

    private fun assertNoTrace(of: ActivityController<*>) {
        val state = flatten(Bundle().also { of.saveInstanceState(it) })
        assertFalse(state.contains("secret"), "the saved state holds the authorization code")
        assertFalse(state.contains("com.example.app://"), "the saved state holds the redirect")
        assertFalse(state.contains("com.bdayadev.oidc.authtab"), "the saved state holds one of our keys")
    }

    // region Auth Tab

    @Test
    fun `an Auth Tab result delivered to a restored Flutter host is kept for Dart`() {
        // The whole restart as Android does it, with Flutter's own embedding:
        // the engine attaches in onCreate, and the result comes after onStart.
        nextHostPlugin = plugin
        val first = Robolectric.buildActivity(FragmentFlutterHost::class.java).setup()
        idle()
        start()
        val code = shadowOf(first.get()).nextStartedActivityForResult.requestCode
        val state = Bundle()
        first.pause().stop().saveInstanceState(state)
        OidcPlugin.resetProcessState()
        plugin = OidcPlugin()
        nextHostPlugin = plugin

        val next = restore(FragmentFlutterHost::class.java, state)
        deliver(next.get(), code, Activity.RESULT_OK, REDIRECT)
        next.resume()
        idle()

        assertEquals(listOf(REDIRECT), pending())
        assertNoTrace(next)
    }

    @Test
    fun `an Auth Tab result that comes after the plugin attached is kept for Dart`() {
        start()
        val code = launchedCode()
        val next = restore(ComponentActivity::class.java, killProcess())
        attach(plugin, next.get())
        idle()

        assertTrue(deliver(next.get(), code, Activity.RESULT_OK, REDIRECT))
        idle()

        assertEquals(listOf(REDIRECT), pending())
        assertNoTrace(next)
    }

    @Test
    fun `an Auth Tab result parked before the plugin attached is kept for Dart`() {
        start()
        val code = launchedCode()
        val next = restore(ComponentActivity::class.java, killProcess())
        deliver(next.get(), code, Activity.RESULT_OK, REDIRECT)
        assertContains(flatten(Bundle().also { next.saveInstanceState(it) }), "secret")

        attach(plugin, next.get())
        idle()

        assertEquals(listOf(REDIRECT), pending())
        assertNoTrace(next)
    }

    @Test
    fun `an Auth Tab the user closed after the restart leaves nothing behind`() {
        start()
        val code = launchedCode()
        val next = restore(ComponentActivity::class.java, killProcess())
        attach(plugin, next.get())
        idle()

        deliver(next.get(), code, Activity.RESULT_CANCELED)
        idle()

        assertEquals(emptyList(), pending())
        assertNoTrace(next)
        assertFalse(file().exists(), "nothing is left to remember")
    }

    @Test
    fun `an Auth Tab whose sign-in times out after the restart is not resumed`() {
        start(mapOf("flowTimeoutSeconds" to 60))
        val code = launchedCode()
        restart()
        age(61_000)

        deliver(host.get(), code, Activity.RESULT_OK, REDIRECT)
        idle()

        assertEquals(emptyList(), pending())
    }

    @Test
    fun `a sign-in in an Auth Tab is resumed once`() {
        start()
        val code = launchedCode()
        restart()
        deliver(host.get(), code, Activity.RESULT_OK, REDIRECT)
        idle()
        assertEquals(listOf(REDIRECT), pending())
        forget("s")

        finishInBrowser(REDIRECT) // the same redirect again, on the other path

        assertEquals(emptyList(), pending())
    }

    @Test
    fun `an interrupted sign-in outlives the tabs that are tracked`() {
        // Its Auth Tab can't report any more, but a browser that opened it as a
        // Custom Tab still sends its answer to the redirect activity.
        start(state = "a")
        restart()
        repeat(8) { start(state = "later$it") }
        plugin.cancel()

        finishInBrowser(redirectOf("a"))

        assertEquals(listOf(redirectOf("a")), pending())
    }

    @Test
    fun `an open Auth Tab outlives a second kill and a configuration change`() {
        start()
        val code = launchedCode()
        host = restore(ComponentActivity::class.java, killProcess())
        attach(plugin, host.get())
        idle()
        host = restore(ComponentActivity::class.java, killProcess())
        attach(plugin, host.get())
        idle()
        plugin.onDetachedFromActivityForConfigChanges()
        host.recreate()
        val binding = mock(ActivityPluginBinding::class.java)
        `when`(binding.activity).thenReturn(host.get())
        plugin.onReattachedToActivityForConfigChanges(binding)

        deliver(host.get(), code, Activity.RESULT_OK, REDIRECT)
        idle()

        assertEquals(listOf(REDIRECT), pending())
    }

    @Test
    fun `an adopted Auth Tab does not end a sign-in of the new process`() {
        start()
        val code = launchedCode()
        host = restore(ComponentActivity::class.java, killProcess())
        attach(plugin, host.get())
        idle()
        val results = start()

        deliver(host.get(), code, Activity.RESULT_CANCELED)
        idle()

        assertTrue(results.isEmpty(), "the old tab's result is not the new flow's")
    }

    @Test
    fun `an Auth Tab whose sign-in the app cancelled is not resumed`() {
        start()
        val code = launchedCode()
        plugin.cancel()
        val next = restore(ComponentActivity::class.java, killProcess())
        deliver(next.get(), code, Activity.RESULT_OK, REDIRECT)

        attach(plugin, next.get())
        idle()

        assertEquals(emptyList(), pending())
        assertNoTrace(next)
    }

    @Test
    fun `an Auth Tab whose sign-in timed out is not resumed`() {
        start(mapOf("flowTimeoutSeconds" to 5))
        val code = launchedCode()
        idle(6_000)
        val next = restore(ComponentActivity::class.java, killProcess())
        deliver(next.get(), code, Activity.RESULT_OK, REDIRECT)

        attach(plugin, next.get())
        idle()

        assertEquals(emptyList(), pending())
        assertNoTrace(next)
    }

    @Test
    fun `an Auth Tab outlives the engine that opened it`() {
        // The host is destroyed to free memory, and its engine with it, while
        // the process lives on. Dart, and the call it waited in, are gone.
        start()
        val code = launchedCode()
        val state = Bundle()
        host.pause().stop().saveInstanceState(state)
        plugin.detachFromEngine(messenger)
        plugin = OidcPlugin()
        val next = restore(ComponentActivity::class.java, state)
        plugin.attachToEngine(messenger)
        attach(plugin, next.get())
        idle()

        deliver(next.get(), code, Activity.RESULT_OK, REDIRECT)
        idle()

        assertEquals(listOf(REDIRECT), pending())
    }

    @Test
    fun `the open tab of another engine on the same host is left alone`() {
        val results = start()
        val code = launchedCode()

        val other = OidcPlugin()
        other.attachToEngine(FakeMessenger())
        attach(other, host.get())
        idle()
        deliver(host.get(), code, Activity.RESULT_OK, REDIRECT)
        idle()

        assertEquals(REDIRECT, results.single().getOrNull(), "its own flow still gets the result")
        assertEquals(emptyList(), pending())
    }

    @Test
    fun `an open tab is taken over by the engine that stays on the host`() {
        // Whether the engine that had the tab goes before the other one comes or
        // after, and whether it opened the tab itself or took it over too.
        for (takenOver in listOf(false, true)) {
            for (goesFirst in listOf(true, false)) {
                val name = "takenOver=$takenOver goesFirst=$goesFirst"
                start()
                val code = launchedCode()
                if (takenOver) restart()
                val other = OidcPlugin()
                val stay = {
                    other.attachToEngine(FakeMessenger())
                    attach(other, host.get())
                    idle()
                }
                val go = {
                    plugin.onDetachedFromActivity()
                    plugin.detachFromEngine(messenger)
                    idle()
                }
                if (goesFirst) go() else stay()
                if (goesFirst) stay() else go()

                deliver(host.get(), code, Activity.RESULT_OK, REDIRECT)
                idle()

                assertEquals(listOf(REDIRECT), pending(of = other), name)
                assertNoTrace(host)
                forget("s", on = other)
                plugin = other
            }
        }
    }

    @Test
    fun `only what identifies an open sign-in is stored, and only while it is open`() {
        start()
        val code = launchedCode()
        val content = file().readText()
        assertContains(content, "com.bdayadev.oidc.authtab")
        assertFalse(content.contains("op.example.com"), "not the request")

        deliver(host.get(), code, Activity.RESULT_OK, REDIRECT)

        assertFalse(file().exists())
    }

    @Test
    fun `an Auth Tab that did not open is not listed`() {
        val failing = Robolectric.buildActivity(FailingAuthTabActivity::class.java).setup().get()
        attach(plugin, failing)
        failing.failNextLaunch = true
        val results = start()
        assertEquals(1, results.size)
        assertFalse(file().exists())
    }

    // endregion

    // region Custom Tab

    private fun redirectActivity(uri: String?): ActivityController<OidcRedirectActivity> =
        Robolectric.buildActivity(
            OidcRedirectActivity::class.java,
            Intent(Intent.ACTION_VIEW, uri?.let(Uri::parse)),
        )

    /** The user finishes the sign-in in the browser and is sent back to the app. */
    private fun finishInBrowser(uri: String) {
        val receiver = redirectActivity(uri).create()
        idle()
        assertTrue(receiver.get().isFinishing)
    }

    /** Kills the process and restores the host in a new one. */
    private fun restart() {
        host = restore(ComponentActivity::class.java, killProcess())
        plugin.attachToEngine(messenger)
        attach(plugin, host.get())
        idle()
    }

    @Test
    fun `a Custom Tab sign-in that was open when the process died is resumed`() {
        start(customTab)
        killProcess()

        finishInBrowser(REDIRECT)

        attach(plugin, host.get())
        assertEquals(listOf(REDIRECT), pending())
    }

    @Test
    fun `a Custom Tab sign-in the app cancelled is not resumed`() {
        start(customTab)
        plugin.cancel()
        killProcess()

        finishInBrowser(REDIRECT)

        attach(plugin, host.get())
        assertEquals(emptyList(), pending())
        assertFalse(file().exists(), "no authorization code is left on the disk")
    }

    @Test
    fun `a Custom Tab sign-in that timed out is not resumed`() {
        start(customTab + ("flowTimeoutSeconds" to 5))
        idle(6_000)
        killProcess()

        finishInBrowser(REDIRECT)

        attach(plugin, host.get())
        assertEquals(emptyList(), pending())
    }

    @Test
    fun `a Custom Tab sign-in whose tab the user closed is not resumed`() {
        val results = start(customTab)
        host.pause().stop().restart().start().resume()
        idle(2_000)
        assertEquals(1, results.size)
        killProcess()

        finishInBrowser(REDIRECT)

        attach(plugin, host.get())
        assertEquals(emptyList(), pending())
    }

    @Test
    fun `the timeout of a sign-in counts on after the process died`() {
        start(customTab + ("flowTimeoutSeconds" to 60))
        killProcess()
        age(61_000)

        finishInBrowser(REDIRECT)

        attach(plugin, host.get())
        assertEquals(emptyList(), pending())
    }

    @Test
    fun `a link is refused when no sign-in was open`() {
        killProcess()

        finishInBrowser(REDIRECT)

        attach(plugin, host.get())
        assertEquals(emptyList(), pending())
        assertFalse(file().exists())
    }

    @Test
    fun `a sign-in is resumed once`() {
        start(customTab)
        restart()
        finishInBrowser(REDIRECT)
        assertEquals(listOf(REDIRECT), pending())
        forget("s")

        finishInBrowser(REDIRECT) // the user reloads the browser's last page

        assertEquals(emptyList(), pending())
    }

    @Test
    fun `a sign-in that Dart forgot is not resumed when its redirect comes later`() {
        for (inAuthTab in listOf(true, false)) {
            start(if (inAuthTab) emptyMap() else customTab, state = "a")
            val code = if (inAuthTab) launchedCode() else null
            restart()

            assertEquals(emptyList<String>(), forget("a", "unknown").getOrThrow())
            if (code == null) {
                finishInBrowser(redirectOf("a"))
            } else {
                deliver(host.get(), code, Activity.RESULT_OK, redirectOf("a"))
                idle()
            }

            assertEquals(emptyList(), pending())
            assertNoTrace(host)
            assertFalse(file().exists(), "no authorization code is left on the disk")
        }
    }

    @Test
    fun `forgetting a sign-in leaves the others`() {
        start(customTab, state = "a")
        restart()
        start(customTab, state = "b")
        restart()

        forget("a")
        finishInBrowser(redirectOf("a"))
        finishInBrowser(redirectOf("b"))

        assertEquals(listOf(redirectOf("b")), pending())
    }

    @Test
    fun `the call of a forgotten sign-in still gets its redirect`() {
        val results = start(customTab)
        messenger.listen()

        forget("s")
        finishInBrowser(REDIRECT)

        assertEquals(REDIRECT, results.single().getOrNull())
        assertEquals(emptyList(), pending())
        assertTrue(messenger.events.none { "redirectIgnored" in it.toString() })
    }

    @Test
    fun `both of two sign-ins that were open when their process died are resumed`() {
        start(customTab, state = "a")
        restart()
        start(customTab, state = "b")
        killProcess()

        finishInBrowser(redirectOf("a"))
        finishInBrowser(redirectOf("b"))

        attach(plugin, host.get())
        assertEquals(listOf(redirectOf("a"), redirectOf("b")), pending())
    }

    @Test
    fun `an older open sign-in does not bring back a newer one that was cancelled`() {
        // Both have the same redirect_uri, like all sign-ins of most apps.
        start(customTab, state = "a")
        restart()
        start(customTab, state = "b")
        plugin.cancel()
        killProcess()

        finishInBrowser(redirectOf("b"))
        attach(plugin, host.get())
        assertEquals(emptyList(), pending())

        finishInBrowser(redirectOf("a"))
        assertEquals(listOf(redirectOf("a")), pending())
    }

    @Test
    fun `an engine that goes away does not bring back an ended sign-in of another engine`() {
        start(customTab, state = "a")
        val other = OidcPlugin()
        other.attachToEngine(FakeMessenger())
        attach(other, host.get())
        start(customTab, state = "b", on = other)
        other.cancel()

        plugin.detachFromEngine(messenger)
        finishInBrowser(redirectOf("b"))
        assertEquals(emptyList(), pending(other))

        finishInBrowser(redirectOf("a"))
        assertEquals(listOf(redirectOf("a")), pending(other))
    }

    @Test
    fun `the redirect of a sign-in that another engine waits for is not kept`() {
        // Its call is still pending, so it was not interrupted.
        start(customTab, state = "a")
        val other = OidcPlugin()
        other.attachToEngine(FakeMessenger())
        attach(other, host.get())
        start(customTab, state = "b", on = other)
        other.cancel()

        finishInBrowser(redirectOf("a"))

        assertEquals(emptyList(), pending())
    }

    @Test
    fun `a browser that opened the Auth Tab as a Custom Tab can answer too`() {
        start()
        val state = killProcess()

        finishInBrowser(REDIRECT)

        val next = restore(ComponentActivity::class.java, state)
        attach(plugin, next.get())
        idle()
        assertEquals(listOf(REDIRECT), pending())
        assertNoTrace(next)
    }

    @Test
    fun `a signed response is matched by the state inside it`() {
        // JARM: the redirect has one parameter, a JWT with the whole answer.
        fun jarm(state: String): String {
            val claims = """{"iss":"https://op.example.com","code":"secret","state":"$state"}"""
            val payload = Base64.encodeToString(claims.toByteArray(), Base64.URL_SAFE or Base64.NO_PADDING or Base64.NO_WRAP)
            return "com.example.app://callback?response=e30.$payload.c2ln"
        }
        start(customTab)
        killProcess()

        finishInBrowser(jarm("other"))
        attach(plugin, host.get())
        assertEquals(emptyList(), pending())

        finishInBrowser(jarm("s"))
        assertEquals(listOf(jarm("s")), pending())
    }

    @Test
    fun `an encrypted response is not kept`() {
        // Its state can't be read, so Dart can't tell which sign-in it answers.
        start(customTab)
        killProcess()

        finishInBrowser("com.example.app://callback?response=e30.a2V5.aXY.Y2lwaGVy.dGFn")

        attach(plugin, host.get())
        assertEquals(emptyList(), pending())
    }

    @Test
    fun `an answer in the fragment or without an authority is recognised`() {
        for (uri in listOf(
            "com.example.app://callback#code=secret&state=s",
            "com.example.app:/callback?code=secret&state=s",
            "com.example.app:callback?code=secret&state=s",
        )) {
            plugin = OidcPlugin().also { attach(it, host.get()) }
            plugin.authorize(
                "https://op.example.com/authorize?client_id=c&state=s",
                uri.substringBefore('?').substringBefore('#'),
                "com.example.app",
                customTab + ("state" to "s"),
            ) {}
            idle()
            OidcPlugin.resetProcessState()
            plugin = OidcPlugin().also { attach(it, host.get()) }

            finishInBrowser(uri)

            assertEquals(listOf(uri), pending())
            forget("s")
        }
    }

    @Test
    fun `an interrupted sign-in gets its answer while a logout with the same address is open`() {
        val claims = """{"code":"secret","state":"a"}"""
        val payload = Base64.encodeToString(claims.toByteArray(), Base64.URL_SAFE or Base64.NO_PADDING or Base64.NO_WRAP)
        for (rest in listOf(
            "?code=secret&state=a",
            "#code=secret&state=a",
            "#access_token=secret&state=a",
            "#id_token=secret&state=a",
            "?error=access_denied&state=a",
            "?response=e30.$payload.c2ln",
        )) {
            val answer = "com.example.app://callback$rest"
            start(customTab, state = "a")
            restart()
            val logout = mutableListOf<Result<String?>>()
            plugin.endSession(
                "https://op.example.com/logout?state=out",
                "com.example.app://callback",
                "com.example.app",
                customTab + ("state" to "out"),
            ) { logout.add(it) }
            idle()

            finishInBrowser(answer)

            assertEquals(listOf(answer), pending())
            assertTrue(logout.isEmpty(), "the logout waits for its own answer")
            finishInBrowser("com.example.app://callback?state=out")
            assertEquals("com.example.app://callback?state=out", logout.single().getOrNull())
            forget("a")
        }
    }

    @Test
    fun `a logout is not listed and its redirect is not kept`() {
        plugin.endSession(
            "https://op.example.com/logout?state=s",
            "com.example.app://callback",
            "com.example.app",
            customTab,
        ) {}
        assertFalse(file().exists())
        killProcess()

        finishInBrowser(REDIRECT)

        attach(plugin, host.get())
        assertEquals(emptyList(), pending())
    }

    private fun browserOpened() = shadowOf(host.get()).nextStartedActivity != null

    @Test
    fun `the browser opens only once the sign-in is on the disk`() {
        // From then on Android can kill the process at any moment.
        for (path in listOf(customTab, emptyMap())) {
            val io = HeldExecutor()
            OidcPlugin.io = io

            start(path)
            assertFalse(browserOpened(), "a kill right after this would lose the sign-in")
            assertFalse(file().exists(), "written by the main thread")
            io.runAll()
            assertEquals(1, stored().getJSONObject("openSignIns").length())
            idle()

            assertTrue(browserOpened())
            plugin.cancel()
            io.runAll()
            assertFalse(file().exists())
            while (browserOpened()) Unit // the dismiss relaunch
        }
    }

    @Test
    fun `a disk that does not answer holds the browser back for half a second only`() {
        val io = HeldExecutor()
        OidcPlugin.io = io
        start(customTab)
        idle(499)
        assertFalse(browserOpened())

        idle(1)
        assertTrue(browserOpened())

        io.runAll()
        idle()
        assertFalse(browserOpened(), "one browser per sign-in")
    }

    @Test
    fun `a sign-in cancelled before its browser opened opens none and leaves nothing`() {
        val io = HeldExecutor()
        OidcPlugin.io = io
        val results = start(customTab)
        plugin.cancel()
        assertEquals(1, results.size)
        while (browserOpened()) Unit // the dismiss relaunch

        io.runAll()
        idle(1_000)

        assertFalse(browserOpened())
        assertFalse(file().exists())
    }

    @Test
    fun `a redirect that starts the process is stored before its activity finishes`() {
        start(customTab)
        killProcess()
        val io = HeldExecutor()
        OidcPlugin.io = io

        val receiver = redirectActivity(REDIRECT).create()
        idle()
        assertFalse(receiver.get().isFinishing, "the process may be killed before the redirect is stored")
        io.runAll()
        assertEquals(1, stored().getJSONObject("redirects").length())
        idle()

        assertTrue(receiver.get().isFinishing)
        OidcPlugin.io = Executor(Runnable::run)
        plugin.attachToEngine(messenger)
        attach(plugin, host.get())
        assertEquals(listOf(REDIRECT), pending())
    }

    @Test
    fun `a late redirect of a sign-in this process ended is not kept`() {
        start(customTab)
        plugin.cancel()

        val receiver = redirectActivity(REDIRECT).create()
        idle()

        assertTrue(receiver.get().isFinishing)
        assertEquals(emptyList(), pending())
    }

    @Test
    fun `a redirect whose engine is gone is kept`() {
        start(customTab)
        plugin.detachFromEngine(messenger)

        redirectActivity(REDIRECT).create()
        idle()

        plugin = OidcPlugin()
        plugin.attachToEngine(messenger)
        attach(plugin, host.get())
        assertEquals(listOf(REDIRECT), pending())
    }

    @Test
    fun `a redirect that its flow takes is not kept`() {
        val results = start(customTab)

        val receiver = redirectActivity(REDIRECT).create()
        idle()

        assertTrue(receiver.get().isFinishing)
        assertEquals(REDIRECT, results.single().getOrNull())
        assertEquals(emptyList(), pending())
    }

    @Test
    fun `a start without a link only finishes`() {
        killProcess()
        val receiver = redirectActivity(null).create()
        assertTrue(receiver.get().isFinishing)
        assertFalse(file().exists())
    }

    // endregion

    // region What Dart sees

    @Test
    fun `Dart hears about a redirect that arrives while it is running`() {
        start()
        val code = launchedCode()
        val next = restore(ComponentActivity::class.java, killProcess())
        plugin.attachToEngine(messenger)
        attach(plugin, next.get())
        messenger.listen()
        assertEquals(emptyList(), pending())

        deliver(next.get(), code, Activity.RESULT_OK, REDIRECT)
        idle()

        assertEquals(listOf<Any?>(mapOf("type" to "pendingRedirect")), messenger.events)
        assertEquals(listOf(REDIRECT), pending())
    }

    @Test
    fun `Dart hears about a redirect that arrives through the redirect activity`() {
        start(customTab)
        killProcess()
        plugin.attachToEngine(messenger)
        messenger.listen()

        redirectActivity(REDIRECT).create()
        idle()

        assertEquals(listOf<Any?>(mapOf("type" to "pendingRedirect")), messenger.events)
    }

    @Test
    fun `a list right after the attach has the parked redirect however slow the disk is`() {
        start()
        val code = launchedCode()
        val next = restore(ComponentActivity::class.java, killProcess())
        deliver(next.get(), code, Activity.RESULT_OK, REDIRECT)
        val io = HeldExecutor()
        OidcPlugin.io = io

        attach(plugin, next.get())
        var redirects: Map<String, String>? = null
        plugin.listPendingRedirects { redirects = it.getOrThrow() }
        while (io.runAll()) idle()

        assertEquals(mapOf("s" to REDIRECT), redirects)
    }

    @Test
    fun `a plugin that was never attached still answers Dart`() {
        val detached = OidcPlugin()

        assertEquals(emptyList(), pending(of = detached))
        assertEquals(emptyList<String>(), forget("s", on = detached).getOrThrow())
    }

    @Test
    fun `a forgotten redirect is deleted, the others stay`() {
        start(customTab, state = "a")
        restart()
        start(customTab, state = "b")
        killProcess()
        finishInBrowser(redirectOf("a"))
        finishInBrowser(redirectOf("b"))
        attach(plugin, host.get())

        assertEquals(listOf("a"), forget("a", "unknown").getOrThrow())
        assertEquals(listOf(redirectOf("b")), pending())
        assertEquals(listOf("b"), forget("a", "b").getOrThrow())
        assertFalse(file().exists(), "no authorization code is left on the disk")
    }

    @Test
    fun `only one of two engines gets a redirect that both have listed`() {
        start(customTab)
        restart()
        val other = OidcPlugin()
        other.attachToEngine(FakeMessenger())
        attach(other, host.get())
        finishInBrowser(REDIRECT)
        assertEquals(listOf(REDIRECT), pending())
        assertEquals(listOf(REDIRECT), pending(of = other))

        // Both ask before either of them has its answer.
        val answers = mutableListOf<List<String>>()
        for (engine in listOf(plugin, other)) {
            engine.forgetSignIns(listOf("s")) { answers.add(it.getOrThrow()) }
        }
        idle()

        assertEquals(listOf(emptyList<String>(), listOf("s")), answers.sortedBy { it.size })
        assertEquals(emptyList<String>(), pending())
        assertEquals(emptyList<String>(), pending(of = other))
    }

    // endregion

    // region Limits

    private fun store() = InterruptedSignInStore(ApplicationProvider.getApplicationContext())

    /** Keeps [redirect] as the answer of a sign-in that sent [state] and is open. */
    private fun keep(redirect: String = REDIRECT, state: String = "s"): Boolean {
        store().open("key", "com.example.app://callback", state, timeoutMs = null)
        return store().answer("key", Uri.parse(redirect))
    }

    @Test
    fun `only the newest redirects are kept`() {
        for (n in 1..9) keep(redirectOf("s$n"), state = "s$n")
        assertEquals((2..9).map { "s$it" to redirectOf("s$it") }, store().redirects().toList())
    }

    @Test
    fun `only the newest open sign-ins are kept`() {
        for (n in 1..9) store().open("key$n", "com.example.app://callback", "s$n", timeoutMs = null)
        assertEquals((2..9).map { "key$it" }.toSet(), store().openSignIns())
    }

    @Test
    fun `a sign-in is open for a day at most, whatever its own timeout is`() {
        store().open("short", "com.example.app://callback", "a", timeoutMs = 60_000)
        store().open("long", "com.example.app://callback", "b", timeoutMs = Long.MAX_VALUE)
        age(59_000)
        assertEquals(setOf("short", "long"), store().openSignIns())
        age(1_000)
        assertEquals(setOf("long"), store().openSignIns())
        age(InterruptedSignInStore.MAX_AGE_MS - 60_000)
        assertEquals(emptySet(), store().openSignIns())
        assertFalse(file().exists())
    }

    /** Rewrites the file so that everything in it was stored [millis] ago. */
    private fun age(millis: Long) {
        val content = stored()
        for (section in content.keys()) {
            val entries = content.getJSONObject(section)
            for (key in entries.keys()) {
                val entry = entries.getJSONObject(key)
                entry.put("storedAt", entry.getLong("storedAt") - millis)
            }
        }
        file().writeText(content.toString())
    }

    @Test
    fun `a redirect expires after a day and is deleted from the disk`() {
        keep()
        age(InterruptedSignInStore.MAX_AGE_MS - 60_000)
        assertEquals(mapOf("s" to REDIRECT), store().redirects())

        age(120_000)

        assertEquals(emptyMap<String, String>(), store().redirects())
        assertFalse(file().exists())
    }

    @Test
    fun `a redirect stored in the future expires too`() {
        keep()
        age(-2 * InterruptedSignInStore.MAX_AGE_MS)
        assertEquals(emptyMap<String, String>(), store().redirects())
    }

    @Test
    fun `an Auth Tab that is open for more than a day is not resumed`() {
        start()
        val code = launchedCode()
        val state = killProcess()
        age(InterruptedSignInStore.MAX_AGE_MS + 1)
        val next = restore(ComponentActivity::class.java, state)
        deliver(next.get(), code, Activity.RESULT_OK, REDIRECT)

        attach(plugin, next.get())
        idle()

        assertEquals(emptyList(), pending())
        assertNoTrace(next)
    }

    @Test
    fun `a damaged file is replaced`() {
        keep()
        file().writeText("{\"redirects\":{\"$REDIRECT")
        assertEquals(emptyMap<String, String>(), store().redirects())
        keep()
        assertEquals(mapOf("s" to REDIRECT), store().redirects())
    }

    @Test
    fun `a file that can't be written is not an error`() {
        file().deleteRecursively()
        val directory = checkNotNull(file().parentFile)
        directory.deleteRecursively()
        directory.writeText("not a directory")
        try {
            keep()
            assertEquals(emptyMap<String, String>(), store().redirects())
        } finally {
            directory.delete()
        }
    }

    /**
     * Makes every write of [block] fail while the file can still be read:
     * AtomicFile writes the new version under this name first, and can't create
     * it where there is a directory.
     */
    private fun withoutWriting(block: () -> Unit) {
        val blocker = File("${file().path}.new")
        File(blocker, "full").mkdirs()
        try {
            block()
        } finally {
            blocker.deleteRecursively()
        }
    }

    @Test
    fun `a redirect that can't be stored is not announced and its sign-in stays open`() {
        start(customTab)
        restart()
        messenger.listen()
        val before = file().readText()

        withoutWriting {
            finishInBrowser(REDIRECT)
            assertEquals(before, file().readText())
        }

        assertEquals(emptyList<Any?>(), messenger.events)
        assertEquals(emptyList(), pending())

        finishInBrowser(REDIRECT) // the user reloads the browser's last page
        assertEquals(listOf(REDIRECT), pending())
    }

    @Test
    fun `Dart hears when a sign-in can't be forgotten`() {
        start(customTab, state = "a")
        restart()
        start(customTab, state = "b")
        withoutWriting { assertTrue(forget("a").isFailure) }
    }

    @Test
    fun `nothing about the redirect is logged`() {
        start()
        val code = launchedCode()
        val next = restore(ComponentActivity::class.java, killProcess())
        deliver(next.get(), code, Activity.RESULT_OK, REDIRECT)
        attach(plugin, next.get())
        idle()
        pending()
        keep("$REDIRECT&x=".padEnd(InterruptedSignInStore.MAX_REDIRECT_LENGTH + 1, 'x'))
        file().writeText("{\"redirects\":{\"$REDIRECT")
        store().redirects()

        val ours = ShadowLog.getLogsForTag("OidcPlugin").map { "${it.msg} ${it.throwable}" }
        assertEquals(2, ours.size, "the refused and the damaged one are reported")
        assertTrue(ours.none { it.contains("secret") || it.contains("com.example.app") })
    }

    // endregion
}

/** Holds the tasks back until the test runs them. */
private class HeldExecutor : Executor {
    private val tasks = ArrayDeque<Runnable>()

    override fun execute(task: Runnable) {
        tasks.add(task)
    }

    /** Runs all tasks, and those they add. Returns whether there were any. */
    fun runAll(): Boolean {
        val any = tasks.isNotEmpty()
        while (tasks.isNotEmpty()) tasks.removeFirst().run()
        return any
    }
}
