package com.boolaa.app

import android.content.Context
import android.content.res.Configuration
import androidx.test.core.app.ApplicationProvider
import com.boolaa.app.core.BoolaaJson
import com.boolaa.app.core.Poll
import com.boolaa.app.core.PollCodec
import com.boolaa.app.core.PollMerge
import com.boolaa.app.core.PollOption
import com.boolaa.app.core.PollRules
import com.boolaa.app.core.PollVote
import com.boolaa.app.core.PollVoteResult
import com.boolaa.app.core.SearchHit
import com.boolaa.app.core.SearchKind
import com.boolaa.app.core.SearchRules
import com.boolaa.app.core.UserFacingError
import com.boolaa.app.core.UserFacingError.Companion.classify
import com.boolaa.app.model.ChatMessage
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.w3c.dom.Element
import java.io.File
import java.time.Instant
import java.util.Locale
import javax.xml.parsers.DocumentBuilderFactory

/** Polls in chat (docs/boolaa-spec.md "Polls", 20261210100000_chat_polls.sql): pure rules, merging, parsing, errors. */
class PollsTest {
    private val me = "u-me"
    private val bob = "u-bob"
    private val carol = "u-carol"
    private val pizza = PollOption("o1", 0, "Pizza")
    private val sushi = PollOption("o2", 1, "Sushi")
    private val tacos = PollOption("o3", 2, "Tacos")
    private val single = Poll("p1", "m1", bob, "Dinner?", multiple = false, options = listOf(pizza, sushi, tacos))
    private val multi = single.copy(id = "p2", messageId = "m2", multiple = true)

    private fun vote(id: String, poll: String, option: String, user: String) = PollVote(id, poll, option, user)

    // Choices

    @Test fun single_choice_switches_and_takes_back() {
        assertEquals(setOf("o1"), PollRules.nextChoice(false, emptySet(), "o1"))
        // Tapping another option switches.
        assertEquals(setOf("o2"), PollRules.nextChoice(false, setOf("o1"), "o2"))
        // Tapping your current option takes the vote back.
        assertEquals(emptySet<String>(), PollRules.nextChoice(false, setOf("o1"), "o1"))
    }

    @Test fun multiple_choice_toggles_each_option() {
        val a = PollRules.nextChoice(true, emptySet(), "o1")
        assertEquals(setOf("o1"), a)
        val b = PollRules.nextChoice(true, a, "o3")
        assertEquals(setOf("o1", "o3"), b)
        assertEquals(setOf("o3"), PollRules.nextChoice(true, b, "o1"))
        assertEquals(emptySet<String>(), PollRules.nextChoice(true, setOf("o3"), "o3"))
    }

    // Vote merging

    @Test fun vote_result_replaces_my_rows_for_that_poll_only() {
        val rows = mapOf(
            "v1" to vote("v1", "p1", "o1", me),
            "v2" to vote("v2", "p1", "o2", bob),
            "v3" to vote("v3", "p2", "o1", me),
        )
        // Single-choice switch: o1 → o2 (the server returns my new row).
        val switched = PollMerge.applyMine(rows, "p1", me, listOf(PollVoteResult("v9", "o2")))
        assertEquals(setOf("v2", "v3", "v9"), switched.keys)
        assertEquals(PollVote("v9", "p1", "o2", me), switched["v9"])
        // Take the vote back: [] drops my rows of p1, keeps p2's.
        val back = PollMerge.applyMine(switched, "p1", me, emptyList())
        assertEquals(setOf("v2", "v3"), back.keys)
        // Multiple: the full new set.
        val many = PollMerge.applyMine(back, "p2", me, listOf(PollVoteResult("v3", "o1"), PollVoteResult("v4", "o3")))
        assertEquals(setOf("v2", "v3", "v4"), many.keys)
        // The same answer again changes nothing (same instance).
        assertSame(many, PollMerge.applyMine(many, "p2", me, listOf(PollVoteResult("v3", "o1"), PollVoteResult("v4", "o3"))))
    }

    @Test fun live_inserts_and_deletes_merge_by_id() {
        val v = vote("v1", "p1", "o1", bob)
        val one = PollMerge.addVote(emptyMap(), v)
        assertEquals(1, one.size)
        // The echo of a row we already hold (our own vote) changes nothing.
        assertSame(one, PollMerge.addVote(one, v))
        assertTrue(PollMerge.removeVote(one, "v1").isEmpty())
        // A DELETE for an id we don't hold changes nothing.
        assertSame(one, PollMerge.removeVote(one, "unknown"))
    }

