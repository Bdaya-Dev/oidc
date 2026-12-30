package com.bdayadev.oidc.store

import android.content.Context
import android.os.Build
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.security.KeyStore
import javax.crypto.AEADBadTagException
import javax.crypto.Cipher
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

private const val SESSION = "oidc.secureTokens."
private val tokens = """{"token":"äöü 1"}""".toByteArray()

/**
 * Runs twice: on the emulator with the real Keystore, and on the JVM with a
 * [prepareKeystore] that puts one in memory. No names with spaces here, because
 * the emulator refuses them below API 30.
 */
@RunWith(AndroidJUnit4::class)
class KeystoreTest {
    private val context = ApplicationProvider.getApplicationContext<Context>()
    private lateinit var keystore: Keystore

    private fun aliases(): Set<String> = KeyStore.getInstance("AndroidKeyStore").run {
        load(null)
        aliases().toList().toSet()
    }

    /** The Dart side picks the names. */
    private fun sessionNames() = keystore.pluginNames().filter { it.startsWith(SESSION) }

    private fun readSession() = keystore.readPluginValues(sessionNames())

    private fun assertFails(code: String, call: () -> Unit) =
        assertEquals(code, assertFailsWith<KeystoreError> { call() }.code)

    @Before
    fun setUp() {
        prepareKeystore()
        KeyStore.getInstance("AndroidKeyStore").run {
            load(null)
            aliases().toList().forEach { deleteEntry(it) }
        }
        PluginWriter.values(context).edit().clear().commit()
        PluginWriter.keys(context).edit().clear().commit()
        keystore = Keystore(context)
    }

    @Test
    fun givesBackWhatItEncrypted() {
        val encrypted = keystore.encrypt(1, tokens, true)
        val again = keystore.encrypt(1, tokens, false)

        assertContentEquals(tokens, Keystore(context).decrypt(1, encrypted))
        assertContentEquals(tokens, keystore.decrypt(1, again))
        assertFalse(encrypted.contentEquals(again), "the IV must be new every time")
        assertFalse(String(encrypted, Charsets.ISO_8859_1).contains("token"))
        assertEquals(setOf("${context.packageName}.oidc_default_store.1"), aliases())
    }

    @Test
    fun encryptsALotOfData() {
        val data = ByteArray(300_000) { it.toByte() }

        assertContentEquals(data, keystore.decrypt(1, keystore.encrypt(1, data, true)))
    }

    @Test
    fun refusesDataThatWasChangedOrBelongsToAnotherKey() {
        val encrypted = keystore.encrypt(1, tokens, true)
        keystore.encrypt(2, tokens, true)

        for (index in listOf(0, 12, encrypted.size - 1)) {
            val changed = encrypted.copyOf().also { it[index] = (it[index] + 1).toByte() }
            assertFails("unreadable") { keystore.decrypt(1, changed) }
        }
        assertFails("unreadable") { keystore.decrypt(2, encrypted) }
        assertFails("unreadable") { keystore.decrypt(1, ByteArray(0)) }
        assertFails("unreadable") { keystore.decrypt(1, encrypted.copyOf(27)) }
        assertContentEquals(tokens, keystore.decrypt(1, encrypted))
    }

