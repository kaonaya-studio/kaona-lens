package com.lucasmoreau.kaona.ui

import android.app.Activity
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
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.AutoAwesome
import androidx.compose.material.icons.filled.AutoFixHigh
import androidx.compose.material.icons.filled.Backup
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.FileDownload
import androidx.compose.material.icons.filled.Filter
import androidx.compose.material.icons.filled.Layers
import androidx.compose.material.icons.filled.Palette
import androidx.compose.material.icons.automirrored.filled.ShowChart
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.lucasmoreau.kaona.app.L
import com.lucasmoreau.kaona.render.LookRepository
import com.lucasmoreau.kaona.store.Store

/** Kaona Pro: what it unlocks, the one purchase, and restoring it. */
@Composable
fun ProScreen(onClose: () -> Unit, onPrivacy: () -> Unit) {
    val context = LocalContext.current
    val pro by Store.isPro.collectAsState()
    val price by Store.price.collectAsState()
    val status by Store.status.collectAsState()
    var notice by remember { mutableStateOf<String?>(null) }

    Column(Modifier.fillMaxSize().background(Color.Black).statusBarsPadding().navigationBarsPadding()) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 6.dp)) {
            Spacer(Modifier.weight(1f))
            ToolText(L.t("Done"), onClose)
        }
        Column(Modifier.verticalScroll(rememberScrollState()).padding(horizontal = 20.dp).padding(bottom = 30.dp),
            horizontalAlignment = Alignment.CenterHorizontally) {
            Icon(Icons.Filled.AutoAwesome, null, tint = Kaona.Yellow, modifier = Modifier.size(40.dp))
            Text(L.t("Kaona Pro"), color = Color.White, fontSize = 26.sp, fontWeight = FontWeight.Bold,
                modifier = Modifier.padding(top = 8.dp))
            Text(L.t("Everything the camera and the editor can do."), color = Color.White.copy(alpha = 0.7f),
                fontSize = 15.sp, textAlign = TextAlign.Center, modifier = Modifier.padding(top = 4.dp, bottom = 16.dp))
            // The looks Pro adds, by the names on their padlocked cards in the strip.
            val proLooks = remember { LookRepository.looks.value.filter { it.pro }.map { it.name }.sorted() }
            if (proLooks.isNotEmpty()) {
                Feature(Icons.Filled.Palette, L.f("%lld more looks", proLooks.size), proLooks.joinToString(", "))
            }
            Feature(Icons.Filled.FileDownload, L.t("Your own presets and LUTs"),
                L.t("Import Lightroom presets and LUTs, calibrated to sit right on every photo."))
            Feature(Icons.AutoMirrored.Filled.ShowChart, L.t("Curves and colour"),
                L.t("Point curves, and the hue, saturation and brightness of each colour."))
            Feature(Icons.Filled.AutoFixHigh, L.t("Erase objects"),
                L.t("Paint over a cable, a passer-by, a speck of dust - it is filled from around it."))
            Feature(Icons.Filled.Layers, L.t("One look, many photos"), L.t("Apply a look to a whole selection at once."))
            Feature(Icons.Filled.Filter, L.t("Your edits as presets"),
                L.t("Save any edit as a preset of your own, ready for the next photo."))
            Feature(Icons.Filled.Backup, L.t("Backups"),
                L.t("Your presets, LUTs and recipes in one file, kept wherever you choose."))

            Column(Modifier.padding(top = 18.dp).fillMaxWidth().clip(RoundedCornerShape(12.dp)).background(Color(0xFF1C1C1E))) {
                if (pro) {
                    Row(Modifier.padding(16.dp), verticalAlignment = Alignment.CenterVertically) {
                        Icon(Icons.Filled.CheckCircle, null, tint = Kaona.Green, modifier = Modifier.size(20.dp))
                        Text("  " + L.t("Unlocked - thank you"), color = Kaona.Green, fontSize = 16.sp)
                    }
                } else {
                    Row(Modifier.fillMaxWidth().clickable { (context as? Activity)?.let(Store::buy) }.padding(16.dp),
                        verticalAlignment = Alignment.CenterVertically) {
                        Text(L.t("Unlock Kaona Pro"), color = Kaona.Yellow, fontSize = 16.sp, fontWeight = FontWeight.SemiBold,
                            modifier = Modifier.weight(1f))
                        Text(price ?: L.t("Unavailable"), color = Color.White, fontSize = 16.sp)
                    }
                }
            }
            Text(L.t("One purchase, no subscription."), color = Kaona.Faint, fontSize = 12.sp,
                modifier = Modifier.fillMaxWidth().padding(start = 14.dp, top = 6.dp))
            status?.takeIf { !pro }?.let {
                Text(L.t(it), color = Kaona.Faint, fontSize = 12.sp, modifier = Modifier.fillMaxWidth().padding(start = 14.dp, top = 2.dp))
            }
            Column(Modifier.padding(top = 18.dp).fillMaxWidth().clip(RoundedCornerShape(12.dp)).background(Color(0xFF1C1C1E))) {
                Text(L.t("Restore purchases"), color = Color.White, fontSize = 15.sp,
                    modifier = Modifier.fillMaxWidth().clickable {
                        Store.refreshPurchases { owned ->
                            notice = if (owned) L.t("Purchases restored.") else L.t("Nothing to restore on this Google account.")
                        }
                    }.padding(16.dp))
                LinkRow(L.t("Privacy policy"), "", Color.Transparent, onPrivacy)
            }
        }
    }
    notice?.let {
        AlertDialog(onDismissRequest = { notice = null }, title = { Text(it) },
            confirmButton = { TextButton(onClick = { notice = null }) { Text(L.t("OK")) } })
    }
}

@Composable
private fun Feature(icon: ImageVector, title: String, detail: String) {
    Row(Modifier.fillMaxWidth().padding(vertical = 8.dp)) {
        Icon(icon, null, tint = Kaona.Yellow, modifier = Modifier.size(26.dp).padding(top = 2.dp))
        Column(Modifier.padding(start = 14.dp)) {
            Text(title, color = Color.White, fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
            Text(detail, color = Color.White.copy(alpha = 0.65f), fontSize = 13.sp)
        }
    }
}

/** A locked feature's stand-in, with the way to unlock it. */
@Composable
fun ProLocked(title: String, detail: String, onUnlock: () -> Unit) {
    Column(Modifier.fillMaxWidth().padding(16.dp), horizontalAlignment = Alignment.CenterHorizontally) {
        Icon(androidx.compose.material.icons.Icons.Filled.AutoAwesome, null, tint = Kaona.Yellow, modifier = Modifier.size(22.dp))
        Text(title, color = Color.White, fontWeight = FontWeight.SemiBold, fontSize = 15.sp, modifier = Modifier.padding(top = 6.dp))
        Text(detail, color = Color.White.copy(alpha = 0.6f), fontSize = 13.sp, textAlign = TextAlign.Center)
        Text(L.t("Unlock Kaona Pro"), color = Color.Black, fontWeight = FontWeight.SemiBold, fontSize = 13.sp,
            modifier = Modifier.padding(top = 10.dp).clip(RoundedCornerShape(50)).background(Kaona.Yellow)
                .clickable(onClick = onUnlock).padding(horizontal = 16.dp, vertical = 8.dp))
    }
}
