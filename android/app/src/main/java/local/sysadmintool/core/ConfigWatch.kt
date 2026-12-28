package local.sysadmintool.core

import android.content.Context
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.setValue
import com.jcraft.jsch.ChannelExec
import com.jcraft.jsch.HostKey
import com.jcraft.jsch.HostKeyRepository
import com.jcraft.jsch.JSch
import com.jcraft.jsch.JSchException
import com.jcraft.jsch.Session
import com.jcraft.jsch.UIKeyboardInteractive
import com.jcraft.jsch.UserInfo
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import local.sysadmintool.tools.MonitorState
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.security.MessageDigest
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import java.util.UUID

enum class ConfigKind(val id: String, val title: String, val command: String) {
    MIKROTIK("mikrotik", "MikroTik", "/export"), CISCO("cisco", "Cisco IOS", "show running-config"), HUAWEI("huawei", "Huawei", "display current-configuration"),
    JUNIPER("juniper", "Juniper", "show configuration | display set | no-more"), FORTIGATE("fortigate", "FortiGate", "show"),
    EDGEOS("edgeos", "EdgeOS / VyOS", "/opt/vyatta/bin/vyatta-op-cmd-wrapper show configuration commands"), OPENWRT("openwrt", "OpenWrt", "uci export"), CUSTOM("custom", "Своя команда", "")
}

data class ConfigDevice(
    val id: String = UUID.randomUUID().toString(), val name: String = "", val host: String = "", val port: Int = 22, val user: String = "admin",
    val kind: ConfigKind = ConfigKind.MIKROTIK, val command: String = "", val password: String = "",
    /** Закрытый ключ SSH целиком; пусто — вход по паролю. */
    val key: String = "",
    /** Отпечаток ключа устройства, запомненный при первом входе. */
    val print: String = "", val checked: Long = 0, val error: String? = null, val failures: Int = 0,
) {
    val title get() = name.ifEmpty { host }
    val run get() = if (kind == ConfigKind.CUSTOM) command else kind.command
}

/**
 * Копии настроек сетевого оборудования: забирает их по SSH, хранит версии и сообщает об изменениях.
 * Пароли, ключи и копии лежат в закрытой папке приложения и никуда не выгружаются.
 */
class ConfigWatch private constructor(private val ctx: Context, private val scope: CoroutineScope) {
    data class Version(val file: File, val date: Long)

    private val prefs = Prefs(ctx)
    val devices = mutableStateListOf<ConfigDevice>().apply {
        prefs.objects("configs.list")?.forEach { o ->
            add(ConfigDevice(o.getString("id"), o.optString("name"), o.getString("host"), o.optInt("port", 22), o.optString("user"), ConfigKind.entries.firstOrNull { it.id == o.optString("kind") } ?: ConfigKind.MIKROTIK,
                o.optString("command"), o.optString("password"), o.optString("key"), o.optString("print"), o.optLong("checked"), o.optString("error").ifEmpty { null }, o.optInt("failures")))
        }
    }
    val versions = mutableStateMapOf<String, List<Version>>()
    val busy = mutableStateListOf<String>()
    /** Раз в сколько часов снимать; 0 — только вручную. */
    var every by mutableIntStateOf(prefs.long("configs.every").toInt().takeIf { it in SCHEDULES } ?: 0); private set
    private var loop: Job? = null

    init { devices.forEach { versions[it.id] = scan(it.id) } }

    fun changeEvery(h: Int) { every = h; prefs.setLong("configs.every", h.toLong()) }

    // ---------- Файлы ----------

    private fun dir(id: String) = File(ctx.filesDir, "configs/$id")
    private fun stamp() = SimpleDateFormat("yyyyMMdd-HHmmss", Locale.ROOT).apply { timeZone = TimeZone.getTimeZone("UTC"); isLenient = false }

    private fun scan(id: String): List<Version> = dir(id).listFiles { f -> f.extension == "txt" }.orEmpty()
        .mapNotNull { f -> try { stamp().parse(f.nameWithoutExtension)?.let { Version(f, it.time) } } catch (_: java.text.ParseException) { null } }.sortedByDescending { it.date }

    fun text(v: Version): String = try { v.file.readText() } catch (_: IOException) { "" }

