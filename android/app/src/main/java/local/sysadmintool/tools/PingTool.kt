package local.sysadmintool.tools

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import local.sysadmintool.core.Shell
import local.sysadmintool.core.Validator
import local.sysadmintool.core.WhoisClient
import local.sysadmintool.core.fmt
import local.sysadmintool.ui.ChoiceRow
import local.sysadmintool.ui.Console
import local.sysadmintool.ui.HostField
import local.sysadmintool.ui.Red
import local.sysadmintool.ui.RunButton
import local.sysadmintool.ui.SectionCard
import local.sysadmintool.ui.StatCard
import local.sysadmintool.ui.StatRow
import local.sysadmintool.ui.latencyColor
import kotlin.math.abs
import kotlin.math.max

// ---------------------------------------------------------------- Ping

class PingState(private val scope: CoroutineScope) {
    var host by mutableStateOf("8.8.8.8")
    var count by mutableStateOf(10)
    var interval by mutableStateOf(1.0)
    var error by mutableStateOf<String?>(null)
    val samples = mutableStateListOf<Double?>()   // null — потерянный пакет
    var output by mutableStateOf("")
    var running by mutableStateOf(false)
    private var job: Job? = null

    fun start() {
        val h = Validator.host(host) ?: run { error = "Некорректный адрес"; return }
        error = null
        stop()
        samples.clear()
        running = true
        output = ""
        job = scope.launch {
            val addr = withContext(Dispatchers.IO) { try { java.net.InetAddress.getByName(h) } catch (e: Exception) { null } }
            if (addr == null) { output = "Не удалось разрешить имя $h\n"; running = false; return@launch }
            output = "PING $h (${addr.hostAddress}): 56 байт данных\n"
            try {
                local.sysadmintool.core.IcmpPinger(addr).use { p ->
                    var seq = 1
                    while (isActive && (count == 0 || seq <= count)) {
                        val t0 = System.currentTimeMillis()
                        val ms = withContext(Dispatchers.IO) { p.ping(seq, 2000) }
                        samples += ms
                        if (samples.size > 2000) samples.removeAt(0)
                        append(
                            if (ms != null) "64 байта от ${addr.hostAddress}: icmp_seq=$seq время=${ms.fmt(2)} мс\n"
                            else "Таймаут: icmp_seq=$seq\n"
                        )
                        seq++
                        if (count == 0 || seq <= count) {
                            val wait = (interval * 1000).toLong() - (System.currentTimeMillis() - t0)
                            if (wait > 0) delay(wait)
                        }
                    }
                }
                append(summary())
            } catch (e: Exception) {
                append("Ошибка: ${e.message}\n")
            } finally {
                running = false
            }
        }
    }

    fun stop() {
        if (job?.isActive == true) {
            job?.cancel()
            append(summary())
        }
        running = false
    }

    private fun append(s: String) {
        output += s
        if (output.length > 100_000) output = output.takeLast(60_000)
    }

    private fun summary(): String {
        val v = values
        val stat = if (v.isEmpty()) "" else "\nмин/сред/макс = ${v.min().fmt(2)}/${v.average().fmt(2)}/${v.max().fmt(2)} мс"
        return "--- ${host.trim()}: отправлено ${samples.size}, получено $received, потери ${lossPct.fmt(1)}%$stat\n"
    }

    val received get() = samples.count { it != null }
    val values get() = samples.filterNotNull()
    val lossPct get() = if (samples.isEmpty()) 0.0 else (samples.count { it == null } * 100.0 / samples.size)
    val jitter: Double?
        get() {
            val v = values
            if (v.size < 2) return null
            return v.zipWithNext { a, b -> abs(b - a) }.average()
        }
}

