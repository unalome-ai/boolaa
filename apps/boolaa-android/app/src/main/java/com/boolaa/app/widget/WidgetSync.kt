package com.boolaa.app.widget

import android.content.Context
import android.graphics.Bitmap
import coil3.SingletonImageLoader
import coil3.request.ImageRequest
import coil3.request.allowHardware
import coil3.size.Size
import coil3.toBitmap
import com.boolaa.app.R
import com.boolaa.app.core.BoolaaApi
import com.boolaa.app.core.FoodExpiry
import com.boolaa.app.model.FoodPost
import com.boolaa.app.model.UserProfile
import com.boolaa.app.state.SessionStore
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import java.io.File
import java.time.Instant

/**
 * Keeps the widgets' snapshot current for the selected bubble (docs/boolaa-spec.md, "Widgets"): on bubble and unread
 * changes, on a push, and when the launcher asks the widgets for an update (every 30 minutes, see res/xml/widget_*.xml).
 * Widgets run in the app's process, so this uses the app's own signed-in client; a failed fetch keeps the old snapshot.
 */
class WidgetSync(
    private val context: Context,
    private val api: BoolaaApi,
    private val session: SessionStore,
    private val scope: CoroutineScope,
) {
    val store = WidgetStore(File(context.filesDir, "widgets"))
    private val mutex = Mutex()
    private var pending: Job? = null
    private var lastFetch = 0L
    /** Bumped on sign-out so a fetch still in flight can't write the previous account back. */
    @Volatile private var generation = 0

    fun scheduleRefresh() {
        pending?.cancel()
        pending = scope.launch { delay(1_000); refresh(force = true) }
    }

    /**
     * Fetches and writes the snapshot, then redraws the widgets if anything changed. Without [force] (a widget asking
     * for an update), at most every 2 min. The redraw happens outside the lock: it may call back into [refresh].
     */
    suspend fun refresh(force: Boolean = false) {
        if (fetch(force)) BoolaaWidgets.updateAll(context)
    }

    private suspend fun fetch(force: Boolean): Boolean = mutex.withLock {
        if (!force && System.currentTimeMillis() - lastFetch < THROTTLE_MS) return@withLock false
        val mine = generation
        // A process started for a widget update: wait for the stored session to load.
        val state = withTimeoutOrNull(10_000) { session.state.first { !it.isRestoringSession } } ?: return@withLock false
        val me = state.userId ?: return@withLock false
        val previous = store.load()
        val bubbleId = state.currentBubble?.id ?: state.storedBubbleId ?: previous.bubbleId
        if (bubbleId == null) {
            return@withLock state.memberships?.isEmpty() == true && write(WidgetSnapshot(signedIn = true, updatedAt = System.currentTimeMillis()), mine)
        }
        val name = state.bubbles.firstOrNull { it.id == bubbleId }?.name ?: previous.bubbleName.takeIf { previous.bubbleId == bubbleId }
        val snapshot = withTimeoutOrNull(20_000) { runCatching { coroutineScope {
                val messages = async { api.latestChatMessages(bubbleId, 5) }
                val events = async { api.upcomingEvents(bubbleId, 3) }
                val requests = async { api.joinRequests(bubbleId) }
                val food = async { api.foodPosts(bubbleId, 5) }
                val unread = async { api.chatUnreadCounts() }
                val now = Instant.now()
                val visibleFood = FoodExpiry.visible(food.await(), now).take(2)
                WidgetSnapshot(
                    signedIn = true,
                    bubbleId = bubbleId,
                    bubbleName = name,
                    unread = unread.await().firstOrNull { it.bubbleId == bubbleId }?.unreadCount ?: 0,
                    message = messages.await().filterNot { it.isDeleted }.maxByOrNull { it.createdAt }?.let {
                        WidgetSnapshot.Message(nameOf(it.sender), com.boolaa.app.core.PollRules.preview(it), it.imagePath != null && it.content.isBlank(), it.createdAt.toEpochMilli())
                    },
                    events = events.await().map { WidgetSnapshot.Event(it.title, it.datetime.toEpochMilli(), it.location, it.rsvpList.size) },
                    requests = requests.await().filterNot { me in it.approverIds }.map { nameOf(it.user) },
                    food = visibleFood.map {
                        WidgetSnapshot.Food(nameOf(it.user), it.description, it.createdAt.toEpochMilli(), it.expiresAt?.toEpochMilli(), photo(it, previous))
                    },
                    updatedAt = System.currentTimeMillis(),
                )
            } }.getOrNull() } ?: return@withLock false
        lastFetch = System.currentTimeMillis()
        write(snapshot, mine)
    }

    /** Sign-out and account deletion: "Open Boolaa to sign in", and no photo or text of the account stays behind. */
    fun signedOut() {
        generation++
        pending?.cancel()
        scope.launch(Dispatchers.IO) {
            mutex.withLock {
                store.save(WidgetSnapshot.SIGNED_OUT)
                store.removeFiles(emptySet())
            }
            BoolaaWidgets.updateAll(context)
        }
    }

    /** True when the snapshot changed (the caller redraws the widgets). */
    private suspend fun write(snapshot: WidgetSnapshot, mine: Int): Boolean {
        if (mine != generation) return false
        return withContext(Dispatchers.IO) {
            if (store.load().sameContent(snapshot)) return@withContext false
            store.save(snapshot)
            store.removeFiles(snapshot.food.mapNotNull { it.photoFile }.toSet())
            true
        }
    }

    private fun nameOf(user: UserProfile?) = user?.name?.takeIf { it.isNotBlank() } ?: context.getString(R.string.someone)

    /** A small JPEG of the post's photo next to the snapshot (Coil signs the private URL). */
    private suspend fun photo(post: FoodPost, previous: WidgetSnapshot): String? {
        val name = "food-${post.id.lowercase()}.jpg"
        val file = store.photo(name)
        if (previous.food.any { it.photoFile == name } && file.isFile) return name
        val request = ImageRequest.Builder(context).data(post.image).size(Size(PHOTO_SIDE, PHOTO_SIDE)).allowHardware(false).build()
        val bitmap = SingletonImageLoader.get(context).execute(request).image?.toBitmap() ?: return null
        return withContext(Dispatchers.IO) {
            runCatching {
                store.directory.mkdirs()
                file.outputStream().use { bitmap.compress(Bitmap.CompressFormat.JPEG, 80, it) }
                name
            }.getOrNull()
        }
    }

    private companion object {
        const val THROTTLE_MS = 2 * 60_000L
        const val PHOTO_SIDE = 360
    }
}
