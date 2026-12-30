package com.bdayadev.oidc.store

import android.security.keystore.KeyInfo
import javax.crypto.SecretKey
import javax.crypto.SecretKeyFactory

/** The emulator has the real Keystore. */
internal fun prepareKeystore() = Unit

/** In bits. The Keystore tells the size, but never the key. */
internal fun keySizeOf(key: SecretKey): Int {
    val factory = SecretKeyFactory.getInstance(key.algorithm, ANDROID_KEYSTORE)
    return (factory.getKeySpec(key, KeyInfo::class.java) as KeyInfo).keySize
}
