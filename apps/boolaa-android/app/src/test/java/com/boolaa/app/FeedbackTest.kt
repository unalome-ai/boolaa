package com.boolaa.app

import com.boolaa.app.core.Feedback
import com.boolaa.app.core.FeedbackKind
import com.boolaa.app.core.UserFacingError
import com.boolaa.app.core.UserFacingError.Companion.classify
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.w3c.dom.Element
import java.io.File
import javax.xml.parsers.DocumentBuilderFactory

/** Settings → Send feedback (docs/boolaa-spec.md "Send feedback", 20261207100000_feedback.sql). */
class FeedbackTest {
    @Test fun payload_matches_the_table() {
        val p = Feedback.payload(FeedbackKind.IDEA, "  dark mode please \n", "1.5 (6)", "ro", "Google Pixel 8 Android 15", "b1")
        assertEquals(setOf("kind", "message", "platform", "app_version", "locale", "device", "bubble_id"), p.keys)
        assertEquals("idea", p["kind"]!!.jsonPrimitive.content)
        assertEquals("dark mode please", p["message"]!!.jsonPrimitive.content)
        assertEquals("android", p["platform"]!!.jsonPrimitive.content)
        assertEquals("1.5 (6)", p["app_version"]!!.jsonPrimitive.content)
        assertEquals("ro", p["locale"]!!.jsonPrimitive.content)
        assertEquals("Google Pixel 8 Android 15", p["device"]!!.jsonPrimitive.content)
        assertEquals("b1", p["bubble_id"]!!.jsonPrimitive.content)
        assertEquals("problem", Feedback.payload(FeedbackKind.PROBLEM, "x", "v", "en", "d", null)["kind"]!!.jsonPrimitive.content)
        assertEquals(JsonNull, Feedback.payload(FeedbackKind.PROBLEM, "x", "v", "en", "d", null)["bubble_id"])
    }

    @Test fun lengths_stay_within_the_checks() {
        val p = Feedback.payload(FeedbackKind.PROBLEM, "a".repeat(5000), "v".repeat(50), "x".repeat(20), "d".repeat(200), null)
        assertEquals(4000, p["message"]!!.jsonPrimitive.content.length)
        assertEquals(40, p["app_version"]!!.jsonPrimitive.content.length)
        assertEquals(16, p["locale"]!!.jsonPrimitive.content.length)
        assertEquals(120, p["device"]!!.jsonPrimitive.content.length)
    }

    @Test fun app_version_and_device_strings() {
        assertEquals("1.5 (6)", Feedback.appVersion("1.5", 6))
        assertEquals("samsung SM-S918B Android 14", Feedback.device("samsung", "SM-S918B", "14"))
        assertEquals(120, Feedback.device("M".repeat(100), "X".repeat(100), "15").length)
        assertTrue(Feedback.device("M".repeat(100), "X".repeat(100), "15").startsWith("M".repeat(100) + " X"))
    }

    @Test fun send_and_counter_rules() {
        assertFalse(Feedback.canSend("", busy = false))
        assertFalse(Feedback.canSend("   \n", busy = false))
        assertFalse(Feedback.canSend("hi", busy = true))
        assertTrue(Feedback.canSend("hi", busy = false))
        assertFalse(Feedback.showsCounter(100))
        assertTrue(Feedback.showsCounter(3500))
        assertTrue(Feedback.showsCounter(4000))
    }

    @Test fun too_many_feedback_maps_to_the_rate_limit_text() {
        assertEquals(UserFacingError.TOO_MANY_FEEDBACK, classify("too many feedback", "54000"))
        assertEquals(R.string.feedback_too_many, UserFacingError.TOO_MANY_FEEDBACK.message)
        // Check violations (23514) fall back to the generic error.
        assertNull(classify("new row for relation \"feedback\" violates check constraint \"feedback_message_check\"", "23514"))
        assertEquals(UserFacingError.GENERIC, classify(IllegalStateException("new row for relation \"feedback\" violates check constraint")))
    }

    /** The text as Android shows it (the apostrophe escape removed). */
    private fun strings(dir: String): Map<String, String> {
        val doc = DocumentBuilderFactory.newInstance().newDocumentBuilder().parse(File("src/main/res/$dir/strings_feedback.xml"))
        val nodes = doc.getElementsByTagName("string")
        return (0 until nodes.length).associate { (nodes.item(it) as Element).let { e -> e.getAttribute("name") to e.textContent.replace("\\'", "'") } }
    }

    @Test fun strings_in_all_five_languages() {
        val keys = setOf(
            "feedback_row", "feedback_row_hint", "feedback_title", "feedback_kind_problem", "feedback_kind_idea",
            "feedback_placeholder_problem", "feedback_placeholder_idea", "feedback_note", "feedback_send", "feedback_thanks", "feedback_too_many",
        )
        for (dir in listOf("values", "values-ro", "values-fr", "values-es", "values-it")) {
            val s = strings(dir)
            assertEquals(dir, keys, s.keys)
            assertTrue(dir, s.values.none { it.isBlank() })
        }
        assertEquals("Thanks! We read every message.", strings("values")["feedback_thanks"])
        assertEquals("You've sent a lot of feedback in the last hour. Try again later.", strings("values")["feedback_too_many"])
        assertEquals("Mulțumim! Citim fiecare mesaj.", strings("values-ro")["feedback_thanks"])
        assertEquals("¡Gracias! Leemos todos los mensajes.", strings("values-es")["feedback_thanks"])
        assertEquals("Hai inviato molti feedback nell'ultima ora. Riprova più tardi.", strings("values-it")["feedback_too_many"])
        // French: a narrow no-break space (U+202F) before ? and !.
        val fr = strings("values-fr")
        assertEquals("Merci ! On lit chaque message.", fr["feedback_thanks"])
        assertEquals("Que s'est-il passé ? À quoi t'attendais-tu ?", fr["feedback_placeholder_problem"])
        assertFalse(fr.values.any { Regex("[^ ][?!]").containsMatchIn(it) })
    }
}
