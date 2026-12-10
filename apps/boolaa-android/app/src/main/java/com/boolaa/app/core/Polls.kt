package com.boolaa.app.core

import android.util.Log
import com.boolaa.app.model.ChatMessage
import com.boolaa.app.model.Timestamp
import io.github.jan.supabase.postgrest.query.filter.FilterOperator
import io.github.jan.supabase.realtime.PostgresAction
import io.github.jan.supabase.realtime.RealtimeChannel
import io.github.jan.supabase.realtime.postgresChangeFlow
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonPrimitive
import java.time.Instant
import kotlin.math.roundToInt

// Polls in chat (docs/boolaa-spec.md "Polls", 20261210100000_chat_polls.sql). A poll is a chat message
// (`kind = 'poll'`, content = the question); its options and votes live in `polls`, `poll_options`, `poll_votes`.

/** One row of `poll_options` (never changes after creation). */
@Serializable
data class PollOption(val id: String, val position: Int = 0, val text: String = "")

/** One row of `polls`, with its options embedded (`options:poll_options(id, position, text)`). */
@Serializable
data class Poll(
    val id: String,
    @SerialName("message_id") val messageId: String,
    @SerialName("creator_id") val creatorId: String,
    val question: String = "",
    val multiple: Boolean = false,
    @SerialName("closed_at") val closedAt: Timestamp? = null,
    val options: List<PollOption> = emptyList(),
) {
    val isClosed: Boolean get() = closedAt != null
}

/** One row of `poll_votes`: one per (user, option). */
@Serializable
data class PollVote(
    val id: String,
    @SerialName("poll_id") val pollId: String,
    @SerialName("option_id") val optionId: String,
    @SerialName("user_id") val userId: String,
)

/** An element of `vote_poll`'s answer: the caller's votes after the call. */
@Serializable
data class PollVoteResult(val id: String, @SerialName("option_id") val optionId: String)

/** `create_poll`'s answer. */
@Serializable
data class PollCreated(@SerialName("message_id") val messageId: String, @SerialName("poll_id") val pollId: String)

/** One option as shown: its votes, its share of the voters and whether the reader picked it. */
data class OptionTally(val option: PollOption, val count: Int, val percent: Int, val mine: Boolean, val voterIds: List<String>)

/** A poll as shown: options in position order and the number of distinct voters. */
data class PollTally(val options: List<OptionTally>, val voters: Int, val mine: Set<String>)

/** Pure poll rules (unit-tested): previews, the composer, choices and the tally. */
object PollRules {
    /** Home, widget and search put this in front of a poll's question. */
    const val PREFIX = "📊 "
    const val QUESTION_MAX = 200
    const val OPTION_MAX = 80
    const val MIN_OPTIONS = 2
    const val MAX_OPTIONS = 10
    const val CHUNK = 100

    fun preview(content: String, isPoll: Boolean): String = if (isPoll) PREFIX + content else content

    /** What a chat preview shows for [message] (the question with 📊 for a poll). */
    fun preview(message: ChatMessage): String = preview(message.content, message.isPoll)

    /** Trimmed, empty ones dropped (what `create_poll` keeps). */
    fun cleanOptions(options: List<String>): List<String> = options.map { it.trim() }.filter { it.isNotEmpty() }

    /** "Send poll" is enabled once the question and two different options are filled. */
    fun canSend(question: String, options: List<String>, busy: Boolean = false): Boolean {
        val q = question.trim()
        if (busy || q.isEmpty() || q.length > QUESTION_MAX) return false
        return cleanOptions(options).map { it.lowercase() }.distinct().size >= MIN_OPTIONS
    }

    /** The composer starts with two empty options. */
    fun initialOptions(): List<String> = List(MIN_OPTIONS) { "" }

    /** Sets option [index] (capped at 80); typing into the last one adds a new empty field, up to 10. */
    fun editOption(options: List<String>, index: Int, text: String): List<String> {
        if (index !in options.indices) return options
        val next = options.toMutableList().also { it[index] = text.take(OPTION_MAX) }
        return withTrailingField(next)
    }

    /** Options are removable while more than two remain. */
    fun canRemove(options: List<String>): Boolean = options.size > MIN_OPTIONS

    fun removeOption(options: List<String>, index: Int): List<String> {
        if (!canRemove(options) || index !in options.indices) return options
        return withTrailingField(options.toMutableList().also { it.removeAt(index) })
    }

    private fun withTrailingField(options: MutableList<String>): List<String> {
        if (options.size < MAX_OPTIONS && options.lastOrNull()?.isNotEmpty() == true) options += ""
        return options
    }

