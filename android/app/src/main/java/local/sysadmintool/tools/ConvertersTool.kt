package local.sysadmintool.tools

import android.content.Context
import android.net.Uri
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.ContentCopy
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material.icons.filled.SwapVert
import androidx.compose.material3.Button
import androidx.compose.material3.Checkbox
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Slider
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableDoubleStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import local.sysadmintool.ui.ChoiceRow
import local.sysadmintool.ui.Green
import local.sysadmintool.ui.KV
import local.sysadmintool.ui.Mono
import local.sysadmintool.ui.Orange
import local.sysadmintool.ui.Red
import local.sysadmintool.ui.SectionCard
import org.json.JSONArray
import org.json.JSONObject
import java.security.MessageDigest
import java.security.SecureRandom
import java.text.SimpleDateFormat
import java.time.Instant
import java.time.OffsetDateTime
import java.time.format.DateTimeFormatter
import java.util.Base64
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import java.util.UUID
import kotlin.math.abs
import kotlin.math.ln

/** Логика конвертеров без UI (повторяет macOS-версию). */
object Converters {
    fun b64Encode(s: String, urlSafe: Boolean): String =
        if (urlSafe) Base64.getUrlEncoder().withoutPadding().encodeToString(s.toByteArray())
        else Base64.getEncoder().encodeToString(s.toByteArray())

    /** Обычный и URL-safe Base64, с «=» и без. null — не Base64. */
    fun b64Decode(s: String): ByteArray? {
        var t = s.filterNot { it.isWhitespace() }.replace('-', '+').replace('_', '/')
        if (t.isEmpty() || t.length % 4 == 1) return null
        if (t.length % 4 != 0) t += "=".repeat(4 - t.length % 4)
        return try { Base64.getDecoder().decode(t) } catch (e: IllegalArgumentException) { null }
    }

    /** Текст, если байты — корректный UTF-8, иначе hex. */
    fun describe(b: ByteArray): Pair<String, Boolean> {
        val dec = Charsets.UTF_8.newDecoder()
        return try {
            val s = dec.decode(java.nio.ByteBuffer.wrap(b)).toString()
            if (s.contains('\u0000')) hex(b, " ") to false else s to true
        } catch (e: Exception) { hex(b, " ") to false }
    }

    fun hex(b: ByteArray, sep: String = "") = b.joinToString(sep) { "%02x".format(it) }

    val algos = listOf("MD5" to "MD5", "SHA-1" to "SHA-1", "SHA-256" to "SHA-256", "SHA-384" to "SHA-384", "SHA-512" to "SHA-512")

    fun hashes(b: ByteArray) = algos.map { (n, a) -> n to hex(MessageDigest.getInstance(a).digest(b)) }

    fun hashes(ctx: Context, uri: Uri, size: Long, progress: (Double) -> Unit): List<Pair<String, String>> {
        val mds = algos.map { MessageDigest.getInstance(it.second) }
        ctx.contentResolver.openInputStream(uri)!!.use { ins ->
            val buf = ByteArray(1 shl 20)
            var done = 0L
            while (true) {
                val n = ins.read(buf); if (n < 0) break
                mds.forEach { it.update(buf, 0, n) }
                done += n
                if (size > 0) progress(done.toDouble() / size)
            }
        }
        return algos.mapIndexed { i, (n, _) -> n to hex(mds[i].digest()) }
    }

    data class Jwt(val header: String, val payload: String, val claims: List<Pair<String, String>>, val status: String, val expired: Boolean)

