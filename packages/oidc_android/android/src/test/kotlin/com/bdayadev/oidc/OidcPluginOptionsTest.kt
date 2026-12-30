package com.bdayadev.oidc

import android.app.Activity
import android.net.Uri
import android.os.Looper
import androidx.activity.ComponentActivity
import androidx.browser.customtabs.CustomTabsIntent
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.EventChannel
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.mockito.Mockito.mock
import org.mockito.Mockito.`when`
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertTrue

/**
 * Asserts that `OidcNativeOptionsAndroid` reaches the launched Intent ON THE
 * CUSTOM TABS PATH.
 *
 * Scope matters here and used to be unstated. Every test below pins a
 * non-ComponentActivity host, so none of them can observe the Auth Tab path --
 * which is the DEFAULT on a ComponentActivity host such as
 * FlutterFragmentActivity. A reviewer found that `launchAuthTab` was dropping
 * seven options in silence and no test in this file could have caught it,
 * because the file was built to exercise only the path being fixed.
 * `authTabTakesADifferentPath` below is the counterweight.
 *
 * `platform_options_serialization_test.dart` already pins each option's JSON
 * shape and round-trip, and every one of them passed while the native side read
 * only two keys out of the map. A shape assertion cannot distinguish an option
 * that works from one that is discarded on arrival, so these assert the EFFECT:
 * the extras actually present on the Intent handed to the browser.
 *
 * `native_option_wiring_test.dart` (Dart) is the companion guard — it fails when
 * an option is declared and never referenced natively at all. This file proves
 * the reference is correct.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33])
class OidcPluginOptionsTest {
    @get:Rule
    val process = FreshProcess()

    private lateinit var plugin: OidcPlugin
    private lateinit var activity: Activity

    /** A non-ComponentActivity host, so every flow takes the Custom Tabs path. */
    @Before
    fun setUp() {
        plugin = OidcPlugin()
        activity = Robolectric.buildActivity(Activity::class.java).setup().get()
        val binding = mock(ActivityPluginBinding::class.java)
        `when`(binding.activity).thenReturn(activity)
        plugin.onAttachedToActivity(binding)
    }

    /** Starts a flow with [options] and returns the Intent handed to the browser. */
    private fun launchWith(options: Map<String, Any?>): android.content.Intent {
        plugin.signIn(
            "https://op.example.com/authorize",
            "com.example.app://callback",
            "com.example.app",
            options,
        ) { }
        val intent = shadowOf(activity).nextStartedActivity
        assertNotNull(intent, "a browser Intent must have been launched")
        return intent
    }

    @Test
    fun `showTitle reaches the intent`() {
        assertEquals(
            CustomTabsIntent.NO_TITLE,
            launchWith(mapOf("showTitle" to false))
                .getIntExtra(CustomTabsIntent.EXTRA_TITLE_VISIBILITY_STATE, -1),
        )
        assertEquals(
            CustomTabsIntent.SHOW_PAGE_TITLE,
            launchWith(mapOf("showTitle" to true))
                .getIntExtra(CustomTabsIntent.EXTRA_TITLE_VISIBILITY_STATE, -1),
        )
    }

    @Test
    fun `urlBarHidingEnabled reaches the intent`() {
        assertTrue(
            launchWith(mapOf("urlBarHidingEnabled" to true))
                .getBooleanExtra(CustomTabsIntent.EXTRA_ENABLE_URLBAR_HIDING, false),
        )
    }

    @Test
    fun `shareState maps onto the intent, and browserDefault leaves it alone`() {
        assertEquals(
            CustomTabsIntent.SHARE_STATE_ON,
            launchWith(mapOf("shareState" to "on"))
                .getIntExtra(CustomTabsIntent.EXTRA_SHARE_STATE, -1),
        )
        assertEquals(
            CustomTabsIntent.SHARE_STATE_OFF,
            launchWith(mapOf("shareState" to "off"))
                .getIntExtra(CustomTabsIntent.EXTRA_SHARE_STATE, -1),
        )
        // browserDefault must not pin a value; the browser decides.
        assertEquals(
            CustomTabsIntent.SHARE_STATE_DEFAULT,
            launchWith(mapOf("shareState" to "browserDefault"))
                .getIntExtra(CustomTabsIntent.EXTRA_SHARE_STATE, -1),
        )
    }

    @Test
    fun `closeButtonPosition reaches the intent`() {
        assertEquals(
            CustomTabsIntent.CLOSE_BUTTON_POSITION_END,
            launchWith(mapOf("closeButtonPosition" to "end"))
                .getIntExtra(CustomTabsIntent.EXTRA_CLOSE_BUTTON_POSITION, -1),
        )
        assertEquals(
            CustomTabsIntent.CLOSE_BUTTON_POSITION_START,
            launchWith(mapOf("closeButtonPosition" to "start"))
                .getIntExtra(CustomTabsIntent.EXTRA_CLOSE_BUTTON_POSITION, -1),
        )
    }

    @Test
    fun `colorSchemes reaches the intent, nested params included`() {
        val intent = launchWith(
            mapOf(
                "colorSchemes" to mapOf(
                    "colorScheme" to "dark",
                    "defaultParams" to mapOf("toolbarColor" to 0xFF112233.toInt()),
                ),
            ),
        )
        assertEquals(
            CustomTabsIntent.COLOR_SCHEME_DARK,
            intent.getIntExtra(CustomTabsIntent.EXTRA_COLOR_SCHEME, -1),
        )
        // The default params are folded into the top-level toolbar-color extra.
        assertEquals(
            0xFF112233.toInt(),
            intent.getIntExtra("android.support.customtabs.extra.TOOLBAR_COLOR", 0),
        )
    }

    @Test
    fun `partialCustomTabs reaches the intent`() {
        val intent = launchWith(
            mapOf(
                "partialCustomTabs" to mapOf(
                    "initialHeightPx" to 500,
                    "resizeBehavior" to "fixed",
                    "toolbarCornerRadiusDp" to 8,
                ),
            ),
        )
        assertEquals(
            500,
            intent.getIntExtra(CustomTabsIntent.EXTRA_INITIAL_ACTIVITY_HEIGHT_PX, -1),
        )
        assertEquals(
            CustomTabsIntent.ACTIVITY_HEIGHT_FIXED,
            intent.getIntExtra(CustomTabsIntent.EXTRA_ACTIVITY_HEIGHT_RESIZE_BEHAVIOR, -1),
        )
        assertEquals(
            8,
            intent.getIntExtra(CustomTabsIntent.EXTRA_TOOLBAR_CORNER_RADIUS_DP, -1),
        )
    }

    @Test
    fun `a non-positive partial height is dropped rather than crashing the flow`() {
        // setInitialActivityHeightPx throws on <= 0; a caller's bad value must
        // not take the whole login down.
        val intent = launchWith(
            mapOf("partialCustomTabs" to mapOf("initialHeightPx" to 0)),
        )
        assertEquals(
            -1,
            intent.getIntExtra(CustomTabsIntent.EXTRA_INITIAL_ACTIVITY_HEIGHT_PX, -1),
        )
    }

    @Test
    fun `rawIntentExtras are forwarded verbatim`() {
        val intent = launchWith(
            mapOf(
                "rawIntentExtras" to mapOf(
                    "com.example.STRING" to "hello",
                    "com.example.BOOL" to true,
                    "com.example.INT" to 7,
                ),
            ),
        )
        assertEquals("hello", intent.getStringExtra("com.example.STRING"))
        assertTrue(intent.getBooleanExtra("com.example.BOOL", false))
        assertEquals(7, intent.getIntExtra("com.example.INT", -1))
    }

    @Test
    fun `a Map-valued raw extra is forwarded, not dropped`() {
        // The doc comment on applyRawIntentExtras claims "primitives / List /
        // Map", but the `when` had no Map branch, so Maps fell through to
        // `else` and were emitted as rawIntentExtraSkipped. The test above
        // covered String/Bool/Int only, so it stayed green while a documented
        // type was discarded on arrival -- the same defect this whole file
        // exists to catch, reintroduced in the fix for it.
        val intent = launchWith(
            mapOf("rawIntentExtras" to mapOf("com.example.MAP" to mapOf("a" to 1))),
        )
        @Suppress("UNCHECKED_CAST")
        val received = intent.getSerializableExtra("com.example.MAP") as? Map<String, Any?>
        assertNotNull(received, "a Map extra must reach the Intent")
        assertEquals(1, received["a"])
    }

    /** Attaches a sink that records every event map the plugin emits. */
    private fun captureEvents(): MutableList<Map<String, Any?>> {
        val events = mutableListOf<Map<String, Any?>>()
        val sink = PigeonEventSink<Map<String, Any?>>(
            object : EventChannel.EventSink {
                @Suppress("UNCHECKED_CAST")
                override fun success(event: Any?) {
                    events.add(event as Map<String, Any?>)
                }

                override fun error(code: String?, message: String?, details: Any?) {}

                override fun endOfStream() {}
            },
        )
        val field = OidcPlugin::class.java.getDeclaredField("eventSink")
        field.isAccessible = true
        field.set(plugin, sink)
        return events
    }

    @Test
    fun `a raw extra of an unsupported type is reported with its value type`() {
        val events = captureEvents()
        // Pigeon delivers a Uint8List as a ByteArray (a JVM byte[]), which has no Intent branch.
        launchWith(
            mapOf("rawIntentExtras" to mapOf("com.example.BYTES" to byteArrayOf(1, 2))),
        )
        shadowOf(Looper.getMainLooper()).idle()

        val skipped = events.single { it["type"] == "rawIntentExtraSkipped" }
        assertEquals("com.example.BYTES", skipped["key"])
        // Class.getSimpleName() of a JVM byte[] is "byte[]", not "ByteArray".
        assertEquals("byte[]", skipped["valueType"])
    }

    @Test
    fun `a payload key can never overwrite the event envelope`() {
        val events = captureEvents()
        val emit = OidcPlugin::class.java.getDeclaredMethod(
            "emit",
            String::class.java,
            Map::class.java,
        )
        emit.isAccessible = true
        emit.invoke(
            plugin,
            "someEvent",
            mapOf("type" to "Hijacked", "flowId" to "x", "timestampMs" to 1L, "k" to "v"),
        )
        shadowOf(Looper.getMainLooper()).idle()

        val event = events.single()
        assertEquals("someEvent", event["type"])
        assertEquals("v", event["k"])
        assertTrue(event["flowId"] != "x")
        assertTrue(event["timestampMs"] != 1L)
    }

    @Test
    fun `ephemeralBrowsing still reaches the intent`() {
        // Regression: this one already worked, and must survive the refactor
        // that introduced the option-application helpers.
        assertTrue(
            launchWith(mapOf("ephemeralBrowsing" to true))
                .getBooleanExtra(CustomTabsIntent.EXTRA_ENABLE_EPHEMERAL_BROWSING, false),
        )
    }

    @Test
    fun `authTabTakesADifferentPath - a ComponentActivity host bypasses Custom Tabs options`() {
        // The path difference is the point. On a ComponentActivity host the
        // plugin registers an Auth Tab launcher and prefers it, and
        // AuthTabIntent.Builder has no equivalent for title visibility, share
        // state, close-button position, colour schemes, partial heights or raw
        // extras -- so an app setting them there gets nothing, while the same
        // app on a plain FlutterActivity gets everything.
        //
        // Characterising it here so the asymmetry cannot change unnoticed: if
        // someone teaches launchAuthTab to apply an option, this test fails and
        // the docs on OidcNativeOptionsAndroid must be updated with it.
        val componentPlugin = OidcPlugin()
        val componentActivity =
            Robolectric.buildActivity(ComponentActivity::class.java).setup().get()
        val binding = mock(ActivityPluginBinding::class.java)
        `when`(binding.activity).thenReturn(componentActivity)
        componentPlugin.onAttachedToActivity(binding)

        componentPlugin.signIn(
            "https://op.example.com/authorize",
            "com.example.app://callback",
            "com.example.app",
            mapOf("showTitle" to false),
        ) { }

        val intent = shadowOf(componentActivity).nextStartedActivity
        // Either no Custom Tab was launched at all (Auth Tab went through the
        // result launcher), or if one was, it carries no title-visibility
        // extra. Both express the same fact: Custom Tabs options do not apply
        // on this path.
        val titleExtra = intent?.getIntExtra(
            CustomTabsIntent.EXTRA_TITLE_VISIBILITY_STATE,
            -1,
        ) ?: -1
        assertEquals(
            -1,
            titleExtra,
            "Custom Tabs options must not be expected to apply on the Auth Tab path",
        )
    }

    @Test
    fun `cancel dismisses an Auth Tab the same way`() {
        val componentPlugin = OidcPlugin()
        val componentActivity =
            Robolectric.buildActivity(ComponentActivity::class.java).setup().get()
        val binding = mock(ActivityPluginBinding::class.java)
        `when`(binding.activity).thenReturn(componentActivity)
        componentPlugin.onAttachedToActivity(binding)
        val results = mutableListOf<Result<String?>>()
        componentPlugin.signIn(
            "https://op.example.com/authorize",
            "com.example.app://callback",
            "com.example.app",
            emptyMap(),
        ) { results.add(it) }
        // Drain whatever the Auth Tab launch started.
        while (shadowOf(componentActivity).nextStartedActivity != null) { /* drain */ }

        componentPlugin.cancel()

        assertEquals(1, results.size)
        val started = shadowOf(componentActivity).nextStartedActivity
        assertNotNull(started, "the host must be re-launched to pop the Auth Tab")
        assertEquals(componentActivity.javaClass.name, started.component?.className)
        assertTrue(started.flags and android.content.Intent.FLAG_ACTIVITY_CLEAR_TOP != 0)
    }

    @Test
    fun `a dismissed Auth Tab's late cancel does not end the next flow`() {
        // `await cancelInteraction(); await login();` on a ComponentActivity
        // host. Cancel pops the first Auth Tab, which then reports
        // RESULT_CANCELED, possibly after the second flow started. That result
        // belongs to the first flow.
        val componentPlugin = OidcPlugin()
        val componentActivity =
            Robolectric.buildActivity(ComponentActivity::class.java).setup().get()
        val binding = mock(ActivityPluginBinding::class.java)
        `when`(binding.activity).thenReturn(componentActivity)
        componentPlugin.onAttachedToActivity(binding)
        fun start(results: MutableList<Result<String?>>) = componentPlugin.signIn(
            "https://op.example.com/authorize",
            "com.example.app://callback",
            "com.example.app",
            emptyMap(),
        ) { results.add(it) }

        val first = mutableListOf<Result<String?>>()
        start(first)
        val firstCode = shadowOf(componentActivity).nextStartedActivityForResult.requestCode
        componentPlugin.cancel()
        assertEquals(1, first.size)

        val second = mutableListOf<Result<String?>>()
        start(second)
        val secondCode = shadowOf(componentActivity).nextStartedActivityForResult.requestCode
        // The dismissed tab's result lands after the second flow started.
        componentActivity.activityResultRegistry.dispatchResult(
            firstCode,
            Activity.RESULT_CANCELED,
            null,
        )
        assertTrue(second.isEmpty(), "the first flow's late cancel must not end the second flow")

        // The second tab's own result still ends the second flow.
        componentActivity.activityResultRegistry.dispatchResult(
            secondCode,
            Activity.RESULT_CANCELED,
            null,
        )
        assertEquals(1, second.size)
    }

    @Test
    fun `an Auth Tab launch that throws fails the flow once and leaves later logins working`() {
        val failing = Robolectric.buildActivity(FailingAuthTabActivity::class.java).setup().get()
        val componentPlugin = OidcPlugin()
        val binding = mock(ActivityPluginBinding::class.java)
        `when`(binding.activity).thenReturn(failing)
        componentPlugin.onAttachedToActivity(binding)
        fun start(results: MutableList<Result<String?>>) = componentPlugin.signIn(
            "https://op.example.com/authorize",
            "com.example.app://callback",
            "com.example.app",
            emptyMap(),
        ) { results.add(it) }

        val first = mutableListOf<Result<String?>>()
        failing.failNextLaunch = true
        start(first)
        assertEquals(1, first.size, "the call must end exactly once")
        assertEquals("START_FAILED", (first.single().exceptionOrNull() as? FlutterError)?.code)

        // A launch that never opened a tab must not leave an id in front of
        // the next login's own result.
        val second = mutableListOf<Result<String?>>()
        start(second)
        val requestCode = shadowOf(failing).nextStartedActivityForResult.requestCode
        failing.activityResultRegistry.dispatchResult(
            requestCode,
            Activity.RESULT_OK,
            android.content.Intent().setData(Uri.parse("com.example.app://callback?code=c&state=s")),
        )
        assertEquals(1, second.size, "the next login's result must not be dropped")
        assertEquals("com.example.app://callback?code=c&state=s", second.single().getOrNull())
    }

    @Test
    fun `defaults produce a bare intent, so an unset option changes nothing`() {
        val intent = launchWith(emptyMap())
        assertEquals(-1, intent.getIntExtra(CustomTabsIntent.EXTRA_COLOR_SCHEME, -1))
        assertEquals(-1, intent.getIntExtra(CustomTabsIntent.EXTRA_CLOSE_BUTTON_POSITION, -1))
        assertEquals(
            -1,
            intent.getIntExtra(CustomTabsIntent.EXTRA_INITIAL_ACTIVITY_HEIGHT_PX, -1),
        )
    }
}

/** A host whose next activity-for-result launch throws, like a missing browser. */
class FailingAuthTabActivity : ComponentActivity() {
    var failNextLaunch = false

    override fun startActivityForResult(
        intent: android.content.Intent,
        requestCode: Int,
        options: android.os.Bundle?,
    ) {
        if (failNextLaunch) {
            failNextLaunch = false
            throw android.content.ActivityNotFoundException("no browser")
        }
        super.startActivityForResult(intent, requestCode, options)
    }
}
