package com.boolaa.app.ui.chat

import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.Saver
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.SemanticsPropertyKey
import androidx.compose.ui.semantics.SemanticsPropertyReceiver
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import com.boolaa.app.R
import com.boolaa.app.core.OptionTally
import com.boolaa.app.core.Poll
import com.boolaa.app.core.PollRules
import com.boolaa.app.core.PollTally
import com.boolaa.app.model.UserProfile
import com.boolaa.app.ui.components.Avatar
import com.boolaa.app.ui.components.BoolaaIcons
import com.boolaa.app.ui.components.BoolaaSheet
import com.boolaa.app.ui.components.BoolaaTextField
import com.boolaa.app.ui.components.ErrorDialog
import com.boolaa.app.ui.components.Haptics
import com.boolaa.app.ui.components.PrimaryButton
import com.boolaa.app.ui.components.boolaaCard
import com.boolaa.app.ui.components.clickableRipple
import com.boolaa.app.ui.components.displayName
import com.boolaa.app.ui.theme.BoolaaTheme
import com.boolaa.app.ui.theme.Feature
import com.boolaa.app.ui.theme.Hue
import com.boolaa.app.ui.theme.Motion
import com.boolaa.app.ui.theme.Radius
import com.boolaa.app.ui.theme.Type

// Polls in chat (docs/boolaa-spec.md "Polls"): the card inside a message, the "New poll" sheet and the "Votes" sheet.

/** The web's `data-poll-id` / `data-selected`, readable by Compose UI tests. */
val PollIdKey = SemanticsPropertyKey<String>("PollId")
var SemanticsPropertyReceiver.pollId by PollIdKey
val PollSelectedKey = SemanticsPropertyKey<Boolean>("PollSelected")
var SemanticsPropertyReceiver.pollSelected by PollSelectedKey

/** Polls keep the chat feature colour (grape), whatever the bubble's hue. */
private val PollHue: Hue get() = Feature.CHAT.hue

/**
 * The poll inside its message bubble (the caller draws the sender's bubble style): the "Poll" label, the question in
 * bold, one row per option with a bar filled to its share of the voters, and the vote summary. [textColor] is the
 * text colour of the bubble (onFill on yours). Results are always visible; options are disabled once closed.
 */
@Composable
internal fun PollCard(
    poll: Poll, tally: PollTally, textColor: Color, onVote: (String) -> Unit, onShowVotes: () -> Unit,
) {
    val label = buildList {
        add(stringResource(R.string.poll_label))
        if (poll.multiple) add(stringResource(R.string.poll_label_multiple))
        if (poll.isClosed) add(stringResource(R.string.poll_label_closed))
    }.joinToString(" · ")
    val summary = if (tally.voters == 0) stringResource(R.string.poll_no_votes)
        else pluralStringResource(R.plurals.poll_votes, tally.voters, tally.voters)
    val showVoters = stringResource(R.string.poll_show_voters)
    Column(
        Modifier.fillMaxWidth().testTag("chat-poll-card").semantics { pollId = poll.id }.padding(12.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
            Icon(BoolaaIcons.Poll, contentDescription = null, tint = textColor.copy(alpha = 0.85f), modifier = Modifier.size(15.dp))
            Text(label, style = Type.caption, color = textColor.copy(alpha = 0.85f))
        }
        Text(poll.question, style = Type.headline.copy(fontWeight = FontWeight.Bold), color = textColor)
        tally.options.forEach { o ->
            PollOptionRow(o, multiple = poll.multiple, closed = poll.isClosed, onVote = { onVote(o.option.id) }, onShowVotes = onShowVotes)
        }
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            // "3 votes, show who voted": opens the Votes sheet.
            Text(
                summary, style = Type.caption.copy(fontWeight = FontWeight.SemiBold), color = textColor,
                modifier = Modifier.heightIn(min = 48.dp).clip(RoundedCornerShape(12.dp))
                    .clickableRipple(scale = 0.98f, role = Role.Button, onClick = onShowVotes)
                    .clearAndSetSemantics { contentDescription = listOf(summary, showVoters).joinToString(", "); role = Role.Button }
                    .padding(horizontal = 4.dp, vertical = 14.dp)
                    .testTag("poll-summary"),
            )
            if (poll.isClosed) {
                Text(stringResource(R.string.poll_closed), style = Type.caption, color = textColor.copy(alpha = 0.85f),
                    modifier = Modifier.testTag("poll-closed"))
            }
        }
    }
}

