package local.sysadmintool.tools

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Checkbox
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import local.sysadmintool.Tool
import local.sysadmintool.core.Prefs
import local.sysadmintool.core.Updates
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Switch
import androidx.compose.runtime.rememberCoroutineScope
import kotlinx.coroutines.launch

/** Какие инструменты скрыты из бокового меню. Хранятся именно скрытые: новые инструменты после обновления видны сразу. */
class ToolVisibility(private val prefs: Prefs) {
    private var hidden by mutableStateOf(prefs.string(KEY).orEmpty().split(',').filter { it.isNotEmpty() }.toSet())

    fun isVisible(t: Tool) = t.name !in hidden
    val visible get() = Tool.entries.filter { isVisible(it) }
    val first get() = visible.firstOrNull() ?: Tool.OVERVIEW

    /** Последний видимый инструмент скрыть нельзя: меню осталось бы пустым. */
    fun canHide(tools: List<Tool>) = visible.any { it !in tools }

    fun set(tools: List<Tool>, on: Boolean) {
        if (!on && !canHide(tools)) return
        val names = tools.map { it.name }.toSet()
        hidden = if (on) hidden - names else hidden + names
        prefs.setString(KEY, hidden.sorted().joinToString(","))
    }

    private companion object { const val KEY = "hiddenTools" }
}

/** Настройки программы: галочки инструментов по разделам. */
@Composable
fun ToolSettingsDialog(v: ToolVisibility, updates: Updates, close: () -> Unit) {
    val scope = rememberCoroutineScope()
    AlertDialog(
        onDismissRequest = close,
        title = { Text("Настройки") },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState())) {
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically) {
                    Text("Версия ${updates.version}")
                    if (updates.available != null) TextButton({ updates.open() }) { Text("Открыть страницу") }
                    else TextButton({ scope.launch { updates.check() } }, enabled = !updates.checking) { Text("Проверить") }
                }
                if (updates.status.isNotEmpty()) Text(updates.status, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text("Раз в сутки проверять обновления", Modifier.weight(1f))
                    Switch(updates.auto, { updates.changeAuto(it) })
                }
                HorizontalDivider(Modifier.padding(vertical = 10.dp))
                Text(
                    "Отметьте инструменты, которые нужны в меню. Скрытые не выключаются: мониторинг и проверка сертификатов продолжают работать.",
                    style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                Tool.entries.groupBy { it.section }.forEach { (name, tools) ->
                    val all = tools.all { v.isVisible(it) }
                    Row(
                        Modifier.fillMaxWidth().padding(top = 12.dp),
                        horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically,
                    ) {
                        Text(name, style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                        TextButton(onClick = { v.set(tools, !all) }, enabled = !all || v.canHide(tools)) {
                            Text(if (all) "Скрыть раздел" else "Показать раздел")
                        }
                    }
                    tools.forEach { t ->
                        val on = v.isVisible(t)
                        val enabled = !on || v.canHide(listOf(t))
                        Row(
                            Modifier.fillMaxWidth().heightIn(min = 48.dp)
                                .toggleable(on, enabled = enabled, role = Role.Checkbox) { v.set(listOf(t), it) },
                            horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically,
                        ) {
                            Checkbox(on, null, enabled = enabled)
                            Icon(t.icon, null, Modifier.size(20.dp), tint = MaterialTheme.colorScheme.primary)
                            Text(t.title, style = MaterialTheme.typography.bodyLarge)
                        }
                    }
                }
            }
        },
        confirmButton = { TextButton(onClick = close) { Text("Готово") } },
        dismissButton = {
            TextButton(onClick = { v.set(Tool.entries, true) }, enabled = v.visible.size < Tool.entries.size) { Text("Показать все") }
        },
    )
}
