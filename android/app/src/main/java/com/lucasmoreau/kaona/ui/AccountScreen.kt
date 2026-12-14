package com.lucasmoreau.kaona.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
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
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.AccountCircle
import androidx.compose.material.icons.filled.Warning
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.OffsetMapping
import androidx.compose.ui.text.input.TransformedText
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.lucasmoreau.kaona.account.KaonaAccount
import com.lucasmoreau.kaona.account.KaonaApi
import com.lucasmoreau.kaona.app.L
import com.lucasmoreau.kaona.store.Store
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import java.text.DateFormat
import java.util.Date

/**
 * Kaona ID: signing in, what it brings, signing another Kaona app in, and
 * leaving - signing out, or deleting the account altogether.
 *
 * Optional from end to end. Nothing in the camera or the editor asks for it,
 * and this screen says so before it asks for an address.
 */
@Composable
fun AccountScreen(onClose: () -> Unit, onPro: () -> Unit, onPrivacy: () -> Unit, onDevices: () -> Unit) {
    val scope = rememberCoroutineScope()
    val context = androidx.compose.ui.platform.LocalContext.current
    val user by KaonaAccount.user.collectAsState()
    val syncing by KaonaAccount.isSyncing.collectAsState()
    val note by KaonaAccount.syncNote.collectAsState()
    val lastSync by KaonaAccount.lastSync.collectAsState()
    val pro by Store.isPro.collectAsState()

    var email by remember { mutableStateOf("") }
    var code by remember { mutableStateOf("") }
    var codeSent by remember { mutableStateOf(false) }
    var busy by remember { mutableStateOf(false) }
    var problem by remember { mutableStateOf<String?>(null) }
    var pairing by remember { mutableStateOf("") }
    var pairingRequest by remember { mutableStateOf<String?>(null) }
    var confirmingSignOut by remember { mutableStateOf(false) }
    var confirmingDelete by remember { mutableStateOf(false) }

    val cleanEmail = email.trim().lowercase()
    val digits = code.filter { it.isDigit() }

    /** One thing at a time, with what went wrong said in a dialog. */
    fun run(work: suspend () -> Unit) {
        busy = true
        scope.launch {
            try {
                work()
            } catch (e: KaonaApi.Failure) {
                problem = if (e.status == 400 || e.status == 404) L.t("That code is wrong or has expired. Ask for a new one.") else e.message
            } catch (e: Exception) {
                problem = e.message ?: ""
            } finally {
                busy = false
            }
        }
    }

    Column(Modifier.fillMaxSize().background(Color.Black).statusBarsPadding().navigationBarsPadding()) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 8.dp, vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
            ToolIcon(Icons.AutoMirrored.Filled.ArrowBack, L.t("Close"), onClick = onClose)
            Spacer(Modifier.weight(1f))
            Text("Kaona ID", color = Color.White, fontWeight = FontWeight.SemiBold, fontSize = 16.sp)
            Spacer(Modifier.weight(1f))
            Spacer(Modifier.size(48.dp))
        }
        Column(Modifier.verticalScroll(rememberScrollState()).padding(horizontal = 16.dp).padding(bottom = 30.dp)) {
            val current = user
            if (current == null) {
                Group(header = L.t("Sign in"),
                    footer = if (codeSent) L.f("A code was sent to %@. It is good for a few minutes.", cleanEmail) + " " +
                        L.t("Type it here, or touch the link in the e-mail on this phone.")
                    else L.t("No password: a code is sent to your address each time you sign in. The same Kaona ID works in every Kaona app.")) {
                    OutlinedTextField(email, { email = it }, enabled = !codeSent, singleLine = true,
                        label = { Text(L.t("E-mail address")) },
                        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Email, capitalization = KeyboardCapitalization.None, autoCorrectEnabled = false),
                        modifier = Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 8.dp))
                    if (codeSent) {
                        OutlinedTextField(code, { code = it }, singleLine = true, label = { Text(L.t("Six-digit code")) },
                            keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.NumberPassword),
                            modifier = Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 8.dp))
                        // The code copied from the mail or its notification, in one touch.
                        AccountAction(L.t("Paste the code"), Color.White, enabled = !busy) {
                            val clip = context.getSystemService(android.content.ClipboardManager::class.java)
                                ?.primaryClip?.takeIf { it.itemCount > 0 }?.getItemAt(0)?.coerceToText(context)?.toString().orEmpty()
                            code = clip.filter { it.isDigit() }.take(6)
                        }
                        AccountAction(L.t("Sign in"), Kaona.Yellow, enabled = !busy && digits.length == 6, busy = busy) {
                            run { KaonaAccount.signIn(cleanEmail, digits) }
                        }
                        AccountAction(L.t("Use another address"), Color.White, enabled = !busy) {
                            codeSent = false
                            code = ""
                        }
                    } else {
                        AccountAction(L.t("Send me a code"), Kaona.Yellow, enabled = !busy && cleanEmail.contains("@"), busy = busy) {
                            run {
                                KaonaAccount.requestCode(cleanEmail)
                                codeSent = true
                            }
                        }
                    }
                }
                Group(header = L.t("What an account is for"), footer = L.t("An account is optional. Kaona Lens works fully without one.")) {
                    for (line in listOf(
                        L.t("Your camera settings and recipes, on every phone you sign in on"),
                        L.t("With Kaona Pro, the presets and LUTs you imported"),
                        L.t("Your photos are never sent: they stay on your phone"),
                    )) {
                        Text(line, color = Color.White, fontSize = 14.sp, modifier = Modifier.padding(horizontal = 14.dp, vertical = 9.dp))
                    }
                }
            } else {
                Group {
                    Row(Modifier.fillMaxWidth().padding(14.dp), verticalAlignment = Alignment.CenterVertically) {
                        Icon(Icons.Filled.AccountCircle, contentDescription = null, tint = Kaona.Yellow, modifier = Modifier.size(40.dp))
                        Column(Modifier.padding(start = 12.dp)) {
                            Text(current.label, color = Color.White, fontSize = 15.sp)
                            Text(L.t("Signed in"), color = Kaona.Faint, fontSize = 12.sp)
                        }
                    }
                }
                val footer = buildList {
                    if (lastSync > 0) add(L.f("Last synchronised %@.", DateFormat.getDateTimeInstance(DateFormat.MEDIUM, DateFormat.SHORT).format(Date(lastSync))))
                    note?.let { add(it) }
                    add(L.t("Settings, recipes and looks only - never a photo."))
                    add(L.t("Presets made in Kaona Frame come here as recipes."))
                }.joinToString(" ")
                Group(header = L.t("Synchronisation"), footer = footer) {
                    AccountAction(L.t("Synchronise now"), Color.White, enabled = !syncing, busy = syncing) { KaonaAccount.sync() }
                    if (!pro) AccountAction(L.t("Your imported presets and LUTs follow you with Kaona Pro"), Kaona.Yellow, onClick = onPro)
                }
                Group(header = L.t("Another Kaona app"),
                    footer = L.t("To sign another Kaona app in without typing your address there, enter the code it shows - or point this camera at its QR code.")) {
                    // Only the 8 letters and digits are kept; the hyphen is drawn.
                    OutlinedTextField(pairing, { pairing = pairingCharacters(it) }, singleLine = true, placeholder = { Text("ABCD-EFGH") },
                        textStyle = androidx.compose.ui.text.TextStyle(fontFamily = FontFamily.Monospace, color = Color.White, fontSize = 16.sp),
                        visualTransformation = PairingCodeHyphen,
                        keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Characters, autoCorrectEnabled = false,
                            keyboardType = KeyboardType.Ascii, imeAction = ImeAction.Go),
                        keyboardActions = KeyboardActions(onGo = { if (pairing.length == 8) pairingRequest = formatPairingCode(pairing) }),
                        modifier = Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 8.dp))
                    AccountAction(L.t("Sign that device in"), Color.White, enabled = pairing.length == 8) { pairingRequest = formatPairingCode(pairing) }
                }
                Group(footer = L.t("Every device where your Kaona ID is open. Sign out the ones you don't recognise.")) {
                    LinkRow(L.t("Signed-in devices"), "", Color.Transparent, onDevices)
                }
                Group(footer = L.t("Signing out leaves everything on this phone as it is. Deleting removes the account and everything kept with it, for every Kaona app.")) {
                    AccountAction(L.t("Sign out"), Color.White) { confirmingSignOut = true }
                    AccountAction(L.t("Delete my Kaona ID…"), Kaona.Red) { confirmingDelete = true }
                }
            }
            Group { LinkRow(L.t("Privacy policy"), "", Color.Transparent, onPrivacy) }
        }
    }

    pairingRequest?.let { PairingDialog(it) { pairingRequest = null } }
    if (confirmingSignOut) {
        AlertDialog(onDismissRequest = { confirmingSignOut = false }, title = { Text(L.t("Sign out of Kaona ID?")) },
            confirmButton = { TextButton(onClick = { confirmingSignOut = false; run { KaonaAccount.signOut() } }) { Text(L.t("Sign out")) } },
            dismissButton = { TextButton(onClick = { confirmingSignOut = false }) { Text(L.t("Cancel")) } })
    }
    if (confirmingDelete) {
        AlertDialog(onDismissRequest = { confirmingDelete = false }, title = { Text(L.t("Delete your Kaona ID?")) },
            text = { Text(L.t("The account is deleted at once, with everything kept with it for every Kaona app: settings, looks, and what the other apps saved. It cannot be undone. Your photos and what is on this phone stay.")) },
            confirmButton = {
                TextButton(onClick = { confirmingDelete = false; run { KaonaAccount.deleteAccount() } }) {
                    Text(L.t("Delete my Kaona ID"), color = Kaona.Red)
                }
            },
            dismissButton = { TextButton(onClick = { confirmingDelete = false }) { Text(L.t("Cancel")) } })
    }
    problem?.let {
        AlertDialog(onDismissRequest = { problem = null }, title = { Text("Kaona ID") }, text = { Text(it) },
            confirmButton = { TextButton(onClick = { problem = null }) { Text(L.t("OK")) } })
    }
}

