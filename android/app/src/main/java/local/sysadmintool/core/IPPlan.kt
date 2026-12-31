package local.sysadmintool.core

import android.content.Context
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * План адресов: кто на каком IP отвечал, какие адреса закреплены и какие свободны.
 * Записи хранятся по IP: MAC-адреса Android 10+ не показывает.
 */
class IPPlan private constructor(ctx: Context) {
    data class Entry(
        val ip: String,
        /** Адрес закреплён: его не предлагаем как свободный. */
        val reserved: Boolean = false, val name: String? = null, val note: String? = null,
        /** MAC устройства, за которым закреплён адрес. */
        val owner: String? = null,
        /** Кто отвечал последним и когда, мс. */
        val mac: String? = null, val host: String? = null, val last: Long? = null,
    ) {
        val isEmpty get() = !reserved && name == null && note == null && owner == null && last == null
        /** Закреплён за одним устройством, а отвечает другое. */
        val conflict get() = owner != null && mac != null && owner != mac
    }

    /** Диапазон, который раздаёт DHCP-сервер. */
    data class Pool(val subnet: String, val from: String, val to: String)

    data class Net(val base: Long, val prefix: Int) {
        val top get() = base or (IPv4.mask(prefix).inv() and 0xFFFFFFFFL)
        val key get() = "${IPv4.str(base)}/$prefix"
    }

    enum class State(val title: String) {
        ONLINE("в сети"), OFFLINE("сейчас не в сети"), STALE("давно не отвечал"), RESERVED("в резерве"), FREE("свободен"), SERVICE("служебный");
        val busy get() = this == ONLINE || this == OFFLINE || this == STALE
    }

    enum class Filter(val title: String) { ALL("Все"), BUSY("Заняты"), FREE("Свободны"), RESERVED("Резерв"), STALE("Давно молчат") }

    data class Row(val address: Long, val state: State, val entry: Entry?, val name: String, val dhcp: Boolean) {
        val ip get() = IPv4.str(address)
        val reserved get() = entry?.reserved == true
        val conflict get() = entry?.conflict == true
        fun passes(f: Filter) = when (f) {
            Filter.ALL -> true
            Filter.BUSY -> state.busy
            Filter.FREE -> state == State.FREE
            Filter.RESERVED -> reserved
            Filter.STALE -> state == State.STALE
        }
    }

    class Seen(val ip: String, val mac: String?, val host: String?)

    private val prefs = Prefs(ctx)
    val entries = mutableStateMapOf<String, Entry>().apply {
        prefs.objects("ipplan.entries")?.forEach { o ->
            fun s(k: String) = o.optString(k).ifEmpty { null }
            val ip = s("ip") ?: return@forEach
            put(ip, Entry(ip, o.optBoolean("reserved"), s("name"), s("note"), s("owner"), s("mac"), s("host"), o.optLong("last").takeIf { it > 0 }))
        }
    }
    val pools = mutableStateListOf<Pool>().apply { prefs.objects("ipplan.pools")?.forEach { add(Pool(it.optString("subnet"), it.optString("from"), it.optString("to"))) } }
    var subnet by mutableStateOf(prefs.string("ipplan.subnet").orEmpty()); private set
    var filter by mutableStateOf(Filter.ALL)

    fun changeSubnet(v: String) { subnet = v; prefs.setString("ipplan.subnet", v) }

    private fun store() = prefs.setObjects("ipplan.entries", entries.values.map {
        JSONObject().put("ip", it.ip).put("reserved", it.reserved).put("name", it.name).put("note", it.note).put("owner", it.owner).put("mac", it.mac).put("host", it.host).put("last", it.last)
    })
    private fun storePools() = prefs.setObjects("ipplan.pools", pools.map { JSONObject().put("subnet", it.subnet).put("from", it.from).put("to", it.to) })

    fun pool(n: Net): LongRange? {
        val p = pools.firstOrNull { it.subnet == n.key } ?: return null
        val a = IPv4.parse(p.from) ?: return null; val b = IPv4.parse(p.to) ?: return null
        return if (a <= b) a..b else null
    }

