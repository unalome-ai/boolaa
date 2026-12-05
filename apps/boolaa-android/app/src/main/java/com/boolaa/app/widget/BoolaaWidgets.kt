package com.boolaa.app.widget

import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.TextUnit
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.net.toUri
import androidx.glance.ColorFilter
import androidx.glance.GlanceId
import androidx.glance.GlanceModifier
import androidx.glance.Image
import androidx.glance.ImageProvider
import androidx.glance.LocalContext
import androidx.glance.LocalSize
import androidx.glance.action.Action
import androidx.glance.action.clickable
import androidx.glance.appwidget.GlanceAppWidget
import androidx.glance.appwidget.GlanceAppWidgetReceiver
import androidx.glance.appwidget.SizeMode
import androidx.glance.appwidget.action.actionStartActivity
import androidx.glance.appwidget.cornerRadius
import androidx.glance.appwidget.provideContent
import androidx.glance.appwidget.updateAll
import androidx.glance.background
import androidx.glance.color.ColorProvider
import androidx.glance.layout.Alignment
import androidx.glance.layout.Box
import androidx.glance.layout.Column
import androidx.glance.layout.ColumnScope
import androidx.glance.layout.ContentScale
import androidx.glance.layout.Row
import androidx.glance.layout.Spacer
import androidx.glance.layout.fillMaxHeight
import androidx.glance.layout.fillMaxSize
import androidx.glance.layout.fillMaxWidth
import androidx.glance.layout.height
import androidx.glance.layout.padding
import androidx.glance.layout.size
import androidx.glance.layout.width
import androidx.glance.text.FontWeight
import androidx.glance.text.Text
import androidx.glance.text.TextStyle
import androidx.glance.unit.ColorProvider
import com.boolaa.app.BoolaaApplication
import com.boolaa.app.MainActivity
import com.boolaa.app.R
import com.boolaa.app.core.Formats
import com.boolaa.app.core.PushPayload
import com.boolaa.app.ui.theme.Brand
import com.boolaa.app.ui.theme.Feature
import com.boolaa.app.ui.theme.Hue
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId

/**
 * Home-screen widgets (docs/boolaa-spec.md, "Widgets"), the same five as iOS: Chat, Next event, Join requests and
 * Food Circle (small 2×2, medium 4×2 and anything between), and "Your bubble" (4×4, all four). They show the bubble
 * selected in the app, from [WidgetSync]'s snapshot; a tap opens the screen the matching notification opens.
 */
object BoolaaWidgets {
    suspend fun updateAll(context: Context) {
        ChatWidget().updateAll(context)
        EventWidget().updateAll(context)
        RequestsWidget().updateAll(context)
        FoodWidget().updateAll(context)
        OverviewWidget().updateAll(context)
    }
}

/** Shared loading: a throttled refresh (the launcher's 30-minute update lands here), then the stored snapshot. */
abstract class BoolaaWidget : GlanceAppWidget() {
    override val sizeMode: SizeMode = SizeMode.Exact

    override suspend fun provideGlance(context: Context, id: GlanceId) {
        val sync = (context.applicationContext as BoolaaApplication).container.widgets
        sync.refresh()
        val snapshot = sync.store.load()
        val now = System.currentTimeMillis()
        val photo = snapshot.availableFood(now).firstOrNull()?.photoFile?.let { name ->
            runCatching { BitmapFactory.decodeFile(sync.store.photo(name).path) }.getOrNull()
        }
        provideContent { Frame(snapshot) { Content(snapshot, now, photo) } }
    }

    @Composable abstract fun Content(s: WidgetSnapshot, now: Long, photo: Bitmap?)
}

class ChatWidget : BoolaaWidget() {
    @Composable override fun Content(s: WidgetSnapshot, now: Long, photo: Bitmap?) {
        val ctx = LocalContext.current
        val small = isSmall()
        Column(GlanceModifier.fillMaxSize().padding(14.dp).clickable(open(ctx, WidgetKind.CHAT, s))) {
            Header(R.drawable.ic_widget_chat, ctx.getString(R.string.chat), Feature.CHAT.hue, s.bubbleName.takeUnless { small }, s.unread)
            Spacer(GlanceModifier.defaultWeight())
            val m = s.message
            if (m == null) {
                Empty(ctx.getString(R.string.chat_empty_title))
            } else {
                Row(GlanceModifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    Text(m.sender, GlanceModifier.defaultWeight(), style = strong(14.sp), maxLines = 1)
                    Text(shortDate(m.at, ctx), style = muted(11.sp), maxLines = 1)
                }
                Text(if (m.isPhoto) ctx.getString(R.string.photo) else m.text, style = muted(13.sp), maxLines = if (small) 3 else 2)
            }
        }
    }
}

