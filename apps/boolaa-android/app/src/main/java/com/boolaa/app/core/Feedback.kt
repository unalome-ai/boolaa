package com.boolaa.app.core

import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put

/** Settings → "Send feedback" (docs/boolaa-spec.md "Send feedback", 20261207100000_feedback.sql). */
enum class FeedbackKind(val wire: String) { PROBLEM("problem"), IDEA("idea") }

object Feedback {
    /** The `message` check: 1–4000 characters after trimming. */
    const val MESSAGE_MAX = 4000
    /** The counter shows from here on ("a counter near the limit"). */
    const val COUNTER_FROM = 3500
    const val APP_VERSION_MAX = 40
    const val LOCALE_MAX = 16
    const val DEVICE_MAX = 120

    fun showsCounter(length: Int): Boolean = length >= COUNTER_FROM

    fun canSend(message: String, busy: Boolean): Boolean = !busy && message.isNotBlank()

    /** `"1.5 (6)"`: versionName and versionCode. */
    fun appVersion(versionName: String, versionCode: Int): String = "$versionName ($versionCode)".take(APP_VERSION_MAX)

    /** `"Google Pixel 8 Android 15"`: manufacturer, model and Android version, cut to 120. */
    fun device(manufacturer: String?, model: String?, release: String?): String =
        "${manufacturer.orEmpty()} ${model.orEmpty()} Android ${release.orEmpty()}".trim().take(DEVICE_MAX)

    /** The insert body; `user_id` defaults to `auth.uid()` on the server. */
    fun payload(kind: FeedbackKind, message: String, appVersion: String, locale: String, device: String, bubbleId: String?): JsonObject =
        buildJsonObject {
            put("kind", kind.wire)
            put("message", message.trim().take(MESSAGE_MAX))
            put("platform", "android")
            put("app_version", appVersion.take(APP_VERSION_MAX))
            put("locale", locale.take(LOCALE_MAX))
            put("device", device.take(DEVICE_MAX))
            put("bubble_id", bubbleId?.let(::JsonPrimitive) ?: JsonNull)
        }
}
