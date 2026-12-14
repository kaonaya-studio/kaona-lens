package com.lucasmoreau.kaona.ui

import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material.icons.filled.Tune
import androidx.compose.material.icons.outlined.Thermostat
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.tween
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.lucasmoreau.kaona.CameraViewModel
import com.lucasmoreau.kaona.app.L
import com.lucasmoreau.kaona.photos.SaveOptions
import com.lucasmoreau.kaona.photos.ShotRecipe
import com.lucasmoreau.kaona.render.AspectRatio
import com.lucasmoreau.kaona.store.Store

/**
 * The look panel, section by section as on the iPhone: the strip, intensity,
 * grain, halation, black point, what the shutter saves, white balance,
 * vignette, lens, framing, viewfinder aids, timer and recipes.
 */
@Composable
fun LookPanel(model: CameraViewModel, onClose: () -> Unit, onPresets: () -> Unit, onPro: () -> Unit) {
    val maxHeight = (LocalConfiguration.current.screenHeightDp * 0.5f).dp
    var naming by remember { mutableStateOf(false) }
    Column(
        Modifier
            .fillMaxWidth()
            .padding(horizontal = 12.dp)
            .padding(bottom = 16.dp)
            .navigationBarsPadding()
            .clip(RoundedCornerShape(18.dp))
            .background(Kaona.Panel)
            .pointerInput(Unit) {
                var pulled = 0f
                detectVerticalDragGestures(
                    onDragStart = { pulled = 0f },
                    onDragEnd = { if (pulled > 40.dp.toPx()) onClose() },
                ) { _, amount -> pulled += amount }
            }
            .padding(16.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Box(Modifier.size(36.dp, 4.dp).clip(CircleShape).background(Color.White.copy(alpha = 0.3f)))
        Column(
            Modifier.heightIn(max = maxHeight).verticalScroll(rememberScrollState()).padding(top = 10.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            LookStrip(model, onPresets, onPro)
            if (model.selectedLook != null) {
                LabelledSlider(L.t("Intensity"), model.intensity, 0f..1f, "${(model.intensity * 100).toInt()}%",
                    onChange = model::changeIntensity)
            }
            LabelledSlider(L.t("Grain"), model.grain, 0f..1f, percent(model.grain), onChange = model::changeGrain)
            LabelledSlider(L.t("Halation"), model.halation, 0f..1f, percent(model.halation), onChange = model::changeHalation)
            LabelledSlider(L.t("Black"), model.blackPoint, -0.4f..0.4f, signed(model.blackPoint), onChange = model::changeBlackPoint)
            SaveRow(model)
            HorizontalDivider(color = Color.White.copy(alpha = 0.15f))
            LabelledSlider(L.t("Temp"), model.temperature, -1f..1f, signed(model.temperature), onChange = {
                model.changeTemperature(it)
                KaonaHud.show(Icons.Outlined.Thermostat, (it + 1f) / 2f, signed(it))
            })
            LabelledSlider(L.t("Tint"), model.tint, -1f..1f, signed(model.tint), onChange = model::changeTint)
            LabelledSlider(L.t("Vignette"), model.vignette, 0f..1f, percent(model.vignette), onChange = model::changeVignette)
            LabelledSlider(L.t("Lens"), model.lens, 0f..1f, percent(model.lens), onChange = model::changeLens)
            ChipRow(L.t("Frame")) {
                for (option in AspectRatio.entries) {
                    ToggleChip(option.label, model.aspect == option) { model.selectAspect(option) }
                }
            }
            ChipRow(L.t("Aids")) {
                ToggleChip(L.t("Grid"), model.grid) { model.toggleGrid() }
                ToggleChip(L.t("Zebras"), model.zebras) { model.toggleZebras() }
                ToggleChip(L.t("Peaking"), model.peaking) { model.togglePeaking() }
                ToggleChip(L.t("Histo"), model.showsHistogram) { model.toggleHistogram() }
            }
            ChipRow(L.t("Timer")) {
                ToggleChip(L.t("Off"), model.timer == 0) { model.selectTimer(0) }
                ToggleChip("3s", model.timer == 3) { model.selectTimer(3) }
                ToggleChip("10s", model.timer == 10) { model.selectTimer(10) }
            }
            LongExposureRow(model)
            RecipeRow(model) { naming = true }
        }
        Text(
            L.t("Close"),
            color = Color.White,
            fontSize = 13.sp,
            fontWeight = FontWeight.SemiBold,
            modifier = Modifier
                .padding(top = 10.dp)
                .fillMaxWidth()
                .clip(RoundedCornerShape(10.dp))
                .background(Kaona.ChipOff)
                .clickable(onClick = onClose)
                .padding(vertical = 10.dp),
            textAlign = androidx.compose.ui.text.style.TextAlign.Center,
        )
    }
    if (naming) RecipeNamer(onDone = { name ->
        naming = false
        if (name != null) model.saveRecipe(name)
    })
}

@Composable
private fun LookStrip(model: CameraViewModel, onPresets: () -> Unit, onPro: () -> Unit) {
    val pro by Store.isPro.collectAsState()
    val listState = rememberLazyListState()
    // The strip's item for the chosen look: Neutral first, then the looks.
    // None when the chosen look is locked, as no card is lit then.
    val selectedItem = if (model.selectedLookId.isEmpty()) 0 else
        model.looks.indexOfFirst { it.id == model.selectedLookId && !(it.pro && !pro) }.let { if (it < 0) -1 else it + 1 }
    val frame = rememberLookFrame(selectedItem)
    LazyRow(state = listState, horizontalArrangement = Arrangement.spacedBy(8.dp), contentPadding = PaddingValues(end = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier.drawWithContent {
            drawContent()
            drawLookFrame(frame, listState)
        }) {
        item {
            LookCard(L.t("Neutral"), model.lookPreviews[""], model.selectedLookId.isEmpty()) { model.select("") }
        }
        // Keyed by place as well as name: a key used twice is a crash, and a
        // backup from elsewhere is not obliged to keep names unique.
        itemsIndexed(model.looks, key = { index, look -> "$index:${look.id}" }) { _, look ->
            // Pro's looks are shown to everyone, on the same sample photograph:
            // what they do can be seen before it is bought.
            val locked = look.pro && !pro
            LookCard(look.name, model.lookPreviews[look.id], !locked && model.selectedLookId == look.id, locked) {
                if (locked) onPro() else model.select(look.id)
            }
        }
        item {
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                SmallRound(Icons.Filled.Add) { onPresets() }
                SmallRound(Icons.Filled.Tune) { onPresets() }
            }
        }
    }
}

/**
 * The kit's `pill` on the look strip, as on the iPhone: one white frame for
 * the chosen look, which slides from card to card (340 ms, the pill's curve).
 * It is drawn over the strip, from the cards' places at each frame, so a
 * scroll during the slide carries it along and nothing recomposes. With the
 * animations off, or when the last card is out of sight, it is set at once.
 */
private class LookFrame {
    var from by mutableIntStateOf(-1)
    var to by mutableIntStateOf(-1)
    val progress = Animatable(1f)
}

@Composable
private fun rememberLookFrame(selectedItem: Int): LookFrame {
    val reduced = reducedMotion()
    val frame = remember { LookFrame() }
    LaunchedEffect(selectedItem) {
        val previous = frame.to
        if (previous == selectedItem) return@LaunchedEffect
        frame.from = previous
        frame.to = selectedItem
        if (reduced || previous < 0 || selectedItem < 0) {
            frame.progress.snapTo(1f)
        } else {
            frame.progress.snapTo(0f)
            frame.progress.animateTo(1f, tween(340, easing = KaonaEasing12.Pill))
        }
    }
    return frame
}

private fun DrawScope.drawLookFrame(frame: LookFrame, listState: LazyListState) {
    val to = frame.to
    if (to < 0) return
    val items = listState.layoutInfo.visibleItemsInfo
    val end = items.firstOrNull { it.index == to } ?: return
    val start = items.firstOrNull { it.index == frame.from } ?: end
    val x = start.offset + (end.offset - start.offset) * frame.progress.value
    // The card's square: 58 dp, centred in its 64 dp column, at the top of the
    // strip (the look cards are its tallest items).
    val stroke = 2.dp.toPx()
    val card = 58.dp.toPx()
    drawRoundRect(
        Color.White,
        topLeft = Offset(x + 3.dp.toPx() + stroke / 2, stroke / 2),
        size = Size(card - stroke, card - stroke),
        cornerRadius = CornerRadius(6.dp.toPx() - stroke / 2),
        style = Stroke(stroke),
    )
}

@Composable
private fun SmallRound(icon: androidx.compose.ui.graphics.vector.ImageVector, onClick: () -> Unit) {
    Box(Modifier.size(30.dp).clip(CircleShape).background(Kaona.ChipOff).clickable(onClick = onClick),
        contentAlignment = Alignment.Center) {
        Icon(icon, contentDescription = null, tint = Color.White, modifier = Modifier.size(16.dp))
    }
}

@Composable
private fun LookCard(name: String, preview: ImageBitmap?, selected: Boolean, locked: Boolean = false, onClick: () -> Unit) {
    Column(horizontalAlignment = Alignment.CenterHorizontally, modifier = Modifier.width(64.dp).clickable(onClick = onClick)) {
        Box(
            Modifier.size(58.dp).clip(RoundedCornerShape(6.dp))
                // The chosen look's white frame is the strip's, which slides.
                .border(1.dp, Color.White.copy(alpha = 0.2f), RoundedCornerShape(6.dp))
                .background(Color.White.copy(alpha = 0.08f)),
        ) {
            if (preview != null) {
                Image(preview, contentDescription = name, contentScale = ContentScale.Crop, modifier = Modifier.size(58.dp))
            }
            if (locked) {
                Box(Modifier.align(Alignment.TopEnd).padding(3.dp).size(17.dp).clip(CircleShape).background(Kaona.Yellow),
                    contentAlignment = Alignment.Center) {
                    Icon(Icons.Filled.Lock, contentDescription = "Kaona Pro", tint = Color.Black, modifier = Modifier.size(10.dp))
                }
            }
        }
        Text(name, fontSize = 10.sp, color = Color.White.copy(alpha = if (selected) 1f else 0.75f), maxLines = 1,
            overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(top = 4.dp))
    }
}

@Composable
private fun SaveRow(model: CameraViewModel) {
    val options = model.saveOptions
    Column {
        ChipRow(L.t("Save")) {
            ToggleChip(L.t("Neutral"), options.neutral) { model.changeSaveOptions(options.copy(neutral = !options.neutral)) }
            ToggleChip(L.t("Look"), options.looked) { model.changeSaveOptions(options.copy(looked = !options.looked)) }
            ToggleChip(L.t("Max"), options.full) { model.changeSaveOptions(options.copy(full = !options.full)) }
            ToggleChip(L.t("Compressed"), options.compressed) { model.changeSaveOptions(options.copy(compressed = !options.compressed)) }
        }
        Text(explanation(options), fontSize = 11.sp, color = Kaona.Faint, modifier = Modifier.padding(start = 66.dp, top = 4.dp))
    }
}

private fun explanation(options: SaveOptions): String {
    if (options.isEmpty) return L.t("Nothing will be saved.")
    val parts = buildList {
        if (options.neutral) add(L.t("Neutral: full quality, no look"))
        if (options.looked) add(L.t("Look: the photograph as made, everyday quality"))
        if (options.full) add(L.t("Max: the look at full quality"))
        if (options.compressed) add(L.t("Compressed: light JPEG"))
    }
    return parts.joinToString(" · ")
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun RecipeRow(model: CameraViewModel, onNew: () -> Unit) {
    ChipRow(L.t("Recipe")) {
        LazyRow(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            itemsIndexed(model.recipes, key = { index, recipe -> "$index:${recipe.name}" }) { _, recipe ->
                var menu by remember { mutableStateOf(false) }
                Box {
                    Text(
                        recipe.name,
                        fontSize = 12.sp,
                        color = if (model.activeRecipe == recipe.name) Color.Black else Color.White,
                        modifier = Modifier.clip(RoundedCornerShape(50))
                            .background(if (model.activeRecipe == recipe.name) Kaona.ChipOn else Kaona.ChipOff)
                            .combinedClickable(onClick = { model.applyRecipe(recipe) }, onLongClick = { menu = true })
                            .padding(horizontal = 10.dp, vertical = 5.dp),
                    )
                    DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
                        DropdownMenuItem(text = { Text(L.t("Update from current settings")) },
                            onClick = { menu = false; model.updateRecipe(recipe) })
                        DropdownMenuItem(text = { Text(L.t("Delete"), color = Kaona.Red) },
                            onClick = { menu = false; model.deleteRecipe(recipe) })
                    }
                }
            }
            item {
                Box(Modifier.size(width = 28.dp, height = 26.dp).clip(RoundedCornerShape(50)).background(Kaona.ChipOff)
                    .clickable(onClick = onNew), contentAlignment = Alignment.Center) {
                    Icon(Icons.Filled.Add, contentDescription = L.t("Save recipe"), tint = Color.White, modifier = Modifier.size(14.dp))
                }
            }
        }
    }
}

@Composable
fun RecipeNamer(onDone: (String?) -> Unit) {
    var name by remember { mutableStateOf("") }
    AlertDialog(
        onDismissRequest = { onDone(null) },
        title = { Text(L.t("Save recipe")) },
        text = {
            Column {
                Text(L.t("Stores the look, intensity, grain, halation, black point and white balance. Framing and resolution are left alone."),
                    fontSize = 13.sp)
                OutlinedTextField(name, { name = it }, placeholder = { Text(L.t("Name")) }, singleLine = true,
                    modifier = Modifier.padding(top = 12.dp))
            }
        },
        confirmButton = { TextButton(onClick = { onDone(name) }) { Text(L.t("Save")) } },
        dismissButton = { TextButton(onClick = { onDone(null) }) { Text(L.t("Cancel")) } },
    )
}

/** For other screens that list recipes. */
fun recipeSummary(recipe: ShotRecipe): String = recipe.name

/**
 * A long exposure, on something steady: the viewfinder's frames averaged, as
 * the iPhone's tripod mode does. Not in video, and not with the night
 * extension, which takes the frames away.
 */
@Composable
private fun LongExposureRow(model: CameraViewModel) {
    Column {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            MonoText(L.t("Long"), size = 11.sp, color = Color.White.copy(alpha = 0.9f), weight = FontWeight.Normal,
                modifier = Modifier.width(66.dp))
            Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(6.dp),
                verticalAlignment = Alignment.CenterVertically) {
                for (seconds in listOf(0, 1, 2, 4, 8, 15, 30)) {
                    ToggleChip(if (seconds == 0) L.t("Off") else "${seconds}s", model.longExposure == seconds,
                        enabled = !model.videoMode) { model.selectLongExposure(seconds) }
                }
            }
        }
        if (model.longExposure > 0) {
            Text(L.t("Stacked from preview frames - lower resolution."), color = Color.White.copy(alpha = 0.5f),
                fontSize = 11.sp, modifier = Modifier.padding(start = 66.dp, top = 4.dp))
        }
    }
}