    @Test
    fun protectsTheStartOfTheFileToo() {
        val encrypted = keystore.encrypt(1, tokens, true)

        fun decryptWith(header: String): ByteArray {
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            val key = keystoreKey("${context.packageName}.oidc_default_store.1")
            cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, encrypted, 0, 12))
            cipher.updateAAD(header.toByteArray())
            return cipher.doFinal(encrypted, 12, encrypted.size - 12)
        }

        assertContentEquals(tokens, decryptWith("v1.1"))
        assertFailsWith<AEADBadTagException> { decryptWith("v2.1") }
    }

    @Test
    fun makesAKeyOnlyWhenItIsToldTo() {
        val code =
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) "unreadable" else "keyMissing"

        assertFails(code) { keystore.encrypt(1, tokens, false) }
        assertFails(code) { keystore.decrypt(1, ByteArray(40)) }
        assertTrue(aliases().isEmpty())
    }

    @Test
    fun aNewKeyLeavesTheOthersAlone() {
        val first = keystore.encrypt(1, tokens, true)
        keystore.encrypt(2, tokens, true)
        assertContentEquals(tokens, keystore.decrypt(1, first))

        keystore.encrypt(1, tokens, true)
        assertFails("unreadable") { keystore.decrypt(1, first) }
    }

    @Test
    fun makesAKeyWith256Bits() {
        keystore.encrypt(1, tokens, true)

        val key = keystoreKey("${context.packageName}.oidc_default_store.1") as SecretKey
        assertEquals(256, keySizeOf(key))
    }

    @Test
    fun namesTheFolderWithoutBackups() {
        assertEquals(context.noBackupFilesDir.path, keystore.folder())
    }

    @Test
    fun readsWhatEachVersionOfThePluginHasStored() {
        for (isVersion9 in listOf(true, false)) {
            setUp()
            PluginWriter(context, isVersion9).run {
                write("${SESSION}currentToken", """{"token":"äöü 1"}""")
                write("${SESSION}long", "x".repeat(5000))
                write("${SESSION}empty", "")
                write("oidc.other.secureTokens.currentToken", "another manager")
                write("app", "a value of the app")
            }
            PluginWriter.values(context).edit().putString("not a value", "1").commit()
            assertEquals(
                setOf(
                    "${SESSION}currentToken",
                    "${SESSION}long",
                    "${SESSION}empty",
                    "oidc.other.secureTokens.currentToken",
                    "app",
                ),
                keystore.pluginNames().toSet(),
            )
            val values = PluginWriter.values(context).all
            val keys = PluginWriter.keys(context).all
            val aliases = aliases()

            assertEquals(
                mapOf(
                    "${SESSION}currentToken" to """{"token":"äöü 1"}""",
                    "${SESSION}long" to "x".repeat(5000),
                    "${SESSION}empty" to "",
                ),
                readSession(),
            )

            assertEquals(values, PluginWriter.values(context).all)
            assertEquals(keys, PluginWriter.keys(context).all)
            assertEquals(aliases, aliases())
        }
    }

    @Test
    fun findsNothingWhereThePluginHasNothingAndMakesNoKey() {
        assertTrue(readSession().isEmpty())

        PluginWriter(context, false).run {
            write("app", "a value of the app")
            loseKey()
        }
        assertTrue(readSession().isEmpty())
        assertTrue(aliases().isEmpty())
    }

    @Test
    fun tellsADamagedValueFromOneThatIsNotThere() {
        for (isVersion9 in listOf(true, false)) {
            setUp()
            PluginWriter(context, isVersion9).run {
                write("${SESSION}currentToken", "1")
                // What a wrong key of version 9 can give.
                write("${SESSION}noText", byteArrayOf(-1, -2, 0x31))
            }
            PluginWriter.writeRaw(context, "${SESSION}noBase64", "*")
            PluginWriter.writeRaw(context, "${SESSION}short", "AAAA")
            PluginWriter.writeRaw(context, "${SESSION}onlyAnIv", "A".repeat(22) + "==")
            PluginWriter.writeRaw(context, "${SESSION}zeros", "A".repeat(64))
            PluginWriter.writeRaw(context, "${SESSION}odd", "A".repeat(60))
            PluginWriter.values(context).edit()
                .putInt("VGhpcyBpcyB0aGUgcHJlZml4IGZvciBhIHNlY3VyZSBzdG9yYWdlCg_${SESSION}int", 1)
                .commit()

            val damaged = listOf("noText", "noBase64", "short", "onlyAnIv", "zeros", "odd", "int")
                .associate { SESSION + it to null }
            assertEquals(
                mapOf("${SESSION}currentToken" to "1") + damaged,
                keystore.readPluginValues(sessionNames() + "${SESSION}notThere"),
            )

            PluginWriter.writeRaw(context, "${SESSION}currentToken", "*")
            assertEquals(damaged + ("${SESSION}currentToken" to null), readSession())
        }
    }

    @Test
    fun aValueOfVersion9CountsOnlyWhileNoneOfALaterVersionDoes() {
        val old = PluginWriter(context, true)
        old.write("${SESSION}currentToken", "old token")
        old.write("${SESSION}currentUserInfo", "old user")
        // Version 11 makes its key at the first call, and can't read the values.
        val current = PluginWriter(context, false)
        assertEquals("old token", readSession()["${SESSION}currentToken"])

        current.write("${SESSION}currentToken", "new token")

        assertEquals(
            mapOf("${SESSION}currentToken" to "new token", "${SESSION}currentUserInfo" to null),
            readSession(),
        )
    }

    @Test
    fun aLostKeyOfThePluginIsAnErrorAndIsNotReplaced() {
        for (isVersion9 in listOf(true, false)) {
            setUp()
            PluginWriter(context, isVersion9).run {
                write("${SESSION}currentToken", "1")
                loseKey()
            }

            assertFails("failed") { readSession() }
            assertTrue(aliases().isEmpty())

            PluginWriter.keys(context).edit().clear().commit()
            assertFails("failed") { readSession() }
            assertNotNull(PluginWriter.rawValue(context, "${SESSION}currentToken"))
        }
    }

    @Test
    fun removesAllValuesOfASessionAndNoOthers() {
        PluginWriter(context, false).run {
            write("${SESSION}currentToken", "1")
            write("oidc.other.secureTokens.currentToken", "another manager")
            loseKey()
        }
        PluginWriter.writeRaw(context, "${SESSION}damaged", "*")
        val keys = PluginWriter.keys(context).all

        assertFalse(keystore.removePluginValues(sessionNames()))

        assertNull(PluginWriter.rawValue(context, "${SESSION}currentToken"))
        assertNull(PluginWriter.rawValue(context, "${SESSION}damaged"))
        assertNotNull(PluginWriter.rawValue(context, "oidc.other.secureTokens.currentToken"))
        assertEquals(keys, PluginWriter.keys(context).all)
        assertTrue(readSession().isEmpty())
        assertTrue(keystore.removePluginValues(listOf("${SESSION}currentToken")))
    }
}