    /**
     * The reader's new choice after tapping [tapped]. Single: vote for it (switching), or take the vote back when it is
     * the current one. Multiple: toggle it within the set.
     */
    fun nextChoice(multiple: Boolean, mine: Set<String>, tapped: String): Set<String> = when {
        multiple -> if (tapped in mine) mine - tapped else mine + tapped
        tapped in mine -> emptySet()
        else -> setOf(tapped)
    }

    /** Share of the voters, rounded (0 when nobody voted). */
    fun percent(count: Int, voters: Int): Int = if (voters <= 0) 0 else (count * 100.0 / voters).roundToInt()

    /**
     * Counts [votes] for [poll]. [overlay] is the reader's optimistic choice while a vote is in flight: it replaces
     * [me]'s rows. Votes for other polls or unknown options are ignored.
     */
    fun tally(poll: Poll, votes: Collection<PollVote>, me: String?, overlay: Set<String>? = null): PollTally {
        val optionIds = poll.options.mapTo(HashSet()) { it.id }
        val rows = votes.filter { it.pollId == poll.id && it.optionId in optionIds }
            .let { list -> if (overlay != null && me != null) list.filterNot { it.userId == me } else list }
            .map { it.optionId to it.userId }
            .let { list -> if (overlay != null && me != null) list + overlay.filter { it in optionIds }.map { it to me } else list }
            .distinct()
        val voters = rows.mapTo(HashSet()) { it.second }.size
        val mine = rows.filter { it.second == me }.mapTo(LinkedHashSet()) { it.first }
        val options = poll.options.sortedBy { it.position }.map { o ->
            val ids = rows.filter { it.first == o.id }.map { it.second }
            OptionTally(o, ids.size, percent(ids.size, voters), o.id in mine, ids)
        }
        return PollTally(options, voters, mine)
    }
}

/**
 * Pure merge rules for polls and votes, keyed by id (a realtime DELETE of a vote carries only its id). Every function
 * returns the same map when nothing changes (the echo of our own vote), so Compose has nothing to redraw.
 */
object PollMerge {
    fun addVote(rows: Map<String, PollVote>, v: PollVote): Map<String, PollVote> = if (rows[v.id] == v) rows else rows + (v.id to v)

    fun removeVote(rows: Map<String, PollVote>, id: String): Map<String, PollVote> = if (id in rows) rows - id else rows

    /** Applies `vote_poll`'s answer for [me]: drop my old rows for [pollId], add these. */
    fun applyMine(rows: Map<String, PollVote>, pollId: String, me: String, result: List<PollVoteResult>): Map<String, PollVote> {
        val next = rows.filterValues { !(it.pollId == pollId && it.userId == me) }.toMutableMap()
        result.forEach { next[it.id] = PollVote(it.id, pollId, it.optionId, me) }
        return if (next == rows) rows else next
    }

    /** Replaces the votes held for [pollIds] with [fetched] (the server's answer for exactly those polls). */
    fun replaceFor(rows: Map<String, PollVote>, pollIds: Set<String>, fetched: List<PollVote>): Map<String, PollVote> {
        val next = rows.filterValues { it.pollId !in pollIds }.toMutableMap()
        fetched.filter { it.pollId in pollIds }.forEach { next[it.id] = it }
        return if (next == rows) rows else next
    }

    fun dropPoll(rows: Map<String, PollVote>, pollId: String): Map<String, PollVote> =
        if (rows.values.none { it.pollId == pollId }) rows else rows.filterValues { it.pollId != pollId }

    /** Replaces the polls held for [messageIds] (keyed by message id) with [fetched]. */
    fun replacePolls(polls: Map<String, Poll>, messageIds: Set<String>, fetched: List<Poll>): Map<String, Poll> {
        val next = polls.filterKeys { it !in messageIds }.toMutableMap()
        fetched.filter { it.messageId in messageIds }.forEach { next[it.messageId] = it.copy(options = it.options.sortedBy { o -> o.position }) }
        return if (next == polls) polls else next
    }

    /** A realtime UPDATE of a poll we hold (closing): the record has no options, so ours stay. */
    fun updatePoll(polls: Map<String, Poll>, record: Poll): Map<String, Poll> {
        val held = polls.values.firstOrNull { it.id == record.id } ?: return polls
        val next = held.copy(closedAt = record.closedAt ?: held.closedAt, question = record.question.ifEmpty { held.question }, multiple = record.multiple)
        return if (next == held) polls else polls + (held.messageId to next)
    }

