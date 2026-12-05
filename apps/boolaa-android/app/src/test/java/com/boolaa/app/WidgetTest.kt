package com.boolaa.app

import com.boolaa.app.core.PushPayload
import com.boolaa.app.core.PushRouting
import com.boolaa.app.core.PushScreen
import com.boolaa.app.widget.WidgetKind
import com.boolaa.app.widget.WidgetSnapshot
import com.boolaa.app.widget.WidgetStore
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.nio.file.Files

/** Home-screen widgets (docs/boolaa-spec.md, "Widgets"): the snapshot, its time filters and the tap routing. */
class WidgetTest {
    private val bubble = "aaaaaaaa-0000-0000-0000-000000000001"

    @Test fun past_events_and_expired_food_drop_out() {
        val s = WidgetSnapshot(
            signedIn = true, bubbleId = bubble,
            events = listOf(WidgetSnapshot.Event("Brunch", 100), WidgetSnapshot.Event("Movie", 200)),
            food = listOf(WidgetSnapshot.Food("Bob", "Soup", 10, expiresAt = 150), WidgetSnapshot.Food("Ana", "Bread", 5)),
        )
        assertEquals(listOf("Movie"), s.upcomingEvents(150).map { it.title })
        assertEquals(listOf("Bread"), s.availableFood(150).map { it.text })
        assertEquals(listOf("Soup", "Bread"), s.availableFood(149).map { it.text })
    }

    @Test fun store_round_trips_and_cleans_photos() {
        val dir = Files.createTempDirectory("widgets").toFile()
        val store = WidgetStore(dir)
        assertFalse(store.load().signedIn)
        val s = WidgetSnapshot(signedIn = true, bubbleId = bubble, bubbleName = "Flatmates", unread = 3, requests = listOf("Carol"),
            food = listOf(WidgetSnapshot.Food("Bob", null, 1, photoFile = "food-a.jpg")), updatedAt = 42)
        store.save(s)
        assertEquals(s, store.load())
        assertTrue(s.sameContent(s.copy(updatedAt = 99)))
        assertFalse(s.sameContent(s.copy(unread = 4)))
        store.photo("food-a.jpg").writeText("x")
        store.photo("food-old.jpg").writeText("x")
        store.removeFiles(setOf("food-a.jpg"))
        assertEquals(setOf(WidgetStore.SNAPSHOT_FILE, "food-a.jpg"), dir.list()!!.toSet())
        dir.deleteRecursively()
    }

    @Test fun taps_route_like_the_matching_notification() {
        val screens = WidgetKind.entries.associateWith { kind ->
            val payload = PushPayload.from(mapOf(PushPayload.KEY_TYPE to kind.pushType, PushPayload.KEY_BUBBLE to bubble))!!
            PushRouting.resolve(payload, listOf(bubble)).screen
        }
        assertEquals(mapOf(WidgetKind.CHAT to PushScreen.CHAT, WidgetKind.EVENTS to PushScreen.EVENTS,
            WidgetKind.REQUESTS to PushScreen.HOME, WidgetKind.FOOD to PushScreen.FOOD), screens)
    }
}
