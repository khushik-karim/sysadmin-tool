package local.sysadmintool.tools

import android.Manifest
import android.annotation.SuppressLint
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.location.LocationManager
import android.net.wifi.ScanResult
import android.net.wifi.WifiManager
import android.os.Build
import android.provider.Settings
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material.icons.filled.LockOpen
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material3.Button
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.drawText
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.ContextCompat
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import local.sysadmintool.ui.Green
import local.sysadmintool.ui.KV
import local.sysadmintool.ui.Mono
import local.sysadmintool.ui.Orange
import local.sysadmintool.ui.Red
import local.sysadmintool.ui.SectionCard
import local.sysadmintool.ui.StatCard
import local.sysadmintool.ui.StatRow
import kotlin.math.abs

data class WifiNet(
    val ssid: String, val bssid: String, val rssi: Int, val freq: Int, val channel: Int,
    val widthMhz: Int, val security: String, val standard: String,
) {
    val band get() = when { freq >= 5925 -> "6 ГГц"; freq >= 4900 -> "5 ГГц"; else -> "2.4 ГГц" }
    val key get() = bssid
}

object WifiUtil {
    fun channel(freq: Int) = when {
        freq == 2484 -> 14
        freq in 2412..2472 -> (freq - 2407) / 5
        freq in 5160..5885 -> (freq - 5000) / 5
        freq in 5955..7115 -> (freq - 5950) / 5
        else -> 0
    }

    fun width(sr: ScanResult) = when (sr.channelWidth) {
        ScanResult.CHANNEL_WIDTH_40MHZ -> 40
        ScanResult.CHANNEL_WIDTH_80MHZ -> 80
        ScanResult.CHANNEL_WIDTH_160MHZ, ScanResult.CHANNEL_WIDTH_80MHZ_PLUS_MHZ -> 160
        else -> if (Build.VERSION.SDK_INT >= 33 && sr.channelWidth == ScanResult.CHANNEL_WIDTH_320MHZ) 320 else 20
    }

    fun security(caps: String) = when {
        caps.contains("SAE") && caps.contains("PSK") -> "WPA2/WPA3"
        caps.contains("SAE") -> "WPA3"
        caps.contains("EAP") -> "WPA-Enterprise"
        caps.contains("RSN") || caps.contains("WPA2") -> "WPA2"
        caps.contains("WPA") -> "WPA"
        caps.contains("WEP") -> "WEP"
        caps.contains("OWE") -> "OWE"
        else -> "Открытая"
    }

    fun standard(sr: ScanResult): String {
        if (Build.VERSION.SDK_INT < 30) return "—"
        return when (sr.wifiStandard) {
            ScanResult.WIFI_STANDARD_LEGACY -> "a/b/g"
            ScanResult.WIFI_STANDARD_11N -> "Wi-Fi 4"
            ScanResult.WIFI_STANDARD_11AC -> "Wi-Fi 5"
            ScanResult.WIFI_STANDARD_11AX -> "Wi-Fi 6"
            8 -> "Wi-Fi 7"            // WIFI_STANDARD_11BE (API 33)
            else -> "—"
        }
    }

    fun quality(rssi: Int) = when {
        rssi >= -55 -> "Отличный" to Green
        rssi >= -67 -> "Хороший" to Green
        rssi >= -75 -> "Средний" to Orange
        else -> "Слабый" to Red
    }
}

class WifiState(private val ctx: Context, private val scope: CoroutineScope) {
    private val wm = ctx.applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager

    var ssid by mutableStateOf<String?>(null)
    var bssid by mutableStateOf<String?>(null)
    var rssi by mutableIntStateOf(0)
    var linkSpeed by mutableIntStateOf(0)
    var freq by mutableIntStateOf(0)
    var connected by mutableStateOf(false)
    val history = mutableStateListOf<Int>()
    val networks = mutableStateListOf<WifiNet>()
    var lastScan by mutableStateOf("")
    var scanNote by mutableStateOf<String?>(null)
    private var monitor: Job? = null

