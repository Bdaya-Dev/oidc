package com.bdayadev.oidc

import android.content.Context
import android.net.Uri
import android.util.AtomicFile
import android.util.Log
import org.json.JSONException
import org.json.JSONObject
import java.io.File
import java.io.FileNotFoundException
import java.io.FileOutputStream
import java.io.IOException
import kotlin.math.abs

/**
 * What has to outlive the app's process while a sign-in is open in the browser:
 * which sign-ins are open, and the redirects that answered one of them when no
 * flow was waiting any more.
 *
 * A sign-in is listed from before its browser opens until it ends, so one that
 * is still listed in a new process was interrupted, and one that the app
 * cancelled, that timed out or that the user closed is not listed. Only the
 * redirect of a listed sign-in is kept, and it ends that sign-in.
 *
 * A redirect can carry an authorization code, so it is kept in the app's
 * private storage, in [Context.getNoBackupFilesDir], which no backup or device
 * transfer copies whatever rules the app sets. It is deleted when Dart says so
 * ([forget]) and after [MAX_AGE_MS] otherwise, and never logged.
 *
 * Holds no state of its own: every call reads the file, and writes it back when
 * something changed or expired. Calls must come from one background thread.
 */
internal class InterruptedSignInStore(context: Context) {
    private val file = AtomicFile(File(context.noBackupFilesDir, FILE_NAME))

    /**
     * The redirects are listed under the `state` of the sign-in they answer, the
     * open sign-ins under their key. Both by insertion, oldest first.
     */
    private class Content(
        val redirects: MutableMap<String, JSONObject>,
        val openSignIns: MutableMap<String, JSONObject>,
    )

    /** What a change returned, and whether the file has it. */
    private class Edited<T>(val result: T, val isSaved: Boolean)

    /** The kept redirects by the `state` of the sign-in they answer, oldest first. */
    fun redirects(): Map<String, String> = edit { redirects.mapValues { it.value.optString(REDIRECT) } }.result

    /**
     * Ends the sign-ins that sent one of [states], and deletes the redirects
     * that answered one. Returns the states that had a redirect, or null if the
     * file still has them. So of several callers, only one gets a redirect.
     */
    fun forget(states: Set<String>): Set<String>? = edit {
        openSignIns.values.removeAll { it.optString(STATE) in states }
        states.filterTo(mutableSetOf()) { redirects.remove(it) != null }
    }.run { if (isSaved) result else null }

    /** The keys of the sign-ins that have not ended. */
    fun openSignIns(): Set<String> = edit { openSignIns.keys.toSet() }.result

    /**
     * Lists the sign-in [key], which sent [state] and waits for a redirect to
     * [redirectUri]. It counts as ended after [timeoutMs], its own timeout,
     * whether or not its process lives that long, and after [MAX_AGE_MS] at
     * the latest.
     */
    fun open(key: String, redirectUri: String, state: String, timeoutMs: Long?) {
        val entry = entry(minOf(timeoutMs ?: MAX_AGE_MS, MAX_AGE_MS))
            .put(REDIRECT_URI, redirectUri)
            .put(STATE, state)
        edit { openSignIns[key] = entry }
    }

    fun close(key: String) {
        edit { openSignIns.remove(key) }
    }

    /**
     * Ends the sign-in [key], whose tab returned [redirect], and keeps the
     * redirect if the sign-in was still open and this is its answer. Returns
     * whether it was kept. One write does both, so a kill in between loses
     * neither. If it fails, the sign-in stays listed as open.
     */
    fun answer(key: String, redirect: Uri): Boolean {
        val link = RedirectLink(redirect)
        return edit {
            val signIn = openSignIns.remove(key)
            signIn != null && link.answers(signIn) && keep(redirect.toString(), of = signIn)
        }.run { result && isSaved }
    }

    /**
     * The same for a [redirect] that names no key. It answers the open sign-in
     * whose `redirect_uri` it goes to and whose `state` it carries. Sign-ins in
     * [except] are not considered.
     */
    fun answer(redirect: Uri, except: Set<String>): Boolean {
        val link = RedirectLink(redirect)
        return edit {
            val key = openSignIns.entries
                .firstOrNull { (key, signIn) -> key !in except && link.answers(signIn) }?.key
            val signIn = key?.let { openSignIns.remove(it) }
            signIn != null && keep(redirect.toString(), of = signIn)
        }.run { result && isSaved }
    }