    fun closePoll(polls: Map<String, Poll>, pollId: String, at: Instant): Map<String, Poll> {
        val held = polls.values.firstOrNull { it.id == pollId } ?: return polls
        if (held.closedAt != null) return polls
        return polls + (held.messageId to held.copy(closedAt = at))
    }

    fun chunks(ids: Collection<String>): List<List<String>> = ids.distinct().chunked(PollRules.CHUNK)
}

/** Decoding of the poll RPC answers and realtime records. */
object PollCodec {
    private val json get() = BoolaaJson.json

    fun polls(data: String): List<Poll> = json.decodeFromString(ListSerializer(Poll.serializer()), data)

    fun votes(data: String): List<PollVote> = json.decodeFromString(ListSerializer(PollVote.serializer()), data)

    /** `vote_poll` returns a jsonb array `[{id, option_id}]`. */
    fun voteResult(data: String): List<PollVoteResult> {
        val element = json.parseToJsonElement(data)
        val array = element as? JsonArray ?: return emptyList()
        return array.map { json.decodeFromJsonElement(PollVoteResult.serializer(), it) }
    }

    /** `create_poll` returns a jsonb object (PostgREST may wrap it in an array). */
    fun created(data: String): PollCreated {
        val element = json.parseToJsonElement(data)
        val obj = if (element is JsonArray) element.first() else element
        return json.decodeFromJsonElement(PollCreated.serializer(), obj)
    }

    /** `close_poll` returns a bare timestamptz (a JSON string). */
    fun closedAt(data: String): Instant? {
        val element = json.parseToJsonElement(data)
        val raw = ((if (element is JsonArray) element.firstOrNull() else element) as? JsonPrimitive)?.takeIf { it.isString }?.content
        return raw?.let { BoolaaJson.parseTimestamp(it) }
    }

    fun pollRecord(record: JsonObject): Poll? =
        runCatching { json.decodeFromJsonElement(Poll.serializer(), record) }.getOrNull()

    fun voteRecord(record: JsonObject): PollVote? =
        runCatching { json.decodeFromJsonElement(PollVote.serializer(), record) }.getOrNull()
}

/**
 * The polls of one chat: [polls] by message id, [votes] by id and [pending], the reader's optimistic choice per poll
 * while a vote is in flight. [holds] tells whether a message is in the chat's list. Call [refresh] after a full load
 * (and on reconnect) and [sync] whenever the poll messages held change.
 */
class PollStore(private val api: BoolaaApi, private val bubbleId: String, private val holds: (String) -> Boolean) {
    private val _polls = MutableStateFlow<Map<String, Poll>>(emptyMap())
    val polls = _polls.asStateFlow()
    private val _votes = MutableStateFlow<Map<String, PollVote>>(emptyMap())
    val votes = _votes.asStateFlow()
    private val _pending = MutableStateFlow<Map<String, Set<String>>>(emptyMap())
    val pending = _pending.asStateFlow()
    private val loaded = mutableSetOf<String>()
    private val sequence = mutableMapOf<String, Int>()

    private suspend fun fetch(messageIds: Set<String>): Pair<List<Poll>, List<PollVote>> {
        val polls = api.polls(messageIds)
        val votes = api.pollVotes(polls.map { it.id })
        return polls to votes
    }

    private fun apply(messageIds: Set<String>, polls: List<Poll>, votes: List<PollVote>) {
        val previous = _polls.value.filterKeys { it in messageIds }.values.map { it.id }
        _polls.update { PollMerge.replacePolls(it, messageIds, polls) }
        _votes.update { PollMerge.replaceFor(it, (previous + polls.map { p -> p.id }).toSet(), votes) }
    }

    /** Reloads everything for [messageIds]; a failure leaves the cards as they were. */
    suspend fun refresh(messageIds: Collection<String>) {
        val set = messageIds.toSet()
        synchronized(loaded) { loaded.clear(); loaded += set }
        runCatching { if (set.isEmpty()) emptyList<Poll>() to emptyList() else fetch(set) }
            .onSuccess { (polls, votes) ->
                val pollIds = polls.mapTo(HashSet()) { it.id }
                _polls.update { current -> PollMerge.replacePolls(current.filterKeys { it in set }, set, polls) }
                _votes.update { current -> PollMerge.replaceFor(current.filterValues { it.pollId in pollIds }, pollIds, votes) }
            }
            .onFailure { e ->
                if (e is kotlinx.coroutines.CancellationException) throw e
                synchronized(loaded) { loaded -= set }
                Log.w("Boolaa", "polls refresh failed", e)
            }
    }

