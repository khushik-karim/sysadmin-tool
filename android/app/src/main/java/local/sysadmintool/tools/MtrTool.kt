package local.sysadmintool.tools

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
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import local.sysadmintool.core.IcmpPinger
import local.sysadmintool.core.Shell
import local.sysadmintool.core.Validator
import local.sysadmintool.core.fmt
import local.sysadmintool.ui.ChoiceRow
import local.sysadmintool.ui.Green
import local.sysadmintool.ui.HostField
import local.sysadmintool.ui.Mono
import local.sysadmintool.ui.Orange
import local.sysadmintool.ui.Red
import local.sysadmintool.ui.RunButton
import local.sysadmintool.ui.SectionCard
import local.sysadmintool.ui.latencyColor
import java.net.Inet4Address
import java.net.InetAddress
import kotlin.math.sqrt

data class MtrHop(
    val ttl: Int,
    val ip: String?,
    val name: String? = null,
    val sent: Int = 0,
    val received: Int = 0,
    val last: Double? = null,
    val best: Double? = null,
    val worst: Double? = null,
    val sum: Double = 0.0,
    val sumSq: Double = 0.0,
    val history: List<Double?> = emptyList(),
) {
    val loss get() = if (sent == 0) 0.0 else (sent - received) * 100.0 / sent
    val avg get() = if (received == 0) null else sum / received
    val stdev: Double?
        get() {
            val a = avg ?: return null
            if (received < 2) return null
            return sqrt(maxOf(0.0, sumSq / received - a * a))
        }

    fun record(ms: Double?): MtrHop = copy(
        sent = sent + 1,
        received = received + if (ms != null) 1 else 0,
        last = ms ?: last,
        best = if (ms != null) minOf(best ?: ms, ms) else best,
        worst = if (ms != null) maxOf(worst ?: ms, ms) else worst,
        sum = sum + (ms ?: 0.0),
        sumSq = sumSq + (ms ?: 0.0) * (ms ?: 0.0),
        history = (history + listOf(ms)).takeLast(40),
    )
}

/**
 * Android не отдаёт приложению адрес узла из ICMP «Time Exceeded» (нет доступа к
 * MSG_ERRQUEUE), поэтому MTR устроен как pathping: маршрут находится через
 * системный ping с растущим TTL, а затем каждый узел пингуется напрямую по кругу.
 */
class MtrState(private val scope: CoroutineScope) {
    var host by mutableStateOf("8.8.8.8")
    var rounds by mutableIntStateOf(0)          // 0 — бесконечно
    var interval by mutableStateOf(1.0)
    var resolveNames by mutableStateOf(true)
    val hops = mutableStateListOf<MtrHop>()
    var running by mutableStateOf(false)
    var status by mutableStateOf("")
    var completed by mutableIntStateOf(0)
    private var job: Job? = null

    private val fromRe = Regex("From ([\\d.]+)")
    private val replyRe = Regex("bytes from ([\\d.]+)")

    fun start() {
        val h = Validator.host(host) ?: run { status = "Некорректный адрес"; return }
        job?.cancel()
        hops.clear()
        completed = 0
        running = true
        job = scope.launch {
            val target = withContext(Dispatchers.IO) {
                try { InetAddress.getAllByName(h).firstOrNull { it is Inet4Address }?.hostAddress } catch (e: Exception) { null }
            }
            if (target == null) {
                status = if (Validator.isIPv6(h)) "MTR поддерживает только IPv4" else "Не удалось разрешить имя $h"
                running = false
                return@launch
            }
            status = "Поиск маршрута до $target…"
            val route = discover(target)
            hops.addAll(route.mapIndexed { i, ip -> MtrHop(i + 1, ip) })
            if (resolveNames) resolve()
            status = if (route.lastOrNull() == target) "Маршрут до $h ($target): ${route.size} узл." else "Узел $target не ответил: показаны найденные участки"

            val pingers = route.map { ip ->
                ip?.let { try { IcmpPinger(InetAddress.getByName(it)) } catch (e: Exception) { null } }
            }
            // Номера пакетов со случайного начала: ответы на запросы поиска маршрута
            // (у системного ping они начинаются с 1) не должны засчитываться как наши.
            val seqBase = kotlin.random.Random.nextInt(1000, 30000)
            try {
                var round = 0
                while (isActive && (rounds == 0 || round < rounds)) {
                    val t0 = System.currentTimeMillis()
                    val results = pingers.mapIndexed { i, p ->
                        async(Dispatchers.IO) { p?.let { runCatching { it.ping((seqBase + round) and 0xFFFF, 2000) }.getOrNull() } }
                    }.awaitAll()
                    results.forEachIndexed { i, ms ->
                        if (i < hops.size && hops[i].ip != null) hops[i] = hops[i].record(ms)
                    }
                    round++
                    completed = round
                    val wait = (interval * 1000).toLong() - (System.currentTimeMillis() - t0)
                    if (wait > 0 && (rounds == 0 || round < rounds)) delay(wait)
                }
            } finally {
                pingers.forEach { it?.close() }
                running = false
            }
        }
    }

