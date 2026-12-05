package com.boolaa.app.widget

import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import java.io.File

/**
 * What the home-screen widgets show (docs/boolaa-spec.md, "Widgets"), mirroring iOS Shared/WidgetSnapshot.swift.
 * [WidgetSync] writes it to filesDir/widgets for the selected bubble; the Glance widgets read it. Times are epoch millis.
 */
@Serializable
data class WidgetSnapshot(
    val signedIn: Boolean = false,
    val bubbleId: String? = null,
    val bubbleName: String? = null,
    /** Unread chat messages in this bubble. */
    val unread: Int = 0,
    val message: Message? = null,
    /** The next few upcoming events, soonest first, so the widget moves on when one starts. */
    val events: List<Event> = emptyList(),
    /** Names of the people waiting for my vote to join. */
    val requests: List<String> = emptyList(),
    /** The newest food still up for grabs, newest first. */
    val food: List<Food> = emptyList(),
    val updatedAt: Long = 0,
) {
    @Serializable data class Message(val sender: String, val text: String, val isPhoto: Boolean, val at: Long)
    @Serializable data class Event(val title: String, val at: Long, val location: String? = null, val going: Int = 0)
    @Serializable data class Food(val poster: String, val text: String? = null, val at: Long, val expiresAt: Long? = null, val photoFile: String? = null)

    fun upcomingEvents(now: Long) = events.filter { it.at >= now }
    fun availableFood(now: Long) = food.filter { (it.expiresAt ?: Long.MAX_VALUE) > now }

    /** Same content, ignoring when it was fetched (no widget update when nothing changed). */
    fun sameContent(other: WidgetSnapshot) = copy(updatedAt = 0) == other.copy(updatedAt = 0)

    companion object {
        val SIGNED_OUT = WidgetSnapshot()
    }
}

/** The widget kinds and the push type whose tap routing each one reuses. */
enum class WidgetKind(val pushType: String) {
    CHAT("chat"), EVENTS("new_event"), REQUESTS("approval"), FOOD("food")
}

/** Reads and writes the snapshot (and the food photos next to it). */
class WidgetStore(val directory: File) {
    private val file get() = File(directory, SNAPSHOT_FILE)

    fun load(): WidgetSnapshot =
        runCatching { json.decodeFromString(WidgetSnapshot.serializer(), file.readText()) }.getOrDefault(WidgetSnapshot.SIGNED_OUT)

    fun save(snapshot: WidgetSnapshot) {
        directory.mkdirs()
        val tmp = File(directory, "$SNAPSHOT_FILE.tmp")
        tmp.writeText(json.encodeToString(WidgetSnapshot.serializer(), snapshot))
        tmp.renameTo(file)
    }

    fun photo(name: String) = File(directory, name)

    /** Photos the snapshot no longer points at (all of them on sign-out). */
    fun removeFiles(except: Set<String>) {
        directory.listFiles()?.filter { it.name != SNAPSHOT_FILE && it.name !in except }?.forEach { it.delete() }
    }

    companion object {
        const val SNAPSHOT_FILE = "snapshot.json"
        private val json = Json { ignoreUnknownKeys = true }
    }
}