    fun decodeJwt(raw: String): Jwt? {
        var token = raw.trim()
        if (token.lowercase().startsWith("bearer ")) token = token.drop(7).trim()
        val parts = token.split('.')
        if (parts.size != 3 && parts.size != 5) return null
        val h = b64Decode(parts[0]) ?: return null
        val p = b64Decode(parts[1]) ?: return null
        if (parts.size == 5) return Jwt(pretty(h), "", emptyList(), "JWE: содержимое зашифровано, читается только заголовок", false)
        val obj = try { JSONObject(String(p)) } catch (e: Exception) { return Jwt(pretty(h), pretty(p), emptyList(), "", false) }
        val now = System.currentTimeMillis() / 1000.0
        val names = mapOf("iat" to "Выдан (iat)", "nbf" to "Действует с (nbf)", "exp" to "Истекает (exp)")
        val claims = mutableListOf<Pair<String, String>>()
        var expired = false
        for (k in listOf("iat", "nbf", "exp")) {
            val v = obj.optDouble(k, Double.NaN)
            if (v.isNaN()) continue
            claims += names[k]!! to "${fullDate(v)} (${relative(v - now)})"
            if (k == "exp") expired = v < now
        }
        for (k in listOf("iss", "sub", "aud")) if (obj.has(k)) claims += k to obj.get(k).toString()
        val status = if (!obj.has("exp")) "Срок действия не указан" else if (expired) "Токен истёк" else "Токен действителен по времени"
        return Jwt(pretty(h), pretty(p), claims, status, expired)
    }

    fun pretty(b: ByteArray): String {
        val s = String(b)
        return try {
            when (s.trim().firstOrNull()) {
                '{' -> JSONObject(s).toString(2)
                '[' -> JSONArray(s).toString(2)
                else -> describe(b).first
            }.replace("\\/", "/")
        } catch (e: Exception) { describe(b).first }
    }

    fun fullDate(sec: Double, utc: Boolean = false): String {
        val f = SimpleDateFormat("d MMMM yyyy, HH:mm:ss", Locale("ru"))
        if (utc) f.timeZone = TimeZone.getTimeZone("UTC")
        return f.format(Date((sec * 1000).toLong())) + if (utc) " UTC" else ""
    }

    fun relative(diffSec: Double): String {
        val a = abs(diffSec)
        val (n, unit) = when {
            a < 60 -> return if (diffSec >= 0) "через несколько секунд" else "только что"
            a < 3600 -> (a / 60).toLong() to listOf("минуту", "минуты", "минут")
            a < 86400 -> (a / 3600).toLong() to listOf("час", "часа", "часов")
            a < 86400 * 365 -> (a / 86400).toLong() to listOf("день", "дня", "дней")
            else -> (a / (86400 * 365.25)).toLong() to listOf("год", "года", "лет")
        }
        val w = plural(n, unit)
        return if (diffSec >= 0) "через $n $w" else "$n $w назад"
    }

    fun plural(n: Long, forms: List<String>): String {
        val m10 = n % 10; val m100 = n % 100
        return when {
            m10 == 1L && m100 != 11L -> forms[0]
            m10 in 2..4 && m100 !in 12..14 -> forms[1]
            else -> forms[2]
        }
    }

    /** Unix-время (с, мс, мкс) или дата. Возвращает секунды и способ распознавания. */
    fun parseTime(raw: String): Pair<Double, String>? {
        val s = raw.trim()
        s.toDoubleOrNull()?.let { n ->
            return when {
                abs(n) < 1e11 -> n to "секунды"
                abs(n) < 1e14 -> n / 1000 to "миллисекунды"
                else -> n / 1e6 to "микросекунды"
            }
        }
        try { return Instant.parse(s).toEpochMilli() / 1000.0 to "ISO 8601" } catch (_: Exception) {}
        try { return OffsetDateTime.parse(s, DateTimeFormatter.ISO_OFFSET_DATE_TIME).toInstant().toEpochMilli() / 1000.0 to "ISO 8601" } catch (_: Exception) {}
        for (fmt in listOf("yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy-MM-dd", "dd.MM.yyyy HH:mm:ss", "dd.MM.yyyy HH:mm", "dd.MM.yyyy")) {
            val f = SimpleDateFormat(fmt, Locale.US).apply { isLenient = false }
            val pos = java.text.ParsePosition(0)
            val d = f.parse(s, pos)
            if (d != null && pos.index == s.length) return d.time / 1000.0 to "местное время"
        }
        return null
    }

