package com.lucasmoreau.kaona.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.lucasmoreau.kaona.app.L

/**
 * The privacy policy, as in the iPhone app and on lucasmoreau.fr/kaona/privacy,
 * in Android's words - and the one thing Android adds: the map's tiles.
 */
@Composable
fun PrivacyScreen(onClose: () -> Unit) {
    val sections = listOf(
        L.t("In short") to L.t("Kaona collects nothing about you unless you choose to sign in with a Kaona ID, which is optional. It has no analytics, no advertising and no tracking. Without an account, it sends nothing to its developer or to anyone else - unless you send a bug report yourself."),
        L.t("Photos and videos") to L.t("The camera and microphone are used only to take the photos and videos you ask for. They are saved to your phone's gallery. Kaona shows the photographs it took and edits what you choose. Nothing leaves your phone unless you share it yourself."),
        L.t("Location") to L.t("If you allow it, the place where a photo is taken is written into that photo, as the camera app does. It stays in the photo, on your phone; you can turn it off in Settings. When you share a photo from Kaona, its location is removed unless you choose to keep it."),
        L.t("The map") to L.t("The map of your photos is drawn with OpenStreetMap: to show it, the phone downloads map images of the area you look at from OpenStreetMap's servers. Those servers see that area - so roughly where the photos on it were taken - and your connection's IP address, as any website does. Nothing else about you or your photos is sent."),
        L.t("Presets, LUTs and backups") to L.t("Presets and LUTs you import, and the recipes you save, stay on your phone, unless you sign in with a Kaona ID (see Kaona ID). A backup goes only where you put it."),
        "Kaona ID" to L.t("Signing in is optional. If you do, your e-mail address is kept to identify your account, with the name of your phone and the dates you signed in. A code is e-mailed to you each time, through an e-mail delivery service that sees your address for that purpose only. Your camera settings and your recipes - and, with Kaona Pro, the presets and LUTs you imported - are kept with the account on the developer's server, so that you find them again on another phone or after reinstalling. They are not shared with anyone and not used for anything else. Your photos and videos are never sent. You can sign out at any time, and delete the account and everything kept with it at once, from Settings > Kaona ID."),
        L.t("Purchases") to L.t("Purchases are made through Google Play and handled by Google. Kaona learns only which purchases are yours, never your payment details."),
        L.t("Diagnostics") to L.t("Kaona keeps a technical log on your phone to help find faults. It is never sent anywhere unless you share it yourself or include it in a bug report; it is deleted with the app."),
        L.t("Bug reports") to L.t("If you report a bug from Settings, what you write, your phone's model, its Android version and Kaona's version - and the last lines of the technical log, if you leave it on - are sent to the Kaona suite's server, only then, and only to fix what went wrong. The server passes the report to the developer's Discord channel and keeps the 200 most recent reports; older ones are deleted as new ones arrive."),
        L.t("Children") to L.t("Kaona collects nothing from anyone who has not signed in, children included. Kaona ID is not meant for children."),
        L.t("Changes") to L.t("If this policy changes, the new version will be in the app and on its web page, with the date it was updated."),
    )
    Column(Modifier.fillMaxSize().background(Color.Black).statusBarsPadding().navigationBarsPadding()) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 6.dp)) {
            Spacer(Modifier.weight(1f))
            ToolText(L.t("Done"), onClose)
        }
        Column(Modifier.verticalScroll(rememberScrollState()).padding(horizontal = 20.dp).padding(bottom = 30.dp)) {
            Text(L.t("Privacy policy"), color = Color.White, fontSize = 26.sp, fontWeight = FontWeight.Bold)
            Text(L.f("Updated %@", java.time.LocalDate.of(2026, 12, 3)
                .format(java.time.format.DateTimeFormatter.ofLocalizedDate(java.time.format.FormatStyle.LONG).withLocale(L.locale))), color = Kaona.Faint, fontSize = 12.sp, modifier = Modifier.padding(top = 4.dp, bottom = 10.dp))
            for ((title, text) in sections) {
                Text(title, color = Color.White, fontSize = 17.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.padding(top = 16.dp))
                Text(text, color = Color.White.copy(alpha = 0.75f), fontSize = 14.sp, modifier = Modifier.padding(top = 4.dp))
            }
        }
    }
}