/**
 * One option: a circle (single) or square (multiple) check mark, the text and the count, on the card colour with a bar
 * behind it in the feature colour (stronger for your choices). Reads "Pizza, 2 votes, 40 percent" (+ "Selected") as a
 * radio button or checkbox; the count is its own button that opens the Votes sheet.
 */
@Composable
private fun PollOptionRow(o: OptionTally, multiple: Boolean, closed: Boolean, onVote: () -> Unit, onShowVotes: () -> Unit) {
    val c = BoolaaTheme.colors
    val view = LocalView.current
    val shape = RoundedCornerShape(14.dp)
    val fraction by animateFloatAsState(o.percent / 100f, Motion.fade(), label = "poll-bar")
    val bar = PollHue.fill.copy(alpha = if (o.mine) (if (c.isDark) 0.55f else 0.42f) else (if (c.isDark) 0.28f else 0.18f))
    val a11y = pluralStringResource(R.plurals.poll_option_a11y, o.count, o.option.text, o.count, o.percent)
    val selectedLabel = stringResource(R.string.poll_selected)
    val showVoters = stringResource(R.string.poll_show_voters)
    val tap = { Haptics.light(view); onVote() }
    val toggle = if (multiple) Modifier.toggleable(value = o.mine, enabled = !closed, role = Role.Checkbox, onValueChange = { tap() })
        else Modifier.selectable(selected = o.mine, enabled = !closed, role = Role.RadioButton, onClick = tap)
    Row(
        Modifier.fillMaxWidth().heightIn(min = 48.dp).clip(shape).background(c.card)
            .drawBehind {
                val w = size.width * fraction
                val x = if (layoutDirection == LayoutDirection.Ltr) 0f else size.width - w
                drawRect(bar, Offset(x, 0f), Size(w, size.height))
            }
            .border(if (o.mine) 2.dp else 1.dp, if (o.mine) PollHue.fill else c.hairline, shape)
            .then(toggle)
            .semantics(mergeDescendants = true) {
                contentDescription = a11y
                if (o.mine) stateDescription = selectedLabel
                pollSelected = o.mine
            }
            .testTag("poll-option")
            .padding(start = 10.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        val mark = when {
            multiple && o.mine -> BoolaaIcons.CheckboxOn
            multiple -> BoolaaIcons.CheckboxOff
            o.mine -> BoolaaIcons.RadioOn
            else -> BoolaaIcons.RadioOff
        }
        Icon(mark, contentDescription = null, tint = if (o.mine) PollHue.text else c.textSecondary, modifier = Modifier.size(20.dp))
        Text(o.option.text, style = Type.body.copy(fontWeight = if (o.mine) FontWeight.SemiBold else FontWeight.Normal),
            color = c.textPrimary, modifier = Modifier.weight(1f).padding(vertical = 10.dp).clearAndSetSemantics { })
        Box(
            Modifier.size(48.dp).clip(CircleShape).clickableRipple(role = Role.Button, onClick = onShowVotes)
                .clearAndSetSemantics { contentDescription = showVoters; role = Role.Button }
                .testTag("poll-option-count"),
            contentAlignment = Alignment.Center,
        ) { Text(o.count.toString(), style = Type.subheadline.copy(fontWeight = FontWeight.SemiBold), color = c.textPrimary) }
    }
}

/**
 * "Votes": each option with the avatars and names of who picked it (yours as "You"), "No votes" when nobody did.
 * [profileOf] gives the members already loaded for the chat (unknown → "Someone").
 */
@Composable
internal fun PollVotesSheet(poll: Poll, tally: PollTally, me: String, profileOf: (String) -> UserProfile?, onDismiss: () -> Unit) {
    val c = BoolaaTheme.colors
    val you = stringResource(R.string.poll_you)
    BoolaaSheet(onDismiss, stringResource(R.string.poll_votes_title), tag = "poll-votes-sheet", spacing = 12.dp) {
        Text(poll.question, style = Type.headline, color = c.textPrimary)
        tally.options.forEach { o ->
            Column(Modifier.fillMaxWidth().boolaaCard(14.dp).testTag("poll-votes-option"), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(o.option.text, style = Type.headline, color = c.textPrimary, modifier = Modifier.weight(1f))
                    Text(pluralStringResource(R.plurals.poll_votes, o.count, o.count), style = Type.caption, color = c.textSecondary)
                }
                if (o.voterIds.isEmpty()) {
                    Text(stringResource(R.string.poll_no_votes_option), style = Type.subheadline, color = c.textSecondary)
                } else {
                    // Yours first, then in the order the votes arrived.
                    o.voterIds.sortedBy { it != me }.forEach { id ->
                        val profile = profileOf(id)
                        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                            Avatar(profile, 28.dp)
                            Text(if (id == me) you else displayName(profile), style = Type.body, color = c.textPrimary)
                        }
                    }
                }
            }
        }
    }
}