    /** Предыдущая версия того же устройства. */
    fun previous(id: String, v: Version): Version? = versions[id]?.let { l -> l.indexOf(v).takeIf { it >= 0 }?.let { l.getOrNull(it + 1) } }

    // ---------- Список ----------

    private fun store() = prefs.setObjects("configs.list", devices.map { d ->
        JSONObject().put("id", d.id).put("name", d.name).put("host", d.host).put("port", d.port).put("user", d.user).put("kind", d.kind.id).put("command", d.command).put("password", d.password)
            .put("key", d.key).put("print", d.print).put("checked", d.checked).put("error", d.error ?: "").put("failures", d.failures)
    })

    private fun change(id: String, f: (ConfigDevice) -> ConfigDevice) { val i = devices.indexOfFirst { it.id == id }; if (i >= 0) { devices[i] = f(devices[i]); store() } }

    /** Текст ошибки или null. */
    fun save(device: ConfigDevice): String? {
        val h = Validator.host(device.host)
        if (h.isNullOrEmpty()) return "Укажите адрес устройства"
        var d = device.copy(host = h, name = device.name.trim().take(80), user = device.user.trim(), command = device.command.trim())
        if (d.port !in 1..65535) return "Порт — число от 1 до 65535"
        if (d.user.isEmpty() || d.user.any { it.isWhitespace() }) return "Укажите имя пользователя"
        if (d.kind == ConfigKind.CUSTOM && (d.command.isEmpty() || '\n' in d.command)) return "Введите команду, которая выводит настройки"
        if (d.key.isEmpty() && d.password.isEmpty()) return "Введите пароль или выберите файл ключа"
        if (devices.any { it.id != d.id && it.host == d.host && it.port == d.port }) return "Это устройство уже есть в списке"
        val i = devices.indexOfFirst { it.id == d.id }
        if (i >= 0) {
            if (devices[i].host != d.host || devices[i].port != d.port) d = d.copy(print = "")
            devices[i] = d.copy(error = null, failures = 0)
        } else { devices += d; versions[d.id] = emptyList() }
        store()
        return null
    }

    /** Вместе с устройством удаляются все его копии. */
    fun remove(d: ConfigDevice) { devices.removeAll { it.id == d.id }; versions.remove(d.id); dir(d.id).deleteRecursively(); store() }

    /** Ключ устройства сменился законно (сброс, замена): при следующем входе запомним новый. */
    fun trustNew(id: String) { change(id) { it.copy(print = "") }; checkNow(id) }

    // ---------- Снятие ----------

    fun checkNow(id: String) { scope.launch { check(id) } }
    fun checkAll() { scope.launch { for (id in devices.map { it.id }) check(id) } }

    suspend fun check(id: String) {
        val d = devices.firstOrNull { it.id == id } ?: return
        if (id in busy) return
        busy += id
        try {
            val r = withContext(Dispatchers.IO) { fetch(d) }
            // Пока шёл опрос, устройство могли удалить.
            if (devices.none { it.id == id }) return
            var problem = r.error
            if (problem == null) problem = try { keep(r.text, d); null } catch (e: IOException) { "не удалось записать файл: ${e.message}" }
            change(id) { it.copy(print = r.print.ifEmpty { it.print }, checked = System.currentTimeMillis(), error = problem, failures = if (problem == null) 0 else it.failures + 1) }
            // О первой неудаче не сообщаем: устройство могло перезагружаться.
            if (problem != null && devices.firstOrNull { it.id == id }?.failures == 2) tell(id, "🟠", "Не удаётся снять настройки: ${d.title}", problem.replaceFirstChar { it.uppercase() })
        } finally { busy -= id }
    }

    private suspend fun keep(text: String, d: ConfigDevice) {
        val last = versions[d.id]?.firstOrNull()
        val diff = withContext(Dispatchers.IO) {
            val new = ConfigText.lines(text); val old = last?.let { ConfigText.lines(text(it)) }
            if (new == old) return@withContext null
            dir(d.id).mkdirs()
            File(dir(d.id), stamp().format(Date()) + ".txt").writeText(text)
            old?.let { ConfigText.counts(ConfigText.diff(it, new)) } ?: (0 to 0)
        } ?: return
        // Удалили во время записи: копию не оставляем.
        if (devices.none { it.id == d.id }) { dir(d.id).deleteRecursively(); return }
        val l = scan(d.id)
        l.drop(MAX_VERSIONS).forEach { it.file.delete() }
        versions[d.id] = l.take(MAX_VERSIONS)
        if (last != null) tell(d.id, "🟣", "Изменились настройки: ${d.title}", "Добавлено строк: ${diff.first}, убрано: ${diff.second}. Что именно — в «Копиях конфигураций».")
    }