    /** Loads the polls of poll messages not loaded yet (live arrivals, older pages). */
    suspend fun sync(messageIds: Collection<String>) {
        val fresh = synchronized(loaded) { messageIds.filter { it !in loaded }.toSet().also { loaded += it } }
        if (fresh.isEmpty()) return
        runCatching { fetch(fresh) }
            .onSuccess { (polls, votes) -> apply(fresh, polls, votes) }
            .onFailure { e ->
                if (e is kotlinx.coroutines.CancellationException) throw e
                synchronized(loaded) { loaded -= fresh }
                Log.w("Boolaa", "polls sync failed", e)
            }
    }

    fun pollById(id: String): Poll? = _polls.value.values.firstOrNull { it.id == id }

    /** The reader's current choice in [pollId] (the optimistic one while a vote is in flight). */
    fun mine(pollId: String, me: String): Set<String> =
        _pending.value[pollId] ?: _votes.value.values.filter { it.pollId == pollId && it.userId == me }.mapTo(LinkedHashSet()) { it.optionId }

    /**
     * Taps [optionId]: shows the new choice at once, sends it, then applies the server's answer. A failure reverts to
     * what the server holds and is rethrown (the caller shows the error). Only the latest tap's answer clears [pending].
     */
    suspend fun vote(pollId: String, optionId: String, me: String) {
        val poll = pollById(pollId) ?: return
        if (poll.isClosed) return
        val choice = PollRules.nextChoice(poll.multiple, mine(pollId, me), optionId)
        val seq = synchronized(sequence) { (sequence[pollId] ?: 0).plus(1).also { sequence[pollId] = it } }
        _pending.update { it + (pollId to choice) }
        fun latest() = synchronized(sequence) { sequence[pollId] == seq }
        try {
            val result = api.votePoll(pollId, choice)
            _votes.update { PollMerge.applyMine(it, pollId, me, result) }
            if (latest()) _pending.update { it - pollId }
        } catch (e: Throwable) {
            if (latest()) _pending.update { it - pollId }
            throw e
        }
    }

    /** Creator only: closes [pollId] and shows it closed right away (everyone else gets the UPDATE live). */
    suspend fun close(pollId: String) {
        val at = api.closePoll(pollId) ?: Instant.now()
        _polls.update { PollMerge.closePoll(it, pollId, at) }
    }

    /** A poll message was soft-deleted: the server deleted the poll; drop it here too. */
    fun dropMessage(messageId: String) {
        val poll = _polls.value[messageId] ?: return
        _polls.update { it - messageId }
        _votes.update { PollMerge.dropPoll(it, poll.id) }
        _pending.update { it - poll.id }
    }

    fun onPollUpdate(record: JsonObject) {
        val p = PollCodec.pollRecord(record) ?: return
        if (holds(p.messageId)) _polls.update { PollMerge.updatePoll(it, p) }
    }

    fun onVoteInsert(record: JsonObject) {
        val v = PollCodec.voteRecord(record) ?: return
        if (pollById(v.pollId) != null) _votes.update { PollMerge.addVote(it, v) }
    }

    fun onVoteDelete(id: String) = _votes.update { PollMerge.removeVote(it, id) }

    /**
     * Adds the poll listeners to the chat's channel (call before it subscribes): UPDATE on `polls` and INSERT on
     * `poll_votes` filtered by bubble (RLS-checked by Realtime), DELETE on `poll_votes` unfiltered (only the id).
     */
    fun listenOn(ch: RealtimeChannel): CoroutineScope.() -> Unit {
        val updates = ch.postgresChangeFlow<PostgresAction.Update>(schema = "public") {
            table = "polls"
            filter("bubble_id", FilterOperator.EQ, bubbleId)
        }
        val inserts = ch.postgresChangeFlow<PostgresAction.Insert>(schema = "public") {
            table = "poll_votes"
            filter("bubble_id", FilterOperator.EQ, bubbleId)
        }
        val deletes = ch.postgresChangeFlow<PostgresAction.Delete>(schema = "public") { table = "poll_votes" }
        return {
            launch(start = CoroutineStart.UNDISPATCHED) { updates.collect { onPollUpdate(it.record) } }
            launch(start = CoroutineStart.UNDISPATCHED) { inserts.collect { onVoteInsert(it.record) } }
            launch(start = CoroutineStart.UNDISPATCHED) {
                deletes.collect { a -> a.oldRecord["id"]?.jsonPrimitive?.content?.let { onVoteDelete(it) } }
            }
        }
    }
}