class EventWidget : BoolaaWidget() {
    @Composable override fun Content(s: WidgetSnapshot, now: Long, photo: Bitmap?) {
        val ctx = LocalContext.current
        val small = isSmall()
        val hue = Feature.EVENTS.hue
        Column(GlanceModifier.fillMaxSize().padding(14.dp).clickable(open(ctx, WidgetKind.EVENTS, s))) {
            Header(R.drawable.ic_widget_event, ctx.getString(R.string.widget_next_event), hue, s.bubbleName.takeUnless { small })
            Spacer(GlanceModifier.defaultWeight())
            val e = s.upcomingEvents(now).firstOrNull()
            if (e == null) {
                Empty(ctx.getString(R.string.widget_nothing_planned))
            } else {
                Text(Formats.dateTime(Instant.ofEpochMilli(e.at), locale(ctx)), style = TextStyle(color = hueText(hue), fontSize = 12.sp, fontWeight = FontWeight.Bold), maxLines = 1)
                Text(e.title, style = strong(if (small) 15.sp else 17.sp), maxLines = 2)
                if (!small && !e.location.isNullOrBlank()) Text(e.location, style = muted(12.sp), maxLines = 1)
            }
        }
    }
}

class RequestsWidget : BoolaaWidget() {
    @Composable override fun Content(s: WidgetSnapshot, now: Long, photo: Bitmap?) {
        val ctx = LocalContext.current
        val small = isSmall()
        val hue = Hue.mint
        Column(GlanceModifier.fillMaxSize().padding(14.dp).clickable(open(ctx, WidgetKind.REQUESTS, s))) {
            Header(R.drawable.ic_widget_requests, ctx.getString(R.string.widget_join_requests), hue, s.bubbleName.takeUnless { small })
            Spacer(GlanceModifier.defaultWeight())
            if (s.requests.isEmpty()) {
                Empty(ctx.getString(R.string.widget_nobody_waiting))
            } else {
                Text(Formats.number(s.requests.size.toLong(), locale(ctx)), style = TextStyle(color = hueText(hue), fontSize = 36.sp, fontWeight = FontWeight.Bold))
                Text(ctx.getString(R.string.home_waiting_for_approval), style = strong(13.sp), maxLines = 2)
                if (!small) Text(s.requests.take(3).joinToString(", "), style = muted(12.sp), maxLines = 1)
            }
        }
    }
}

class FoodWidget : BoolaaWidget() {
    @Composable override fun Content(s: WidgetSnapshot, now: Long, photo: Bitmap?) {
        val ctx = LocalContext.current
        val small = isSmall()
        val hue = Feature.FOOD.hue
        val post = s.availableFood(now).firstOrNull()
        Row(GlanceModifier.fillMaxSize().padding(14.dp).clickable(open(ctx, WidgetKind.FOOD, s))) {
            Column(GlanceModifier.defaultWeight().fillMaxHeight()) {
                Header(R.drawable.ic_widget_food, ctx.getString(R.string.tab_food), hue, s.bubbleName.takeUnless { small })
                Spacer(GlanceModifier.defaultWeight())
                if (post == null) {
                    Empty(ctx.getString(R.string.food_empty_title))
                } else {
                    if (small && photo != null) {
                        Image(ImageProvider(photo), null, GlanceModifier.fillMaxWidth().height(56.dp).cornerRadius(12.dp), contentScale = ContentScale.Crop)
                        Spacer(GlanceModifier.height(6.dp))
                    }
                    Text(post.poster, style = strong(14.sp), maxLines = 1)
                    if (!post.text.isNullOrBlank()) Text(post.text, style = muted(12.sp), maxLines = if (small) 1 else 2)
                }
            }
            if (!small && post != null) {
                Spacer(GlanceModifier.width(12.dp))
                Thumb(photo, hue, GlanceModifier.width(110.dp).fillMaxHeight())
            }
        }
    }
}

