package com.lucasmoreau.kaona.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.lucasmoreau.kaona.app.BugReport
import com.lucasmoreau.kaona.app.L
import kotlinx.coroutines.launch

/** Report a bug: what went wrong, in the person's words, sent only when they tap Send. */
@Composable
fun BugReportScreen(onClose: () -> Unit) {
    val scope = rememberCoroutineScope()
    var message by remember { mutableStateOf("") }
    var includeLog by remember { mutableStateOf(true) }
    var sending by remember { mutableStateOf(false) }
    var notice by remember { mutableStateOf<String?>(null) }
    var sent by remember { mutableStateOf(false) }

    // A report on its way finishes before the screen can be left.
    BackHandler(enabled = sending) {}

    Column(Modifier.fillMaxSize().background(Color.Black).statusBarsPadding().navigationBarsPadding().imePadding()) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
            ToolText(L.t("Cancel")) { if (!sending) onClose() }
            Spacer(Modifier.weight(1f))
            Text(L.t("Report a bug"), color = Color.White, fontWeight = FontWeight.SemiBold, fontSize = 16.sp)
            Spacer(Modifier.weight(1f))
            val canSend = message.trim().length >= BugReport.MIN_LENGTH && !sending
            Text(if (sending) L.t("Sending…") else L.t("Send"), color = Kaona.Yellow, fontSize = 15.sp,
                fontWeight = FontWeight.SemiBold,
                modifier = Modifier.alpha(if (canSend) 1f else 0.4f)
                    .then(if (canSend) Modifier.clickableNoRipple {
                        sending = true
                        scope.launch {
                            val outcome = BugReport.send(message, includeLog)
                            sending = false
                            when (outcome) {
                                BugReport.Outcome.Sent -> {
                                    sent = true
                                    notice = L.t("Thank you - your report was sent.")
                                }
                                BugReport.Outcome.TooSoon -> notice = L.t("Please wait a minute before sending another report.")
                                BugReport.Outcome.TooShort -> notice = L.t("Say a little more about what went wrong.")
                                is BugReport.Outcome.Failed ->
                                    notice = L.t("The report could not be sent. Check the connection and try again.")
                            }
                        }
                    } else Modifier)
                    .padding(horizontal = 10.dp, vertical = 8.dp))
        }
        Column(Modifier.verticalScroll(rememberScrollState()).padding(horizontal = 16.dp).padding(bottom = 30.dp)) {
            Text(L.t("Tell me what went wrong: what you did, what you expected, and what happened instead."),
                color = Color.White.copy(alpha = 0.75f), fontSize = 14.sp, modifier = Modifier.padding(top = 12.dp, bottom = 12.dp))
            OutlinedTextField(
                value = message,
                onValueChange = { message = it.take(8000) },
                placeholder = { Text(L.t("What happened?")) },
                enabled = !sending,
                modifier = Modifier.fillMaxWidth().heightIn(min = 180.dp),
                colors = OutlinedTextFieldDefaults.colors(
                    focusedTextColor = Color.White, unfocusedTextColor = Color.White,
                    focusedBorderColor = Kaona.Yellow, unfocusedBorderColor = Color.White.copy(alpha = 0.25f),
                    cursorColor = Kaona.Yellow,
                ),
            )
            Group(footer = L.t("Your message, your phone's model, its Android version and Kaona's version are sent to the developer, with the last lines of the technical log if you leave it on. Nothing is sent until you tap Send.")) {
                SettingSwitch(L.t("Include the technical log"), includeLog) { includeLog = it }
            }
        }
    }
    notice?.let {
        AlertDialog(
            onDismissRequest = { notice = null; if (sent) onClose() },
            title = { Text(it) },
            confirmButton = { TextButton(onClick = { notice = null; if (sent) onClose() }) { Text(L.t("OK")) } },
        )
    }
}