private val OptionsSaver = Saver<List<String>, ArrayList<String>>(save = { ArrayList(it) }, restore = { it.toList() })

/**
 * "New poll": the question, the options (two to start; a new empty one appears when the last gets text, up to 10, each
 * removable while more than 2 remain), "Allow multiple answers" and "Send poll". [onSend] gets the trimmed question and
 * options and calls back with an error message (the sheet then stays, text kept) or null when sent (the caller closes).
 */
@Composable
internal fun NewPollSheet(busy: Boolean, onDismiss: () -> Unit, onSend: (String, List<String>, Boolean, (Int?) -> Unit) -> Unit) {
    val c = BoolaaTheme.colors
    val view = LocalView.current
    var question by rememberSaveable { mutableStateOf("") }
    var options by rememberSaveable(stateSaver = OptionsSaver) { mutableStateOf(PollRules.initialOptions()) }
    var multiple by rememberSaveable { mutableStateOf(false) }
    var error by remember { mutableStateOf<Int?>(null) }
    BoolaaSheet(onDismiss, stringResource(R.string.poll_new_title), tag = "poll-sheet", spacing = 12.dp) {
        Text(stringResource(R.string.poll_question), style = Type.headline, color = c.textPrimary)
        BoolaaTextField(
            question, { question = it.take(PollRules.QUESTION_MAX) }, stringResource(R.string.poll_question_placeholder),
            singleLine = false, enabled = !busy, modifier = Modifier.testTag("poll-question"),
        )
        Text(stringResource(R.string.poll_options), style = Type.headline, color = c.textPrimary)
        val removable = PollRules.canRemove(options)
        options.forEachIndexed { i, text ->
            val n = i + 1
            Row(verticalAlignment = Alignment.CenterVertically) {
                BoolaaTextField(
                    text, { options = PollRules.editOption(options, i, it) }, stringResource(R.string.poll_option_placeholder, n),
                    enabled = !busy, modifier = Modifier.weight(1f).testTag("poll-option-$n"),
                )
                if (removable) {
                    val removeLabel = stringResource(R.string.poll_remove_option, n)
                    Box(
                        Modifier.padding(start = 4.dp).size(48.dp).clip(CircleShape)
                            .clickableRipple(enabled = !busy, role = Role.Button) { options = PollRules.removeOption(options, i) }
                            .semantics { contentDescription = removeLabel }
                            .testTag("poll-option-remove-$n"),
                        contentAlignment = Alignment.Center,
                    ) { Icon(BoolaaIcons.Close, contentDescription = null, tint = c.textSecondary, modifier = Modifier.size(20.dp)) }
                }
            }
        }
        // The whole row is the switch: "Allow multiple answers, off, switch".
        Row(
            Modifier.fillMaxWidth().heightIn(min = 56.dp).clip(RoundedCornerShape(Radius.field))
                .toggleable(value = multiple, enabled = !busy, role = Role.Switch, onValueChange = { Haptics.toggle(view, it); multiple = it })
                .testTag("poll-multiple")
                .padding(horizontal = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(stringResource(R.string.poll_multiple), style = Type.body.copy(fontWeight = FontWeight.Medium), color = c.textPrimary,
                modifier = Modifier.weight(1f).padding(end = 12.dp))
            Switch(multiple, onCheckedChange = null, enabled = !busy,
                colors = SwitchDefaults.colors(checkedTrackColor = PollHue.fill, checkedThumbColor = PollHue.onFill))
        }
        PrimaryButton(
            stringResource(R.string.poll_send),
            onClick = { onSend(question.trim(), PollRules.cleanOptions(options), multiple) { failed -> error = failed } },
            enabled = PollRules.canSend(question, options, busy), loading = busy, hue = PollHue,
            modifier = Modifier.widthIn(max = 640.dp).testTag("poll-send"),
        )
        ErrorDialog(error?.let { stringResource(it) }, onDismiss = { error = null })
    }
}
