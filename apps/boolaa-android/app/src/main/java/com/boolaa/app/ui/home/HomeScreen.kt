package com.boolaa.app.ui.home

import com.boolaa.app.ui.settings.NotificationsAskCard
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import com.boolaa.app.core.InviteLink
import com.boolaa.app.ui.invite.InviteFriendsSheet
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewmodel.compose.viewModel
import com.boolaa.app.AppContainer
import com.boolaa.app.R
import com.boolaa.app.core.Formats
import com.boolaa.app.core.LiveTables
import com.boolaa.app.core.TableWatch
import com.boolaa.app.model.Bubble
import com.boolaa.app.model.BubbleMember
import com.boolaa.app.model.JoinRequest
import com.boolaa.app.ui.components.UnreadBadge
import com.boolaa.app.ui.settings.RequestRow
import com.boolaa.app.model.BubbleEvent
import com.boolaa.app.model.ChatMessage
import com.boolaa.app.model.FoodPost
import com.boolaa.app.model.MarketItem
import com.boolaa.app.model.MarketStatus
import com.boolaa.app.model.SharedLink
import com.boolaa.app.ui.BaseViewModel
import com.boolaa.app.ui.ErrorDialogFor
import com.boolaa.app.ui.LocalAppContainer
import com.boolaa.app.ui.components.BoolaaIcons
import com.boolaa.app.ui.components.BoolaaRefreshBox
import com.boolaa.app.ui.components.EmptyState
import com.boolaa.app.ui.components.FeatureBadge
import com.boolaa.app.ui.components.FitText
import com.boolaa.app.ui.components.StickerLabel
import com.boolaa.app.core.StickerKind
import com.boolaa.app.ui.components.RemoteImage
import com.boolaa.app.ui.components.SectionHeader
import com.boolaa.app.ui.components.SkeletonList
import com.boolaa.app.ui.components.boolaaCard
import com.boolaa.app.ui.components.clickableRipple
import com.boolaa.app.ui.components.displayName
import com.boolaa.app.ui.components.dockClearance
import com.boolaa.app.ui.components.glow
import com.boolaa.app.ui.components.popIn
import com.boolaa.app.ui.components.scrollFade
import com.boolaa.app.ui.shell.MainTab
import com.boolaa.app.ui.shell.ShellNavigator
import com.boolaa.app.ui.theme.BoolaaTheme
import com.boolaa.app.ui.theme.Feature
import com.boolaa.app.ui.theme.Hue
import com.boolaa.app.ui.theme.Radius
import com.boolaa.app.ui.theme.Type
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.flow.MutableStateFlow
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.flow.asStateFlow
import java.net.URI
import java.time.Instant

/** One entry of the combined Home feed. */
sealed class FeedItem {
    abstract val key: String
    /** Recency key: when the item was posted. */
    abstract val date: Instant

    data class Message(val message: ChatMessage) : FeedItem() { override val key = "m-${message.id}"; override val date = message.createdAt }
    data class Food(val post: FoodPost) : FeedItem() { override val key = "f-${post.id}"; override val date = post.createdAt }
    data class Market(val item: MarketItem) : FeedItem() { override val key = "i-${item.id}"; override val date = item.createdAt }
    data class Event(val event: BubbleEvent) : FeedItem() { override val key = "e-${event.id}"; override val date = event.createdAt }
    data class Link(val link: SharedLink) : FeedItem() { override val key = "l-${link.id}"; override val date = link.createdAt }

    companion object {
        /** Merges the sections into one feed, newest first. Chat is one card: the newest message (FeedCard shows the unread count). */
        fun combine(
            messages: List<ChatMessage>, food: List<FoodPost>, market: List<MarketItem>,
            events: List<BubbleEvent>, links: List<SharedLink>, now: java.time.Instant = java.time.Instant.now(),
        ): List<FeedItem> =
            // Expired and handed-over food is never rendered (docs/boolaa-spec.md "Requests and picking").
            (listOfNotNull(messages.filterNot { it.isDeleted }.maxByOrNull { it.createdAt }?.let(::Message)) + com.boolaa.app.core.FoodExpiry.visible(food, now).map(::Food) + market.map(::Market) + events.map(::Event) + links.map(::Link))
                .sortedByDescending { it.date }
    }
}

