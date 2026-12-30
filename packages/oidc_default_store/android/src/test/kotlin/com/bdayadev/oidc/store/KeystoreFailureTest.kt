package com.bdayadev.oidc.store

import android.content.Context
import android.content.ContextWrapper
import android.content.SharedPreferences
import android.security.keystore.KeyPermanentlyInvalidatedException
import androidx.test.core.app.ApplicationProvider
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import java.security.ProviderException
import java.security.UnrecoverableKeyException
import kotlin.test.assertContains
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertTrue

/** Failures of the Keystore that nobody can cause on an emulator. */
@RunWith(RobolectricTestRunner::class)
class KeystoreFailureTest {
    private val context = ApplicationProvider.getApplicationContext<Context>()
    private val keystore = Keystore(context)

    @Before
    fun setUp() = prepareKeystore()

    /** The error of a read whose key can't be loaded because of [failure]. */
    private fun errorFor(failure: Exception): KeystoreError {
        MemoryKeystore.failure = null
        val encrypted = keystore.encrypt(1, ByteArray(3), true)
        MemoryKeystore.failure = failure
        return assertFailsWith<KeystoreError> { keystore.decrypt(1, encrypted) }
    }

    /** Before Android 13 the class is hidden, so apps see no more than its text. */
    private fun keystoreFailure(code: Int, message: String): Exception {
        val cause = Class.forName("android.security.KeyStoreException")
            .getConstructor(Int::class.javaPrimitiveType, String::class.java)
            .newInstance(code, message) as Throwable
        return UnrecoverableKeyException("Failed to obtain information about key")
            .apply { initCause(cause) }
    }

    /** The codes and texts are from `KeyStore2.getKeyStoreException` in Android 13. */
    @Test
    fun `tells a damaged key from a failure that can pass`() {
        val permanent = mapOf(
            -33 to "Invalid key blob",
            7 to "Key not found",
            8 to "Key blob corrupted",
            // Like this only on Android 7 to 9. Later versions name no cause, but
            // it only happens to keys that need the user to authenticate.
            17 to "Key permanently invalidated",
        )
        for ((code, text) in permanent) {
            for (message in listOf(text, "$text (internal Keystore code: $code message: x)")) {
                assertEquals("unreadable", errorFor(keystoreFailure(code, message)).code, text)
            }
        }
        assertEquals("unreadable", errorFor(KeyPermanentlyInvalidatedException()).code)

        val passing = mapOf(
            2 to "User authentication required",
            4 to "System error",
            -31 to "Too many operations",
            -1000 to "Unknown error",
        )
        for ((code, text) in passing) {
            assertEquals("failed", errorFor(keystoreFailure(code, text)).code, text)
        }
        assertEquals("failed", errorFor(ProviderException("Key not found")).code)
    }

    @Test
    fun `says what the Keystore reported`() {
        val message = errorFor(keystoreFailure(-31, "Too many operations")).message.orEmpty()

        assertContains(message, "UnrecoverableKeyException < ")
        assertContains(message, "Too many operations")
    }

    @Test
    fun `a missing key can come back before Android 12`() {
        for ((apiLevel, code) in mapOf(24 to "keyMissing", 30 to "keyMissing", 31 to "unreadable")) {
            val error = assertFailsWith<KeystoreError> {
                Keystore(context, apiLevel).decrypt(1, ByteArray(40))
            }
            assertEquals(code, error.code, "API $apiLevel")
        }
    }

    @Test
    fun `quotes no other error, because it can have a name or a value in it`() {
        val error = errorFor(IllegalStateException("secret"))

        assertEquals("failed", error.code)
        assertEquals("IllegalStateException", error.message)
    }

    @Test
    fun `a failing Keystore is an error for the plugin's values, not a gap`() {
        PluginWriter(context, false).write("s.currentToken", "1")
        MemoryKeystore.failure = ProviderException("busy")

        assertFailsWith<KeystoreError> { keystore.readPluginValues(listOf("s.currentToken")) }
    }

    @Test
    fun `a removal that could not be saved is saved by the next one`() {
        PluginWriter(context, false).write("s.currentToken", "1")
        val saved = mutableListOf(false, true)
        var commits = 0
        val failing = object : ContextWrapper(context) {
            override fun getSharedPreferences(name: String, mode: Int): SharedPreferences {
                val real = super.getSharedPreferences(name, mode)
                return object : SharedPreferences by real {
                    override fun edit(): SharedPreferences.Editor {
                        val editor = real.edit()
                        return object : SharedPreferences.Editor by editor {
                            // Like Android's: the copy in memory changes anyway.
                            override fun commit(): Boolean {
                                commits++
                                editor.commit()
                                return saved.removeAt(0)
                            }
                        }
                    }
                }
            }
        }

        fun remove() = Keystore(failing).run { removePluginValues(pluginNames()) }

        assertFailsWith<KeystoreError> { remove() }
        assertTrue(keystore.pluginNames().isEmpty())
        assertFalse(remove())
        assertEquals(2, commits)

        assertTrue(remove())
        assertEquals(2, commits, "nothing is left to save")
    }
}