    @Test fun replace_and_drop() {
        val rows = mapOf("v1" to vote("v1", "p1", "o1", bob), "v2" to vote("v2", "p2", "o1", bob))
        val replaced = PollMerge.replaceFor(rows, setOf("p1"), listOf(vote("v5", "p1", "o2", carol), vote("v6", "p3", "o1", carol)))
        assertEquals(setOf("v2", "v5"), replaced.keys)
        assertEquals(setOf("v2"), PollMerge.dropPoll(rows, "p1").keys)
        assertSame(rows, PollMerge.dropPoll(rows, "p9"))
    }

    @Test fun poll_updates_keep_options_and_close_once() {
        val polls = mapOf("m1" to single)
        val at = Instant.parse("2026-12-10T10:00:00Z")
        val closed = PollMerge.updatePoll(polls, single.copy(options = emptyList(), closedAt = at))
        assertEquals(at, closed["m1"]!!.closedAt)
        assertEquals(3, closed["m1"]!!.options.size)
        // Unknown polls are ignored; closing twice keeps the first time.
        assertSame(polls, PollMerge.updatePoll(polls, single.copy(id = "other")))
        assertSame(closed, PollMerge.closePoll(closed, "p1", at.plusSeconds(60)))
        assertEquals(at, PollMerge.closePoll(polls, "p1", at)["m1"]!!.closedAt)
    }

    @Test fun replace_polls_sorts_options_by_position() {
        val fetched = single.copy(options = listOf(tacos, pizza, sushi))
        val out = PollMerge.replacePolls(mapOf("m9" to multi), setOf("m1", "m9"), listOf(fetched))
        assertEquals(setOf("m1"), out.keys)
        assertEquals(listOf("o1", "o2", "o3"), out["m1"]!!.options.map { it.id })
    }

    // Tally

    @Test fun percentages_use_distinct_voters() {
        val votes = listOf(
            vote("a", "p2", "o1", me), vote("b", "p2", "o2", me),
            vote("c", "p2", "o1", bob), vote("d", "p2", "o1", carol),
        )
        val t = PollRules.tally(multi, votes, me)
        assertEquals(3, t.voters)
        assertEquals(listOf(3, 1, 0), t.options.map { it.count })
        // votes / distinct voters: 3/3, 1/3, 0/3.
        assertEquals(listOf(100, 33, 0), t.options.map { it.percent })
        assertEquals(setOf("o1", "o2"), t.mine)
        assertEquals(listOf(true, true, false), t.options.map { it.mine })
        assertEquals(listOf(me, bob, carol), t.options[0].voterIds)
    }

    @Test fun no_votes_means_zero_percent() {
        val t = PollRules.tally(single, emptyList(), me)
        assertEquals(0, t.voters)
        assertTrue(t.options.all { it.count == 0 && it.percent == 0 && !it.mine })
        assertEquals(0, PollRules.percent(0, 0))
        assertEquals(67, PollRules.percent(2, 3))
        assertEquals(40, PollRules.percent(2, 5))
    }

    @Test fun options_come_in_position_order_and_foreign_votes_are_ignored() {
        val shuffled = single.copy(options = listOf(tacos, sushi, pizza))
        val votes = listOf(vote("a", "p1", "o2", bob), vote("b", "p9", "o1", carol), vote("c", "p1", "zz", carol))
        val t = PollRules.tally(shuffled, votes, me)
        assertEquals(listOf("Pizza", "Sushi", "Tacos"), t.options.map { it.option.text })
        assertEquals(1, t.voters)
        assertEquals(100, t.options[1].percent)
    }

    @Test fun optimistic_overlay_replaces_my_votes() {
        val votes = listOf(vote("a", "p1", "o1", me), vote("b", "p1", "o1", bob))
        // Switch to sushi while the vote is in flight.
        val switching = PollRules.tally(single, votes, me, overlay = setOf("o2"))
        assertEquals(listOf(1, 1, 0), switching.options.map { it.count })
        assertEquals(setOf("o2"), switching.mine)
        assertEquals(2, switching.voters)
        // Taking it back: I no longer count as a voter.
        val back = PollRules.tally(single, votes, me, overlay = emptySet())
        assertEquals(1, back.voters)
        assertEquals(100, back.options[0].percent)
        assertTrue(back.mine.isEmpty())
    }

    // Composer

