package com.bdayadev.oidc

import android.net.Uri
import android.util.Base64
import android.util.JsonReader
import android.util.JsonToken
import java.io.IOException
import java.io.StringReader

/**
 * What the flow in progress waits for: a link to [redirectUri] that answers the
 * request with this [state]. For a sign-in without a [state], only the address
 * is compared.
 */
internal class ExpectedRedirect(
    val redirectUri: Uri,
    val state: String?,
    val isSignIn: Boolean,
)

/**
 * Why a link does not answer the flow in progress. [reason] is all that is
 * reported about such a link; nothing in the link itself may be.
 */
internal enum class Mismatch(val reason: String) {
    /** It does not go to the redirect URI. */
    OTHER_ADDRESS("otherAddress"),

    /** Its `state` belongs to another request. */
    OTHER_STATE("otherState"),

    /** It has no `state` that can be read, or more than one. */
    NO_STATE("noState"),
}

/**
 * A link that reached the app as a redirect. Reading it never throws, whatever it
 * holds.
 *
 * It is taken apart as text, because [Uri] has no parameters for a link without
 * a slash after its scheme ("com.example.app:callback?code=") and throws when
 * asked for one.
 *
 * The rule for [mismatchWith]: a link is turned away only if it certainly does
 * not answer the flow. One that is turned away by mistake leaves the user in the
 * browser, while one that is let through by mistake is still checked by Dart.
 */
internal class RedirectLink(link: Uri) {
    private val address: Address
    private val query: Map<String, List<String>>
    private val fragment: Map<String, List<String>>

    init {
        val text = link.toString()
        val beforeFragment = text.substringBefore('#')
        address = Address.of(beforeFragment)
        query = parameters(beforeFragment.substringAfter('?', ""))
        fragment = parameters(text.substringAfter('#', ""))
    }

    /** The answer to a sign-in, in either of the places it can be in. */
    private val answers = listOf(query, fragment).map(::signInAnswer)

    fun hasParameter(name: String) = name in query || name in fragment

    /** Whether this link goes to [redirectUri], whatever it carries. */
    fun goesTo(redirectUri: Uri): Boolean = address == Address.of(redirectUri.toString())

    /**
     * Why this link does not answer the flow that waits for [expected]; null if
     * it does. For a link that comes while the browser is open: the flow goes on
     * after one that is turned away.
     */
    fun mismatchWith(expected: ExpectedRedirect): Mismatch? {
        if (!goesTo(expected.redirectUri)) return Mismatch.OTHER_ADDRESS
        val state = expected.state
        val isAnswer = when {
            state != null && answers.any { it.states.singleOrNull() == state } -> true
            // The state of a sign-out's answer is Dart's to check: a wrong one
            // makes logout() fail. Turned away here, the call would end as if
            // the user had closed the browser, and that signs them out.
            !expected.isSignIn -> !answersSignIn()
            // Providers leave the state out of an error, or empty, and Dart reports it.
            else -> state == null || answers.any { it.hasError && it.states.all(String::isEmpty) }
        }
        return when {
            isAnswer -> null
            answers.any { it.states.size == 1 } -> Mismatch.OTHER_STATE
            else -> Mismatch.NO_STATE
        }
    }

    /**
     * Whether this link carries what only the answer to a sign-in has. Sign-in
     * and sign-out can share one address, and a sign-in that no call waits for
     * any more can be answered while a sign-out is open.
     *
     * An error counts with a state only: that of a sign-out may come without.
     */
    private fun answersSignIn() = SIGN_IN_PARAMETERS.any(::hasParameter) ||
        answers.any { it.hasError && it.states.size == 1 }

    /**
     * Whether this link carries the [state] of a sign-in and goes to its
     * [redirectUri]. For a sign-in that no call waits for any more: its answer
     * is only of use with the state, by which Dart finds the sign-in.
     */
    fun carries(redirectUri: Uri, state: String): Boolean =
        answers.any { it.states.singleOrNull() == state } && goesTo(redirectUri)

    /** The part before the query, in the form Dart compares (`_isSameEndpoint`). */
    private data class Address(val scheme: String, val host: String, val port: Int, val path: String) {
        companion object {
            fun of(link: String): Address {
                val uri = Uri.parse(link.substringBefore('#').substringBefore('?'))
                val scheme = uri.scheme.orEmpty().lowercase()
                // Not Uri.getPort: it logs the text of a port it can't read.
                val port = uri.encodedAuthority.orEmpty().substringAfterLast('@')
                    .substringAfterLast(':', "").takeIf { ']' !in it }.orEmpty()
                val path = if (uri.isOpaque) uri.schemeSpecificPart else uri.path
                return Address(
                    scheme,
                    uri.host.orEmpty().lowercase(),
                    if (port.isEmpty()) DEFAULT_PORTS[scheme] ?: 0 else port.toIntOrNull() ?: -1,
                    // Servers that rebuild the address may add a slash.
                    path.orEmpty().removeSuffix("/"),
                )
            }
        }
    }

    /** What decides whether a sign-in's answer is the one waited for. */
    private class Answer(val states: List<String>, val hasError: Boolean)

    private companion object {
        const val STATE = "state"
        const val ERROR = "error"
        const val RESPONSE = "response"
        val SIGN_IN_PARAMETERS = listOf("code", "access_token", "id_token", RESPONSE)
        val DEFAULT_PORTS = mapOf("https" to 443, "http" to 80)
        val NOTHING = Answer(emptyList(), hasError = false)

        fun parameters(encoded: String): Map<String, List<String>> = encoded.split('&').filter(String::isNotEmpty)
            .groupBy({ decode(it.substringBefore('=')) }, { decode(it.substringAfter('=', "")) })

        // Puts a replacement character where the bytes are not UTF-8.
        fun decode(text: String): String = Uri.decode(text.replace('+', ' '))

        fun signInAnswer(parameters: Map<String, List<String>>): Answer {
            val responses = parameters[RESPONSE]
                ?: return Answer(parameters[STATE].orEmpty(), ERROR in parameters)
            // Next to a JWT, Dart uses none of the other parameters.
            return responses.singleOrNull()?.let(::signedAnswer) ?: NOTHING
        }

        /**
         * The claims of a JARM answer, which are not verified here: they only
         * tell whose answer it is, and Dart verifies it. Null if they can't be
         * read. An encrypted answer (five parts) can't, and Dart refuses it too:
         * see `_decodeJarmResponse` in oidc_core, and change both together.
         *
         * Read as a stream, because only the claims at the top level matter.
         */
        fun signedAnswer(jwt: String): Answer? {
            val parts = jwt.split('.', limit = 4)
            if (parts.size != 3) return null
            return try {
                val claims = String(Base64.decode(parts[1], Base64.URL_SAFE), Charsets.UTF_8)
                JsonReader(StringReader(claims)).use(::readClaims)
            } catch (_: IllegalArgumentException) { // Base64, and a number that is none
                null
            } catch (_: IllegalStateException) { // not the type asked for
                null
            } catch (_: IOException) { // not JSON
                null
            }
        }

        fun readClaims(reader: JsonReader): Answer? {
            val states = mutableListOf<String>()
            var hasError = false
            reader.beginObject()
            while (reader.hasNext()) {
                when (reader.nextName()) {
                    STATE -> {
                        if (reader.peek() != JsonToken.STRING) return null
                        states += reader.nextString()
                    }
                    ERROR -> {
                        hasError = true
                        reader.skipValue()
                    }
                    else -> reader.skipValue()
                }
            }
            reader.endObject()
            return Answer(states, hasError)
        }
    }
}
