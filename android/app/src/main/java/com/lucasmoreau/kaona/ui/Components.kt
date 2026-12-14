package com.lucasmoreau.kaona.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.TextUnit
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

/** The iPhone's colours: system yellow for anything engaged, whites for the rest. */
object Kaona {
    val Yellow = Color(0xFFFFD60A)
    val Red = Color(0xFFFF3B30)
    val Green = Color(0xFF34C759)
    val ChipOff = Color.White.copy(alpha = 0.14f)
    val ChipOn = Color.White.copy(alpha = 0.9f)
    val Faint = Color.White.copy(alpha = 0.45f)
    val Panel = Color(0xF0000000)
    val Mono = FontFamily.Monospace
}

@Composable
fun MonoText(
    text: String,
    size: TextUnit = 11.sp,
    color: Color = Color.White,
    weight: FontWeight = FontWeight.SemiBold,
    modifier: Modifier = Modifier,
) {
    Text(text, fontFamily = Kaona.Mono, fontSize = size, color = color, fontWeight = weight,
        maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = modifier)
}

/** A capsule that is white when on, faint when off - the iPhone's toggleChip. */
@Composable
fun ToggleChip(text: String, on: Boolean, enabled: Boolean = true, onClick: () -> Unit) {
    Text(
        text,
        fontSize = 12.sp,
        fontWeight = FontWeight.Medium,
        color = if (on) Color.Black else Color.White,
        maxLines = 1,
        modifier = Modifier
            .alpha(if (enabled) 1f else 0.35f)
            .clip(RoundedCornerShape(50))
            .background(if (on) Kaona.ChipOn else Kaona.ChipOff)
            .clickable(enabled = enabled, onClick = onClick)
            .padding(horizontal = 10.dp, vertical = 5.dp),
    )
}

/** A round control with an icon glyph or a short label. */
@Composable
fun RoundButton(
    label: String,
    size: Dp = 40.dp,
    on: Boolean = false,
    accent: Color = Kaona.ChipOn,
    textSize: TextUnit = 11.sp,
    onClick: () -> Unit,
) {
    Box(
        Modifier
            .size(size)
            .clip(CircleShape)
            .background(if (on) accent else Kaona.ChipOff)
            .clickable(onClick = onClick),
        contentAlignment = Alignment.Center,
    ) {
        MonoText(label, size = textSize, color = if (on) Color.Black else Color.White)
    }
}

/**
 * A rounded square with a symbol over a small word - the focus and flash
 * chips: what the control is, and which way it is set.
 */
@Composable
fun IconChip(icon: androidx.compose.ui.graphics.vector.ImageVector, label: String, on: Boolean, width: Dp = 52.dp,
             onClick: () -> Unit) {
    Column(
        Modifier
            .width(width)
            .height(40.dp)
            .clip(RoundedCornerShape(10.dp))
            .background(if (on) Kaona.Yellow else Kaona.ChipOff)
            .clickable(onClick = onClick),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.Center,
    ) {
        androidx.compose.material3.Icon(icon, contentDescription = label, tint = if (on) Color.Black else Color.White,
            modifier = Modifier.size(18.dp))
        MonoText(label, size = 8.sp, color = if (on) Color.Black else Color.White.copy(alpha = 0.85f), weight = FontWeight.Bold)
    }
}

/** A labelled slider row: label, slider, value - the panel's labelledSlider. */
@Composable
fun LabelledSlider(
    label: String,
    value: Float,
    range: ClosedFloatingPointRange<Float>,
    display: String,
    enabled: Boolean = true,
    onChange: (Float) -> Unit,
) {
    Row(Modifier.fillMaxWidth().alpha(if (enabled) 1f else 0.4f), verticalAlignment = Alignment.CenterVertically) {
        MonoText(label, size = 11.sp, color = Color.White.copy(alpha = 0.9f), weight = FontWeight.Normal,
            modifier = Modifier.width(66.dp))
        Slider(
            value = value,
            onValueChange = onChange,
            valueRange = range,
            enabled = enabled,
            modifier = Modifier.weight(1f).height(32.dp),
            colors = SliderDefaults.colors(
                thumbColor = Color.White,
                activeTrackColor = Color.White.copy(alpha = 0.85f),
                inactiveTrackColor = Color.White.copy(alpha = 0.2f),
            ),
        )
        MonoText(display, size = 11.sp, color = Color.White.copy(alpha = 0.9f), weight = FontWeight.Normal,
            modifier = Modifier.width(56.dp).padding(start = 8.dp))
    }
}

/** A row with a fixed-width label and chips after it. */
@Composable
fun ChipRow(label: String, content: @Composable RowScope.() -> Unit) {
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        MonoText(label, size = 11.sp, color = Color.White.copy(alpha = 0.9f), weight = FontWeight.Normal,
            modifier = Modifier.width(66.dp))
        Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically,
            content = content)
    }
}

fun percent(value: Float): String = if (value < 0.005f) com.lucasmoreau.kaona.app.L.t("off") else "${(value * 100).toInt()}%"

fun signed(value: Float): String = if (kotlin.math.abs(value) < 0.005f) "0" else String.format(java.util.Locale.US, "%+.0f", value * 100)
