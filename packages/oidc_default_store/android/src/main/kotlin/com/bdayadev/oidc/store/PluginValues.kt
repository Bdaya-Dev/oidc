package com.bdayadev.oidc.store

import android.content.Context
import android.content.SharedPreferences
import android.util.Base64
import java.nio.ByteBuffer
import java.nio.charset.CharacterCodingException
import java.security.Key
import java.security.spec.AlgorithmParameterSpec
import java.security.spec.MGF1ParameterSpec
import javax.crypto.BadPaddingException
import javax.crypto.Cipher
import javax.crypto.IllegalBlockSizeException
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.IvParameterSpec
import javax.crypto.spec.OAEPParameterSpec
import javax.crypto.spec.PSource

/** Before every name of a value in the plugin's file. */
private const val NAME_PREFIX = "VGhpcyBpcyB0aGUgcHJlZml4IGZvciBhIHNlY3VyZSBzdG9yYWdlCg_"

/** The name of the key in [KEY_FILE] in version 9. Later ones put AES in front. */
private const val KEY_NAME = "VGhpcyBpcyB0aGUga2V5IGZvciBhIHNlY3VyZSBzdG9yYWdlIEFFUyBLZXkK"

private const val VALUE_FILE = "FlutterSecureStorage"
private const val KEY_FILE = "FlutterSecureKeyStorage"

/**
 * What `flutter_secure_storage` 9 to 11 keeps with its default options: every
 * value encrypted with one AES key, which is stored encrypted with an RSA key
 * from the Keystore. Never creates a key.
 */
internal class PluginValues(private val context: Context) {
    fun names(): List<String> = file().all.keys
        .filter { it.startsWith(NAME_PREFIX) }
        .map { it.removePrefix(NAME_PREFIX) }

    /**
     * The values with these [names], with `null` for a damaged one. Leaves out a
     * name that isn't there, and throws if a key is missing or doesn't work.
     */
    fun read(names: List<String>): Map<String, String?> {
        val all = file().all
        val stored = names.mapNotNull { name -> all[NAME_PREFIX + name]?.let { name to "$it" } }
        if (stored.isEmpty()) {
            return emptyMap()
        }
        val keys = context.getSharedPreferences(KEY_FILE, Context.MODE_PRIVATE)
        val formats = Format.values().filter { keys.contains(it.keyName) }
        if (formats.isEmpty()) {
            throw KeystoreError("failed", "The key file of flutter_secure_storage has no key")
        }
        // The first one that fits any value. Version 10 converts all values at
        // once, and 11 leaves the old ones next to its own, where they can be of
        // an earlier user. Those count as damaged.
        return formats.firstNotNullOfOrNull { format ->
            val key = format.unwrap(context, keys.getString(format.keyName, null).orEmpty())
            stored.associate { (name, value) -> name to format.decrypt(key, value) }
                .takeIf { values -> values.any { it.value != null } }
        } ?: stored.associate { (name, _) -> name to null }
    }

    /** Returns `true` only if there was nothing to remove. */
    fun remove(names: List<String>): Boolean {
        val stored = names.map { NAME_PREFIX + it }.filter { file().contains(it) }
        if (stored.isEmpty() && !hasUnsavedRemoval) {
            return true
        }
        val editor = file().edit()
        stored.forEach { editor.remove(it) }
        // A failed commit has still changed the copy in memory, where the names
        // are gone then.
        hasUnsavedRemoval = !editor.commit()
        if (hasUnsavedRemoval) {
            throw KeystoreError("failed", "The file of flutter_secure_storage can't be written")
        }
        return false
    }

    /** Android has one instance of it per process, which the plugin uses as well. */
    private fun file(): SharedPreferences =
        context.getSharedPreferences(VALUE_FILE, Context.MODE_PRIVATE)

    private companion object {
        @Volatile
        var hasUnsavedRemoval = false
    }
}

/**
 * How a version of the plugin stores. What it notes about its algorithms isn't
 * reliable after a conversion that was cut off.
 */
private enum class Format(
    val keyName: String,
    private val alias: String,
    private val keyCipher: String,
    private val keyParameters: AlgorithmParameterSpec?,
    private val valueCipher: String,
    private val ivSize: Int,
    private val valueParameters: (iv: ByteArray) -> AlgorithmParameterSpec,
) {
    VERSION_10_AND_11(
        "AES$KEY_NAME",
        "FlutterSecureStoragePluginKeyOAEP",
        "RSA/ECB/OAEPPadding",
        OAEPParameterSpec("SHA-256", "MGF1", MGF1ParameterSpec.SHA1, PSource.PSpecified.DEFAULT),
        "AES/GCM/NoPadding",
        12,
        { GCMParameterSpec(128, it) },
    ),
    VERSION_9(
        KEY_NAME,
        "FlutterSecureStoragePluginKey",
        "RSA/ECB/PKCS1Padding",
        null,
        "AES/CBC/PKCS7Padding",
        16,
        ::IvParameterSpec,
    ),
    ;

    fun unwrap(context: Context, wrapped: String): Key {
        val key = keystoreKey("${context.packageName}.$alias")
            ?: throw KeystoreError("failed", "The key of flutter_secure_storage is not in the Keystore")
        // The provider that the plugin uses. Without the name, another one can
        // be chosen, which can't use a key from the Keystore.
        val cipher = Cipher.getInstance(keyCipher, "AndroidKeyStoreBCWorkaround")
        cipher.init(Cipher.UNWRAP_MODE, key, keyParameters)
        return cipher.unwrap(Base64.decode(wrapped, Base64.DEFAULT), "AES", Cipher.SECRET_KEY)
    }

    /** The value, or `null` if it is damaged. The Keystore isn't involved here. */
    fun decrypt(key: Key, value: String): String? {
        val cipher = Cipher.getInstance(valueCipher)
        val data = try {
            Base64.decode(value, Base64.DEFAULT)
        } catch (e: IllegalArgumentException) {
            return null
        }
        // Nothing after the IV would be an empty value for version 9.
        if (data.size <= ivSize) {
            return null
        }
        cipher.init(Cipher.DECRYPT_MODE, key, valueParameters(data.copyOf(ivSize)))
        return try {
            // Strict, because version 9 has no tag that proves the key was right.
            val text = cipher.doFinal(data, ivSize, data.size - ivSize)
            Charsets.UTF_8.newDecoder().decode(ByteBuffer.wrap(text)).toString()
        } catch (e: BadPaddingException) {
            null
        } catch (e: IllegalBlockSizeException) {
            null
        } catch (e: CharacterCodingException) {
            null
        }
    }
}