    fun hasPermission() =
        ContextCompat.checkSelfPermission(ctx, Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED

    fun locationEnabled(): Boolean {
        val lm = ctx.getSystemService(Context.LOCATION_SERVICE) as LocationManager
        return if (Build.VERSION.SDK_INT >= 28) lm.isLocationEnabled else true
    }

    val wifiEnabled get() = wm.isWifiEnabled

    @Suppress("DEPRECATION")
    @SuppressLint("MissingPermission")
    fun readConnection() {
        val info = wm.connectionInfo
        connected = local.sysadmintool.core.NetInfo.active(ctx)?.transport == "Wi-Fi" && info != null
        ssid = info?.ssid?.trim('"')?.takeIf { it != "<unknown ssid>" }
        bssid = info?.bssid?.takeIf { it != "02:00:00:00:00:00" }
        rssi = info?.rssi ?: 0
        linkSpeed = info?.linkSpeed ?: 0
        freq = info?.frequency ?: 0
        if (connected && rssi > -127 && rssi != 0) {
            history += rssi
            if (history.size > 120) history.removeAt(0)
        }
    }

    fun startMonitoring() {
        if (monitor?.isActive == true) return
        monitor = scope.launch {
            while (isActive) {
                readConnection()
                delay(1000)
            }
        }
    }

    fun stopMonitoring() { monitor?.cancel() }

    @Suppress("DEPRECATION")
    fun requestScan() {
        val ok = wm.startScan()
        scanNote = if (ok) null else "Android ограничивает частоту сканирования (4 раза за 2 минуты) — показаны последние результаты."
        loadResults()
    }

    @SuppressLint("MissingPermission")
    fun loadResults() {
        if (!hasPermission()) return
        val list = wm.scanResults.map { sr ->
            @Suppress("DEPRECATION")
            val name = if (Build.VERSION.SDK_INT >= 33) sr.wifiSsid?.toString()?.trim('"') ?: "" else sr.SSID
            WifiNet(
                ssid = name.ifEmpty { "<скрытая>" },
                bssid = sr.BSSID ?: "",
                rssi = sr.level,
                freq = sr.frequency,
                channel = WifiUtil.channel(sr.frequency),
                widthMhz = WifiUtil.width(sr),
                security = WifiUtil.security(sr.capabilities ?: ""),
                standard = WifiUtil.standard(sr),
            )
        }.sortedByDescending { it.rssi }
        networks.clear(); networks.addAll(list)
        lastScan = java.text.SimpleDateFormat("HH:mm:ss", java.util.Locale.US).format(java.util.Date())
    }

    /** Наименее загруженный канал из 1/6/11 по сумме «мощности» соседей. */
    fun recommend24(): Pair<Int, String>? {
        val nets = networks.filter { it.band == "2.4 ГГц" }
        if (nets.isEmpty()) return null
        val score = listOf(1, 6, 11).associateWith { ch ->
            nets.filter { abs(it.channel - ch) < 5 }.sumOf { (100 + it.rssi).coerceAtLeast(0) }
        }
        val best = score.minBy { it.value }
        return best.key to score.entries.joinToString("  ") { "к.${it.key}: ${it.value}" }
    }

    val receiver = object : BroadcastReceiver() {
        override fun onReceive(c: Context?, i: Intent?) { loadResults() }
    }
}

@Composable
fun WifiScreen(s: WifiState) {
    val ctx = LocalContext.current
    var granted by androidx.compose.runtime.remember { mutableStateOf(s.hasPermission()) }
    val launcher = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { r ->
        granted = r[Manifest.permission.ACCESS_FINE_LOCATION] == true
        if (granted) s.requestScan()
    }

    DisposableEffect(granted) {
        s.startMonitoring()
        if (granted) {
            ContextCompat.registerReceiver(
                ctx, s.receiver, IntentFilter(WifiManager.SCAN_RESULTS_AVAILABLE_ACTION), ContextCompat.RECEIVER_NOT_EXPORTED,
            )
            s.requestScan()
        }
        onDispose {
            s.stopMonitoring()
            if (granted) try { ctx.unregisterReceiver(s.receiver) } catch (_: Exception) {}
        }
    }

    Column(
        Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        if (!s.wifiEnabled) SectionCard { Text("Wi-Fi выключен", color = MaterialTheme.colorScheme.error) }

        if (!granted) SectionCard("Нужен доступ к геолокации") {
            Text(
                "Android показывает имена сетей и результаты сканирования Wi-Fi только приложениям с доступом к точной геолокации. Координаты приложение не запрашивает и никуда не отправляет.",
                style = MaterialTheme.typography.bodySmall,
            )
            Button(onClick = {
                val perms = buildList {
                    add(Manifest.permission.ACCESS_FINE_LOCATION); add(Manifest.permission.ACCESS_COARSE_LOCATION)
                    if (Build.VERSION.SDK_INT >= 33) add(Manifest.permission.NEARBY_WIFI_DEVICES)
                }
                launcher.launch(perms.toTypedArray())
            }) { Text("Разрешить") }
        } else if (!s.locationEnabled()) SectionCard {
            Text("Включите «Местоположение» в настройках — без него Android не отдаёт результаты сканирования.", style = MaterialTheme.typography.bodySmall)
            FilledTonalButton(onClick = { ctx.startActivity(Intent(Settings.ACTION_LOCATION_SOURCE_SETTINGS)) }) { Text("Открыть настройки") }
        }

        SectionCard("Текущее подключение") {
            if (!s.connected) {
                Text("Нет подключения к Wi-Fi", color = MaterialTheme.colorScheme.onSurfaceVariant)
            } else {
                val (q, qc) = WifiUtil.quality(s.rssi)
                StatRow {
                    StatCard("Сигнал", "${s.rssi} dBm", Modifier.weight(1f), qc)
                    StatCard("Качество", q, Modifier.weight(1f), qc)
                    StatCard("Скорость", "${s.linkSpeed} Мбит/с", Modifier.weight(1f))
                }
                KV("SSID", s.ssid ?: if (granted) "—" else "скрыт (нет разрешения)")
                KV("BSSID", s.bssid ?: "—")
                local.sysadmintool.core.Oui.describe(s.bssid).takeIf { it.isNotEmpty() }?.let { KV("Производитель", it, mono = false) }
                KV("Частота", if (s.freq > 0) "${s.freq} МГц · канал ${WifiUtil.channel(s.freq)}" else "—")
                if (s.history.size > 1) RssiChart(s.history)
            }
        }

        if (granted) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("Сети вокруг: ${s.networks.size}" + if (s.lastScan.isNotEmpty()) "  ·  ${s.lastScan}" else "", Modifier.weight(1f))
                FilledTonalButton(onClick = { s.requestScan() }) { Icon(Icons.Filled.Refresh, null); Text(" Скан") }
            }
            s.scanNote?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant) }

            val n24 = s.networks.filter { it.band == "2.4 ГГц" }
            val n5 = s.networks.filter { it.band == "5 ГГц" }
            if (n24.isNotEmpty()) SectionCard("Каналы 2.4 ГГц") {
                ChannelChart(n24, 1, 14, s.bssid)
                s.recommend24()?.let { (ch, detail) ->
                    Text("Рекомендуемый канал: $ch", color = Green, style = MaterialTheme.typography.titleSmall)
                    Text("Загрузка: $detail", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
            if (n5.isNotEmpty()) SectionCard("Каналы 5 ГГц") { ChannelChart(n5, 32, 177, s.bssid) }

            SectionCard("Сети") {
                s.networks.forEach { n ->
                    HorizontalDivider()
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Icon(
                            if (n.security == "Открытая") Icons.Filled.LockOpen else Icons.Filled.Lock, null,
                            tint = if (n.security == "Открытая") Orange else MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier.padding(end = 8.dp),
                        )
                        Column(Modifier.weight(1f)) {
                            Text(n.ssid + if (n.bssid == s.bssid) "  ✓" else "", style = MaterialTheme.typography.bodyMedium)
                            Text(
                                "${n.bssid}" + local.sysadmintool.core.Oui.describe(n.bssid).let { if (it.isEmpty()) "" else " ($it)" } + "  ·  к.${n.channel} (${n.band}, ${n.widthMhz} МГц)  ·  ${n.security}  ·  ${n.standard}",
                                style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                        Text("${n.rssi}", fontFamily = Mono, color = WifiUtil.quality(n.rssi).second, modifier = Modifier.width(40.dp))
                    }
                }
            }
        }
    }
}

@Composable
private fun RssiChart(h: List<Int>) {
    val c = MaterialTheme.colorScheme.primary
    val grid = MaterialTheme.colorScheme.outlineVariant
    Text("Сигнал за последние ${h.size} с", style = MaterialTheme.typography.labelSmall)
    Canvas(Modifier.fillMaxWidth().height(100.dp)) {
        val minV = -95f; val maxV = -30f
        listOf(-50f, -70f, -90f).forEach { v ->
            val y = size.height * (maxV - v) / (maxV - minV)
            drawLine(grid, Offset(0f, y), Offset(size.width, y), 1f)
        }
        val dx = size.width / maxOf(1, h.size - 1)
        val p = Path()
        h.forEachIndexed { i, v ->
            val y = size.height * (maxV - v.toFloat().coerceIn(minV, maxV)) / (maxV - minV)
            if (i == 0) p.moveTo(0f, y) else p.lineTo(i * dx, y)
        }
        drawPath(p, c, style = Stroke(3f))
    }
}

private val palette = listOf(
    Color(0xFF4DA3FF), Color(0xFFFF9F0A), Color(0xFF34C759), Color(0xFFFF453A), Color(0xFFBF5AF2),
    Color(0xFF64D2FF), Color(0xFFFFD60A), Color(0xFFFF6482), Color(0xFF30D158), Color(0xFFAC8E68),
)

/** Каждая сеть — трапеция шириной в её полосу частот и высотой по уровню сигнала. */
@Composable
private fun ChannelChart(nets: List<WifiNet>, minCh: Int, maxCh: Int, mine: String?) {
    val tm = rememberTextMeasurer()
    val label = MaterialTheme.colorScheme.onSurfaceVariant
    val grid = MaterialTheme.colorScheme.outlineVariant
    Canvas(Modifier.fillMaxWidth().height(180.dp)) {
        val bottom = size.height - 18f
        val minDb = -95f; val maxDb = -25f
        fun x(ch: Float) = (ch - (minCh - 2)) / ((maxCh + 2) - (minCh - 2)) * size.width
        fun y(db: Int) = bottom * (maxDb - db.toFloat().coerceIn(minDb, maxDb)) / (maxDb - minDb)
        drawLine(grid, Offset(0f, bottom), Offset(size.width, bottom), 1f)
        val ticks = if (maxCh <= 14) (1..14).toList() else listOf(36, 52, 100, 116, 132, 149, 165)
        ticks.forEach { ch ->
            val tx = x(ch.toFloat())
            val t = tm.measure("$ch", TextStyle(fontSize = 9.sp, color = label))
            drawText(t, topLeft = Offset(tx - t.size.width / 2, bottom + 3))
        }
        nets.sortedBy { it.rssi }.forEachIndexed { idx, n ->
            val color = palette[(n.bssid.hashCode() and 0x7fffffff) % palette.size]
            val half = n.widthMhz / 10f   // 5 МГц на канал → ширина/2 в каналах
            val center = n.channel.toFloat()
            val top = y(n.rssi)
            val path = Path().apply {
                moveTo(x(center - half), bottom)
                lineTo(x(center - half + 1f), top)
                lineTo(x(center + half - 1f), top)
                lineTo(x(center + half), bottom)
            }
            drawPath(path, color.copy(alpha = 0.18f))
            drawPath(path, color, style = Stroke(if (n.bssid == mine) 5f else 2.5f))
            if (idx >= nets.size - 6) {
                val t = tm.measure(n.ssid.take(14), TextStyle(fontSize = 9.sp, color = color))
                drawText(t, topLeft = Offset((x(center) - t.size.width / 2).coerceIn(0f, size.width - t.size.width), (top - t.size.height).coerceAtLeast(0f)))
            }
        }
    }
}
