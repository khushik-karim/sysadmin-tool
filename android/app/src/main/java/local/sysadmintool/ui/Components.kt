package local.sysadmintool.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.ContentCopy
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.Stop
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

val Green = Color(0xFF34C759)
val Orange = Color(0xFFFF9F0A)
val Red = Color(0xFFFF453A)
val Mono = FontFamily.Monospace

@Composable
fun SectionCard(title: String? = null, modifier: Modifier = Modifier, content: @Composable ColumnScope.() -> Unit) {
    Card(
        modifier = modifier.fillMaxWidth(),
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainer),
        shape = RoundedCornerShape(12.dp),
    ) {
        Column(Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            if (title != null) Text(title, style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
            content()
        }
    }
}

@Composable
fun StatCard(title: String, value: String, modifier: Modifier = Modifier, color: Color = Color.Unspecified) {
    Card(
        modifier = modifier,
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainer),
        shape = RoundedCornerShape(10.dp),
    ) {
        Column(Modifier.padding(10.dp)) {
            Text(title, style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1)
            Text(value, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold, color = color, maxLines = 1)
        }
    }
}

/** Ряд карточек статистики одинаковой ширины. */
@Composable
fun StatRow(content: @Composable RowScope.() -> Unit) {
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp), content = content)
}

@Composable
fun KV(key: String, value: String, mono: Boolean = true, keyWidth: Int = 120) {
    Row(Modifier.fillMaxWidth().padding(vertical = 1.dp)) {
        Text(key, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = Modifier.width(keyWidth.dp), fontSize = 13.sp)
        SelectionContainer {
            Text(value.ifEmpty { "—" }, fontFamily = if (mono) Mono else null, fontSize = 13.sp)
        }
    }
}

@Composable
fun Console(text: String, modifier: Modifier = Modifier, placeholder: String = "Здесь появится вывод команды") {
    val clipboard = LocalClipboardManager.current
    val vScroll = rememberScrollState()
    LaunchedEffect(text.length) { vScroll.animateScrollTo(vScroll.maxValue) }
    Box(
        modifier
            .fillMaxWidth()
            .heightIn(min = 120.dp, max = 480.dp)
            .background(Color(0xFF0B0E11), RoundedCornerShape(10.dp))
    ) {
        SelectionContainer {
            Text(
                text.ifEmpty { placeholder },
                fontFamily = Mono, fontSize = 11.sp, lineHeight = 14.sp,
                color = if (text.isEmpty()) Color.Gray else Color(0xFFE6E6E6),
                modifier = Modifier
                    .fillMaxWidth()
                    .verticalScroll(vScroll)
                    .horizontalScroll(rememberScrollState())
                    .padding(10.dp)
            )
        }
        if (text.isNotEmpty()) {
            IconButton(onClick = { clipboard.setText(AnnotatedString(text)) }, modifier = Modifier.align(Alignment.TopEnd)) {
                Icon(Icons.Filled.ContentCopy, "Скопировать", tint = Color.Gray)
            }
        }
    }
}

@Composable
fun HostField(value: String, onChange: (String) -> Unit, label: String, modifier: Modifier = Modifier, onGo: () -> Unit = {}) {
    OutlinedTextField(
        value = value, onValueChange = onChange, label = { Text(label) }, singleLine = true,
        modifier = modifier,
        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri, imeAction = ImeAction.Go, autoCorrectEnabled = false),
        keyboardActions = KeyboardActions(onGo = { onGo() }),
        textStyle = MaterialTheme.typography.bodyMedium.copy(fontFamily = Mono),
    )
}

@Composable
fun RunButton(running: Boolean, onStart: () -> Unit, onStop: () -> Unit, startText: String = "Запуск") {
    if (running) {
        Button(onClick = onStop, colors = ButtonDefaults.buttonColors(containerColor = MaterialTheme.colorScheme.errorContainer, contentColor = MaterialTheme.colorScheme.onErrorContainer)) {
            Icon(Icons.Filled.Stop, null); Text(" Стоп")
        }
    } else {
        Button(onClick = onStart) { Icon(Icons.Filled.PlayArrow, null); Text(" $startText") }
    }
}

/** Набор вариантов в виде «чипов» (замена выпадающим спискам на телефоне). */
@Composable
fun <T> ChoiceRow(label: String, options: List<Pair<T, String>>, selected: T, onSelect: (T) -> Unit) {
    Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.horizontalScroll(rememberScrollState())) {
        Text(label, style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
        options.forEach { (v, t) ->
            androidx.compose.material3.FilterChip(
                selected = v == selected, onClick = { onSelect(v) }, label = { Text(t) },
                modifier = Modifier.padding(start = 6.dp)
            )
        }
    }
}

fun latencyColor(v: Double?): Color = when {
    v == null -> Color.Unspecified
    v < 30 -> Green
    v < 100 -> Orange
    else -> Red
}
