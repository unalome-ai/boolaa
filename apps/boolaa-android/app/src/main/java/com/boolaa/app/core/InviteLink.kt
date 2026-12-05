package com.boolaa.app.core

import com.google.zxing.BarcodeFormat
import com.google.zxing.EncodeHintType
import com.google.zxing.common.BitMatrix
import com.google.zxing.qrcode.QRCodeWriter
import com.google.zxing.qrcode.decoder.ErrorCorrectionLevel
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import java.net.URI
import java.net.URLDecoder
import java.net.URLEncoder

/**
 * Invite links (docs/boolaa-spec.md, "Invite links"): `https://boolaa.ro/join/CODE[?from=Name]`, where CODE is the bubble's
 * invite code and `from` the sharer's first name (a display label only). Opening one only shows a preview; joining still goes through request_to_join and the members' vote.
 */
object InviteLink {
    const val HOST = "boolaa.ro"
    private val HOSTS = setOf(HOST, "www.$HOST")
    /** Custom schemes, used when the App Link isn't verified: the legacy `boolaa://` and the auth scheme. */
    private val SCHEMES = setOf("boolaa", Backend.AUTH_SCHEME)

    /** Uppercase, without spaces, dashes or anything else that isn't a letter or digit (as normalize_invite_code). */
    fun normalize(code: String): String = code.filter { it.isLetterOrDigit() && it.code < 128 }.uppercase()

    /** A normalised code of 4-32 ASCII letters and digits, or null. */
    fun validCode(raw: String): String? = normalize(raw).takeIf { it.length in 4..32 }

    /** Longest inviter name carried in (or read from) a link's `from` query. */
    const val MAX_FROM = 30

    /**
     * Always the production host, so shared links work for everyone. [from] is the sharer's first name
     * ([firstName]); the link gets `?from=<name>` (URL-encoded) only when it isn't empty.
     */
    fun url(code: String, from: String? = null): String {
        val base = "https://$HOST/join/${normalize(code)}"
        val name = sanitizeFrom(from) ?: return base
        return "$base?from=" + URLEncoder.encode(name, "UTF-8").replace("+", "%20")
    }

    /** The sharer's first name for [url]: the profile name trimmed, its first word, at most [MAX_FROM] characters. */
    fun firstName(profileName: String?): String? =
        profileName?.trim()?.split(Regex("\\s+"))?.firstOrNull()?.let(::capped)?.takeIf { it.isNotEmpty() }

    /**
     * A `from` value made safe to show: trimmed, whitespace collapsed, control characters dropped, at most
     * [MAX_FROM] characters; null when nothing is left. A display label only: anyone can edit a link.
     */
    fun sanitizeFrom(raw: String?): String? {
        if (raw == null) return null
        val cleaned = buildString {
            raw.codePoints().forEach { cp ->
                when {
                    Character.isWhitespace(cp) || Character.isSpaceChar(cp) -> append(' ')
                    Character.getType(cp).toByte() in HIDDEN_TYPES -> Unit
                    else -> appendCodePoint(cp)
                }
            }
        }.trim().replace(Regex(" +"), " ")
        return capped(cleaned).trim().takeIf { it.isNotEmpty() }
    }

    /** Control, format (bidi overrides, zero-width), private-use and unpaired surrogate characters. */
    private val HIDDEN_TYPES = setOf(Character.CONTROL, Character.FORMAT, Character.PRIVATE_USE, Character.SURROGATE, Character.UNASSIGNED)

    /** At most [MAX_FROM] code points, never splitting a surrogate pair. */
    private fun capped(s: String): String =
        if (s.codePointCount(0, s.length) <= MAX_FROM) s else s.substring(0, s.offsetByCodePoints(0, MAX_FROM))

    /** An opened invite link: its code and the inviter's (sanitised) first name, if the link carried one. */
    data class Opened(val code: String, val from: String? = null)

    /** [parse] plus the `from` query (`/join/CODE?from=Ana`). */
    fun parseLink(link: String?): Opened? {
        val code = parse(link) ?: return null
        val query = link!!.trim().substringBefore('#').substringAfter('?', "")
        val from = query.split('&').firstNotNullOfOrNull { part ->
            val (key, value) = part.split('=', limit = 2).let { it[0] to it.getOrNull(1) }
            if (key == "from" && value != null) runCatching { URLDecoder.decode(value, "UTF-8") }.getOrNull() else null
        }
        return Opened(code, sanitizeFrom(from))
    }

    /**
     * The invite code in an opened link, or null if it isn't an invite:
     * `https://(www.)boolaa.ro/join/CODE[/][?…]`, `boolaa://join/CODE`, `ro.boolaa.app://join/CODE`.
     */
    fun parse(link: String?): String? {
        if (link.isNullOrBlank()) return null
        val trimmed = link.trim()
        // A malformed query (a bad %-escape) doesn't hide the code: retry without the query and fragment.
        val uri = runCatching { URI(trimmed) }.getOrNull()
            ?: runCatching { URI(trimmed.substringBefore('#').substringBefore('?')) }.getOrNull() ?: return null
        val scheme = uri.scheme?.lowercase() ?: return null
        val host = uri.host?.lowercase()
        // Decoded path: percent-escapes must not turn into code characters ("%F0…" is not "F0…").
        val segments = (uri.path ?: "").split('/').filter { it.isNotEmpty() }
        val code = when {
            scheme == "https" && host in HOSTS && segments.size == 2 && segments[0] == "join" -> segments[1]
            scheme in SCHEMES && host == "join" && segments.size == 1 -> segments[0]
            else -> return null
        }
        if (uri.port != -1 && scheme == "https") return null
        return validCode(code)
    }

    /** QR modules for [url] (medium error correction, 2-module quiet zone). Rendered by the settings dialog. */
    fun qrMatrix(url: String): BitMatrix =
        QRCodeWriter().encode(url, BarcodeFormat.QR_CODE, 0, 0, mapOf(
            EncodeHintType.ERROR_CORRECTION to ErrorCorrectionLevel.M,
            EncodeHintType.MARGIN to 2,
            EncodeHintType.CHARACTER_SET to "UTF-8",
        ))
}

/** One row of `get_invite_preview(p_code)`; no row means the code matches no bubble. */
@Serializable
data class InvitePreview(
    /** Set only when the caller is already a member (to switch to it). */
    @SerialName("bubble_id") val bubbleId: String? = null,
    val name: String,
    val logo: String? = null,
    @SerialName("member_count") val memberCount: Int,
    @SerialName("max_size") val maxSize: Int,
    val status: String,
) {
    enum class Status { MEMBER, PENDING, FULL, OPEN }

    val kind: Status
        get() = when (status) {
            "member" -> Status.MEMBER
            "pending" -> Status.PENDING
            "full" -> Status.FULL
            else -> Status.OPEN
        }
}
