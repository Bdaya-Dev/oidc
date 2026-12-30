package com.bdayadev.oidc.store

import android.security.keystore.KeyGenParameterSpec
import java.io.InputStream
import java.io.OutputStream
import java.security.Key
import java.security.KeyPair
import java.security.KeyPairGenerator
import java.security.KeyPairGeneratorSpi
import java.security.KeyStoreSpi
import java.security.Provider
import java.security.SecureRandom
import java.security.Security
import java.security.cert.Certificate
import java.security.spec.AlgorithmParameterSpec
import java.util.Collections
import java.util.Date
import java.util.Enumeration
import javax.crypto.KeyGeneratorSpi
import javax.crypto.SecretKey
import javax.crypto.spec.SecretKeySpec

/** Puts a Keystore in memory, because Robolectric has none. */
internal fun prepareKeystore() {
    MemoryKeystore.keys.clear()
    MemoryKeystore.failure = null
    // Every time, because Robolectric can load all classes again, but the list of
    // providers belongs to the JVM.
    for (provider in listOf(MemoryKeystoreProvider(), BcWorkaroundProvider())) {
        Security.removeProvider(provider.name)
        Security.addProvider(provider)
    }
}

/** In bits. */
internal fun keySizeOf(key: SecretKey): Int = key.encoded.size * 8

/** What the Keystore holds, and how the next look for a key fails. */
internal object MemoryKeystore {
    val keys = mutableMapOf<String, Key>()
    var failure: Exception? = null
}

private class MemoryKeystoreProvider : Provider("AndroidKeyStore", 1.0, "In memory") {
    init {
        put("KeyStore.AndroidKeyStore", MemoryKeyStoreSpi::class.java.name)
        put("KeyGenerator.AES", MemoryKeyGenerator::class.java.name)
        put("KeyPairGenerator.RSA", MemoryKeyPairGenerator::class.java.name)
    }
}

/** The real one also takes the keys of Bouncy Castle. */
private class BcWorkaroundProvider :
    Provider("AndroidKeyStoreBCWorkaround", 1.0, "RSA by Bouncy Castle") {
    init {
        put(
            "Cipher.RSA",
            "org.bouncycastle.jcajce.provider.asymmetric.rsa.CipherSpi\$NoPadding",
        )
    }
}

internal class MemoryKeyGenerator : KeyGeneratorSpi() {
    private lateinit var spec: KeyGenParameterSpec

    override fun engineInit(params: AlgorithmParameterSpec, random: SecureRandom?) {
        spec = params as KeyGenParameterSpec
    }

    override fun engineInit(random: SecureRandom?): Unit = throw UnsupportedOperationException()

    override fun engineInit(keysize: Int, random: SecureRandom?): Unit =
        throw UnsupportedOperationException()

    override fun engineGenerateKey(): SecretKey {
        val secret = ByteArray(spec.keySize / 8).also { SecureRandom().nextBytes(it) }
        return SecretKeySpec(secret, "AES").also { MemoryKeystore.keys[spec.keystoreAlias] = it }
    }
}

internal class MemoryKeyPairGenerator : KeyPairGeneratorSpi() {
    private lateinit var alias: String

    override fun initialize(params: AlgorithmParameterSpec, random: SecureRandom?) {
        alias = (params as KeyGenParameterSpec).keystoreAlias
    }

    override fun initialize(keysize: Int, random: SecureRandom?): Unit =
        throw UnsupportedOperationException()

    override fun generateKeyPair(): KeyPair =
        KeyPairGenerator.getInstance("RSA", "BC").run {
            initialize(2048)
            generateKeyPair().also { MemoryKeystore.keys[alias] = it.private }
        }
}

internal class MemoryKeyStoreSpi : KeyStoreSpi() {
    override fun engineGetKey(alias: String, password: CharArray?): Key? {
        MemoryKeystore.failure?.let { throw it }
        return MemoryKeystore.keys[alias]
    }

    override fun engineLoad(stream: InputStream?, password: CharArray?) = Unit

    override fun engineAliases(): Enumeration<String> =
        Collections.enumeration(MemoryKeystore.keys.keys.toList())

    /** Like the real one, which reports a failure as "no such key". */
    override fun engineContainsAlias(alias: String) =
        MemoryKeystore.failure == null && alias in MemoryKeystore.keys

    override fun engineDeleteEntry(alias: String) {
        MemoryKeystore.keys.remove(alias)
    }

    override fun engineSize() = MemoryKeystore.keys.size

    override fun engineIsKeyEntry(alias: String) = engineContainsAlias(alias)

    override fun engineIsCertificateEntry(alias: String) = false

    override fun engineGetCertificateChain(alias: String): Array<Certificate>? = null

    override fun engineGetCertificate(alias: String): Certificate? = null

    override fun engineGetCreationDate(alias: String): Date? = null

    override fun engineGetCertificateAlias(cert: Certificate?): String? = null

    override fun engineSetKeyEntry(
        alias: String,
        key: Key?,
        password: CharArray?,
        chain: Array<Certificate>?,
    ): Unit = throw UnsupportedOperationException()

    override fun engineSetKeyEntry(alias: String, key: ByteArray?, chain: Array<Certificate>?): Unit =
        throw UnsupportedOperationException()

    override fun engineSetCertificateEntry(alias: String, cert: Certificate?): Unit =
        throw UnsupportedOperationException()

    override fun engineStore(stream: OutputStream?, password: CharArray?): Unit =
        throw UnsupportedOperationException()
}
