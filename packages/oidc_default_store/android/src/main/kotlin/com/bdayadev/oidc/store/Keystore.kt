package com.bdayadev.oidc.store

import android.content.Context
import android.os.Build
import android.security.KeyStoreException
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyPermanentlyInvalidatedException
import android.security.keystore.KeyProperties
import java.security.Key
import java.security.KeyStore
import javax.crypto.AEADBadTagException
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.spec.GCMParameterSpec

private const val IV_SIZE = 12
private const val TAG_SIZE = 16

/**
 * Encrypts with AES-256-GCM and a key that never leaves the Android Keystore,
 * and reads what `flutter_secure_storage` has left. All rules about tokens are
 * in Dart.
 */
internal class Keystore(private val context: Context) : AndroidKeystoreApi {
    private val pluginValues = PluginValues(context)

    override fun folder(): String = context.noBackupFilesDir.path

    /** The IV, then the encrypted data with its tag. The Keystore chooses the IV. */
    override fun encrypt(number: Long, data: ByteArray, createKey: Boolean): ByteArray =
        reporting {
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(
                Cipher.ENCRYPT_MODE,
                if (createKey) newKey(alias(number)) else existingKey(number),
            )
            cipher.updateAAD(header(number))
            val iv = cipher.iv
            val encrypted = cipher.doFinal(data)
            iv + encrypted
        }

    override fun decrypt(number: Long, encrypted: ByteArray): ByteArray = reporting {
        if (encrypted.size < IV_SIZE + TAG_SIZE) {
            throw AEADBadTagException()
        }
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(
            Cipher.DECRYPT_MODE,
            existingKey(number),
            GCMParameterSpec(TAG_SIZE * 8, encrypted, 0, IV_SIZE),
        )
        cipher.updateAAD(header(number))
        cipher.doFinal(encrypted, IV_SIZE, encrypted.size - IV_SIZE)
    }

    override fun readPluginValues(prefix: String): Map<String, String> =
        reporting { pluginValues.read(prefix) }

    override fun removePluginValues(prefix: String) = reporting { pluginValues.remove(prefix) }

    private fun alias(number: Long) = "${context.packageName}.oidc_default_store.$number"

    /** What the file starts with. As additional data, so that nobody can change it. */
    private fun header(number: Long) = "v1.$number".toByteArray()

    private fun existingKey(number: Long): Key = keystoreKey(alias(number))
        ?: throw KeystoreError(
            // Android 11 and older also find no key while the Keystore's service
            // can't be reached.
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) "unreadable" else "keyMissing",
            "The key is not in the Keystore",
        )

    private fun newKey(alias: String): Key =
        KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, ANDROID_KEYSTORE).run {
            init(
                KeyGenParameterSpec.Builder(
                    alias,
                    KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
                )
                    .setKeySize(256)
                    .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                    .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                    .build(),
            )
            generateKey()
        }
}

internal const val ANDROID_KEYSTORE = "AndroidKeyStore"

/**
 * The key, or `null` if there is none. Not `containsAlias`, which also says
 * `false` when the Keystore fails.
 */
internal fun keystoreKey(alias: String): Key? =
    KeyStore.getInstance(ANDROID_KEYSTORE).run {
        load(null)
        getKey(alias, null)
    }

/** Turns what [action] throws into one of the codes of [AndroidKeystoreApi]. */
private fun <T> reporting(action: () -> T): T = try {
    action()
} catch (e: KeystoreError) {
    throw e
} catch (e: Exception) {
    val causes = generateSequence<Throwable>(e) { it.cause }.take(10).toList()
    throw KeystoreError(
        if (causes.any(::isPermanent)) "unreadable" else "failed",
        // Only the Keystore's own text. Others can quote names or values.
        causes.joinToString(" < ") { if (isFromKeystore(it)) "$it" else it.javaClass.simpleName },
    )
}

private fun isPermanent(error: Throwable): Boolean = when {
    error is AEADBadTagException || error is KeyPermanentlyInvalidatedException -> true
    !isFromKeystore(error) -> false
    // Android also calls a locked Keystore and any "system error" not transient,
    // but both can pass.
    Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU -> with(error as KeyStoreException) {
        !isTransientFailure && !isSystemError && !requiresUserAuthentication()
    }
    // The text of KM_ERROR_INVALID_KEY_BLOB. Before Android 13 apps get no code.
    else -> error.message.orEmpty().startsWith("Invalid key blob")
}

/** By name, because apps can't use the class before Android 13. */
private fun isFromKeystore(error: Throwable) =
    error.javaClass.name == "android.security.KeyStoreException"
