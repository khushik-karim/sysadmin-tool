package local.sysadmintool.core

import android.content.Context
import java.util.zip.Inflater
import java.util.zip.InflaterInputStream

/**
 * Производитель сетевого устройства по первым трём байтам MAC (реестр IEEE MA-L).
 * База — assets/oui.deflate: raw DEFLATE текста «AABBCC<TAB>Название», общая с macOS
 * (Resources/oui, собирается scripts/make-oui.py).
 */
object Oui {
    @Volatile private var table: Map<Int, String> = emptyMap()

    /** Загружает базу (~40 тыс. записей); вызывать в фоне. */
    fun load(ctx: Context) {
        if (table.isNotEmpty()) return
        table = try {
            ctx.assets.open("oui.deflate").use { raw ->
                val map = HashMap<Int, String>(48_000)
                InflaterInputStream(raw, Inflater(true)).bufferedReader().forEachLine { line ->
                    val tab = line.indexOf('\t')
                    if (tab == 6) line.substring(0, 6).toIntOrNull(16)?.let { map[it] = line.substring(7) }
                }
                map
            }
        } catch (e: Exception) {
            emptyMap()
        }
    }

    private fun bytes(mac: String): IntArray? {
        val parts = mac.split(':', '-')
        if (parts.size != 6) return null
        val b = parts.mapNotNull { it.toIntOrNull(16)?.takeIf { v -> v in 0..255 } }
        return if (b.size == 6) b.toIntArray() else null
    }

    fun vendor(mac: String): String? {
        val b = bytes(mac) ?: return null
        return table[(b[0] shl 16) or (b[1] shl 8) or b[2]]
    }

    /** Локально администрируемый адрес: «частный» случайный MAC телефонов и ноутбуков. */
    fun isLocallyAdministered(mac: String): Boolean = bytes(mac)?.let { it[0] and 0x02 != 0 } ?: false

    /** Текст для интерфейса: производитель, «случайный MAC» или пустая строка. */
    fun describe(mac: String?): String {
        if (mac.isNullOrEmpty()) return ""
        vendor(mac)?.let { return it }
        return if (isLocallyAdministered(mac)) "Случайный (частный) MAC" else ""
    }
}