class HomeViewModel(private val container: AppContainer, private val bubbleId: String) : BaseViewModel() {
    private val _items = MutableStateFlow<List<FeedItem>?>(null)
    val items = _items.asStateFlow()
    /** Pending requests to join this bubble, and the members whose votes count (their progress line). */
    private val _requests = MutableStateFlow<List<JoinRequest>>(emptyList())
    val requests = _requests.asStateFlow()
    private val _members = MutableStateFlow<List<BubbleMember>>(emptyList())
    val members = _members.asStateFlow()

    /** Join requests and members stay live while Home exists (both tables are in the realtime publication). */
    private val live = LiveTables.open(
        container.api.client, viewModelScope, "home:$bubbleId",
        listOf(TableWatch("bubble_members", "bubble_id", bubbleId), TableWatch("join_requests", "bubble_id", bubbleId)),
    ) { table, action ->
        val relevant = when (table) {
            "bubble_members" -> LiveTables.oldValue(action, "bubble_id")?.let { it == bubbleId } ?: true
            else -> LiveTables.oldValue(action, "id")?.let { id -> _requests.value.any { it.id == id } } ?: true
        }
        if (relevant) load()
    }

    override fun onCleared() {
        container.appScope.launch { live.close() }
    }

    fun approve(r: JoinRequest) = launchCatching(trackBusy = false) {
        if (container.api.approveJoinRequest(r.id)) container.session.reload()
        load()
    }

    fun reject(r: JoinRequest) = launchCatching(trackBusy = false) {
        container.api.rejectJoinRequest(r.id)
        load()
    }

    private val cacheKey = com.boolaa.app.core.CacheKeys.home(bubbleId)
    /** What Home caches: the five lists it combines (docs/boolaa-spec.md "Offline and poor network"). */
    private val cached = MutableStateFlow<HomeSnapshot?>(null)

    init {
        offlineAware(container, cached, cacheKey, HomeSnapshot.serializer()) { load() }
        viewModelScope.launch {
            cached.collect { snap ->
                if (snap != null && _items.value == null) { _items.value = snap.combine(); _requests.value = snap.requests; _members.value = snap.members }
            }
        }
        load()
        reloadOnBlockChange(container.session) { load() }
    }

    fun load(refresh: Boolean = false) = runLoad(container, hasData = { _items.value != null }, trackBusy = refresh) {
        val api = container.api
        val snapshot = coroutineScope {
            // Deleted messages are skipped (spec "Chat": Home).
            val m = async { api.latestChatMessages(bubbleId, 5) }
            val f = async { api.foodPosts(bubbleId, 5) }
            val i = async { api.marketItems(bubbleId, 5) }
            val e = async { api.upcomingEvents(bubbleId, 5) }
            val l = async { api.links(bubbleId, 5) }
            val r = async { api.joinRequests(bubbleId) }
            val mem = async { api.members(bubbleId) }
            HomeSnapshot(m.await(), f.await(), i.await(), e.await(), l.await(), r.await(), mem.await())
        }
        _items.value = snapshot.combine()
        _requests.value = snapshot.requests
        _members.value = snapshot.members
        saveCache(container, cacheKey, HomeSnapshot.serializer(), snapshot)
    }
}

@kotlinx.serialization.Serializable
data class HomeSnapshot(
    val messages: List<com.boolaa.app.model.ChatMessage> = emptyList(),
    val food: List<com.boolaa.app.model.FoodPost> = emptyList(),
    val market: List<com.boolaa.app.model.MarketItem> = emptyList(),
    val events: List<com.boolaa.app.model.BubbleEvent> = emptyList(),
    val links: List<com.boolaa.app.model.SharedLink> = emptyList(),
    val requests: List<JoinRequest> = emptyList(),
    val members: List<BubbleMember> = emptyList(),
) {
    fun combine() = FeedItem.combine(messages, food, market, events, links)
}

