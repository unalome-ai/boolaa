package com.boolaa.app.ui.settings

import android.os.Build
import android.widget.Toast
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextAlign
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewmodel.compose.viewModel
import com.boolaa.app.AppContainer
import com.boolaa.app.BuildConfig
import com.boolaa.app.R
import com.boolaa.app.core.Feedback
import com.boolaa.app.core.FeedbackKind
import com.boolaa.app.state.LocaleManager
import com.boolaa.app.ui.BaseViewModel
import com.boolaa.app.ui.ErrorDialogFor
import com.boolaa.app.ui.LocalAppContainer
import com.boolaa.app.ui.components.BoolaaSheet
import com.boolaa.app.ui.components.BoolaaTextField
import com.boolaa.app.ui.components.PrimaryButton
import com.boolaa.app.ui.components.SegmentedPill
import com.boolaa.app.ui.theme.BoolaaTheme
import com.boolaa.app.ui.theme.Type

class FeedbackViewModel(private val container: AppContainer) : BaseViewModel() {
    /** Inserts the row (return=minimal); failures open the error dialog ('too many feedback' → the rate-limit text). */
    fun send(kind: FeedbackKind, message: String, bubbleId: String?, onSent: () -> Unit) = launchCatching(onSuccess = onSent) {
        container.api.sendFeedback(
            Feedback.payload(
                kind = kind,
                message = message,
                appVersion = Feedback.appVersion(BuildConfig.VERSION_NAME, BuildConfig.VERSION_CODE),
                locale = LocaleManager.effective(),
                device = Feedback.device(Build.MANUFACTURER, Build.MODEL, Build.VERSION.RELEASE),
                bubbleId = bubbleId,
            )
        )
    }
}

/**
 * Settings → Send feedback (docs/boolaa-spec.md "Send feedback"): Report a problem / Suggest an improvement, the message
 * (≤ 4000, counter near the limit), what is sent, and Send. On success the sheet closes and a toast thanks the user
 * (TalkBack reads toasts politely, like the app's other confirmations).
 */
@Composable
fun FeedbackSheet(bubbleId: String?, onDismiss: () -> Unit) {
    val container = LocalAppContainer.current
    val vm: FeedbackViewModel = viewModel(key = "feedback") { FeedbackViewModel(container) }
    val busy by vm.busy.collectAsStateWithLifecycle()
    var kind by rememberSaveable { mutableStateOf(FeedbackKind.PROBLEM) }
    var message by rememberSaveable { mutableStateOf("") }
    val context = LocalContext.current
    val thanks = stringResource(R.string.feedback_thanks)
    val c = BoolaaTheme.colors

    BoolaaSheet(onDismiss, stringResource(R.string.feedback_title), tag = "feedback-sheet") {
        SegmentedPill(
            options = listOf(
                FeedbackKind.PROBLEM to stringResource(R.string.feedback_kind_problem),
                FeedbackKind.IDEA to stringResource(R.string.feedback_kind_idea),
            ),
            selected = kind, onSelect = { kind = it },
            tagFor = { if (it == FeedbackKind.PROBLEM) "feedback-kind-problem" else "feedback-kind-idea" },
        )
        BoolaaTextField(
            message, { message = it.take(Feedback.MESSAGE_MAX) },
            stringResource(if (kind == FeedbackKind.PROBLEM) R.string.feedback_placeholder_problem else R.string.feedback_placeholder_idea),
            singleLine = false, minLines = 5, enabled = !busy, modifier = Modifier.testTag("feedback-message"),
        )
        if (Feedback.showsCounter(message.length)) {
            Text(stringResource(R.string.requests_note_counter, message.length, Feedback.MESSAGE_MAX), style = Type.caption2,
                color = c.textSecondary, textAlign = TextAlign.End, modifier = Modifier.fillMaxWidth().testTag("feedback-counter"))
        }
        Text(stringResource(R.string.feedback_note), style = Type.subheadline, color = c.textSecondary)
        PrimaryButton(
            stringResource(R.string.feedback_send),
            onClick = {
                vm.send(kind, message, bubbleId) {
                    onDismiss()
                    Toast.makeText(context.applicationContext, thanks, Toast.LENGTH_SHORT).show()
                }
            },
            enabled = Feedback.canSend(message, busy), loading = busy, modifier = Modifier.testTag("feedback-send"),
        )
        ErrorDialogFor(vm)
    }
}