/** "Your bubble": the four features stacked (widgets can't scroll); each row opens its own screen. */
class OverviewWidget : BoolaaWidget() {
    @Composable override fun Content(s: WidgetSnapshot, now: Long, photo: Bitmap?) {
        val ctx = LocalContext.current
        val bubbleHue = Hue.forId(s.bubbleId)
        Column(GlanceModifier.fillMaxSize().padding(12.dp)) {
            Row(GlanceModifier.fillMaxWidth().padding(bottom = 6.dp), verticalAlignment = Alignment.CenterVertically) {
                Box(GlanceModifier.size(12.dp).cornerRadius(6.dp).background(bubbleHue.fill)) {}
                Spacer(GlanceModifier.width(8.dp))
                Text(s.bubbleName.orEmpty(), style = strong(16.sp), maxLines = 1)
            }
            val m = s.message
            OverviewRow(ctx, WidgetKind.CHAT, s, R.drawable.ic_widget_chat, Feature.CHAT.hue, ctx.getString(R.string.chat),
                m?.let { "${it.sender}: ${if (it.isPhoto) ctx.getString(R.string.photo) else it.text}" } ?: ctx.getString(R.string.chat_empty_title),
                count = s.unread)
            val e = s.upcomingEvents(now).firstOrNull()
            OverviewRow(ctx, WidgetKind.EVENTS, s, R.drawable.ic_widget_event, Feature.EVENTS.hue, ctx.getString(R.string.widget_next_event),
                e?.let { "${it.title} · ${Formats.dateTime(Instant.ofEpochMilli(it.at), locale(ctx))}" } ?: ctx.getString(R.string.widget_nothing_planned))
            OverviewRow(ctx, WidgetKind.REQUESTS, s, R.drawable.ic_widget_requests, Hue.mint, ctx.getString(R.string.widget_join_requests),
                if (s.requests.isEmpty()) ctx.getString(R.string.widget_nobody_waiting) else s.requests.take(3).joinToString(", "),
                count = s.requests.size)
            val f = s.availableFood(now).firstOrNull()
            OverviewRow(ctx, WidgetKind.FOOD, s, R.drawable.ic_widget_food, Feature.FOOD.hue, ctx.getString(R.string.tab_food),
                f?.let { listOfNotNull(it.poster, it.text?.takeIf(String::isNotBlank)).joinToString(": ") } ?: ctx.getString(R.string.food_empty_title),
                photo = photo.takeIf { f != null }, last = true)
        }
    }

    @Composable private fun ColumnScope.OverviewRow(
        ctx: Context, kind: WidgetKind, s: WidgetSnapshot, icon: Int, hue: Hue, title: String, detail: String,
        count: Int = 0, photo: Bitmap? = null, last: Boolean = false,
    ) {
        Row(
            GlanceModifier.fillMaxWidth().defaultWeight().cornerRadius(16.dp).background(wash(hue)).padding(horizontal = 10.dp)
                .clickable(open(ctx, kind, s)),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            IconDot(icon, hue, 30)
            Spacer(GlanceModifier.width(10.dp))
            Column(GlanceModifier.defaultWeight()) {
                Text(title, style = TextStyle(color = hueText(hue), fontSize = 11.sp, fontWeight = FontWeight.Bold), maxLines = 1)
                Text(detail, style = TextStyle(color = INK, fontSize = 13.sp), maxLines = 2)
            }
            if (photo != null) {
                Spacer(GlanceModifier.width(8.dp))
                Image(ImageProvider(photo), null, GlanceModifier.size(40.dp).cornerRadius(10.dp), contentScale = ContentScale.Crop)
            }
            if (count > 0) { Spacer(GlanceModifier.width(8.dp)); Badge(count, if (kind == WidgetKind.CHAT) Brand.danger else hue.deep) }
        }
        if (!last) Spacer(GlanceModifier.height(6.dp))
    }
}

class ChatWidgetReceiver : GlanceAppWidgetReceiver() { override val glanceAppWidget: GlanceAppWidget = ChatWidget() }
class EventWidgetReceiver : GlanceAppWidgetReceiver() { override val glanceAppWidget: GlanceAppWidget = EventWidget() }
class RequestsWidgetReceiver : GlanceAppWidgetReceiver() { override val glanceAppWidget: GlanceAppWidget = RequestsWidget() }
class FoodWidgetReceiver : GlanceAppWidgetReceiver() { override val glanceAppWidget: GlanceAppWidget = FoodWidget() }
class OverviewWidgetReceiver : GlanceAppWidgetReceiver() { override val glanceAppWidget: GlanceAppWidget = OverviewWidget() }

// MARK: Shared pieces

private val CARD = ColorProvider(day = Color.White, night = Color(0xFF221C33))
private val INK = ColorProvider(day = Color(0xFF1E1638), night = Color(0xFFF5F2FF))
private val INK_SECONDARY = ColorProvider(day = Color(0xFF5C5574), night = Color(0xFFABA4C4))

