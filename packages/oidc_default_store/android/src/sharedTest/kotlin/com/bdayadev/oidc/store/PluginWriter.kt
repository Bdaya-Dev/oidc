package com.bdayadev.oidc.store

import android.content.Context
import android.content.SharedPreferences
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.SecureRandom
import java.security.spec.AlgorithmParameterSpec
import java.security.spec.MGF1ParameterSpec
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.IvParameterSpec
import javax.crypto.spec.OAEPParameterSpec
import javax.crypto.spec.PSource
import javax.crypto.spec.SecretKeySpec

/**
 * Stores values the way `flutter_secure_storage` does with its default options,
 * after `RSACipher18Implementation` and `StorageCipher18Implementation` of 9.2.3,
 * and `KeyCipherImplementationRSAOAEP` and `StorageCipherImplementationGCM` of
 * 11.1.1.
 */
internal class PluginWriter(private val context: Context, private val isVersion9: Boolean) {
    val alias = context.packageName +
        if (isVersion9) ".FlutterSecureStoragePluginKey" else ".FlutterSecureStoragePluginKeyOAEP"
    private val keyName =
        if (isVersion9) {
            "VGhpcyBpcyB0aGUga2V5IGZvciBhIHNlY3VyZSBzdG9yYWdlIEFFUyBLZXkK"
        } else {
            "AESVGhpcyBpcyB0aGUga2V5IGZvciBhIHNlY3VyZSBzdG9yYWdlIEFFUyBLZXkK"
        }
    private val key = SecretKeySpec(randomBytes(16), "AES")

    init {
        val keyPair = KeyPairGenerator.getInstance("RSA", "AndroidKeyStore").run {
            initialize(
                KeyGenParameterSpec.Builder(
                    alias,
                    KeyProperties.PURPOSE_DECRYPT or KeyProperties.PURPOSE_ENCRYPT,
                )
                    .setDigests(KeyProperties.DIGEST_SHA256)
                    .setBlockModes(KeyProperties.BLOCK_MODE_ECB)
                    .setEncryptionPaddings(
                        if (isVersion9) {
                            KeyProperties.ENCRYPTION_PADDING_RSA_PKCS1
                        } else {
                            KeyProperties.ENCRYPTION_PADDING_RSA_OAEP
                        },
                    )
                    .build(),
            )
            generateKeyPair()
        }
        val cipher = Cipher.getInstance(
            if (isVersion9) "RSA/ECB/PKCS1Padding" else "RSA/ECB/OAEPPadding",
            "AndroidKeyStoreBCWorkaround",
        )
        val parameters: AlgorithmParameterSpec? = if (isVersion9) {
            null
        } else {
            OAEPParameterSpec("SHA-256", "MGF1", MGF1ParameterSpec.SHA1, PSource.PSpecified.DEFAULT)
        }
        cipher.init(Cipher.WRAP_MODE, keyPair.public, parameters)
        keys(context).edit().putString(keyName, encode(cipher.wrap(key))).commit()
    }

    fun write(name: String, value: String) = write(name, value.toByteArray())

    fun write(name: String, value: ByteArray) {
        val iv = randomBytes(if (isVersion9) 16 else 12)
        val cipher = Cipher.getInstance(
            if (isVersion9) "AES/CBC/PKCS7Padding" else "AES/GCM/NoPadding",
        )
        val parameters: AlgorithmParameterSpec =
            if (isVersion9) IvParameterSpec(iv) else GCMParameterSpec(128, iv)
        cipher.init(Cipher.ENCRYPT_MODE, key, parameters)
        writeRaw(context, name, encode(iv + cipher.doFinal(value)))
    }

    /** As if the Keystore had lost the key. */
    fun loseKey() = KeyStore.getInstance("AndroidKeyStore").run {
        load(null)
        deleteEntry(alias)
    }

    companion object {
        private const val PREFIX = "VGhpcyBpcyB0aGUgcHJlZml4IGZvciBhIHNlY3VyZSBzdG9yYWdlCg_"

        fun values(context: Context): SharedPreferences =
            context.getSharedPreferences("FlutterSecureStorage", Context.MODE_PRIVATE)

        fun keys(context: Context): SharedPreferences =
            context.getSharedPreferences("FlutterSecureKeyStorage", Context.MODE_PRIVATE)

        fun writeRaw(context: Context, name: String, value: String) {
            values(context).edit().putString(PREFIX + name, value).commit()
        }

        fun rawValue(context: Context, name: String): String? =
            values(context).getString(PREFIX + name, null)

        /** With line breaks, like the plugin. */
        private fun encode(data: ByteArray) = Base64.encodeToString(data, Base64.DEFAULT)

        private fun randomBytes(size: Int) = ByteArray(size).also { SecureRandom().nextBytes(it) }
    }
}