    private const val similar = "Il1O0o"
    const val symbols = "!@#$%^&*()-_=+[]{};:,.?/"
    private val rnd = SecureRandom()

    fun alphabet(upper: Boolean, lower: Boolean, digits: Boolean, sym: Boolean, noSimilar: Boolean): List<String> {
        val sets = mutableListOf<String>()
        if (upper) sets += "ABCDEFGHIJKLMNOPQRSTUVWXYZ"
        if (lower) sets += "abcdefghijklmnopqrstuvwxyz"
        if (digits) sets += "0123456789"
        if (sym) sets += symbols
        return sets.map { set -> if (noSimilar) set.filterNot { it in similar } else set }.filter { it.isNotEmpty() }
    }

    /** SecureRandom; хотя бы один символ из каждого набора. */
    fun password(length: Int, sets: List<String>): String {
        if (sets.isEmpty() || length < sets.size) return ""
        val all = sets.joinToString("")
        val chars = sets.map { it[rnd.nextInt(it.length)] }.toMutableList()
        while (chars.size < length) chars += all[rnd.nextInt(all.length)]
        for (i in chars.indices.reversed()) { val j = rnd.nextInt(i + 1); val t = chars[i]; chars[i] = chars[j]; chars[j] = t }
        return chars.joinToString("")
    }

    fun entropy(length: Int, sets: List<String>): Double {
        val n = sets.sumOf { it.length }
        return if (n > 1) length * ln(n.toDouble()) / ln(2.0) else 0.0
    }

    fun strength(bits: Double): Pair<String, Color> = when {
        bits < 45 -> "слабый" to Red
        bits < 70 -> "средний" to Orange
        bits < 100 -> "сильный" to Green
        else -> "очень сильный" to Green
    }
}

class ConvertersState(private val ctx: Context, private val scope: CoroutineScope) {
    enum class Mode(val title: String) { BASE64("Base64"), HASH("Хэши"), JWT("JWT"), TIME("Время"), PASSWORD("Пароли"), UUID("UUID") }

    var mode by mutableStateOf(Mode.BASE64)
    var b64Input by mutableStateOf("Привет, SysAdmin!")
    var b64Decode by mutableStateOf(false)
    var b64UrlSafe by mutableStateOf(false)
    var hashInput by mutableStateOf("hello")
    var fileName by mutableStateOf<String?>(null)
    var fileHashes by mutableStateOf<List<Pair<String, String>>>(emptyList())
    var fileProgress by mutableStateOf<Double?>(null)
    var compare by mutableStateOf("")
    var jwtInput by mutableStateOf(
        Converters.b64Encode("""{"alg":"HS256","typ":"JWT"}""", true) + "." +
            Converters.b64Encode("""{"sub":"admin","name":"SysAdmin Tool","iat":1735689600,"exp":1893456000}""", true) + ".signature"
    )
    var timeInput by mutableStateOf((System.currentTimeMillis() / 1000).toString())
    var pwLength by mutableDoubleStateOf(20.0)
    var pwUpper by mutableStateOf(true)
    var pwLower by mutableStateOf(true)
    var pwDigits by mutableStateOf(true)
    var pwSymbols by mutableStateOf(true)
    var pwNoSimilar by mutableStateOf(false)
    var passwords by mutableStateOf<List<String>>(emptyList())
    var uuidCount by mutableIntStateOf(5)
    var uuidUpper by mutableStateOf(false)
    var uuids by mutableStateOf<List<String>>(emptyList())

    init { generatePasswords(); generateUuids() }

    val pwSets get() = Converters.alphabet(pwUpper, pwLower, pwDigits, pwSymbols, pwNoSimilar)

    fun generatePasswords() { val s = pwSets; passwords = List(5) { Converters.password(pwLength.toInt(), s) } }