@Composable
fun PingScreen(s: PingState) {
    Column(
        Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            HostField(s.host, { s.host = it }, "Хост или IP", Modifier.weight(1f)) { s.start() }
            RunButton(s.running, { s.start() }, { s.stop() })
        }
        ChoiceRow("Пакетов", listOf(5 to "5", 10 to "10", 50 to "50", 0 to "∞"), s.count) { s.count = it }
        ChoiceRow("Интервал", listOf(0.2 to "0.2 с", 0.5 to "0.5 с", 1.0 to "1 с", 2.0 to "2 с"), s.interval) { s.interval = it }
        s.error?.let { Text(it, color = MaterialTheme.colorScheme.error) }

        val v = s.values
        StatRow {
            StatCard("Отпр. / получ.", "${s.samples.size} / ${s.received}", Modifier.weight(1f))
            StatCard("Потери", "${s.lossPct.fmt(0)} %", Modifier.weight(1f), if (s.lossPct > 0) Red else latencyColor(0.0))
        }
        StatRow {
            StatCard("Мин", v.minOrNull()?.let { "${it.fmt()} мс" } ?: "—", Modifier.weight(1f))
            StatCard("Сред", if (v.isEmpty()) "—" else "${v.average().fmt()} мс", Modifier.weight(1f), latencyColor(v.takeIf { it.isNotEmpty() }?.average()))
            StatCard("Макс", v.maxOrNull()?.let { "${it.fmt()} мс" } ?: "—", Modifier.weight(1f))
            StatCard("Джиттер", s.jitter?.let { "${it.fmt()} мс" } ?: "—", Modifier.weight(1f))
        }
        if (s.samples.isNotEmpty()) {
            SectionCard("Задержка, мс") { LatencyChart(s.samples) }
        }
        Console(s.output, Modifier.height(260.dp))
    }
}

@Composable
private fun LatencyChart(samples: List<Double?>) {
    val line = MaterialTheme.colorScheme.primary
    val grid = MaterialTheme.colorScheme.outlineVariant
    val pts = samples.takeLast(120)
    val maxV = max(10.0, (pts.filterNotNull().maxOrNull() ?: 10.0) * 1.15)
    Row(verticalAlignment = Alignment.Top) {
        Column(Modifier.height(140.dp), verticalArrangement = Arrangement.SpaceBetween) {
            Text(maxV.fmt(0), style = MaterialTheme.typography.labelSmall)
            Text((maxV / 2).fmt(0), style = MaterialTheme.typography.labelSmall)
            Text("0", style = MaterialTheme.typography.labelSmall)
        }
        Canvas(Modifier.fillMaxWidth().height(140.dp).padding(start = 6.dp)) {
            for (i in 0..2) {
                val y = size.height * i / 2
                drawLine(grid, Offset(0f, y), Offset(size.width, y), 1f)
            }
            if (pts.isEmpty()) return@Canvas
            val dx = if (pts.size > 1) size.width / (pts.size - 1) else 0f
            val path = Path()
            var started = false
            pts.forEachIndexed { i, v ->
                val x = i * dx
                if (v == null) {
                    drawLine(Red, Offset(x, 0f), Offset(x, size.height), 2f)
                    started = false
                } else {
                    val y = (size.height * (1 - v / maxV)).toFloat()
                    if (!started) { path.moveTo(x, y); started = true } else path.lineTo(x, y)
                    drawCircle(line, 3f, Offset(x, y))
                }
            }
            drawPath(path, line, style = Stroke(width = 3f))
        }
    }
}

// ---------------------------------------------------------------- Traceroute

data class Hop(val ttl: Int, val ip: String?, val ms: Double?, var name: String? = null)

/** В Android нет утилиты traceroute: используем ping с растущим TTL (ответ «Time to live exceeded»). */
class TraceState(private val scope: CoroutineScope) {
    var host by mutableStateOf("google.com")
    var maxHops by mutableStateOf(30)
    var resolveNames by mutableStateOf(true)
    val hops = mutableStateListOf<Hop>()
    var running by mutableStateOf(false)
    var status by mutableStateOf("")
    private var job: Job? = null

    private val fromRe = Regex("From ([\\d.]+)")
    private val replyRe = Regex("bytes from ([\\d.]+)")