    /** Текст ошибки или null. Пустые поля убирают диапазон. */
    fun setPool(n: Net, from: String, to: String): String? {
        val f = from.trim(); val t = to.trim()
        if (f.isNotEmpty() || t.isNotEmpty()) {
            val p = checkedPool(n.key, f, t) ?: return "Укажите первый и последний адрес DHCP из подсети ${n.key}"
            pools.removeAll { it.subnet == n.key }; pools += p
        } else pools.removeAll { it.subnet == n.key }
        storePools()
        return null
    }

    fun rows(n: Net, live: Set<String>, label: (Entry) -> String?): List<Row> {
        val dhcp = pool(n); val now = System.currentTimeMillis()
        return (n.base..n.top).map { a ->
            val ip = IPv4.str(a); val e = entries[ip]
            Row(a, state(a, n, e, ip in live, now), e, e?.let { it.name ?: label(it) ?: it.host }.orEmpty(), dhcp?.contains(a) == true)
        }
    }

    // ---------- Изменения ----------

    /** Ответившие адреса после сканирования LAN. */
    fun observe(list: List<Seen>) {
        if (list.isEmpty()) return
        val now = System.currentTimeMillis()
        for (s in list) {
            if (IPv4.parse(s.ip) == null) continue
            var e = entries[s.ip] ?: Entry(s.ip)
            val mac = Backup.mac(s.mac)
            // Адрес перешёл к другому устройству: старое имя из сети к нему не относится.
            if (mac != null && mac != e.mac) e = e.copy(host = null, mac = mac)
            entries[s.ip] = e.copy(host = s.host?.take(200)?.ifEmpty { null } ?: e.host, last = now)
        }
        if (entries.size > MAX_ENTRIES)
            entries.values.filter { !it.reserved && it.name == null && it.note == null }.sortedBy { it.last ?: 0 }.take(entries.size - MAX_ENTRIES).forEach { entries.remove(it.ip) }
        store()
    }

    /** Текст ошибки или null. */
    fun save(ip: String, reserved: Boolean, name: String, note: String, owner: String): String? {
        val mac = Backup.mac(owner.trim())
        if (owner.isNotBlank() && mac == null) return "MAC-адрес выглядит так: aa:bb:cc:dd:ee:ff"
        val e = (entries[ip] ?: Entry(ip)).copy(reserved = reserved, name = name.trim().take(80).ifEmpty { null }, note = note.trim().take(500).ifEmpty { null }, owner = if (reserved) mac else null)
        if (e.isEmpty) entries.remove(ip) else entries[ip] = e
        store()
        return null
    }

    /** Забыть всё об адресе: он снова свободен, пока кто-нибудь не ответит. */
    fun forget(ip: String) { entries.remove(ip); store() }

    fun merge(list: List<Entry>, dhcp: List<Pool>): String {
        var added = 0; var updated = 0; var same = 0
        for (n in list) {
            val was = entries[n.ip]
            if (was == null) { entries[n.ip] = n; added++; continue }
            var e = was.copy(reserved = was.reserved || n.reserved, name = n.name ?: was.name, note = n.note ?: was.note, owner = n.owner ?: was.owner)
            if (n.last != null && n.last > (e.last ?: 0)) e = e.copy(last = n.last, mac = n.mac ?: e.mac, host = n.host ?: e.host)
            if (e == was) same++ else { entries[n.ip] = e; updated++ }
        }
        store()
        for (p in dhcp) { pools.removeAll { it.subnet == p.subnet }; pools += p }
        if (dhcp.isNotEmpty()) storePools()
        return Backup.summary(added, updated, same)
    }