    fun generateUuids() {
        uuids = List(uuidCount.coerceIn(1, 100)) { UUID.randomUUID().toString().let { if (uuidUpper) it.uppercase() else it } }
    }

    fun hashFile(uri: Uri) {
        val (name, size) = ctx.contentResolver.query(uri, null, null, null, null)?.use { c ->
            c.moveToFirst()
            val n = c.getColumnIndex(android.provider.OpenableColumns.DISPLAY_NAME).let { if (it >= 0) c.getString(it) else null }
            val s = c.getColumnIndex(android.provider.OpenableColumns.SIZE).let { if (it >= 0) c.getLong(it) else 0L }
            n to s
        } ?: (null to 0L)
        fileName = name ?: "файл"
        fileHashes = emptyList(); fileProgress = 0.0
        scope.launch {
            val r = withContext(Dispatchers.IO) {
                try { Converters.hashes(ctx, uri, size) { p -> scope.launch(Dispatchers.Main) { fileProgress = p } } } catch (e: Exception) { null }
            }
            fileHashes = r ?: emptyList(); fileProgress = null
            if (r == null) fileName = "$fileName: не удалось прочитать"
        }
    }

    fun matches(v: String): Boolean {
        val c = compare.lowercase().filterNot { it.isWhitespace() || it == ':' }
        return c.isNotEmpty() && c == v
    }
}

@Composable
fun ConvertersScreen(s: ConvertersState) {
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        ChoiceRow("", ConvertersState.Mode.entries.map { it to it.title }, s.mode) { s.mode = it }
        when (s.mode) {
            ConvertersState.Mode.BASE64 -> Base64Pane(s)
            ConvertersState.Mode.HASH -> HashPane(s)
            ConvertersState.Mode.JWT -> JwtPane(s)
            ConvertersState.Mode.TIME -> TimePane(s)
            ConvertersState.Mode.PASSWORD -> PasswordPane(s)
            ConvertersState.Mode.UUID -> UuidPane(s)
        }
    }
}

@Composable
private fun CopyIcon(text: String) {
    val cb = LocalClipboardManager.current
    IconButton(onClick = { cb.setText(AnnotatedString(text)) }) { Icon(Icons.Filled.ContentCopy, "Скопировать", tint = Color.Gray) }
}

@Composable
private fun MonoValue(text: String, color: Color = Color.Unspecified, modifier: Modifier = Modifier) {
    SelectionContainer(modifier) { Text(text, fontFamily = Mono, fontSize = 13.sp, color = color) }
}