    @Test fun composer_adds_a_field_when_the_last_gets_text_up_to_ten() {
        var options = PollRules.initialOptions()
        assertEquals(listOf("", ""), options)
        options = PollRules.editOption(options, 0, "Pizza")
        assertEquals(2, options.size)
        options = PollRules.editOption(options, 1, "Sushi")
        assertEquals(listOf("Pizza", "Sushi", ""), options)
        repeat(20) { options = PollRules.editOption(options, options.lastIndex, "x$it") }
        assertEquals(PollRules.MAX_OPTIONS, options.size)
        assertEquals(80, PollRules.editOption(options, 0, "a".repeat(200))[0].length)
    }

    @Test fun options_are_removable_while_more_than_two_remain() {
        val two = listOf("Pizza", "")
        assertFalse(PollRules.canRemove(two))
        assertSame(two, PollRules.removeOption(two, 0))
        val three = listOf("Pizza", "Sushi", "")
        assertEquals(listOf("Pizza", ""), PollRules.removeOption(three, 1))
        // A full list that loses one gets its empty field back.
        val ten = List(10) { "o$it" }
        assertEquals(listOf("o0", "o1", "o2", "o3", "o4", "o5", "o6", "o7", "o8", ""), PollRules.removeOption(ten, 9))
    }

    @Test fun send_needs_a_question_and_two_different_options() {
        assertFalse(PollRules.canSend("", listOf("a", "b")))
        assertFalse(PollRules.canSend("   ", listOf("a", "b")))
        assertFalse(PollRules.canSend("Dinner?", listOf("Pizza", "")))
        assertFalse(PollRules.canSend("Dinner?", listOf("Pizza", " pizza ")))
        assertFalse(PollRules.canSend("Dinner?", listOf("Pizza", "Sushi"), busy = true))
        assertFalse(PollRules.canSend("q".repeat(201), listOf("Pizza", "Sushi")))
        assertTrue(PollRules.canSend(" Dinner? ", listOf(" Pizza ", "", "Sushi")))
        assertEquals(listOf("Pizza", "Sushi"), PollRules.cleanOptions(listOf(" Pizza ", "  ", "Sushi", "")))
    }

    // Previews

    @Test fun previews_put_the_chart_before_a_polls_question() {
        val poll = ChatMessage("m1", "b1", bob, "Pizza or sushi?", Instant.EPOCH, kind = ChatMessage.KIND_POLL)
        assertEquals("📊 Pizza or sushi?", PollRules.preview(poll))
        assertEquals("Hi", PollRules.preview(poll.copy(content = "Hi", kind = ChatMessage.KIND_TEXT)))
        // A deleted poll is no poll any more.
        assertFalse(poll.copy(deletedAt = Instant.EPOCH).isPoll)
        val hits = listOf(
            SearchHit(SearchKind.CHAT_MESSAGE, "m1", null, "Pizza or sushi?", bob, "Bob", Instant.EPOCH, null, emptyList()),
            SearchHit(SearchKind.CHAT_MESSAGE, "m2", null, "pizza tonight", bob, "Bob", Instant.EPOCH, null, emptyList()),
            SearchHit(SearchKind.EVENT, "m1", "Pizza", null, bob, "Bob", Instant.EPOCH, null, emptyList()),
        )
        assertEquals(listOf("m1", "m2"), SearchRules.chatIds(hits))
        assertEquals(listOf(true, false, false), SearchRules.markPolls(hits, setOf("m1")).map { it.isPoll })
    }

    // Parsing

    @Test fun parses_poll_rows_with_embedded_options() {
        val polls = PollCodec.polls(
            """[{"id":"p1","message_id":"m1","creator_id":"u1","question":"Dinner?","multiple":true,
               "closed_at":"2026-12-10T10:00:00.123456+00:00",
               "options":[{"id":"o2","position":1,"text":"Sushi"},{"id":"o1","position":0,"text":"Pizza"}]},
              {"id":"p2","message_id":"m2","creator_id":"u2","question":"Hike?","multiple":false,"closed_at":null,"options":[]}]"""
        )
        assertEquals(2, polls.size)
        assertTrue(polls[0].multiple)
        assertTrue(polls[0].isClosed)
        assertEquals(Instant.parse("2026-12-10T10:00:00.123456Z"), polls[0].closedAt)
        assertEquals(setOf("Pizza", "Sushi"), polls[0].options.map { it.text }.toSet())
        assertFalse(polls[1].isClosed)
        val votes = PollCodec.votes("""[{"id":"v1","poll_id":"p1","option_id":"o1","user_id":"u2"}]""")
        assertEquals(PollVote("v1", "p1", "o1", "u2"), votes.single())
    }

