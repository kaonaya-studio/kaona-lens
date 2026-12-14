package com.lucasmoreau.kaona.ui

import android.content.Context
import android.content.Intent
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Box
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
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Backup
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.RadioButtonUnchecked
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material.icons.filled.Restore
import androidx.compose.material.icons.filled.Share
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.FileProvider
import com.lucasmoreau.kaona.CameraViewModel
import com.lucasmoreau.kaona.app.Diagnostics
import com.lucasmoreau.kaona.app.L
import com.lucasmoreau.kaona.render.Look
import com.lucasmoreau.kaona.render.LookCatalog
import com.lucasmoreau.kaona.store.Store
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import java.time.LocalDate

/**
 * Presets & LUTs: what has been imported, a backup of it all, and the looks
 * that come with the app. Importing and backups are Kaona Pro's.
 */
@Composable
fun PresetManagerScreen(model: CameraViewModel, onClose: () -> Unit, onPro: () -> Unit) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val pro by Store.isPro.collectAsState()
    var renaming by remember { mutableStateOf<Look?>(null) }
    var problem by remember { mutableStateOf<String?>(null) }
    var notice by remember { mutableStateOf<String?>(null) }
    // Choosing several imported looks, to delete them together: with dozens of
    // presets in, one menu per row is not a way to tidy up.
    var selecting by remember { mutableStateOf(false) }
    var picked by remember { mutableStateOf(setOf<String>()) }
    var confirmingDelete by remember { mutableStateOf(false) }

    val importer = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { uris ->
        if (uris.isNotEmpty()) model.importLooks(uris) { problem = it }
    }
    val exporter = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("application/json")) { uri ->
        if (uri == null) return@rememberLauncherForActivityResult
        scope.launch {
            val text = model.makeBackup()
            val written = withContext(Dispatchers.IO) {
                runCatching {
                    context.contentResolver.openOutputStream(uri)?.use { it.write(text.toByteArray()) } != null
                }.getOrDefault(false)
            }
            if (written) notice = L.t("Backup saved.") else problem = L.t("Could not save the backup.")
        }
    }
    val restorer = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        if (uri != null) model.restoreBackup(uri) { notice = it }
    }

    val imported = model.looks.filter { it.imported }
    val builtIn = model.looks.filter { !it.imported }

    Column(Modifier.fillMaxSize().background(Color.Black).statusBarsPadding().navigationBarsPadding()) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 8.dp, vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
            ToolIcon(Icons.AutoMirrored.Filled.ArrowBack, L.t("Close"), onClick = onClose)
            Spacer(Modifier.weight(1f))
            Text(L.t("Presets & LUTs"), color = Color.White, fontWeight = FontWeight.SemiBold, fontSize = 16.sp)
            Spacer(Modifier.weight(1f))
            ToolText(L.t("Import")) { if (pro) importer.launch(arrayOf("*/*")) else onPro() }
        }
        Column(Modifier.verticalScroll(rememberScrollState()).padding(horizontal = 16.dp).padding(bottom = 30.dp)) {
            Group(header = L.t("Imported"),
                footer = L.t("Touch and hold a row to rename or delete it; the arrow shares it. Lightroom presets (.xmp) and LUTs (.cube) can both be imported, several at once.")) {
                if (imported.isEmpty()) {
                    Text(L.t("Nothing imported yet."), color = Kaona.Faint, fontSize = 15.sp, modifier = Modifier.padding(14.dp))
                }
                if (imported.isNotEmpty()) {
                    Row(Modifier.fillMaxWidth().padding(horizontal = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                        if (selecting) {
                            ToolText(L.t("Select all")) { picked = imported.map { it.id }.toSet() }
                            if (picked.isNotEmpty()) {
                                Text(L.f("Delete the selection (%lld)", picked.size), color = Kaona.Red, fontSize = 15.sp,
                                    modifier = Modifier.clickable { confirmingDelete = true }.padding(horizontal = 10.dp, vertical = 10.dp))
                            }
                        }
                        Spacer(Modifier.weight(1f))
                        ToolText(if (selecting) L.t("Done") else L.t("Select")) {
                            selecting = !selecting
                            picked = emptySet()
                        }
                    }
                }
                for (look in imported) {
                    if (selecting) {
                        val on = look.id in picked
                        Row(
                            Modifier.fillMaxWidth().clickable { picked = if (on) picked - look.id else picked + look.id }
                                .padding(horizontal = 14.dp, vertical = 8.dp),
                            verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Icon(if (on) Icons.Filled.CheckCircle else Icons.Filled.RadioButtonUnchecked, contentDescription = null,
                                tint = if (on) Kaona.Yellow else Kaona.Faint, modifier = Modifier.padding(end = 12.dp).size(22.dp))
                            Thumbnail(model, look)
                            Text(look.name, color = Color.White, fontSize = 15.sp, modifier = Modifier.padding(start = 12.dp))
                        }
                    } else {
                        ImportedRow(model, look,
                            onRename = { renaming = look },
                            onShare = { share(context, look) },
                            onDelete = { model.deleteLook(look.id) })
                    }
                }
            }
            Group(header = L.t("Backup"),
                footer = L.t("One file with your presets, LUTs and recipes, kept wherever you choose; restoring adds them back, replacing any with the same name.")) {
                ActionRow(Icons.Filled.Backup, L.t("Back up to a file…")) {
                    if (pro) exporter.launch("Kaona backup ${LocalDate.now()}.json") else onPro()
                }
                ActionRow(Icons.Filled.Restore, L.t("Restore a backup…")) {
                    if (pro) restorer.launch(arrayOf("*/*")) else onPro()
                }
            }
            Group(header = L.t("Built in")) {
                for (look in builtIn) {
                    Row(Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                        Thumbnail(model, look)
                        Text(look.name, color = Color.White, fontSize = 15.sp, modifier = Modifier.padding(start = 12.dp).weight(1f))
                        if (look.pro && !pro) {
                            Icon(Icons.Filled.Lock, contentDescription = "Kaona Pro", tint = Kaona.Yellow, modifier = Modifier.size(14.dp))
                        }
                    }
                }
            }
        }
    }

    renaming?.let { look ->
        var name by remember(look.id) { mutableStateOf(look.name) }
        AlertDialog(
            onDismissRequest = { renaming = null },
            title = { Text(L.t("Rename")) },
            text = { OutlinedTextField(name, { name = it }, singleLine = true, label = { Text(L.t("Name")) }) },
            confirmButton = {
                TextButton(onClick = {
                    renaming = null
                    model.renameLook(look.id, name)?.let { problem = it }
                }) { Text(L.t("Rename")) }
            },
            dismissButton = { TextButton(onClick = { renaming = null }) { Text(L.t("Cancel")) } },
        )
    }
    if (confirmingDelete) {
        AlertDialog(
            onDismissRequest = { confirmingDelete = false },
            title = { Text(L.f("Delete %lld imported looks?", picked.size)) },
            text = { Text(L.t("Their recipes are deleted with them. Photos already taken do not change.")) },
            confirmButton = {
                TextButton(onClick = {
                    confirmingDelete = false
                    model.deleteLooks(picked)
                    picked = emptySet()
                    selecting = false
                }) { Text(L.t("Delete"), color = Kaona.Red) }
            },
            dismissButton = { TextButton(onClick = { confirmingDelete = false }) { Text(L.t("Cancel")) } },
        )
    }
    problem?.let {
        AlertDialog(onDismissRequest = { problem = null }, title = { Text(L.t("Something went wrong")) }, text = { Text(it) },
            confirmButton = { TextButton(onClick = { problem = null }) { Text(L.t("OK")) } })
    }
    notice?.let {
        AlertDialog(onDismissRequest = { notice = null }, title = { Text(it) },
            confirmButton = { TextButton(onClick = { notice = null }) { Text(L.t("OK")) } })
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun ImportedRow(model: CameraViewModel, look: Look, onRename: () -> Unit, onShare: () -> Unit, onDelete: () -> Unit) {
    var menu by remember { mutableStateOf(false) }
    Box {
        Row(
            Modifier.fillMaxWidth().combinedClickable(onClick = { menu = true }, onLongClick = { menu = true })
                .padding(start = 14.dp, end = 4.dp, top = 8.dp, bottom = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Thumbnail(model, look)
            Column(Modifier.weight(1f).padding(start = 12.dp)) {
                Text(look.name, color = Color.White, fontSize = 15.sp)
                Text(if (look.isPreset) L.t("Lightroom preset") else L.t("LUT"), color = Kaona.Faint, fontSize = 12.sp)
            }
            ToolIcon(Icons.Filled.Share, L.t("Export"), onClick = onShare)
        }
        DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
            DropdownMenuItem(text = { Text(L.t("Rename")) }, onClick = { menu = false; onRename() })
            DropdownMenuItem(text = { Text(L.t("Export")) }, onClick = { menu = false; onShare() })
            DropdownMenuItem(text = { Text(L.t("Delete"), color = Kaona.Red) }, onClick = { menu = false; onDelete() })
        }
    }
}

@Composable
private fun Thumbnail(model: CameraViewModel, look: Look) {
    val preview = model.lookPreviews[look.id]
    Box(Modifier.size(44.dp).clip(RoundedCornerShape(8.dp)).background(Color(0xFF2C2C2E))) {
        if (preview != null) {
            Image(preview, null, contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize())
        }
    }
}

@Composable
private fun ActionRow(icon: ImageVector, label: String, onClick: () -> Unit) {
    Row(Modifier.fillMaxWidth().clickable(onClick = onClick).padding(14.dp), verticalAlignment = Alignment.CenterVertically) {
        Icon(icon, null, tint = Kaona.Yellow, modifier = Modifier.size(20.dp))
        Text(label, color = Color.White, fontSize = 15.sp, modifier = Modifier.padding(start = 12.dp))
    }
}

/** Hands a look over as its own file: the preset's XMP, which Lightroom reads back, or the cube. */
private fun share(context: Context, look: Look) {
    try {
        val source = LookCatalog.exportFile(context, look.id)
        val folder = File(context.cacheDir, "share").apply { mkdirs() }
        val target = File(folder, look.name.replace("/", "-") + "." + source.extension)
        source.copyTo(target, overwrite = true)
        val uri = FileProvider.getUriForFile(context, context.packageName + ".files", target)
        context.startActivity(Intent.createChooser(Intent(Intent.ACTION_SEND).apply {
            type = "application/octet-stream"
            putExtra(Intent.EXTRA_STREAM, uri)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }, look.name))
    } catch (e: Exception) {
        Diagnostics.log("export ${look.id}: ${e.message}")
    }
}
