package local.sysadmintool.core

import local.sysadmintool.tools.MonTarget
import local.sysadmintool.tools.MonitorState
import java.nio.ByteBuffer
import java.nio.charset.CharacterCodingException

/**
 * Список узлов мониторинга в CSV: одинаковый формат на macOS, Windows и Android.
 * Читает также простой список адресов (по одному в строке) и файлы, пересохранённые в Excel.
 */
object MonitorList {
    data class Row(val kind: MonTarget.Kind, val address: String, val port: Int, val comment: String?, val group: String?, val parent: String?,
        /** Пауза без срока: есть только в резервной копии. */
        val paused: Boolean = false,
        /** Своё правило уведомлений: тоже только в резервной копии. */
        val rule: AlertRule? = null)
    class Parsed(val rows: List<Row>, val errors: List<String>)

    const val MAX_ROWS = 1000
    const val MAX_BYTES = 2_000_000

    fun export(rows: List<Row>): ByteArray {
        fun q(s: String?): String = when {
            s.isNullOrEmpty() -> ""
            s.any { it in ";,\"\t\n" } || s[0] == ' ' || s[0] == '#' || s.last() == ' ' -> "\"" + s.replace("\"", "\"\"") + "\""
            else -> s
        }
        val sb = StringBuilder("Тип;Адрес;Порт;Комментарий;Группа;Зависит от\r\n")
        rows.forEach { r ->
            sb.append(listOf(r.kind.name.lowercase().let { if (it == "ping") "Ping" else it.uppercase() }, q(r.address),
                if (r.port > 0) "${r.port}" else "", q(r.comment), q(r.group), q(r.parent)).joinToString(";")).append("\r\n")
        }
        // BOM нужен Excel, чтобы узнать UTF-8.
        return byteArrayOf(0xEF.toByte(), 0xBB.toByte(), 0xBF.toByte()) + sb.toString().toByteArray()
    }

    /** UTF-8, UTF-16 с меткой или Windows-1251 (так сохраняет русский Excel). */
    private fun decode(d: ByteArray): String {
        val b0 = d.getOrNull(0)?.toInt()?.and(0xFF); val b1 = d.getOrNull(1)?.toInt()?.and(0xFF)
        val s = when {
            b0 == 0xFF && b1 == 0xFE || b0 == 0xFE && b1 == 0xFF -> String(d, Charsets.UTF_16)
            else -> try { Charsets.UTF_8.newDecoder().decode(ByteBuffer.wrap(d)).toString() }
            catch (e: CharacterCodingException) { String(d, charset("windows-1251")) }
        }
        return s.removePrefix("\uFEFF").replace("\r\n", "\n").replace('\r', '\n')
    }

    /** Разбор CSV с кавычками: номер строки файла и ячейки. */
    private fun cells(text: String): List<Pair<Int, List<String>>> {
        // Разделитель — самый частый в первой непустой строке (вне кавычек).
        val counts = HashMap<Char, Int>()
        var quoted = false
        var seen = false
        for (c in text) {
            if (c == '"') quoted = !quoted
            if (!quoted) {
                if (c == '\n') { if (seen) break else continue }
                counts[c] = (counts[c] ?: 0) + 1
            }
            if (c != ' ') seen = true
        }
        val sep = listOf(';', '\t', ',').maxBy { counts[it] ?: 0 }

        val out = ArrayList<Pair<Int, List<String>>>()
        var row = ArrayList<String>()
        val cell = StringBuilder()
        var line = 1
        var start = 1
        quoted = false
        fun endCell() { row.add(cell.toString().trim()); cell.clear() }
        fun endRow() { endCell(); if (row.any { it.isNotEmpty() }) out += start to row; row = ArrayList() }
        var i = 0
        while (i < text.length) {
            val c = text[i]
            if (c == '\n') line++
            when {
                quoted -> if (c != '"') cell.append(c)
                    else if (text.getOrNull(i + 1) == '"') { cell.append(c); i++ }
                    else quoted = false
                c == '"' && cell.isBlank() -> { quoted = true; cell.clear() }
                c == sep -> endCell()
                c == '\n' -> { endRow(); start = line }
                else -> cell.append(c)
            }
            i++
        }
        endRow()
        return out
    }

