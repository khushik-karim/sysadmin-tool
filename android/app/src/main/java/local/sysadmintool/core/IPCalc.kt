package local.sysadmintool.core

import java.net.Inet6Address
import java.net.InetAddress
import kotlin.math.pow

object IPv4 {
    /** Строгий разбор «a.b.c.d» без DNS-запросов. */
    fun parse(s: String): Long? {
        val parts = s.trim().split(".")
        if (parts.size != 4) return null
        var v = 0L
        for (p in parts) {
            if (p.isEmpty() || p.length > 3 || !p.all { it.isDigit() }) return null
            val n = p.toInt()
            if (n > 255) return null
            v = (v shl 8) or n.toLong()
        }
        return v
    }

    fun str(v: Long) = "${v shr 24 and 0xFF}.${v shr 16 and 0xFF}.${v shr 8 and 0xFF}.${v and 0xFF}"

    fun mask(prefix: Int): Long = if (prefix == 0) 0 else (0xFFFFFFFFL shl (32 - prefix)) and 0xFFFFFFFFL

    fun prefixFromMask(m: String): Int? {
        val v = parse(m) ?: return null
        val p = java.lang.Long.bitCount(v)
        return if (mask(p) == v) p else null
    }

    fun binary(v: Long) = (0 until 4).joinToString(".") { i ->
        ((v shr (24 - i * 8)) and 0xFF).toString(2).padStart(8, '0')
    }

    fun kind(v: Long): String {
        fun inNet(net: String, p: Int) = (v and mask(p)) == parse(net)
        return when {
            inNet("10.0.0.0", 8) || inNet("172.16.0.0", 12) || inNet("192.168.0.0", 16) -> "Частный (RFC 1918)"
            inNet("127.0.0.0", 8) -> "Loopback"
            inNet("169.254.0.0", 16) -> "Link-local (APIPA)"
            inNet("100.64.0.0", 10) -> "CGNAT (RFC 6598)"
            inNet("224.0.0.0", 4) -> "Multicast"
            inNet("240.0.0.0", 4) -> "Зарезервирован"
            inNet("0.0.0.0", 8) -> "«Эта сеть»"
            inNet("192.0.2.0", 24) || inNet("198.51.100.0", 24) || inNet("203.0.113.0", 24) -> "Документация (TEST-NET)"
            inNet("198.18.0.0", 15) -> "Бенчмаркинг"
            else -> "Публичный"
        }
    }

    fun klass(v: Long) = when ((v shr 24).toInt()) {
        in 0..127 -> "A"
        in 128..191 -> "B"
        in 192..223 -> "C"
        in 224..239 -> "D (multicast)"
        else -> "E"
    }
}

data class IPv4Result(val address: Long, val prefix: Int) {
    val mask get() = IPv4.mask(prefix)
    val wildcard get() = mask.inv() and 0xFFFFFFFFL
    val network get() = address and mask
    val broadcast get() = network or wildcard
    val total: Long get() = 1L shl (32 - prefix)
    val hosts: Long get() = when (prefix) { 32 -> 1; 31 -> 2; else -> total - 2 }
    val firstHost get() = if (prefix >= 31) network else network + 1
    val lastHost get() = if (prefix >= 31) broadcast else broadcast - 1
    val reverseZone: String
        get() {
            val o = listOf(network shr 24 and 0xFF, network shr 16 and 0xFF, network shr 8 and 0xFF, network and 0xFF)
            return o.take(maxOf(1, prefix / 8)).reversed().joinToString(".") + ".in-addr.arpa"
        }
}

object IPv6 {
    fun parse(s: String): ByteArray? {
        if (!s.contains(':') || !s.all { it.isLetterOrDigit() || it == ':' || it == '.' }) return null
        // InetAddress с литералом IPv6 не выполняет DNS-запрос.
        return try {
            (InetAddress.getByName(s) as? Inet6Address)?.address
        } catch (e: Exception) {
            null
        }
    }

    /** RFC 5952: самая длинная серия нулевых групп (от двух) заменяется на «::». */
    fun compressed(b: ByteArray): String {
        val groups = (0 until 16 step 2).map {
            Integer.toHexString(((b[it].toInt() and 0xFF) shl 8) or (b[it + 1].toInt() and 0xFF))
        }
        var bestStart = -1; var bestLen = 0; var i = 0
        while (i < groups.size) {
            if (groups[i] == "0") {
                var j = i
                while (j < groups.size && groups[j] == "0") j++
                if (j - i > bestLen && j - i > 1) { bestStart = i; bestLen = j - i }
                i = j
            } else i++
        }
        if (bestStart < 0) return groups.joinToString(":")
        val left = groups.subList(0, bestStart).joinToString(":")
        val right = groups.subList(bestStart + bestLen, groups.size).joinToString(":")
        return "$left::$right"
    }

    fun expanded(b: ByteArray) = (0 until 16 step 2).joinToString(":") {
        String.format("%02x%02x", b[it].toInt() and 0xFF, b[it + 1].toInt() and 0xFF)
    }

    fun apply(b: ByteArray, prefix: Int, fillOnes: Boolean) = ByteArray(16) { i ->
        val bits = (prefix - i * 8).coerceIn(0, 8)
        val m = if (bits == 0) 0 else (0xFF shl (8 - bits)) and 0xFF
        val v = b[i].toInt() and 0xFF
        (if (fillOnes) (v and m) or (m.inv() and 0xFF) else v and m).toByte()
    }

    fun kind(b: ByteArray): String {
        val u = b.map { it.toInt() and 0xFF }
        return when {
            u.all { it == 0 } -> "Неуказанный (::)"
            u.take(15).all { it == 0 } && u[15] == 1 -> "Loopback (::1)"
            u[0] == 0xFE && (u[1] and 0xC0) == 0x80 -> "Link-local (fe80::/10)"
            (u[0] and 0xFE) == 0xFC -> "Unique local (fc00::/7)"
            u[0] == 0xFF -> "Multicast (ff00::/8)"
            u[0] == 0x20 && u[1] == 0x01 && u[2] == 0x0D && u[3] == 0xB8 -> "Документация (2001:db8::/32)"
            (u[0] and 0xE0) == 0x20 -> "Global unicast (2000::/3)"
            else -> "Другой"
        }
    }

    fun count(prefix: Int): String {
        val bits = 128 - prefix
        return if (bits < 63) "${1L shl bits}" else "2^$bits ≈ ${String.format("%.3e", 2.0.pow(bits))}"
    }
}