/** Combined recency-sorted feed for the current bubble (spec §5); cards deep-link to their section. */
@Composable
fun HomeScreen(navigator: ShellNavigator) {
    val container = LocalAppContainer.current
    val state by container.session.state.collectAsStateWithLifecycle()
    val bubble = state.currentBubble ?: return
    val vm: HomeViewModel = viewModel(key = "home-${bubble.id}") { HomeViewModel(container, bubble.id) }
    val items by vm.items.collectAsStateWithLifecycle()
    val busy by vm.busy.collectAsStateWithLifecycle()
    val issue by vm.loadIssue.collectAsStateWithLifecycle()
    val requests by vm.requests.collectAsStateWithLifecycle()
    val members by vm.members.collectAsStateWithLifecycle()
    val unreadCounts by container.unread.counts.collectAsStateWithLifecycle()
    val unread = unreadCounts[bubble.id]?.unreadCount ?: 0
    val me = state.userId.orEmpty()
    // Requests waiting for my vote; once I've approved, a request drops out here (Settings lists them all).
    val awaiting = requests.filterNot { me in it.approverIds }
    val listState = rememberLazyListState()
    // A new message moves the unread count: refresh the chat card's preview.
    LaunchedEffect(unread) { if (vm.items.value != null) vm.load() }
    // The view model outlives the screen (tab switches, chat, config changes) and the feed isn't live: reload
    // quietly whenever Home comes back, so messages sent meanwhile show up without a pull to refresh.
    LaunchedEffect(vm) { if (vm.items.value != null) vm.load() }
    val firstName = state.profile?.name?.trim()?.split(Regex("\\s+"))?.firstOrNull()?.takeIf { it.isNotEmpty() }
    // Invite sheet (spec "Invite links"): from the hero's Invite pill, and once right after creating this bubble.
    var showInvite by rememberSaveable(bubble.id) { mutableStateOf(false) }
    LaunchedEffect(bubble.id, state.inviteSheetBubbleId) {
        if (container.session.takeInviteSheet(bubble.id)) showInvite = true
    }
    // Alone: exactly one approved member (me), so the Invite pill stands out and a hint asks to invite friends.
    val alone = members.size == 1

    BoolaaRefreshBox(isRefreshing = busy, onRefresh = { vm.load(refresh = true) }, modifier = Modifier.fillMaxSize().testTag("home-screen")) {
        LazyColumn(
            state = listState,
            contentPadding = PaddingValues(start = 16.dp, end = 16.dp, top = 4.dp, bottom = dockClearance()),
            verticalArrangement = Arrangement.spacedBy(12.dp),
            modifier = Modifier.fillMaxSize(),
        ) {
            item(key = "hero-${bubble.id}") {
                BubbleHero(bubble, firstName, onLinks = navigator::openLinks, onInvite = { showInvite = true }, alone = alone,
                    modifier = Modifier.scrollFade(listState, "hero-${bubble.id}").popIn(0))
            }
            if (awaiting.isNotEmpty()) {
                item(key = "requests-header") {
                    SectionHeader(stringResource(R.string.home_waiting_for_approval), count = awaiting.size, hue = Hue.mint, modifier = Modifier.testTag("home-requests"))
                }
                items(awaiting, key = { "request-${it.id}" }) { r ->
                    RequestRow(r, members, bubble.maxSize, me, onApprove = { vm.approve(r) }, onReject = { vm.reject(r) })
                }
            }
            // Push: the permission is asked from this card's button, never at launch.
            item(key = "notifications-ask") { NotificationsAskCard() }
            val list = items
            item(key = "stale") { com.boolaa.app.ui.components.StaleNotice(issue, vm::retryNow) }
            when {
                list == null -> item(key = "loading") { com.boolaa.app.ui.components.LoadingOrFailed(issue, vm::retryNow, Modifier.padding(top = 8.dp)) }
                list.isEmpty() -> item(key = "empty") {
                    EmptyState(stringResource(R.string.home_empty_title), stringResource(R.string.home_empty_message), hue = com.boolaa.app.core.MascotPlace.HOME.hue(Hue.forId(bubble.id)))
                }
                else -> {
                    item(key = "whats-new") { SectionHeader(stringResource(R.string.whats_new), modifier = Modifier.popIn(1)) }
                    itemsIndexed(list, key = { _, it -> it.key }) { index, item ->
                        FeedCard(item, Modifier.scrollFade(listState, item.key).popIn(index + 1), unread = unread, onClick = {
                            when (item) {
                                is FeedItem.Message -> navigator.openChat()
                                is FeedItem.Food -> navigator.openTab(MainTab.FOOD)
                                is FeedItem.Market -> navigator.openTab(MainTab.MARKETPLACE)
                                is FeedItem.Event -> navigator.openTab(MainTab.EVENTS)
                                is FeedItem.Link -> navigator.openLinks()
                            }
                        })
                    }
                }
            }
        }
    }
    if (showInvite) InviteFriendsSheet(bubble, InviteLink.firstName(state.profile?.name), onDismiss = { showInvite = false })
    ErrorDialogFor(vm)
}

