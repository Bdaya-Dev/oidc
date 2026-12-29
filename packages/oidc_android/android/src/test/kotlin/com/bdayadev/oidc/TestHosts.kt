package com.bdayadev.oidc

import android.content.Context
import android.content.Intent
import android.os.Bundle
import android.os.Looper
import android.os.Parcelable
import androidx.activity.ComponentActivity
import androidx.activity.result.ActivityResult
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterJNI
import io.flutter.embedding.engine.loader.FlutterLoader
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.StandardMethodCodec
import org.junit.rules.TestWatcher
import org.junit.runner.Description
import org.mockito.Mockito.mock
import org.mockito.Mockito.`when`
import org.robolectric.Shadows.shadowOf
import java.nio.ByteBuffer
import java.util.concurrent.Executor

/**
 * A real [FlutterEngine] whose native half is mocked, the way Flutter tests its
 * own embedding. Everything on the Java side is real, so a plugin added to it
 * is attached, detached and sent new intents by Flutter's own code.
 */
internal fun jvmOnlyEngine(context: Context, plugin: OidcPlugin): FlutterEngine {
    val jni = mock(FlutterJNI::class.java)
    `when`(jni.isAttached).thenReturn(true)
    val engine = FlutterEngine(
        context.applicationContext,
        mock(FlutterLoader::class.java),
        jni,
        arrayOf(),
        false,
    )
    engine.plugins.add(plugin)
    return engine
}

/** The plugin the next Flutter host below attaches to its engine. */
internal var nextHostPlugin: OidcPlugin? = null

/** What `flutter create` generates: a plain Activity that forwards new intents. */
internal class PlainFlutterHost : FlutterActivity() {
    override fun provideFlutterEngine(context: Context) =
        jvmOnlyEngine(context, checkNotNull(nextHostPlugin))

    override fun shouldDestroyEngineWithHost() = false
}

/** The host this package recommends: a ComponentActivity that forwards new intents. */
internal class FragmentFlutterHost : FlutterFragmentActivity() {
    override fun provideFlutterEngine(context: Context) =
        jvmOnlyEngine(context, checkNotNull(nextHostPlugin))
}

/**
 * An add-to-app Activity around a FlutterFragment. The app has to forward
 * onNewIntent to the fragment itself, and this one does not.
 */
internal class AddToAppHost : ComponentActivity()

/** Hands [intent] to the host the way ActivityThread does, before the resume. */
internal fun deliverNewIntent(to: android.app.Activity, intent: Intent) {
    val method = android.app.Activity::class.java
        .getDeclaredMethod("onNewIntent", Intent::class.java)
    method.isAccessible = true
    method.invoke(to, intent)
}

/**
 * Every key and value in [bundle], nested bundles and parked Activity Results
 * included, one per line. For asserting that a saved state holds no secret.
 */
internal fun flatten(bundle: Bundle): String = buildString {
    @Suppress("DEPRECATION")
    fun visit(value: Any?) {
        when (value) {
            is Bundle -> for (key in value.keySet()) {
                appendLine(key)
                visit(value.get(key))
            }
            is ActivityResult -> {
                appendLine("ActivityResult ${value.resultCode}")
                visit(value.data)
            }
            is Intent -> {
                appendLine(value.dataString)
                visit(value.extras)
            }
            is Iterable<*> -> value.forEach(::visit)
            is Array<*> -> value.forEach(::visit)
            is Parcelable -> appendLine(value.toString())
            else -> appendLine(value.toString())
        }
    }
    visit(bundle)
}

/**
 * Starts a sign-in the way Dart does, with its `state` in the options, and lets
 * the main thread run until the browser is open.
 */
internal fun OidcPlugin.signIn(
    url: String,
    redirectUri: String?,
    callbackScheme: String?,
    options: Map<String, Any?>,
    callback: (Result<String?>) -> Unit,
) {
    authorize(url, redirectUri, callbackScheme, options + ("state" to "s"), callback)
    shadowOf(Looper.getMainLooper()).idle()
}

/**
 * Starts and leaves each test in a process that has seen no sign-in, and runs
 * the plugin's file access inline, so a test sees its effect at once.
 */
class FreshProcess : TestWatcher() {
    override fun starting(description: Description) = reset()

    override fun finished(description: Description) = reset()

    private fun reset() {
        OidcPlugin.resetProcessState()
        OidcPlugin.io = Executor(Runnable::run)
    }
}

/** The Dart end of the plugin's channels. */
internal class FakeMessenger : BinaryMessenger {
    private val handlers = mutableMapOf<String, BinaryMessenger.BinaryMessageHandler>()
    val events = mutableListOf<Any?>()

    /** Subscribes to the native events, as Dart does. */
    fun listen() {
        val channel = handlers.keys.single { it.endsWith("streamNativeEvents") }
        val call = StandardMethodCodec.INSTANCE
            .encodeMethodCall(io.flutter.plugin.common.MethodCall("listen", null))
        call.rewind()
        handlers.getValue(channel).onMessage(call) {}
    }

    override fun send(channel: String, message: ByteBuffer?) = send(channel, message, null)

    override fun send(channel: String, message: ByteBuffer?, callback: BinaryMessenger.BinaryReply?) {
        if (channel.endsWith("streamNativeEvents") && message != null) {
            message.rewind()
            events.add(StandardMethodCodec.INSTANCE.decodeEnvelope(message))
        }
    }

    override fun setMessageHandler(channel: String, handler: BinaryMessenger.BinaryMessageHandler?) {
        if (handler == null) handlers.remove(channel) else handlers[channel] = handler
    }
}
