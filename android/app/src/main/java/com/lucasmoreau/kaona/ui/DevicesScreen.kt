package com.lucasmoreau.kaona.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.lucasmoreau.kaona.account.KaonaAccount
import com.lucasmoreau.kaona.account.KaonaApi
import com.lucasmoreau.kaona.app.L
import kotlinx.coroutines.launch
import java.text.DateFormat
import java.util.Date

/**
 * Kaona ID › Signed-in devices: every device the account is open on, and a way
 * to sign one out - above all one approved here by mistake with a pairing
 * code. This phone's own session is shown first and is never signed out from
 * here: "Sign out" on the account screen does that.
 */
@Composable
fun DevicesScreen(onClose: () -> Unit) {
    val scope = rememberCoroutineScope()
    val user by KaonaAccount.user.collectAsState()
    var sessions by remember { mutableStateOf<List<KaonaAccount.DeviceSession>?>(null) }
    var loadProblem by remember { mutableStateOf<String?>(null) }
    var problem by remember { mutableStateOf<String?>(null) }
    var note by remember { mutableStateOf<String?>(null) }
    var busy by remember { mutableStateOf(false) }
    var closing by remember { mutableStateOf<DeviceGroup?>(null) }
    var confirmingOthers by remember { mutableStateOf(false) }

    // Signed out meanwhile - here, or the session found ended: nothing left to show.
    LaunchedEffect(user) { if (user == null) onClose() }

    suspend fun load() {
        try {
            sessions = KaonaAccount.sessions()
            loadProblem = null
        } catch (e: Exception) {
            loadProblem = e.message ?: ""
        }
    }
    LaunchedEffect(Unit) { load() }

    /** One sign-out at a time; the list is read again after it, whatever happened. */
    fun act(work: suspend () -> Unit) {
        busy = true
        scope.launch {
            try {
                work()
            } catch (e: KaonaApi.Failure) {
                // 404: already signed out elsewhere - the list read again shows it.
                if (e.status != 404) problem = e.message
            } catch (e: Exception) {
                problem = e.message ?: ""
            } finally {
                load()
                busy = false
            }
        }
    }

    val groups = sessions?.let { deviceGroups(it) }.orEmpty()
    val others = sessions?.count { !it.current } ?: 0

    Column(Modifier.fillMaxSize().background(Color.Black).statusBarsPadding().navigationBarsPadding()) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 8.dp, vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
            ToolIcon(Icons.AutoMirrored.Filled.ArrowBack, L.t("Close"), onClick = onClose)
            Spacer(Modifier.weight(1f))
            Text(L.t("Signed-in devices"), color = Color.White, fontWeight = FontWeight.SemiBold, fontSize = 16.sp)
            Spacer(Modifier.weight(1f))
            Spacer(Modifier.size(48.dp))
        }
        Column(Modifier.verticalScroll(rememberScrollState()).padding(horizontal = 16.dp).padding(bottom = 30.dp)) {
            Group(footer = L.t("Every device where your Kaona ID is open. Sign out the ones you don't recognise.")) {
                when {
                    sessions == null && loadProblem == null ->
                        Row(Modifier.fillMaxWidth().padding(14.dp)) {
                            CircularProgressIndicator(Modifier.size(18.dp), color = Color.White, strokeWidth = 2.dp)
                        }
                    sessions == null -> Text(loadProblem ?: "", color = Color.White, fontSize = 14.sp, modifier = Modifier.padding(14.dp))
                    else -> for (group in groups) DeviceRow(group, enabled = !busy) { closing = group }
                }
            }
            if (others > 0) {
                Group(footer = note) {
                    AccountAction(L.t("Sign out everywhere else"), Kaona.Red, enabled = !busy, busy = busy) { confirmingOthers = true }
                }
            } else if (sessions != null) {
                Text(listOfNotNull(note, L.t("No other device is signed in.")).joinToString(" "), color = Kaona.Faint, fontSize = 12.sp,
                    modifier = Modifier.padding(horizontal = 14.dp, vertical = 12.dp))
            }
        }
    }

    closing?.let { group ->
        AlertDialog(onDismissRequest = { closing = null },
            title = { Text(L.f("Sign out “%@”? It will have to sign in again.", group.label.ifEmpty { L.t("Unnamed device") })) },
            confirmButton = {
                TextButton(onClick = {
                    closing = null
                    act { for (session in group.sessions) KaonaAccount.signOut(session.id) }
                }) { Text(L.t("Sign it out"), color = Kaona.Red) }
            },
            dismissButton = { TextButton(onClick = { closing = null }) { Text(L.t("Cancel")) } })
    }
    if (confirmingOthers) {
        AlertDialog(onDismissRequest = { confirmingOthers = false },
            title = { Text(L.f("Sign out all other devices (%lld)? They will have to sign in again.", others)) },
            confirmButton = {
                TextButton(onClick = {
                    confirmingOthers = false
                    act { note = L.f("Devices signed out: %lld", KaonaAccount.signOutOthers()) }
                }) { Text(L.t("Sign out everywhere else"), color = Kaona.Red) }
            },
            dismissButton = { TextButton(onClick = { confirmingOthers = false }) { Text(L.t("Cancel")) } })
    }
    problem?.let {
        AlertDialog(onDismissRequest = { problem = null }, title = { Text("Kaona ID") }, text = { Text(it) },
            confirmButton = { TextButton(onClick = { problem = null }) { Text(L.t("OK")) } })
    }
}

@Composable
private fun DeviceRow(group: DeviceGroup, enabled: Boolean, onSignOut: () -> Unit) {
    Row(Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 10.dp), verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f)) {
            Text(group.label.ifEmpty { L.t("Unnamed device") }, color = Color.White, fontSize = 15.sp)
            val details = buildList {
                if (group.current) add(L.t("This device"))
                else if (group.lastSeenAt > 0) add(L.f("Last seen %@",
                    DateFormat.getDateTimeInstance(DateFormat.MEDIUM, DateFormat.SHORT, L.locale).format(Date(group.lastSeenAt))))
                if (group.sessions.size > 1) add(L.f("%lld sign-ins", group.sessions.size))
            }
            if (details.isNotEmpty()) Text(details.joinToString(" · "), color = Kaona.Faint, fontSize = 12.sp)
        }
        if (!group.current) {
            TextButton(enabled = enabled, onClick = onSignOut) { Text(L.t("Sign it out"), color = Kaona.Red.copy(alpha = if (enabled) 1f else 0.4f)) }
        }
    }
}

/** The sessions of one device, as the list shows them: one row each. */
internal data class DeviceGroup(
    val label: String,
    val current: Boolean,
    val sessions: List<KaonaAccount.DeviceSession>,
    val lastSeenAt: Long,
)

/**
 * This phone first, alone; then the other sessions grouped by their device's
 * name - every sign-in is a session, so one phone could otherwise show up a
 * dozen times - the most recently seen first.
 */
internal fun deviceGroups(sessions: List<KaonaAccount.DeviceSession>): List<DeviceGroup> {
    val current = sessions.filter { it.current }.map { DeviceGroup(it.device, true, listOf(it), it.lastSeenAt) }
    val others = sessions.filter { !it.current }.groupBy { it.device }
        .map { (label, list) -> DeviceGroup(label, false, list, list.maxOf { it.lastSeenAt }) }
        .sortedByDescending { it.lastSeenAt }
    return current + others
}