@Composable
private fun Base64Pane(s: ConvertersState) {
    ChoiceRow("", listOf(false to "Кодировать", true to "Декодировать"), s.b64Decode) { s.b64Decode = it }
    if (!s.b64Decode) Row(verticalAlignment = Alignment.CenterVertically) {
        Checkbox(s.b64UrlSafe, { s.b64UrlSafe = it }); Text("URL-safe (без + / =)")
    }
    OutlinedTextField(s.b64Input, { s.b64Input = it }, label = { Text(if (s.b64Decode) "Base64" else "Текст") },
        modifier = Modifier.fillMaxWidth(), minLines = 3, textStyle = MaterialTheme.typography.bodyMedium.copy(fontFamily = Mono))
    val (out, err, note) = if (s.b64Decode) {
        val d = Converters.b64Decode(s.b64Input)
        if (d == null) Triple("", true, "Это не Base64")
        else Converters.describe(d).let { (t, isText) -> Triple(t, false, if (isText) "${d.size} байт, UTF-8" else "${d.size} байт, двоичные данные (hex)") }
    } else {
        val o = Converters.b64Encode(s.b64Input, s.b64UrlSafe)
        Triple(o, false, "${s.b64Input.toByteArray().size} байт → ${o.length} символов")
    }
    SectionCard(if (s.b64Decode) "Результат" else "Base64") {
        Row(verticalAlignment = Alignment.Top) {
            MonoValue(if (err) note else out, if (err) Red else Color.Unspecified, Modifier.weight(1f))
            if (!err) CopyIcon(out)
        }
        if (!err) Text(note, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
    OutlinedButton(onClick = { s.b64Input = out; s.b64Decode = !s.b64Decode }, enabled = !err && out.isNotEmpty()) {
        Icon(Icons.Filled.SwapVert, null); Text(" Поменять местами")
    }
}

@Composable
private fun HashTable(s: ConvertersState, rows: List<Pair<String, String>>) {
    rows.forEach { (n, v) ->
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(n, color = MaterialTheme.colorScheme.onSurfaceVariant, fontSize = 13.sp, modifier = Modifier.width(64.dp))
            MonoValue(v, if (s.matches(v)) Green else Color.Unspecified, Modifier.weight(1f))
            CopyIcon(v)
        }
    }
}

@Composable
private fun HashPane(s: ConvertersState) {
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri -> uri?.let(s::hashFile) }
    OutlinedTextField(s.hashInput, { s.hashInput = it }, label = { Text("Текст (UTF-8)") }, modifier = Modifier.fillMaxWidth(),
        minLines = 2, textStyle = MaterialTheme.typography.bodyMedium.copy(fontFamily = Mono))
    val textHashes = Converters.hashes(s.hashInput.toByteArray())
    SectionCard("Хэши текста") { HashTable(s, textHashes) }
    SectionCard("Файл") {
        Row(verticalAlignment = Alignment.CenterVertically) {
            OutlinedButton(onClick = { picker.launch(arrayOf("*/*")) }) { Text("Выбрать файл…") }
            s.fileName?.let { Text("  $it", maxLines = 1, style = MaterialTheme.typography.bodySmall) }
        }
        s.fileProgress?.let { LinearProgressIndicator(progress = { it.toFloat() }, modifier = Modifier.fillMaxWidth()) }
        if (s.fileHashes.isNotEmpty()) HashTable(s, s.fileHashes)
    }
    OutlinedTextField(s.compare, { s.compare = it }, label = { Text("Сравнить с ожидаемым хэшем") }, singleLine = true,
        modifier = Modifier.fillMaxWidth(), textStyle = MaterialTheme.typography.bodyMedium.copy(fontFamily = Mono))
    if (s.compare.isNotBlank()) {
        val hit = (textHashes + s.fileHashes).firstOrNull { s.matches(it.second) }
        Text(if (hit != null) "✓ Совпадает с ${hit.first}" else "✗ Не совпадает ни с одним хэшем", color = if (hit != null) Green else Red)
    }
}