    private fun RedirectLink.answers(signIn: JSONObject) =
        carries(Uri.parse(signIn.optString(REDIRECT_URI)), signIn.optString(STATE))

    /** Keeps [redirect] as the answer of the sign-in [of]. */
    private fun Content.keep(redirect: String, of: JSONObject): Boolean {
        if (redirect.length > MAX_REDIRECT_LENGTH) {
            Log.w(TAG, "Ignored a redirect of ${redirect.length} characters")
            return false
        }
        redirects[of.optString(STATE)] = entry(MAX_AGE_MS).put(REDIRECT, redirect)
        return true
    }

    private fun entry(maxAgeMs: Long) =
        JSONObject().put(STORED_AT, System.currentTimeMillis()).put(MAX_AGE, maxAgeMs)

    private fun <T> edit(change: Content.() -> T): Edited<T> {
        val before = load()
        val content = Content(
            unexpired(before.optJSONObject(REDIRECTS)),
            unexpired(before.optJSONObject(OPEN_SIGN_INS)),
        )
        val result = content.change()
        val after = JSONObject()
        for ((name, entries) in listOf(REDIRECTS to content.redirects, OPEN_SIGN_INS to content.openSignIns)) {
            // The newest are kept: the sign-in the user is busy with is one.
            val kept = entries.entries.drop(maxOf(0, entries.size - MAX_ENTRIES))
            if (kept.isNotEmpty()) {
                after.put(name, JSONObject().apply { kept.forEach { put(it.key, it.value) } })
            }
        }
        return Edited(result, isSaved = after.toString() == before.toString() || save(after))
    }

    private fun unexpired(section: JSONObject?): MutableMap<String, JSONObject> {
        val now = System.currentTimeMillis()
        val entries = LinkedHashMap<String, JSONObject>()
        for (key in section?.keys() ?: return entries) {
            val entry = section.optJSONObject(key) ?: continue
            // Either way round: the clock may have been set back meanwhile.
            if (abs(now - entry.optLong(STORED_AT)) < entry.optLong(MAX_AGE)) entries[key] = entry
        }
        return entries
    }

    private fun load(): JSONObject = try {
        JSONObject(String(file.readFully(), Charsets.UTF_8))
    } catch (_: FileNotFoundException) {
        JSONObject()
    } catch (e: IOException) {
        unreadable(e)
    } catch (e: JSONException) {
        unreadable(e)
    }

    // Only the type is logged: a JSON error quotes the text it failed on.
    private fun unreadable(e: Exception): JSONObject {
        Log.w(TAG, "Could not read the interrupted sign-ins: ${e.javaClass.simpleName}")
        file.delete()
        return JSONObject()
    }

    /** Returns whether the file has [content]. If not, it has what it had before. */
    private fun save(content: JSONObject): Boolean {
        if (content.length() == 0) {
            file.delete()
            return !file.baseFile.exists()
        }
        val bytes = content.toString().toByteArray(Charsets.UTF_8)
        var stream: FileOutputStream? = null
        return try {
            stream = file.startWrite()
            stream.write(bytes)
            file.finishWrite(stream)
            // It only logs when it could not replace the file.
            file.readFully().contentEquals(bytes)
        } catch (e: IOException) {
            file.failWrite(stream)
            Log.w(TAG, "Could not store the interrupted sign-ins: ${e.javaClass.simpleName}")
            false
        }
    }

    companion object {
        internal const val FILE_NAME = "com.bdayadev.oidc.interrupted.json"
        private const val TAG = "OidcPlugin"
        private const val REDIRECTS = "redirects"
        private const val OPEN_SIGN_INS = "openSignIns"
        private const val STORED_AT = "storedAt"
        private const val MAX_AGE = "maxAgeMs"
        private const val REDIRECT = "redirect"
        private const val REDIRECT_URI = "redirectUri"
        private const val STATE = "state"
        internal const val MAX_ENTRIES = 8

        // Room for a JARM response, whose JWT is the whole answer of the provider.
        internal const val MAX_REDIRECT_LENGTH = 32 * 1024

        // Dart forgets the sign-in itself after the same time.
        internal const val MAX_AGE_MS = 24 * 60 * 60 * 1000L
    }
}