    fun start() {
        val h = Validator.host(host) ?: run { status = "Некорректный адрес"; return }
        job?.cancel()
        hops.clear()
        running = true
        job = scope.launch {
            val target = withContext(Dispatchers.IO) {
                try { java.net.Inet4Address.getAllByName(h).firstOrNull { it is java.net.Inet4Address }?.hostAddress } catch (e: Exception) { null }
            }
            if (target == null) { status = "Не удалось разрешить имя $h"; running = false; return@launch }
            status = "Маршрут до $h ($target)"
            for (ttl in 1..maxHops) {
                if (!isActive) break
                val t0 = System.nanoTime()
                val r = Shell.run("/system/bin/ping", "-c", "1", "-W", "2", "-t", "$ttl", target)
                val elapsed = (System.nanoTime() - t0) / 1e6
                val reply = replyRe.find(r.output)
                val from = fromRe.find(r.output)
                val hop = when {
                    // Время из вывода ping не берём: на части прошивок оно некорректно
                    reply != null -> Hop(ttl, reply.groupValues[1], elapsed)
                    from != null -> Hop(ttl, from.groupValues[1], elapsed)
                    else -> Hop(ttl, null, null)
                }
                hops += hop
                if (resolveNames && hop.ip != null) {
                    val idx = hops.size - 1
                    launch(Dispatchers.IO) {
                        val n = try { java.net.InetAddress.getByName(hop.ip).canonicalHostName } catch (e: Exception) { null }
                        if (n != null && n != hop.ip) withContext(Dispatchers.Main) { hops[idx] = hops[idx].copy(name = n) }
                    }
                }
                if (reply != null && reply.groupValues[1] == target) { status = "Готово: $ttl хопов до $target"; break }
            }
            running = false
        }
    }

    fun stop() { job?.cancel(); running = false; status = "Остановлено" }
}

@Composable
fun TraceScreen(s: TraceState) {
    Column(
        Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            HostField(s.host, { s.host = it }, "Хост или IP", Modifier.weight(1f)) { s.start() }
            RunButton(s.running, { s.start() }, { s.stop() })
        }
        ChoiceRow("Макс. хопов", listOf(15 to "15", 30 to "30", 64 to "64"), s.maxHops) { s.maxHops = it }
        ChoiceRow("Имена хостов", listOf(true to "Да", false to "Нет"), s.resolveNames) { s.resolveNames = it }
        if (s.status.isNotEmpty()) Text(s.status, style = MaterialTheme.typography.bodySmall)
        SectionCard {
            if (s.hops.isEmpty()) Text("Нажмите «Запуск»", color = MaterialTheme.colorScheme.onSurfaceVariant)
            s.hops.forEach { h ->
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    Text(String.format("%2d", h.ttl), fontFamily = local.sysadmintool.ui.Mono, modifier = Modifier.padding(end = 10.dp))
                    Column(Modifier.weight(1f)) {
                        Text(h.ip ?: "* * *", fontFamily = local.sysadmintool.ui.Mono)
                        h.name?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant) }
                    }
                    Text(h.ms?.let { "${it.fmt()} мс" } ?: "—", color = latencyColor(h.ms), fontFamily = local.sysadmintool.ui.Mono)
                }
            }
        }
        Text(
            "Время промежуточных хопов измеряется по ответу ICMP «TTL exceeded» и включает накладные расходы на запуск ping.",
            style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }
}

// ---------------------------------------------------------------- Whois

class WhoisState(private val scope: CoroutineScope) {
    var query by mutableStateOf("apple.com")
    var output by mutableStateOf("")
    var running by mutableStateOf(false)
    private var job: Job? = null

    fun start() {
        val q = query.trim()
        if (q.isEmpty() || q.startsWith("-") || q.contains(' ')) { output = "Некорректный запрос"; return }
        running = true
        output = "Запрос…"
        job = scope.launch {
            output = withContext(Dispatchers.IO) { WhoisClient.query(q) }
            running = false
        }
    }

    fun stop() { job?.cancel(); running = false }
}

@Composable
fun WhoisScreen(s: WhoisState) {
    Column(
        Modifier.fillMaxSize().padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            HostField(s.query, { s.query = it }, "Домен, IP или AS", Modifier.weight(1f)) { s.start() }
            RunButton(s.running, { s.start() }, { s.stop() })
        }
        Console(s.output, Modifier.weight(1f))
    }
}
