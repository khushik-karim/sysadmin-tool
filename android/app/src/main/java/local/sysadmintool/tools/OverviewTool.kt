package local.sysadmintool.tools

import android.content.Context
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import local.sysadmintool.core.ActiveNetwork
import local.sysadmintool.core.NetIface
import local.sysadmintool.core.NetInfo
import local.sysadmintool.ui.Green
import local.sysadmintool.ui.KV
import local.sysadmintool.ui.SectionCard

class OverviewState(private val ctx: Context, private val scope: CoroutineScope) {
    var active by mutableStateOf<ActiveNetwork?>(null)
    var ifaces by mutableStateOf<List<NetIface>>(emptyList())
    var public4 by mutableStateOf("…")
    var public6 by mutableStateOf("…")
    var loaded = false

    fun refresh() {
        loaded = true
        scope.launch {
            active = NetInfo.active(ctx)
            ifaces = withContext(Dispatchers.IO) { NetInfo.interfaces() }
            public4 = "…"; public6 = "…"
            val a = async { NetInfo.publicIP(false) }
            val b = async { NetInfo.publicIP(true) }
            public4 = a.await()
            public6 = b.await().let { if (it == public4) "нет IPv6" else it }
        }
    }
}

@Composable
fun OverviewScreen(s: OverviewState) {
    LaunchedEffect(Unit) { if (!s.loaded) s.refresh() }
    Column(
        Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text("Сводка по активному подключению", Modifier.weight(1f), style = MaterialTheme.typography.bodyMedium)
            FilledTonalButton(onClick = { s.refresh() }) { Icon(Icons.Filled.Refresh, null); Text(" Обновить") }
        }

        SectionCard("Подключение") {
            val a = s.active
            if (a == null) {
                Text("Нет активного сетевого подключения", color = MaterialTheme.colorScheme.error)
            } else {
                KV("Тип", a.transport, mono = false)
                KV("Интерфейс", a.iface ?: "—")
                KV("IPv4", a.ipv4?.let { "${it.address}/${it.prefix}" } ?: "—")
                KV("Шлюз", a.gateway ?: "—")
                KV("DNS", a.dns.joinToString("\n"))
                if (!a.domains.isNullOrEmpty()) KV("Домены поиска", a.domains)
            }
        }

        SectionCard("Внешний адрес") {
            KV("Публичный IPv4", s.public4)
            KV("Публичный IPv6", s.public6)
            KV("Аптайм", NetInfo.uptime(), mono = false)
        }

        SectionCard("Интерфейсы") {
            s.ifaces.filter { it.isUp && (it.ipv4.isNotEmpty() || it.ipv6.isNotEmpty()) }.forEach { i ->
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text("● ", color = if (i.isUp) Green else MaterialTheme.colorScheme.outline)
                    Text(i.name, style = MaterialTheme.typography.titleSmall)
                    if (i.isLoopback) Text("  loopback", color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.labelSmall)
                }
                i.ipv4.forEach { KV("IPv4", "${it.address}/${it.prefix}") }
                i.ipv6.forEach { KV("IPv6", it.substringBefore('%')) }
                i.mac?.let { KV("MAC", it) }
            }
            Text(
                "Android 10+ скрывает от приложений настоящий MAC-адрес устройства.",
                style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
    }
}