private fun hueText(hue: Hue) = ColorProvider(day = hue.text(false), night = hue.text(true))
private fun wash(hue: Hue) = ColorProvider(day = hue.wash(false), night = hue.wash(true))
private fun strong(size: TextUnit) = TextStyle(color = INK, fontSize = size, fontWeight = FontWeight.Bold)
private fun muted(size: TextUnit) = TextStyle(color = INK_SECONDARY, fontSize = size)

@Composable private fun isSmall() = LocalSize.current.width < 200.dp

private fun locale(ctx: Context) = ctx.resources.configuration.locales[0]

/** Today: the time; otherwise the date. */
private fun shortDate(at: Long, ctx: Context): String {
    val instant = Instant.ofEpochMilli(at)
    val today = LocalDate.now() == instant.atZone(ZoneId.systemDefault()).toLocalDate()
    return if (today) Formats.time(instant, locale(ctx)) else Formats.date(instant, locale(ctx))
}

/** Opens the app like the matching notification: the push extras, plus a per-widget URI so the intents stay distinct. */
private fun open(ctx: Context, kind: WidgetKind, s: WidgetSnapshot): Action {
    val intent = Intent(ctx, MainActivity::class.java).apply {
        action = Intent.ACTION_VIEW
        data = "ro.boolaa.app://widget/${kind.name.lowercase()}".toUri()
        flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
        s.bubbleId?.let {
            putExtra(PushPayload.KEY_TYPE, kind.pushType)
            putExtra(PushPayload.KEY_BUBBLE, it)
        }
    }
    return actionStartActivity(intent)
}

/** Card background with a wash of the feature colour; signed out (or no bubble): "Open Boolaa to sign in". */
@Composable private fun Frame(s: WidgetSnapshot, content: @Composable () -> Unit) {
    val ctx = LocalContext.current
    Box(GlanceModifier.fillMaxSize().cornerRadius(24.dp).background(CARD)) {
        if (s.signedIn && s.bubbleId != null) {
            content()
        } else {
            Column(GlanceModifier.fillMaxSize().padding(14.dp).clickable(open(ctx, WidgetKind.CHAT, s))) {
                IconDot(R.drawable.ic_widget_chat, Hue.grape, 28)
                Spacer(GlanceModifier.defaultWeight())
                Text(ctx.getString(R.string.widget_sign_in), style = strong(14.sp), maxLines = 3)
            }
        }
    }
}

@Composable private fun IconDot(icon: Int, hue: Hue, size: Int) {
    Box(GlanceModifier.size(size.dp).cornerRadius((size / 2).dp).background(hue.fill), contentAlignment = Alignment.Center) {
        Image(ImageProvider(icon), null, GlanceModifier.size((size * 0.55f).dp), colorFilter = ColorFilter.tint(ColorProvider(hue.onFill)))
    }
}

@Composable private fun Header(icon: Int, title: String, hue: Hue, bubble: String?, count: Int = 0) {
    Row(GlanceModifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        IconDot(icon, hue, 24)
        Spacer(GlanceModifier.width(6.dp))
        Column(GlanceModifier.defaultWeight()) {
            Text(title, style = TextStyle(color = hueText(hue), fontSize = 12.sp, fontWeight = FontWeight.Bold), maxLines = 1)
            if (bubble != null) Text(bubble, style = muted(11.sp), maxLines = 1)
        }
        if (count > 0) Badge(count, Brand.danger)
    }
}

@Composable private fun Badge(count: Int, color: Color) {
    Box(GlanceModifier.cornerRadius(10.dp).background(color).padding(horizontal = 7.dp, vertical = 2.dp)) {
        Text(if (count > 99) "99+" else count.toString(), style = TextStyle(color = ColorProvider(Color.White), fontSize = 11.sp, fontWeight = FontWeight.Bold))
    }
}

@Composable private fun Empty(text: String) {
    Text(text, style = muted(14.sp), maxLines = 2)
}

@Composable private fun Thumb(photo: Bitmap?, hue: Hue, modifier: GlanceModifier) {
    if (photo != null) {
        Image(ImageProvider(photo), null, modifier.cornerRadius(16.dp), contentScale = ContentScale.Crop)
    } else {
        Box(modifier.cornerRadius(16.dp).background(hue.fill), contentAlignment = Alignment.Center) {
            Image(ImageProvider(R.drawable.ic_widget_food), null, GlanceModifier.size(32.dp), colorFilter = ColorFilter.tint(ColorProvider(hue.onFill)))
        }
    }
}