    /** Сами настройки в уведомления не попадают: в них бывают пароли. */
    private fun tell(id: String, mark: String, title: String, body: String) {
        Notifier.send(ctx, "config-$id", title, body)
        MonitorState.get(ctx).telegram.note("$mark $title\n$body")
    }

    private class Answer(val text: String, val error: String?, val print: String)

    /** Ключ устройства сверяем до отправки пароля. */
    private class Keys(val known: String) : HostKeyRepository {
        var seen = ""; var changed = false
        override fun check(host: String?, key: ByteArray): Int {
            seen = MessageDigest.getInstance("SHA-256").digest(key).joinToString("") { "%02x".format(it) }
            changed = known.isNotEmpty() && known != seen
            return if (changed) HostKeyRepository.CHANGED else HostKeyRepository.OK
        }
        override fun add(hostkey: HostKey?, ui: UserInfo?) {}
        override fun remove(host: String?, type: String?) {}
        override fun remove(host: String?, type: String?, key: ByteArray?) {}
        override fun getKnownHostsRepositoryID() = "configs"
        override fun getHostKey(): Array<HostKey> = emptyArray()
        override fun getHostKey(host: String?, type: String?): Array<HostKey> = emptyArray()
    }

    private class Ask(val pass: String) : UserInfo, UIKeyboardInteractive {
        override fun getPassphrase() = pass
        override fun getPassword() = pass
        override fun promptPassword(message: String?) = false
        override fun promptPassphrase(message: String?) = false
        override fun promptYesNo(message: String?) = false
        override fun showMessage(message: String?) {}
        override fun promptKeyboardInteractive(destination: String?, name: String?, instruction: String?, prompt: Array<String>?, echo: BooleanArray?) = Array(prompt?.size ?: 0) { pass }
    }

    private fun fetch(d: ConfigDevice): Answer {
        val keys = Keys(d.print); var session: Session? = null
        try {
            val ssh = JSch(); ssh.hostKeyRepository = keys
            if (d.key.isNotEmpty()) try { ssh.addIdentity("key", d.key.toByteArray(), null, d.password.toByteArray().takeIf { it.isNotEmpty() }) } catch (_: JSchException) { return Answer("", BAD_KEY, "") }
            val s = ssh.getSession(d.user, d.host, d.port); session = s
            if (d.key.isEmpty()) s.setPassword(d.password)
            s.userInfo = Ask(if (d.key.isEmpty()) d.password else "")
            s.setConfig("StrictHostKeyChecking", "yes")
            s.setConfig("PreferredAuthentications", if (d.key.isEmpty()) "password,keyboard-interactive" else "publickey")
            s.setConfig("MaxAuthTries", "1")
            // Старое оборудование новых алгоритмов не знает; новые остаются первыми.
            fun more(k: String, v: String) = s.setConfig(k, (s.getConfig(k).orEmpty().split(',') + v.split(',')).filter { it.isNotEmpty() }.distinct().joinToString(","))
            more("kex", "diffie-hellman-group14-sha1,diffie-hellman-group-exchange-sha1,diffie-hellman-group1-sha1")
            more("server_host_key", "ssh-rsa"); more("PubkeyAcceptedAlgorithms", "ssh-rsa")
            for (k in listOf("cipher.s2c", "cipher.c2s")) more(k, "aes128-cbc,aes256-cbc,3des-cbc")
            for (k in listOf("mac.s2c", "mac.c2s")) more(k, "hmac-sha1")
            s.timeout = 30_000
            s.connect(10_000)
            val ch = s.openChannel("exec") as ChannelExec
            ch.setCommand(d.run); ch.inputStream = null
            val input = ch.inputStream; val out = ByteArrayOutputStream(); val buf = ByteArray(16_384); val end = System.currentTimeMillis() + 120_000
            ch.connect(10_000)
            var broken = false
            try {
                while (true) {
                    // Чтение без ожидания: молчащее устройство не должно держать поток вечно.
                    if (input.available() > 0) { val n = input.read(buf); if (n < 0) break; out.write(buf, 0, n) } else if (ch.isClosed || ch.isEOF || !s.isConnected) { if (input.available() == 0) break } else Thread.sleep(20)
                    if (out.size() > 20_000_000 || System.currentTimeMillis() > end) return Answer("", "устройство отвечало слишком долго или прислало слишком много", keys.seen)
                }
            } catch (_: IOException) { broken = true }
            // Обрыв связи виден не сразу после последнего байта; код завершения пришёл — всё в порядке.
            var wait = 0
            while (!broken && ch.exitStatus < 0 && s.isConnected && wait++ < 25) Thread.sleep(20)
            if (ch.exitStatus < 0 && !s.isConnected) broken = true
            val text = ConfigText.clean(out.toString("UTF-8"))
            if (broken && !ConfigText.finished(text)) return Answer("", "соединение оборвалось", keys.seen)
            return Answer(text, ConfigText.problem(text, d.kind == ConfigKind.CUSTOM), keys.seen)
        } catch (e: Exception) {
            return if (keys.changed) Answer("", KEY_CHANGED, "") else Answer("", explain(e), keys.seen)
        } finally { session?.disconnect() }
    }