    @Test fun parses_rpc_answers() {
        assertEquals(listOf(PollVoteResult("v1", "o1"), PollVoteResult("v2", "o3")),
            PollCodec.voteResult("""[{"id":"v1","option_id":"o1"},{"id":"v2","option_id":"o3"}]"""))
        assertTrue(PollCodec.voteResult("[]").isEmpty())
        assertEquals("m1", PollCodec.created("""{"message_id":"m1","poll_id":"p1"}""").messageId)
        assertEquals("p1", PollCodec.created("""[{"message_id":"m1","poll_id":"p1"}]""").pollId)
        assertEquals(Instant.parse("2026-12-10T10:00:00Z"), PollCodec.closedAt("\"2026-12-10T10:00:00+00:00\""))
        assertNull(PollCodec.closedAt("null"))
    }

    @Test fun parses_realtime_records() {
        // Realtime timestamps look like "2026-12-10 10:00:00.4+00"; the poll record carries no options.
        val record = BoolaaJson.json.parseToJsonElement(
            """{"id":"p1","message_id":"m1","bubble_id":"b1","creator_id":"u1","question":"Dinner?","multiple":false,
               "closed_at":"2026-12-10 10:00:00.4+00","created_at":"2026-12-10 09:00:00+00"}"""
        ).jsonObject
        val poll = PollCodec.pollRecord(record)
        assertNotNull(poll)
        assertEquals(Instant.parse("2026-12-10T10:00:00.400Z"), poll!!.closedAt)
        assertTrue(poll.options.isEmpty())
        val v = PollCodec.voteRecord(BoolaaJson.json.parseToJsonElement(
            """{"id":"v1","poll_id":"p1","option_id":"o1","bubble_id":"b1","user_id":"u2","created_at":"2026-12-10 10:00:00+00"}"""
        ).jsonObject)
        assertEquals(PollVote("v1", "p1", "o1", "u2"), v)
        assertNull(PollCodec.voteRecord(JsonObject(emptyMap())))
    }

    @Test fun chat_messages_carry_their_kind() {
        val poll = BoolaaJson.json.decodeFromString(ChatMessage.serializer(),
            """{"id":"m1","bubble_id":"b1","sender_id":"u1","content":"Dinner?","created_at":"2026-12-10T10:00:00Z","kind":"poll"}""")
        assertTrue(poll.isPoll)
        // Rows from before the migration (and the offline cache) default to text.
        val text = BoolaaJson.json.decodeFromString(ChatMessage.serializer(),
            """{"id":"m2","bubble_id":"b1","sender_id":"u1","content":"Hi","created_at":"2026-12-10T10:00:00Z"}""")
        assertEquals(ChatMessage.KIND_TEXT, text.kind)
        assertFalse(text.isPoll)
    }

    // Errors

    @Test fun maps_poll_errors() {
        assertEquals(UserFacingError.INVALID_POLL, classify("invalid poll", "P0001"))
        assertEquals(UserFacingError.POLL_CLOSED, classify("poll closed", "P0001"))
        // The rest is the generic error ("invalid poll vote" must not read as "invalid poll").
        assertEquals(UserFacingError.GENERIC, classify("invalid poll vote", "P0001"))
        assertEquals(UserFacingError.GENERIC, classify("poll not found", "P0001"))
        assertEquals(UserFacingError.GENERIC, classify("only the poll creator can close it", "P0001"))
        assertEquals(UserFacingError.INVALID_POLL, classify(IllegalStateException("invalid poll")))
        assertEquals(R.string.error_invalid_poll, UserFacingError.INVALID_POLL.message)
        assertEquals(R.string.error_poll_closed, UserFacingError.POLL_CLOSED.message)
    }

    // Strings

    private val dirs = listOf("values", "values-ro", "values-fr", "values-es", "values-it")

    private fun parse(dir: String): Pair<Map<String, String>, Map<String, Map<String, String>>> {
        val doc = DocumentBuilderFactory.newInstance().newDocumentBuilder().parse(File("src/main/res/$dir/strings_polls.xml"))
        val sl = doc.getElementsByTagName("string")
        val strings = (0 until sl.length).associate { (sl.item(it) as Element).let { e -> e.getAttribute("name") to e.textContent } }
        val pl = doc.getElementsByTagName("plurals")
        val plurals = (0 until pl.length).associate { i ->
            val e = pl.item(i) as Element
            val items = e.getElementsByTagName("item")
            e.getAttribute("name") to (0 until items.length).associate { (items.item(it) as Element).let { x -> x.getAttribute("quantity") to x.textContent } }
        }
        return strings to plurals
    }