    private enum class Column { KIND, ADDRESS, PORT, COMMENT, GROUP, PARENT }

    private fun name(s: String) = when (s.lowercase()) {
        "тип", "type", "проверка" -> Column.KIND
        "адрес", "address", "host", "ip", "узел" -> Column.ADDRESS
        "порт", "port" -> Column.PORT
        "комментарий", "comment", "описание", "имя", "name" -> Column.COMMENT
        "группа", "group" -> Column.GROUP
        "зависит от", "depends on", "parent" -> Column.PARENT
        else -> null
    }

    private fun kind(s: String) = when (s.lowercase()) {
        "ping", "icmp" -> MonTarget.Kind.PING
        "tcp", "tcp-порт" -> MonTarget.Kind.TCP
        "http", "https", "http(s)" -> MonTarget.Kind.HTTP
        else -> null
    }

    fun parse(data: ByteArray): Parsed {
        val rows = ArrayList<Row>()
        val errors = ArrayList<String>()
        if (data.size > MAX_BYTES) return Parsed(rows, listOf("Файл слишком большой для списка узлов"))
        var table = cells(decode(data)).filter { !it.second[0].startsWith("#") }
        if (table.isEmpty()) return Parsed(rows, errors)
        var header: List<Column?>? = null
        if (table[0].second.any { name(it) == Column.ADDRESS }) {
            header = table[0].second.map { name(it) }
            table = table.drop(1)
        }
        for ((line, cells) in table) {
            if (rows.size >= MAX_ROWS) { errors += "Строка $line и далее: больше $MAX_ROWS узлов не загружается"; break }
            // Без заголовка: «тип, адрес, порт, комментарий, группа» или «адрес, комментарий, группа».
            val columns = header ?: if (kind(cells[0]) != null) Column.entries else listOf(Column.ADDRESS, Column.COMMENT, Column.GROUP)
            val v = HashMap<Column, String>()
            columns.zip(cells).forEach { (c, s) -> if (c != null && s.isNotEmpty() && c !in v) v[c] = s }
            var address = v[Column.ADDRESS]
            if (address == null) { errors += "Строка $line: нет адреса"; continue }
            var portText = v[Column.PORT]
            // «узел:порт» — ровно одно двоеточие и цифры после него (не IPv6).
            val parts = address.split(":")
            val hostPort = parts.size == 2 && parts[0].isNotEmpty() && parts[1].isNotEmpty() && parts[1].all { it in '0'..'9' }
            val t = v[Column.KIND]
            val k = if (t != null) kind(t) else when {
                "://" in address -> MonTarget.Kind.HTTP
                hostPort || portText != null -> MonTarget.Kind.TCP
                else -> MonTarget.Kind.PING
            }
            if (k == null) { errors += "Строка $line: неизвестный тип «${t?.take(30)}»"; continue }
            if (k == MonTarget.Kind.TCP && portText == null && hostPort) { address = parts[0]; portText = parts[1] }
            val port = if (k == MonTarget.Kind.TCP) portText?.toIntOrNull() ?: 0 else 0
            val problem = MonitorState.problem(k, address, port)
            if (problem != null) { errors += "Строка $line: $problem"; continue }
            if (k != MonTarget.Kind.HTTP) address = Validator.host(address) ?: address
            rows += Row(k, address, port, v[Column.COMMENT]?.let { MonTarget.clean(it) }, v[Column.GROUP]?.let { MonTarget.cleanGroup(it) }, v[Column.PARENT])
        }
        return Parsed(rows, errors)
    }

    /** Итог загрузки для пользователя. */
    fun summary(added: Int, updated: Int, same: Int, lost: Int, errors: List<String>): String {
        if (added + updated + same == 0 && errors.isEmpty()) return "В файле нет узлов."
        val s = mutableListOf("Добавлено: $added")
        if (updated > 0) s += "Обновлены комментарий, группа или зависимость: $updated"
        if (same > 0) s += "Уже были в списке: $same"
        if (lost > 0) s += "Не найден узел из столбца «Зависит от»: $lost"
        if (errors.isNotEmpty()) {
            s += "Пропущено: ${errors.size}"
            s += errors.take(5)
            if (errors.size > 5) s += "…и ещё ${errors.size - 5}"
        }
        return s.joinToString("\n")
    }
}