/**
 * The current bubble as a big, glossy card in its own colour, with the Links and Invite pills. [alone] (the only member)
 * fills the Invite pill and shows a hint under the pills.
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun BubbleHero(
    bubble: Bubble, firstName: String?, onLinks: () -> Unit, modifier: Modifier = Modifier,
    onInvite: () -> Unit = {}, alone: Boolean = false,
) {
    val hue = Hue.forId(bubble.id)
    val on = hue.onFill
    val shape = RoundedCornerShape(Radius.hero)
    Column(
        modifier.fillMaxWidth()
            .glow(hue.fill.copy(alpha = 0.4f), 16.dp, 10.dp, Radius.hero)
            .clip(shape)
            .background(hue.heroGradient)
            .drawBehind {
                // Decoration: plain white circles and one outlined ring, clipped to the card.
                drawCircle(Color.White.copy(alpha = 0.16f), 110.dp.toPx(), Offset(size.width - 30.dp.toPx(), 10.dp.toPx()))
                drawCircle(Color.White.copy(alpha = 0.14f), 34.dp.toPx(), Offset(size.width * 0.68f, size.height - 46.dp.toPx()))
                drawCircle(Color.White.copy(alpha = 0.5f), 15.dp.toPx(), Offset(size.width - 58.dp.toPx(), 42.dp.toPx()), style = Stroke(1.5.dp.toPx()))
            }
            .padding(20.dp),
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        if (firstName != null) Text(stringResource(R.string.home_greeting, firstName), style = Type.chip, color = on)
        FitText(bubble.name, Type.title, color = on, maxLines = 2, minScale = 0.75f, modifier = Modifier.semantics { heading() })
        bubble.description?.takeIf { it.isNotBlank() }?.let {
            Text(it, style = Type.body, color = on, maxLines = 3, overflow = TextOverflow.Ellipsis)
        }
        FlowRow(
            Modifier.padding(top = 8.dp), horizontalArrangement = Arrangement.spacedBy(8.dp),
            itemVerticalAlignment = Alignment.CenterVertically,
        ) {
            HeroPill(BoolaaIcons.Link, stringResource(R.string.links), on, onLinks, Modifier.testTag("home-links"))
            HeroPill(BoolaaIcons.PersonAdd, stringResource(R.string.invite_action), on, onInvite, Modifier.testTag("home-invite"),
                filled = alone, filledContent = hue.fill)
        }
        if (alone) {
            Text(stringResource(R.string.invite_alone_hint), style = Type.subheadline, color = on,
                modifier = Modifier.testTag("home-alone-hint"))
        }
    }
}

/** A pill on the hero: translucent with an outline, or solid ([filled]: [on] background, [filledContent] icon and text). */
@Composable
private fun HeroPill(
    icon: androidx.compose.ui.graphics.vector.ImageVector, label: String, on: Color, onClick: () -> Unit,
    modifier: Modifier = Modifier, filled: Boolean = false, filledContent: Color = on,
) {
    val content = if (filled) filledContent else on
    Row(
        Modifier.heightIn(min = 48.dp).padding(vertical = 4.dp).clip(CircleShape)
            .background(if (filled) on else on.copy(alpha = 0.16f)).border(1.dp, on.copy(alpha = if (filled) 1f else 0.25f), CircleShape)
            .clickableRipple(role = Role.Button, onClick = onClick).then(modifier)
            .padding(horizontal = 14.dp, vertical = 7.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Icon(icon, contentDescription = null, tint = content, modifier = Modifier.size(18.dp))
        Text(label, color = content, style = Type.chip)
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun FeedCard(item: FeedItem, modifier: Modifier = Modifier, unread: Int = 0, onClick: () -> Unit = {}) {
    val locale = LocalConfiguration.current.locales[0]
    val c = BoolaaTheme.colors
    val feature = when (item) {
        is FeedItem.Message -> Feature.CHAT
        is FeedItem.Food -> Feature.FOOD
        is FeedItem.Market -> Feature.MARKET
        is FeedItem.Event -> Feature.EVENTS
        is FeedItem.Link -> Feature.LINKS
    }
    val sticker = when (item) {
        is FeedItem.Message -> StickerKind.CHAT
        is FeedItem.Food -> StickerKind.FOOD
        is FeedItem.Market -> StickerKind.MARKET
        is FeedItem.Event -> StickerKind.EVENT
        is FeedItem.Link -> StickerKind.LINK
    }
    val (icon, kind) = when (item) {
        is FeedItem.Message -> BoolaaIcons.Chat to R.string.feed_kind_chat
        is FeedItem.Food -> BoolaaIcons.Food to R.string.tab_food
        is FeedItem.Market -> BoolaaIcons.Market to R.string.tab_marketplace
        is FeedItem.Event -> BoolaaIcons.Events to R.string.feed_kind_event
        is FeedItem.Link -> BoolaaIcons.Link to R.string.feed_kind_link
    }
    val title = when (item) {
        is FeedItem.Message -> if (item.message.isPhotoOnly) stringResource(R.string.chat_photo)
            else com.boolaa.app.core.PollRules.preview(item.message)
        is FeedItem.Food -> item.post.description?.takeIf { it.isNotBlank() } ?: stringResource(R.string.feed_new_food_post)
        is FeedItem.Market -> item.item.title
        is FeedItem.Event -> item.event.title
        is FeedItem.Link -> item.link.title?.takeIf { it.isNotBlank() } ?: item.link.url
    }
    val subtitle: String? = when (item) {
        is FeedItem.Message -> displayName(item.message.sender)
        is FeedItem.Food -> stringResource(R.string.by_author, displayName(item.post.user))
        is FeedItem.Market -> stringResource(
            R.string.market_subtitle,
            stringResource(if (item.item.status == MarketStatus.FREE) R.string.status_free else R.string.status_trade),
            displayName(item.item.owner),
        )
        is FeedItem.Event -> listOfNotNull(Formats.dateTime(item.event.datetime, locale), item.event.location?.takeIf { it.isNotBlank() }).joinToString(" · ")
        is FeedItem.Link -> if (item.link.tags.isEmpty()) runCatching { URI(item.link.url).host }.getOrNull() else item.link.tags.joinToString(" ") { "#$it" }
    }
    val image = when (item) {
        is FeedItem.Food -> item.post.image
        is FeedItem.Market -> item.item.image
        else -> null
    }
    Row(
        modifier.boolaaCard(0.dp).clickableRipple(onClick = onClick).padding(16.dp).testTag("feed-${item.key}"),
        verticalAlignment = Alignment.Top,
    ) {
        FeatureBadge(icon, feature.hue)
        Spacer(Modifier.width(12.dp))
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
            // The kind sticker (§8.5) and the time share a line when they fit and wrap at large font sizes or long translations.
            FlowRow(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween, itemVerticalAlignment = Alignment.CenterVertically) {
                StickerLabel(stringResource(kind).uppercase(locale), sticker, Modifier.padding(end = 8.dp))
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    // Chat is one card: the unread count of the bubble's chat sits next to the time.
                    if (item is FeedItem.Message) UnreadBadge(unread)
                    Text(Formats.relative(item.date, locale), style = Type.caption2, color = c.textSecondary, maxLines = 1)
                }
            }
            Text(title, style = Type.feedTitle, color = c.textPrimary, maxLines = 2, overflow = TextOverflow.Ellipsis)
            subtitle?.let { Text(it, style = Type.subheadline, color = c.textSecondary, maxLines = 2, overflow = TextOverflow.Ellipsis) }
        }
        if (image != null) {
            Spacer(Modifier.width(12.dp))
            RemoteImage(image, Modifier.size(60.dp).clip(RoundedCornerShape(14.dp)))
        }
    }
}
