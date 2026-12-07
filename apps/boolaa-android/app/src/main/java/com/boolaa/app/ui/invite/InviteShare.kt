package com.boolaa.app.ui.invite

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import androidx.compose.animation.animateColorAsState
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.boolaa.app.R
import com.boolaa.app.core.InviteLink
import com.boolaa.app.model.Bubble
import com.boolaa.app.ui.components.BoolaaIcons
import com.boolaa.app.ui.components.BoolaaSheet
import com.boolaa.app.ui.components.CircleIconButton
import com.boolaa.app.ui.components.Haptics
import com.boolaa.app.ui.components.MorphIcon
import com.boolaa.app.ui.components.bounceOn
import com.boolaa.app.ui.components.clickableRipple
import com.boolaa.app.ui.components.dashedBorder
import com.boolaa.app.ui.theme.BoolaaTheme
import com.boolaa.app.ui.theme.Hue
import com.boolaa.app.ui.theme.Motion
import com.boolaa.app.ui.theme.Radius
import com.boolaa.app.ui.theme.Type
import kotlinx.coroutines.delay

/**
 * The invite code as a ticket (grape wash, dashed outline) with the invite link, copy / share / QR. Shared by Settings
 * and the Home invite sheet. [inviterName] is the sharer's first name ([InviteLink.firstName]): links and the QR code
 * carry it as `?from=`. [onRotate] shows "New code" (Settings only, owner or admin).
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun InviteShareCard(bubble: Bubble, inviterName: String?, modifier: Modifier = Modifier, onRotate: (() -> Unit)? = null) {
    val context = LocalContext.current
    val view = LocalView.current
    var copied by remember { mutableStateOf(false) }
    var linkCopied by remember { mutableStateOf(false) }
    var showQr by rememberSaveable { mutableStateOf(false) }
    val link = InviteLink.url(bubble.inviteCode, inviterName)
    val linkShareText = stringResource(R.string.invite_link_share_text, bubble.name, link, bubble.inviteCode)
    val shareLinkLabel = stringResource(R.string.share_invite_link)
    val copyLinkLabel = stringResource(R.string.copy_invite_link)
    LaunchedEffect(linkCopied) { if (linkCopied) { delay(Motion.COPIED_MS); linkCopied = false } }
    // Both Share buttons send the same message: the link plus the code to type.
    val shareText = linkShareText
    val shareTitle = stringResource(R.string.share_invite_code)
    val copyLabel = stringResource(R.string.copy_invite_code)
    val grape = Hue.grape
    val locale = LocalConfiguration.current.locales[0]
    LaunchedEffect(copied) { if (copied) { delay(Motion.COPIED_MS); copied = false } }
    Column(
        modifier.fillMaxWidth().clip(RoundedCornerShape(Radius.card)).background(grape.wash)
            .dashedBorder(grape.text.copy(alpha = 0.45f), Radius.card, dash = 7.dp, gap = 6.dp).padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        Text(stringResource(R.string.invite_code).uppercase(locale), style = Type.caption.copy(fontWeight = FontWeight.Black),
            color = grape.text)
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(bubble.inviteCode, style = Type.title.copy(letterSpacing = 3.sp), color = grape.text, maxLines = 1, softWrap = false,
                overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f).testTag("invite-code"))
            val copyFill by animateColorAsState(if (copied) Hue.mint.fill else grape.fill.copy(alpha = 0.16f), Motion.fade())
            Box(
                Modifier.size(48.dp).bounceOn(copied, from = 0.8f, enabled = copied).clip(CircleShape).background(copyFill)
                    .clickableRipple(scale = 0.88f) {
                        val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
                        cm.setPrimaryClip(ClipData.newPlainText(shareTitle, bubble.inviteCode))
                        copied = true
                        Haptics.success(view)
                    }
                    .semantics { contentDescription = copyLabel; role = Role.Button }
                    .testTag("copy-invite"),
                contentAlignment = Alignment.Center,
            ) {
                MorphIcon(if (copied) BoolaaIcons.Check else BoolaaIcons.Copy, tint = if (copied) Hue.mint.onFill else grape.text, modifier = Modifier.size(22.dp))
            }
            Spacer(Modifier.width(8.dp))
            CircleIconButton(BoolaaIcons.Share, shareTitle, onClick = {
                val send = Intent(Intent.ACTION_SEND).apply { type = "text/plain"; putExtra(Intent.EXTRA_TEXT, shareText) }
                context.startActivity(Intent.createChooser(send, shareTitle))
            }, filled = true, size = 44.dp, modifier = Modifier.testTag("share-invite"))
        }
        // Invite link https://boolaa.ro/join/CODE?from=Name (spec "Invite links"): opens the app, or the web page without it.
        Text(stringResource(R.string.invite_link).uppercase(locale), style = Type.caption.copy(fontWeight = FontWeight.Black),
            color = grape.text, modifier = Modifier.padding(top = 6.dp))
        Text(link, style = Type.subheadline, color = grape.text, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.testTag("invite-link"))
        FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp), itemVerticalAlignment = Alignment.CenterVertically) {
            CircleIconButton(if (linkCopied) BoolaaIcons.Check else BoolaaIcons.Copy, copyLinkLabel, onClick = {
                val cm = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
                cm.setPrimaryClip(ClipData.newPlainText(copyLinkLabel, link))
                linkCopied = true
                Haptics.success(view)
            }, size = 44.dp, modifier = Modifier.testTag("copy-invite-link"))
            CircleIconButton(BoolaaIcons.Share, shareLinkLabel, onClick = {
                val send = Intent(Intent.ACTION_SEND).apply { type = "text/plain"; putExtra(Intent.EXTRA_TEXT, linkShareText) }
                context.startActivity(Intent.createChooser(send, shareLinkLabel))
            }, size = 44.dp, modifier = Modifier.testTag("share-invite-link"))
            CircleIconButton(BoolaaIcons.QrCode, stringResource(R.string.invite_qr_code), onClick = { showQr = true },
                size = 44.dp, modifier = Modifier.testTag("show-invite-qr"))
            if (onRotate != null) {
                Spacer(Modifier.weight(1f, fill = true))
                TextButton(onClick = onRotate, modifier = Modifier.testTag("rotate-invite")) {
                    Text(stringResource(R.string.rotate_invite_code), style = Type.headline, color = grape.text)
                }
            }
        }
    }
    if (showQr) InviteQrDialog(bubble.name, link, onDismiss = { showQr = false })
}

/** The invite link as a QR code (dark modules on white, so cameras read it in dark mode too). */
@Composable
private fun InviteQrDialog(bubbleName: String, link: String, onDismiss: () -> Unit) {
    val matrix = remember(link) { InviteLink.qrMatrix(link) }
    val qrLabel = stringResource(R.string.invite_qr_code)
    AlertDialog(
        onDismissRequest = onDismiss,
        confirmButton = { TextButton(onClick = onDismiss) { Text(stringResource(R.string.done), style = Type.headline, color = Hue.grape.text) } },
        title = { Text(qrLabel, style = Type.title2) },
        text = {
            Column(Modifier.fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Canvas(
                    Modifier.size(240.dp).clip(RoundedCornerShape(16.dp)).background(Color.White)
                        .semantics { contentDescription = qrLabel }.testTag("invite-qr"),
                ) {
                    val cell = size.minDimension / matrix.width
                    for (y in 0 until matrix.height) for (x in 0 until matrix.width) {
                        if (matrix[x, y]) drawRect(Color.Black, topLeft = Offset(x * cell, y * cell), size = Size(cell + 0.5f, cell + 0.5f))
                    }
                }
                Text(stringResource(R.string.invite_qr_hint, bubbleName), style = Type.subheadline, textAlign = TextAlign.Center)
            }
        },
        shape = RoundedCornerShape(Radius.hero), containerColor = BoolaaTheme.colors.card,
    )
}

/**
 * Home's invite sheet (spec "Invite links"): how inviting works, then the shared invite card (link, share, copy, QR and
 * the code). "New code" stays in Settings.
 */
@Composable
fun InviteFriendsSheet(bubble: Bubble, inviterName: String?, onDismiss: () -> Unit) {
    BoolaaSheet(onDismiss, stringResource(R.string.invite_sheet_title), tag = "invite-sheet", spacing = 16.dp) {
        Text(stringResource(R.string.invite_sheet_body), style = Type.body, color = BoolaaTheme.colors.textSecondary)
        InviteShareCard(bubble, inviterName)
    }
}