    @Test fun strings_in_all_five_languages() {
        val keys = setOf(
            "poll_button", "poll_new_title", "poll_question", "poll_question_placeholder", "poll_options", "poll_option_placeholder",
            "poll_remove_option", "poll_multiple", "poll_send", "poll_label", "poll_label_multiple", "poll_label_closed", "poll_closed",
            "poll_no_votes", "poll_close", "poll_close_confirm_title", "poll_close_confirm_body", "poll_votes_title",
            "poll_no_votes_option", "poll_you", "poll_selected", "poll_show_voters", "error_invalid_poll", "error_poll_closed",
        )
        for (dir in dirs) {
            val (strings, plurals) = parse(dir)
            assertEquals(dir, keys, strings.keys)
            assertTrue(dir, strings.values.none { it.isBlank() })
            assertEquals(dir, setOf("poll_votes", "poll_option_a11y"), plurals.keys)
            assertTrue(dir, strings.getValue("poll_option_placeholder").contains("%1\$d"))
            assertTrue(dir, strings.getValue("poll_remove_option").contains("%1\$d"))
            plurals.getValue("poll_option_a11y").values.forEach { v ->
                assertTrue("$dir $v", v.contains("%1\$s") && v.contains("%2\$d") && v.contains("%3\$d"))
            }
        }
        val en = parse("values").first
        assertEquals("Send poll", en["poll_send"])
        assertEquals("A poll needs a question and at least two different options.", en["error_invalid_poll"])
        assertEquals("This poll is closed.", en["error_poll_closed"])
        assertEquals("Sondaj închis", parse("values-ro").first["poll_closed"])
        assertEquals("Enviar encuesta", parse("values-es").first["poll_send"])
        assertEquals("Rimuovi l’opzione %1\$d", parse("values-it").first["poll_remove_option"])
        // French: a narrow no-break space (U+202F) before ? (as in the other French strings).
        val fr = parse("values-fr").first
        assertEquals("Fermer ce sondage\u202F?", fr["poll_close_confirm_title"])
        assertFalse(fr.values.any { Regex("[^ ][?!]").containsMatchIn(it) })
        // Romanian: one / few / other.
        assertEquals(setOf("one", "few", "other"), parse("values-ro").second.getValue("poll_votes").keys)
    }
}

/** The vote plurals resolved per locale (docs/i18n-glossary.md "Plurals"). */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], application = android.app.Application::class)
class PollPluralsTest {
    private fun ctx(tag: String): Context {
        val base: Context = ApplicationProvider.getApplicationContext()
        val config = Configuration(base.resources.configuration).apply { setLocale(Locale.forLanguageTag(tag)) }
        return base.createConfigurationContext(config)
    }

    private fun votes(tag: String, n: Int) = ctx(tag).resources.getQuantityString(R.plurals.poll_votes, n, n)

    @Test fun vote_counts_per_locale() {
        assertEquals("1 vote", votes("en", 1))
        assertEquals("3 votes", votes("en", 3))
        assertEquals("1 vot", votes("ro", 1))
        assertEquals("2 voturi", votes("ro", 2))
        assertEquals("19 voturi", votes("ro", 19))
        assertEquals("20 de voturi", votes("ro", 20))
        assertEquals("0 vote", votes("fr", 0))
        assertEquals("2 votes", votes("fr", 2))
        assertEquals("2 votos", votes("es", 2))
        assertEquals("1 voto", votes("it", 1))
        assertEquals("5 voti", votes("it", 5))
    }

    @Test fun option_reads_with_votes_and_percent() {
        val en = ctx("en").resources.getQuantityString(R.plurals.poll_option_a11y, 2, "Pizza", 2, 40)
        assertEquals("Pizza, 2 votes, 40 percent", en)
        val ro = ctx("ro").resources.getQuantityString(R.plurals.poll_option_a11y, 20, "Pizza", 20, 100)
        assertEquals("Pizza, 20 de voturi, 100 la sută", ro)
        assertEquals("No votes yet", ctx("en").getString(R.string.poll_no_votes))
        assertEquals("Votes", ctx("en").getString(R.string.poll_votes_title))
    }
}