@Composable
internal fun AccountAction(label: String, color: Color, enabled: Boolean = true, busy: Boolean = false, onClick: () -> Unit) {
    Row(Modifier.fillMaxWidth().clickable(enabled = enabled, onClick = onClick).padding(14.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(label, color = color.copy(alpha = if (enabled) 1f else 0.4f), fontSize = 15.sp, modifier = Modifier.weight(1f))
        if (busy) CircularProgressIndicator(Modifier.size(18.dp), color = Color.White, strokeWidth = 2.dp)
    }
}

/**
 * Signing another Kaona app in to this account, after showing which device
 * asked: a code can come from a screen that is not one's own. Beside the name
 * the other device chose for itself, what the server knows of the code - how
 * long ago it was asked for, and a warning when it was asked from another
 * network than this phone's.
 */
@Composable
fun PairingDialog(code: String, onClose: () -> Unit) {
    val scope = rememberCoroutineScope()
    var pairing by remember { mutableStateOf<KaonaAccount.Pairing?>(null) }
    var message by remember { mutableStateOf<String?>(null) }
    var done by remember { mutableStateOf(false) }
    var busy by remember { mutableStateOf(false) }
    // The age of the code, kept current while the dialog is open.
    var now by remember { mutableLongStateOf(System.currentTimeMillis()) }
    LaunchedEffect(Unit) {
        while (true) {
            delay(15_000)
            now = System.currentTimeMillis()
        }
    }

    fun explain(e: Exception): String =
        if (e is KaonaApi.Failure && (e.status == 404 || e.status == 400)) L.t("This code is unknown or has expired. Show a new one on the other device.")
        else e.message ?: ""

    LaunchedEffect(code) {
        if (!KaonaAccount.isSignedIn) {
            message = L.t("Sign in to your Kaona ID first, in Settings, then show this code again.")
            return@LaunchedEffect
        }
        try { pairing = KaonaAccount.lookUp(code) } catch (e: Exception) { message = explain(e) }
    }

    AlertDialog(
        onDismissRequest = onClose,
        title = { Text("Kaona ID") },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState())) {
                val found = pairing
                when {
                    done -> {
                        Text(L.t("Done. The other device is signing in."))
                        Text(L.t("You can sign it out at any time in Kaona ID › Signed-in devices."), fontSize = 13.sp,
                            modifier = Modifier.padding(top = 10.dp))
                    }
                    message != null -> Text(message ?: "")
                    found == null -> CircularProgressIndicator(Modifier.size(22.dp), strokeWidth = 2.dp)
                    else -> {
                        if (found.otherNetwork) {
                            Column(Modifier.fillMaxWidth().padding(bottom = 12.dp)
                                .background(Kaona.Red.copy(alpha = 0.14f), RoundedCornerShape(10.dp)).padding(12.dp)) {
                                Row(verticalAlignment = Alignment.CenterVertically) {
                                    Icon(Icons.Filled.Warning, contentDescription = null, tint = Kaona.Red, modifier = Modifier.size(20.dp))
                                    Text(L.t("Careful: this code was requested from another network."), color = Kaona.Red,
                                        fontWeight = FontWeight.SemiBold, modifier = Modifier.padding(start = 8.dp))
                                }
                                Text(L.t("Only approve it if the device is in front of you, showing this code on its own screen. Otherwise, someone else would be signing their device in to your account."),
                                    fontSize = 13.sp, modifier = Modifier.padding(top = 6.dp))
                            }
                        }
                        Text(L.t("Sign this device in to your Kaona ID?"), fontWeight = FontWeight.SemiBold)
                        Text(L.t("Presents itself as:"), fontSize = 13.sp, modifier = Modifier.padding(top = 10.dp))
                        Text(KaonaAccount.deviceLabel(found.device).ifEmpty { L.t("Unnamed device") }, fontSize = 18.sp,
                            fontWeight = FontWeight.SemiBold, modifier = Modifier.padding(bottom = 4.dp))
                        found.ageMinutes(now)?.let { minutes ->
                            Text(if (minutes < 1) L.t("Requested less than a minute ago") else L.f("Requested %lld min ago", minutes),
                                fontSize = 13.sp, modifier = Modifier.padding(bottom = 10.dp))
                        }
                        Text(L.t("It will have your Kaona ID as this phone does. Only approve a device that is yours."), fontSize = 13.sp)
                    }
                }
            }
        },
        confirmButton = {
            if (pairing != null && !done && message == null) {
                TextButton(enabled = !busy, onClick = {
                    busy = true
                    scope.launch {
                        try {
                            KaonaAccount.approve(code)
                            done = true
                        } catch (e: Exception) {
                            message = explain(e)
                        } finally {
                            busy = false
                        }
                    }
                }) { Text(L.t("Sign it in")) }
            }
        },
        dismissButton = { TextButton(onClick = onClose) { Text(if (done || message != null) L.t("Done") else L.t("Cancel")) } },
    )
}

// The pairing code

/// What is typed or pasted in a device code, down to the 8 letters and digits
/// the field keeps: upper case, spaces and hyphens dropped. The alphabet is not
/// checked here - the server answers for a code it does not know.
internal fun pairingCharacters(typed: String): String =
    typed.uppercase().filter { it in 'A'..'Z' || it in '0'..'9' }.take(8)

/// The code as the server and the other app show it: `ABCD-EFGH`.
internal fun formatPairingCode(chars: String): String =
    if (chars.length < 4) chars else chars.take(4) + "-" + chars.drop(4)

/// Draws the hyphen after the 4th character, as soon as there is one, without
/// putting it in the text - so Backspace right after it removes the 4th
/// character, and the cursor never stops inside it.
private object PairingCodeHyphen : VisualTransformation {
    override fun filter(text: AnnotatedString): TransformedText {
        val raw = text.text
        val mapping = object : OffsetMapping {
            override fun originalToTransformed(offset: Int) = if (offset >= 4) offset + 1 else offset
            override fun transformedToOriginal(offset: Int) = (if (offset > 4) offset - 1 else offset).coerceAtMost(raw.length)
        }
        return TransformedText(AnnotatedString(formatPairingCode(raw)), mapping)
    }
}