    fun stop() { job?.cancel(); running = false }

    /** Все TTL опрашиваются параллельно; маршрут обрезается на первом ответе от самого узла. */
    private suspend fun discover(target: String): List<String?> = withContext(Dispatchers.IO) {
        val found = (1..30).map { ttl ->
            async {
                val r = Shell.run("/system/bin/ping", "-c", "1", "-W", "2", "-t", "$ttl", target)
                replyRe.find(r.output)?.groupValues?.get(1) ?: fromRe.find(r.output)?.groupValues?.get(1)
            }
        }.awaitAll()
        val end = found.indexOfFirst { it == target }
        if (end >= 0) found.take(end + 1)
        else found.take((found.indexOfLast { it != null } + 1).coerceAtLeast(1))
    }

    private fun resolve() {
        hops.forEachIndexed { i, hop ->
            val ip = hop.ip ?: return@forEachIndexed
            scope.launch {
                val n = withContext(Dispatchers.IO) {
                    try { InetAddress.getByName(ip).canonicalHostName.takeIf { it != ip } } catch (e: Exception) { null }
                }
                if (n != null && i < hops.size && hops[i].ip == ip) hops[i] = hops[i].copy(name = n)
            }
        }
    }
}

@Composable
fun MtrScreen(s: MtrState) {
    Column(
        Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            HostField(s.host, { s.host = it }, "Хост или IP", Modifier.weight(1f)) { s.start() }
            RunButton(s.running, { s.start() }, { s.stop() })
        }
        ChoiceRow("Раундов", listOf(10 to "10", 50 to "50", 100 to "100", 0 to "∞"), s.rounds) { s.rounds = it }
        ChoiceRow("Интервал", listOf(0.5 to "0.5 с", 1.0 to "1 с", 2.0 to "2 с"), s.interval) { s.interval = it }
        if (s.status.isNotEmpty()) Text(
            s.status + if (s.completed > 0) "  ·  раундов: ${s.completed}" else "",
            style = MaterialTheme.typography.bodySmall,
        )

        SectionCard {
            if (s.hops.isEmpty()) Text(
                if (s.running) "Поиск маршрута…" else "Нажмите «Запуск»",
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            s.hops.forEachIndexed { i, h ->
                if (i > 0) HorizontalDivider()
                Column(Modifier.padding(vertical = 4.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text(String.format("%2d", h.ttl), fontFamily = Mono, modifier = Modifier.width(26.dp),
                            color = MaterialTheme.colorScheme.onSurfaceVariant)
                        Column(Modifier.weight(1f)) {
                            Text(h.ip ?: "???", fontFamily = Mono, fontSize = 14.sp)
                            h.name?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1) }
                        }
                        Text(
                            if (h.sent == 0) "—" else "${h.loss.fmt(0)}%",
                            fontFamily = Mono,
                            color = when { h.sent == 0 -> MaterialTheme.colorScheme.onSurfaceVariant; h.loss == 0.0 -> Green; h.loss < 20 -> Orange; else -> Red },
                            modifier = Modifier.padding(end = 10.dp),
                        )
                        Text(h.avg?.let { "${it.fmt()} мс" } ?: "—", fontFamily = Mono, color = latencyColor(h.avg))
                    }
                    if (h.sent > 0) {
                        Text(
                            "посл ${h.last?.fmt() ?: "—"} · лучш ${h.best?.fmt() ?: "—"} · худш ${h.worst?.fmt() ?: "—"} · σ ${h.stdev?.fmt() ?: "—"} · отпр ${h.sent}",
                            style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier.padding(start = 26.dp),
                        )
                        HistoryBars(h.history, Modifier.padding(start = 26.dp, top = 2.dp).fillMaxWidth().height(14.dp))
                    }
                }
            }
        }
        Text(
            "Маршрут определяется через TTL, затем каждый узел пингуется напрямую (как pathping в Windows). " +
                "Потери на промежуточном узле при 0% на следующих обычно означают ограничение ICMP на маршрутизаторе, а не проблему.",
            style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }
}

/** Последние ответы: высота — задержка, красный — потеря. */
@Composable
internal fun HistoryBars(samples: List<Double?>, modifier: Modifier) {
    Canvas(modifier) {
        if (samples.isEmpty()) return@Canvas
        val peak = maxOf(10.0, samples.filterNotNull().maxOrNull() ?: 10.0)
        val w = size.width / 40
        samples.forEachIndexed { i, v ->
            val x = size.width - (samples.size - i) * w
            if (v == null) {
                drawRect(Red.copy(alpha = 0.55f), Offset(x, 0f), Size(maxOf(1f, w - 1), size.height))
            } else {
                val h = maxOf(2f, (size.height * v / peak).toFloat())
                drawRect(latencyColor(v), Offset(x, size.height - h), Size(maxOf(1f, w - 1), h))
            }
        }
    }
}