    fun report(n: Net, rows: List<Row>): Report {
        val r = Report("Подсеть ${n.key}")
        val stale = rows.count { it.state == State.STALE }
        r.metrics(RMetric("Заняты", "${rows.count { it.state.busy }}"), RMetric("Свободны", "${rows.count { it.state == State.FREE }}", RTone.GOOD),
            RMetric("В резерве", "${rows.count { it.reserved }}"), RMetric("Давно молчат", "$stale", if (stale > 0) RTone.WARN else RTone.MUTED))
        pool(n)?.let { r.text("Диапазон DHCP: ${IPv4.str(it.first)} – ${IPv4.str(it.last)}") }
        val used = rows.filter { it.entry != null }
        if (used.isNotEmpty()) r.table(listOf("IP", "Состояние", "Имя", "MAC", "Последний ответ", "Заметка"), used.map { x ->
            listOf(cell(x.ip, mono = true),
                cell(x.state.title + (if (x.reserved && x.state != State.RESERVED) ", в резерве" else "") + if (x.conflict) ", чужое устройство" else "",
                    if (x.conflict) RTone.BAD else if (x.state == State.STALE) RTone.WARN else if (x.state == State.ONLINE) RTone.GOOD else RTone.PLAIN),
                cell(x.name), cell(x.entry?.mac ?: x.entry?.owner ?: "", mono = true), cell(x.entry?.last?.let { date(it) } ?: "—"), cell(x.entry?.note ?: ""))
        })
        val free = freeRanges(rows)
        if (free.isNotEmpty()) {
            r.heading("Свободные адреса", if (pool(n) == null) null else "вне диапазона DHCP")
            r.table(listOf("Адреса", ">Сколько"), free.map { listOf(cell(it.first, mono = true), cell("${it.second}")) })
        }
        return r
    }

    companion object {
        const val STALE_DAYS = 30
        const val MAX_ENTRIES = 5000

        @android.annotation.SuppressLint("StaticFieldLeak")   // хранится только контекст приложения
        private var instance: IPPlan? = null
        fun get(ctx: Context): IPPlan = instance ?: IPPlan(ctx.applicationContext).also { instance = it }

        fun date(ms: Long): String = SimpleDateFormat("dd.MM.yy HH:mm", Locale.ROOT).format(Date(ms))

        fun parse(s: String): Net? {
            val p = s.trim().split('/')
            val ip = p.takeIf { it.size == 2 }?.let { IPv4.parse(it[0]) } ?: return null
            val n = p[1].toIntOrNull()?.takeIf { it in 22..30 } ?: return null
            return Net(ip and IPv4.mask(n), n)
        }

        fun checkedPool(subnet: String, from: String, to: String): Pool? {
            val n = parse(subnet) ?: return null; val a = IPv4.parse(from) ?: return null; val b = IPv4.parse(to) ?: return null
            return if (a <= b && a > n.base && b < n.top) Pool(n.key, IPv4.str(a), IPv4.str(b)) else null
        }

        fun state(a: Long, n: Net, e: Entry?, live: Boolean, now: Long): State = when {
            a == n.base || a == n.top -> State.SERVICE
            live -> State.ONLINE
            e?.last != null -> if (now - e.last > STALE_DAYS * 86_400_000L) State.STALE else State.OFFLINE
            e?.reserved == true -> State.RESERVED
            else -> State.FREE
        }

        /** Первый свободный адрес вне диапазона DHCP: его роутер никому не выдаст. */
        fun firstFree(rows: List<Row>) = rows.firstOrNull { it.state == State.FREE && !it.dhcp }

        /** Свободные адреса подряд: «192.168.1.5 – 192.168.1.19». */
        fun freeRanges(rows: List<Row>): List<Pair<String, Int>> {
            val out = ArrayList<LongArray>()
            for (r in rows) if (r.state == State.FREE && !r.dhcp) {
                val l = out.lastOrNull()
                if (l != null && l[1] + 1 == r.address) l[1] = r.address else out += longArrayOf(r.address, r.address)
            }
            return out.map { (a, b) -> (if (a == b) IPv4.str(a) else "${IPv4.str(a)} – ${IPv4.str(b)}") to (b - a).toInt() + 1 }
        }
    }
}