    private fun explain(e: Exception): String {
        val all = generateSequence<Throwable>(e) { it.cause }.take(5).toList(); val m = all.joinToString(" ") { "${it.javaClass.simpleName} ${it.message}" }.lowercase()
        return when {
            all.any { it is java.net.UnknownHostException } -> "имя не найдено в DNS"
            "refused" in m -> "порт SSH закрыт"
            "auth fail" in m || "auth cancel" in m || "too many authentication" in m || "userauth" in m -> "не подошли имя, пароль или ключ"
            "algorithm negotiation" in m -> "у устройства слишком старый SSH: нет общих алгоритмов"
            "timeout" in m || "timed out" in m || "unreachable" in m || "no route" in m -> "нет ответа"
            "closed by foreign" in m || "reset" in m || "session is down" in m || "end of io" in m || "broken pipe" in m -> "соединение оборвалось"
            else -> (e.message ?: e.javaClass.simpleName).take(160)
        }
    }

    // ---------- Расписание ----------

    /** После неудачи повторяем через час, но не чаще расписания. */
    private fun due(d: ConfigDevice) = every > 0 && System.currentTimeMillis() - d.checked >= (if (d.failures > 0) 1 else every) * 3600_000L

    /** Идёт, пока живо приложение или служба мониторинга. */
    fun start() {
        if (loop != null) return
        loop = scope.launch {
            while (true) {
                delay(30_000)
                // В тихие часы не снимаем: уведомление всё равно пришлось бы откладывать. По мобильной сети — только через VPN.
                if (MonitorState.get(ctx).quietNow || devices.none(::due) || !SnmpWatch.localNetwork(ctx)) continue
                for (d in devices.filter(::due)) check(d.id)
            }
        }
    }

    /** Для сводки: у кого менялись настройки и с кого их не снять. */
    fun digest(since: Long): List<String> = devices.mapNotNull { d ->
        val n = versions[d.id].orEmpty().dropLast(1).count { it.date >= since }
        listOfNotNull(if (n > 0) "изменений: $n" else null, if (d.failures > 1) "не снимаются: ${d.error}" else null).takeIf { it.isNotEmpty() }?.let { "${d.title}: ${it.joinToString(", ")}" }
    }

    companion object {
        val SCHEDULES = listOf(0, 6, 24, 168)
        const val MAX_VERSIONS = 100
        const val KEY_CHANGED = "ключ устройства изменился"
        private const val BAD_KEY = "файл ключа не читается: проверьте его и пароль к нему"
        fun title(h: Int) = when (h) { 0 -> "вручную"; 6 -> "6 часов"; 24 -> "сутки"; else -> "неделя" }

        @android.annotation.SuppressLint("StaticFieldLeak")   // хранится только контекст приложения
        private var instance: ConfigWatch? = null
        fun get(ctx: Context): ConfigWatch = instance ?: ConfigWatch(ctx.applicationContext, CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)).also { instance = it }
    }
}
