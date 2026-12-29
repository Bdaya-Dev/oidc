package com.bdayadev.oidc

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Looper
import android.util.Base64
import androidx.activity.ComponentActivity
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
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
import kotlin.test.assertTrue

private const val STATE = "state-1"

/**
 * Which links are the answer to the flow in progress.
 *
 * A link goes in where Android delivers it: as a start of [OidcRedirectActivity],
 * or as the Activity Result of an Auth Tab.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33])
class RedirectMatchTest {
    @get:Rule
    val process = FreshProcess()

    // One host for all flows of a test, and every redirect screen is destroyed:
    // Robolectric keeps more than a megabyte for each activity that is alive.
    private val host = Robolectric.buildActivity(ComponentActivity::class.java)
    private var plugin: OidcPlugin? = null

    @Before
    fun setUp() {
        host.setup()
    }

    private class Flow(
        val plugin: OidcPlugin,
        val messenger: FakeMessenger,
        val results: List<Result<String?>>,
    ) {
        /** The codes of the warnings that Dart got. */
        val warnings get() = messenger.events.map { it as Map<*, *> }
            .filter { it["type"] == "warning" }.map { it["code"] }

        /** How the flow ended, as Dart hears it, if not with a redirect. */
        val ends get() = messenger.events.map { (it as Map<*, *>)["type"] }
            .filter { it == "failed" || it == "cancelled" }
    }

    private fun idle() = shadowOf(Looper.getMainLooper()).idle()

    private fun start(
        redirectUri: String,
        authTab: Boolean = false,
        signOut: Boolean = false,
        state: String? = STATE,
    ): Flow {
        OidcPlugin.resetProcessState()
        this.plugin?.onDetachedFromActivity()
        while (shadowOf(host.get()).nextStartedActivityForResult != null) Unit // of the flow before
        val plugin = OidcPlugin().also { this.plugin = it }
        val messenger = FakeMessenger()
        plugin.attachToEngine(messenger)
        messenger.listen()
        val binding = mock(ActivityPluginBinding::class.java)
        `when`(binding.activity).thenReturn(host.get())
        plugin.onAttachedToActivity(binding)
        val options = mapOf("useAuthTab" to if (authTab) "auto" else "never", "state" to state)
        val results = mutableListOf<Result<String?>>()
        val scheme = Uri.parse(redirectUri).scheme
        if (signOut) {
            plugin.endSession("https://op.example.com/logout", redirectUri, scheme, options) { results.add(it) }
        } else {
            plugin.authorize("https://op.example.com/authorize", redirectUri, scheme, options) { results.add(it) }
        }
        idle()
        return Flow(plugin, messenger, results)
    }

    /** The browser opens [link], and Android starts the app's redirect screen with it. */
    private fun openLink(link: String) {
        val screen = Robolectric.buildActivity(
            OidcRedirectActivity::class.java,
            Intent(Intent.ACTION_VIEW, Uri.parse(link)),
        ).create()
        idle()
        assertTrue(screen.get().isFinishing)
        screen.destroy()
    }

    /** The Auth Tab closes and hands [link] to the app. */
    private fun returnFromAuthTab(link: String) {
        val code = shadowOf(host.get()).nextStartedActivityForResult.requestCode
        host.get().activityResultRegistry
            .dispatchResult(code, Activity.RESULT_OK, Intent().setData(Uri.parse(link)))
        idle()
    }

    private fun jwt(claims: String): String {
        val payload = Base64.encodeToString(
            claims.toByteArray(),
            Base64.URL_SAFE or Base64.NO_PADDING or Base64.NO_WRAP,
        )
        return "e30.$payload.c2ln"
    }

    /** What follows the redirect URI in a link that answers the sign-in. */
    private val answers = listOf(
        "?state=$STATE&code=secret",
        "?code=secret&state=$STATE&x=%FF",
        "#state=$STATE&access_token=secret",
        "?x=1#state=$STATE&access_token=secret",
        "?state=$STATE&error=access_denied",
        "?error=access_denied",
        "?error=access_denied&state=",
        "#error=access_denied",
        "?response=${jwt("""{"code":"secret","state":"$STATE"}""")}",
        "#response=${jwt("""{"code":"secret","state":"$STATE"}""")}",
        "?response=${jwt("""{"x":{"state":"other","a":[1,{"state":2}]},"state":"$STATE"}""")}",
        "?response=${jwt("""{"error":"access_denied"}""")}",
    )

    private val redirectUris = listOf(
        "com.example.app://callback",
        "com.example.app://callback/path",
        "com.example.app:/cb",
        "com.example.app:cb",
        "https://app.example.com/cb",
    )

    @Test
    fun `every answer that Dart can use completes the sign-in`() {
        for (redirectUri in redirectUris) {
            for (rest in answers) {
                for (authTab in listOf(false, true)) {
                    val flow = start(redirectUri, authTab)
                    if (authTab) returnFromAuthTab(redirectUri + rest) else openLink(redirectUri + rest)
                    assertEquals(redirectUri + rest, flow.results.single().getOrNull(), "Auth Tab: $authTab")
                    assertEquals(emptyList(), flow.warnings)
                }
            }
        }
    }

    @Test
    fun `the ways to write one address count as the same`() {
        val spellings = mapOf(
            "com.example.app://callback" to listOf(
                "com.example.app://callback/",
                "COM.Example.App://CallBack",
            ),
            "COM.Example.App://CallBack" to listOf("com.example.app://callback"),
            "com.example.app://callback/" to listOf("com.example.app://callback"),
            "com.example.app:/cb" to listOf("com.example.app:/cb/", "com.example.app:///cb", "COM.EXAMPLE.APP:/cb"),
            "com.example.app:/cb/" to listOf("com.example.app:/cb"),
            "https://app.example.com/cb" to listOf("https://app.example.com:443/cb", "HTTPS://APP.example.com/cb/"),
            "http://app.example.com:80/cb" to listOf("http://app.example.com/cb"),
            "https://app.example.com" to listOf("https://app.example.com/", "HTTPS://APP.example.com/"),
            "https://app.example.com/" to listOf("https://app.example.com"),
            "https://app.example.com/cb?tenant=1" to listOf("https://app.example.com/cb?tenant=1&"),
        )
        for ((redirectUri, links) in spellings) {
            for (address in links) {
                val link = "$address${if ('?' in address) "" else "?"}state=$STATE"
                for (authTab in listOf(false, true)) {
                    for (signOut in listOf(false, true)) {
                        val flow = start(redirectUri, authTab, signOut)
                        if (authTab) returnFromAuthTab(link) else openLink(link)
                        assertEquals(link, flow.results.singleOrNull()?.getOrNull(), "$redirectUri <- $link")
                    }
                }
            }
        }
    }

    // region Auth Tab

    // An Auth Tab closes with the one link it hands over, so no better one can
    // follow, and only Dart can say what is wrong with it.

    @Test
    fun `an Auth Tab gives Dart every link to the redirect URI`() {
        val redirectUri = "com.example.app://callback"
        val links = listOf(
            "",
            "?code=secret",
            "?code=secret&state=$STATE&state=other",
            "?error=access_denied&state=",
            "?error=access_denied&state=other",
            "#error=access_denied&state=other",
            "?response=not-a-jwt",
            "?response=e30.a2V5.aXY.Y2lwaGVy.dGFn", // encrypted
            "?response=${jwt("""{"code":"secret"}""")}",
        )
        for (rest in links) {
            for (signOut in listOf(false, true)) {
                val flow = start(redirectUri, authTab = true, signOut = signOut)
                returnFromAuthTab(redirectUri + rest)
                assertEquals(redirectUri + rest, flow.results.single().getOrNull(), "Sign-out: $signOut")
                assertEquals(emptyList(), flow.warnings)
            }
        }
    }

    @Test
    fun `an Auth Tab that ends at another address is an error, not a closed tab`() {
        for (signOut in listOf(false, true)) {
            val flow = start("com.example.app://callback", authTab = true, signOut = signOut)

            returnFromAuthTab("com.example.app://welcome?state=$STATE&code=secret")

            val error = flow.results.single().exceptionOrNull() as? FlutterError
            assertEquals("OTHER_ADDRESS", error?.code, "Sign-out: $signOut")
            assertEquals(listOf("failed"), flow.ends)
            assertTrue("secret" !in "$error ${flow.messenger.events}")
        }
    }

    // endregion

    // region Sign-out

    private val signOutUri = "com.example.app:/signed-out"

    @Test
    fun `a sign-out is completed by its own answer, with or without the state`() {
        for (authTab in listOf(false, true)) {
            for (rest in listOf("?state=$STATE", "", "/", "?state=$STATE&x=%FF", "?error=e", "?error=e&state=$STATE")) {
                val flow = start(signOutUri, authTab, signOut = true)
                if (authTab) returnFromAuthTab(signOutUri + rest) else openLink(signOutUri + rest)
                assertEquals(signOutUri + rest, flow.results.singleOrNull()?.getOrNull(), "Auth Tab: $authTab")
            }
        }
    }

    @Test
    fun `an answer to a sign-out with another state goes to Dart, which reports it`() {
        for (authTab in listOf(false, true)) {
            for (rest in listOf("?state=other", "?state=", "?state=$STATE&state=other")) {
                val flow = start(signOutUri, authTab, signOut = true)
                if (authTab) returnFromAuthTab(signOutUri + rest) else openLink(signOutUri + rest)
                assertEquals(signOutUri + rest, flow.results.singleOrNull()?.getOrNull(), "Auth Tab: $authTab")
                assertEquals(emptyList(), flow.warnings)
            }
        }
    }

    @Test
    fun `a sign-out is not listed as a sign-in that can be resumed`() {
        val flow = start(signOutUri, signOut = true)
        OidcPlugin.resetProcessState()

        openLink("$signOutUri?state=$STATE")

        var stored: Map<String, String>? = null
        flow.plugin.listPendingRedirects { stored = it.getOrThrow() }
        idle()
        assertEquals(emptyMap<String, String>(), stored)
    }

    // endregion

    @Test
    fun `a flow whose caller sent no state is matched by the address alone`() {
        val flow = start("com.example.app://callback", state = null)

        openLink("com.example.app://callback?code=secret")

        assertEquals("com.example.app://callback?code=secret", flow.results.single().getOrNull())
    }
}
