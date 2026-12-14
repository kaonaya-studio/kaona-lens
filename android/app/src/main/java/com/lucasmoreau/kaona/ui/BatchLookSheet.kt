package com.lucasmoreau.kaona.ui

import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Check
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import com.lucasmoreau.kaona.CameraViewModel
import com.lucasmoreau.kaona.app.L

/** One look for several photographs, each re-developed from its original. */
@Composable
fun BatchLookSheet(model: CameraViewModel, count: Int, onCancel: () -> Unit, onApply: (String, Float) -> Unit) {
    var lookId by remember { mutableStateOf(model.selectedLookId) }
    var intensity by remember { mutableFloatStateOf(model.intensity) }
    Dialog(onDismissRequest = onCancel) {
        Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(16.dp)).background(Color(0xFF1C1C1E)).padding(16.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                ToolText(L.t("Cancel"), onCancel)
                Spacer(Modifier.weight(1f))
                Text(if (count == 1) L.f("Apply to %lld photo", count) else L.f("Apply to %lld photos", count),
                    color = Color.White, fontWeight = FontWeight.SemiBold, fontSize = 15.sp)
                Spacer(Modifier.weight(1f))
                Text(L.t("Apply"), color = Kaona.Yellow, fontWeight = FontWeight.SemiBold, fontSize = 15.sp,
                    modifier = Modifier.clickable { onApply(lookId, intensity) }.padding(8.dp))
            }
            LabelledSlider(L.t("Intensity"), intensity, 0f..1f, "${(intensity * 100).toInt()}%") { intensity = it }
            Text(L.t("Each photograph is re-developed from its original - the DNG when one was kept - with its own grain, white balance and the rest, and this look in place of its own. The results are saved as new photographs; the originals are not changed."),
                fontSize = 12.sp, color = Kaona.Faint, modifier = Modifier.padding(vertical = 8.dp))
            LazyColumn(Modifier.heightIn(max = 360.dp)) {
                item { LookRow(L.t("Neutral"), lookId.isEmpty()) { lookId = "" } }
                itemsIndexed(model.looks, key = { index, look -> "$index:${look.id}" }) { _, look ->
                    LookRow(look.name, lookId == look.id) { lookId = look.id }
                }
            }
        }
    }
}

@Composable
private fun LookRow(name: String, selected: Boolean, onClick: () -> Unit) {
    Row(Modifier.fillMaxWidth().clickable(onClick = onClick).padding(vertical = 12.dp, horizontal = 4.dp),
        verticalAlignment = Alignment.CenterVertically) {
        Text(name, color = Color.White, fontSize = 15.sp, modifier = Modifier.weight(1f))
        if (selected) Icon(Icons.Filled.Check, null, tint = Kaona.Yellow, modifier = Modifier.size(18.dp))
    }
}