@Composable
private fun JwtPane(s: ConvertersState) {
    OutlinedTextField(s.jwtInput, { s.jwtInput = it }, label = { Text("Токен") }, modifier = Modifier.fillMaxWidth(),
        minLines = 3, textStyle = MaterialTheme.typography.bodySmall.copy(fontFamily = Mono))
    if (s.jwtInput.isBlank()) return
    val t = Converters.decodeJwt(s.jwtInput)
    if (t == null) { Text("Это не JWT: ожидаются три части через точку (header.payload.signature)", color = Red); return }
    if (t.status.isNotEmpty()) Text(t.status, color = if (t.expired) Red else MaterialTheme.colorScheme.onSurfaceVariant)
    if (t.claims.isNotEmpty()) SectionCard("Основное") { t.claims.forEach { (k, v) -> KV(k, v, mono = false, keyWidth = 130) } }
    SectionCard("Заголовок") { Row { MonoValue(t.header, modifier = Modifier.weight(1f)); CopyIcon(t.header) } }
    if (t.payload.isNotEmpty()) SectionCard("Данные (payload)") { Row { MonoValue(t.payload, modifier = Modifier.weight(1f)); CopyIcon(t.payload) } }
    Text("Подпись не проверяется: для этого нужен ключ. Токен разбирается только на телефоне.",
        style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
}

@Composable
private fun TimePane(s: ConvertersState) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        OutlinedTextField(s.timeInput, { s.timeInput = it }, label = { Text("Unix-время или дата") }, singleLine = true,
            modifier = Modifier.weight(1f), textStyle = MaterialTheme.typography.bodyMedium.copy(fontFamily = Mono))
        OutlinedButton(onClick = { s.timeInput = (System.currentTimeMillis() / 1000).toString() }, modifier = Modifier.padding(start = 8.dp)) { Text("Сейчас") }
    }
    val r = Converters.parseTime(s.timeInput)
    if (r == null) {
        if (s.timeInput.isNotBlank()) Text("Не удалось распознать: введите число или дату вида 2025-01-01 12:00:00", color = Red)
        return
    }
    val (sec, note) = r
    SectionCard("Распознано как: $note") {
        KV("Местное время", Converters.fullDate(sec), mono = false)
        KV("UTC", Converters.fullDate(sec, utc = true), mono = false)
        KV("Относительно", Converters.relative(sec - System.currentTimeMillis() / 1000.0), mono = false)
        KV("ISO 8601", Instant.ofEpochMilli((sec * 1000).toLong()).toString())
        KV("Unix, с", sec.toLong().toString())
        KV("Unix, мс", (sec * 1000).toLong().toString())
    }
}

@Composable
private fun PasswordPane(s: ConvertersState) {
    val sets = s.pwSets
    Text("Длина: ${s.pwLength.toInt()}")
    Slider(s.pwLength.toFloat(), { s.pwLength = it.toDouble().let(Math::round).toDouble(); s.generatePasswords() }, valueRange = 8f..64f)
    @Composable fun opt(label: String, v: Boolean, set: (Boolean) -> Unit) = Row(verticalAlignment = Alignment.CenterVertically) {
        Checkbox(v, { set(it); s.generatePasswords() }); Text(label)
    }
    Row { opt("A–Z", s.pwUpper) { s.pwUpper = it }; opt("a–z", s.pwLower) { s.pwLower = it }; opt("0–9", s.pwDigits) { s.pwDigits = it } }
    Row { opt("Символы", s.pwSymbols) { s.pwSymbols = it }; opt("Без похожих (Il1O0)", s.pwNoSimilar) { s.pwNoSimilar = it } }
    if (sets.isEmpty()) { Text("Выберите хотя бы один набор символов", color = Red); return }
    val bits = Converters.entropy(s.pwLength.toInt(), sets)
    val (w, c) = Converters.strength(bits)
    Text("Стойкость: ${bits.toInt()} бит — $w", color = c)
    SectionCard {
        s.passwords.forEach { p -> Row(verticalAlignment = Alignment.CenterVertically) { MonoValue(p, modifier = Modifier.weight(1f)); CopyIcon(p) } }
    }
    Button(onClick = { s.generatePasswords() }) { Icon(Icons.Filled.Refresh, null); Text(" Сгенерировать") }
    Text("Пароли создаются криптостойким генератором (SecureRandom) и никуда не отправляются.",
        style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
}

@Composable
private fun UuidPane(s: ConvertersState) {
    ChoiceRow("Количество", listOf(1 to "1", 5 to "5", 10 to "10", 50 to "50"), s.uuidCount) { s.uuidCount = it; s.generateUuids() }
    Row(verticalAlignment = Alignment.CenterVertically) {
        Checkbox(s.uuidUpper, { s.uuidUpper = it; s.generateUuids() }); Text("Заглавные")
    }
    SectionCard {
        Row { Text("UUID v4", style = MaterialTheme.typography.labelMedium, modifier = Modifier.weight(1f)); CopyIcon(s.uuids.joinToString("\n")) }
        s.uuids.forEach { MonoValue(it) }
    }
    Button(onClick = { s.generateUuids() }) { Icon(Icons.Filled.Refresh, null); Text(" Сгенерировать") }
}
