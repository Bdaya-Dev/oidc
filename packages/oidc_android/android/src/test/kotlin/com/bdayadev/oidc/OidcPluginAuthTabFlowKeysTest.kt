package com.bdayadev.oidc

import android.app.Activity
import android.net.Uri
import android.os.Looper
import android.util.Log
import androidx.activity.ComponentActivity
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.BinaryMessenger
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
import java.time.Duration
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotEquals
import kotlin.test.assertTrue

/**
 * Auth Tab results must reach the flow whose tab produced them (#531).
 *
 * An Activity Result carries no flow id: the only identity is the registry key
 * the launch was registered under. These tests drive the real
 * `ActivityResultRegistry` of a [ComponentActivity] host with the request code
 * each launch was given, so a result is delivered exactly the way Android
 * delivers it, in whatever order the tabs close.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33])
class OidcPluginAuthTabFlowKeysTest {
    @get:Rule
    val process = FreshProcess()

    private lateinit var plugin: OidcPlugin
    private lateinit var host: ActivityController<ComponentActivity>
    private lateinit var activity: ComponentActivity
    private val extraPlugins = mutableListOf<OidcPlugin>()

    @Before
    fun setUp() {
        plugin = OidcPlugin()
        host = Robolectric.buildActivity(ComponentActivity::class.java).setup()
        activity = host.get()
        attach(plugin, activity)
        idle() // the attach is long over when a sign-in starts
    }

    /** The plugin tracks its flow in a static; a pending one must not outlive its test. */
    @After
    fun tearDown() {
        plugin.cancel()
        extraPlugins.forEach { it.cancel() }
    }

    private fun attach(target: OidcPlugin, to: ComponentActivity) {
        val binding = mock(ActivityPluginBinding::class.java)
        `when`(binding.activity).thenReturn(to)
        target.onAttachedToActivity(binding)
    }

    private fun reattach(target: OidcPlugin, to: ComponentActivity) {
        val binding = mock(ActivityPluginBinding::class.java)
        `when`(binding.activity).thenReturn(to)
        target.onReattachedToActivityForConfigChanges(binding)
    }

    private fun start(
        on: OidcPlugin = plugin,
        options: Map<String, Any?> = emptyMap(),
    ): MutableList<Result<String?>> {
        val results = mutableListOf<Result<String?>>()
        on.signIn(
            "https://op.example.com/authorize?client_id=c&state=s",
            "com.example.app://callback",
            "com.example.app",
            options,
        ) { results.add(it) }
        return results
    }

    /** The request code of the Auth Tab the last [start] launched on [on]. */
    private fun launchedCode(on: ComponentActivity = activity): Int =
        shadowOf(on).nextStartedActivityForResult.requestCode

    private fun deliver(
        code: Int,
        resultCode: Int,
        uri: String? = null,
        on: ComponentActivity = activity,
    ): Boolean = on.activityResultRegistry.dispatchResult(
        code,
        resultCode,
        uri?.let { android.content.Intent().setData(Uri.parse(it)) },
    )

    private fun code(r: Result<String?>) = (r.exceptionOrNull() as? FlutterError)?.code

    private fun idle() = shadowOf(Looper.getMainLooper()).idle()

    @Test
    fun `concurrent Auth Tab flows get distinct request codes`() {
        start()
        val codeA = launchedCode()
        plugin.cancel() // the dismiss relaunch is blocked: tab A stays open
        start()
        val codeB = launchedCode()

        assertNotEquals(codeA, codeB, "each flow needs its own launcher key")
    }

    @Test
    fun `B finishing before A gets B its own result and drops A's late one`() {
        // `await cancelInteraction(); await login();` while Android blocks the
        // background relaunch, so tab A stays under tab B.
        val first = start()
        val codeA = launchedCode()
        plugin.cancel()
        assertEquals(1, first.size)
        val second = start()
        val codeB = launchedCode()

        deliver(codeB, Activity.RESULT_OK, "com.example.app://callback?code=b&state=s")
        assertEquals(1, second.size, "B must receive B's result")
        assertEquals("com.example.app://callback?code=b&state=s", second.single().getOrNull())

        deliver(codeA, Activity.RESULT_CANCELED)
        assertEquals(1, second.size, "A's late result must not reach B again")
        assertEquals(1, first.size, "A's call was answered once, by cancel")
    }

    @Test
    fun `A finishing before B leaves B open for its own result`() {
        val first = start()
        val codeA = launchedCode()
        plugin.cancel()
        val second = start()
        val codeB = launchedCode()

        deliver(codeA, Activity.RESULT_CANCELED)
        assertTrue(second.isEmpty(), "A's result must not end B")

        deliver(codeB, Activity.RESULT_OK, "com.example.app://callback?code=b&state=s")
        assertEquals("com.example.app://callback?code=b&state=s", second.single().getOrNull())
        assertEquals(1, first.size)
    }

    @Test
    fun `a settled flow frees its request code`() {
        start()
        val code = launchedCode()
        deliver(code, Activity.RESULT_OK, "com.example.app://callback?code=a&state=s")
        idle()

        assertFalse(
            deliver(code, Activity.RESULT_CANCELED),
            "the key of a flow whose result arrived must be unregistered",
        )
    }

    @Test
    fun `two plugin instances on one activity keep separate launchers`() {
        val other = OidcPlugin()
        extraPlugins.add(other)
        attach(other, activity)

        val mine = start()
        val codeMine = launchedCode()
        val theirs = start(other)
        launchedCode()

        deliver(codeMine, Activity.RESULT_OK, "com.example.app://callback?code=m&state=s")

        assertEquals(
            "com.example.app://callback?code=m&state=s",
            mine.singleOrNull()?.getOrNull(),
            "the result goes to the plugin whose tab produced it",
        )
        assertTrue(theirs.isEmpty())
    }

    @Test
    fun `a configuration change keeps the open flow's result deliverable`() {
        val results = start()
        val code = launchedCode()

        plugin.onDetachedFromActivityForConfigChanges()
        host.recreate()
        val recreated = host.get()
        reattach(plugin, recreated)

        deliver(code, Activity.RESULT_OK, "com.example.app://callback?code=a&state=s", recreated)
        assertEquals("com.example.app://callback?code=a&state=s", results.single().getOrNull())
    }

    @Test
    fun `a result that arrives while the plugin is detached is delivered on reattach`() {
        val results = start()
        val code = launchedCode()

        plugin.onDetachedFromActivityForConfigChanges()
        host.recreate()
        val recreated = host.get()
        deliver(code, Activity.RESULT_OK, "com.example.app://callback?code=a&state=s", recreated)
        assertTrue(results.isEmpty(), "nobody is registered yet; the registry parks it")

        reattach(plugin, recreated)

        assertEquals("com.example.app://callback?code=a&state=s", results.single().getOrNull())
    }

    @Test
    fun `a result parked by a dead process never reaches a new flow`() {
        // Process death: the activity is restored with the registry's saved
        // state, but the plugin instance, and its flows, are new.
        start()
        val oldCode = launchedCode()
        plugin.onDetachedFromActivityForConfigChanges()
        host.recreate()
        val restored = host.get()

        val fresh = OidcPlugin()
        extraPlugins.add(fresh)
        attach(fresh, restored)
        val results = start(fresh)
        val newCode = launchedCode(restored)

        ShadowLog.clear()
        deliver(oldCode, Activity.RESULT_CANCELED, on = restored) // the old tab reports
        assertTrue(results.isEmpty(), "the old flow's result must not end the new flow")

        deliver(newCode, Activity.RESULT_OK, "com.example.app://callback?code=n&state=s", restored)
        assertEquals("com.example.app://callback?code=n&state=s", results.single().getOrNull())
    }

    @Test
    fun `a result with no open flow is dropped and logged without its URI`() {
        val fresh = OidcPlugin()
        extraPlugins.add(fresh)
        attach(fresh, activity)
        val results = start(fresh)
        val code = launchedCode()
        fresh.cancel()
        ShadowLog.clear()

        deliver(code, Activity.RESULT_OK, "com.example.app://callback?code=secret&state=s")

        assertEquals(1, results.size)
        val logs = ShadowLog.getLogs().filter { it.tag == "OidcPlugin" }
        assertTrue(logs.any { it.type == Log.DEBUG }, "the drop is logged at debug level")
        assertTrue(logs.none { (it.msg ?: "").contains("secret") }, "the redirect is never logged")
    }

    @Test
    fun `an Auth Tab that fails to launch frees its key`() {
        val failing = Robolectric.buildActivity(FailingAuthTabActivity::class.java).setup().get()
        val other = OidcPlugin()
        extraPlugins.add(other)
        attach(other, failing)
        failing.failNextLaunch = true

        val results = start(other)

        assertEquals("START_FAILED", code(results.single()))
        // The registry saves every registered key with the Activity; the
        // failed launch's key must not be among them.
        val saved = android.os.Bundle()
        failing.activityResultRegistry.onSaveInstanceState(saved)
        val keys = saved.getStringArrayList("KEY_COMPONENT_ACTIVITY_REGISTERED_KEYS").orEmpty()
        assertTrue(
            keys.none { it.startsWith("com.bdayadev.oidc.authtab") },
            "a launch that threw must unregister its key, but the registry holds $keys",
        )
        // The next launch must not collide with the failed one.
        val next = start(other)
        val nextCode = shadowOf(failing).nextStartedActivityForResult.requestCode
        deliver(nextCode, Activity.RESULT_OK, "com.example.app://callback?code=n&state=s", failing)
        assertEquals("com.example.app://callback?code=n&state=s", next.single().getOrNull())
    }

    @Test
    fun `two results parked while the plugin is detached both settle on reattach`() {
        // Tab A was cancelled but never closed, tab B is the live sign-in, and
        // both report while no plugin is registered. Reattaching drains the two
        // from inside one pass over the open tabs.
        val first = start()
        val codeA = launchedCode()
        plugin.cancel()
        val second = start()
        val codeB = launchedCode()
        plugin.onDetachedFromActivityForConfigChanges()
        host.recreate()
        val recreated = host.get()
        deliver(codeA, Activity.RESULT_OK, "com.example.app://callback?code=a&state=s", recreated)
        deliver(codeB, Activity.RESULT_OK, "com.example.app://callback?code=b&state=s", recreated)

        reattach(plugin, recreated)

        assertEquals("com.example.app://callback?code=b&state=s", second.single().getOrNull())
        assertEquals("USER_CANCELLED", code(first.single()), "A's result is stale and dropped")
    }

    // What the registry saves with the Activity must not outlive the sign-in it
    // belongs to: a parked result holds the redirect, which carries the
    // authorization code, and a key it never forgets is saved forever.

    /** Everything [of] would save if Android stopped it now. */
    private fun savedState(of: ActivityController<ComponentActivity>): String {
        val saved = android.os.Bundle()
        of.saveInstanceState(saved)
        return flatten(saved)
    }

    private fun assertNoTrace(state: String) {
        assertFalse(state.contains("secret"), "the saved state holds the authorization code")
        assertFalse(state.contains("com.example.app://"), "the saved state holds the redirect")
        assertFalse(
            state.contains("com.bdayadev.oidc.authtab"),
            "a key the plugin registered survives in the saved state",
        )
    }

    @Test
    fun `a result drained on reattach leaves nothing in the saved state`() {
        val results = start()
        val code = launchedCode()
        plugin.onDetachedFromActivityForConfigChanges()
        host.recreate()
        deliver(code, Activity.RESULT_OK, "com.example.app://callback?code=secret&state=s", host.get())
        assertTrue(
            savedState(host).contains("code=secret"),
            "precondition: the registry parks the redirect and would save it",
        )

        reattach(plugin, host.get())
        idle()

        assertEquals(1, results.size)
        assertNoTrace(savedState(host))
    }

    @Test
    fun `a tab evicted from the tracked ones leaves nothing in the saved state`() {
        val codes = List(9) { start().let { launchedCode() } } // one more than is tracked
        deliver(codes[0], Activity.RESULT_OK, "com.example.app://callback?code=secret&state=s")
        for (code in codes.drop(1)) deliver(code, Activity.RESULT_CANCELED)
        idle()

        assertNoTrace(savedState(host))
    }

    @Test
    fun `a result parked by a dead process leaves nothing in the saved state`() {
        val engine = mock(BinaryMessenger::class.java)
        plugin.attachToEngine(engine)
        start()
        val code = launchedCode()
        plugin.detachFromEngine(engine)
        host.recreate()
        deliver(code, Activity.RESULT_OK, "com.example.app://callback?code=secret&state=s", host.get())
        assertTrue(savedState(host).contains("code=secret"), "precondition: the redirect is parked")

        val fresh = OidcPlugin()
        extraPlugins.add(fresh)
        attach(fresh, host.get())
        idle()

        assertNoTrace(savedState(host))
    }

    @Test
    fun `detaching the engine leaves no callback of the plugin queued on the main thread`() {
        val engine = mock(BinaryMessenger::class.java)
        plugin.attachToEngine(engine)
        start(options = mapOf("flowTimeoutSeconds" to 30))
        idle()

        plugin.detachFromEngine(engine)
        idle()

        assertEquals(
            Duration.ZERO,
            shadowOf(Looper.getMainLooper()).nextScheduledTaskTime,
            "a timer armed by the flow must not outlive the engine",
        )
    }
}
