package local.sysadmintool.core

import java.io.ByteArrayOutputStream
import java.io.DataInputStream
import java.io.DataOutputStream
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Socket
import java.util.Base64
import kotlin.random.Random

/** Минимальный DNS-клиент (RFC 1035): UDP с переходом на TCP при усечении ответа. */
object DnsClient {
    data class Record(val name: String, val ttl: Long, val type: String, val data: String)
    data class Response(val status: String, val records: List<Record>, val timeMs: Long, val server: String)

    val types = listOf("A", "AAAA", "CNAME", "MX", "NS", "TXT", "SOA", "PTR", "SRV", "CAA", "DS", "DNSKEY", "ANY")

    private val typeCodes = mapOf(
        "A" to 1, "NS" to 2, "CNAME" to 5, "SOA" to 6, "PTR" to 12, "MX" to 15, "TXT" to 16,
        "AAAA" to 28, "SRV" to 33, "DS" to 43, "DNSKEY" to 48, "CAA" to 257, "ANY" to 255,
    )
    private val typeNames = typeCodes.entries.associate { (k, v) -> v to k }
    private val rcodes = mapOf(0 to "NOERROR", 1 to "FORMERR", 2 to "SERVFAIL", 3 to "NXDOMAIN", 4 to "NOTIMP", 5 to "REFUSED")

    /** IP-адрес → имя в зоне in-addr.arpa / ip6.arpa для PTR-запроса. */
    fun reverseName(ip: String): String? {
        IPv4.parse(ip)?.let { v ->
            return listOf(v and 0xFF, v shr 8 and 0xFF, v shr 16 and 0xFF, v shr 24 and 0xFF).joinToString(".") + ".in-addr.arpa"
        }
        IPv6.parse(ip)?.let { b ->
            val hex = b.joinToString("") { String.format("%02x", it.toInt() and 0xFF) }
            return hex.reversed().toCharArray().joinToString(".") + ".ip6.arpa"
        }
        return null
    }

    fun query(name: String, type: String, server: String, timeoutMs: Int = 3000): Response {
        val qname = if (type == "PTR") reverseName(name) ?: name else name
        val qtype = typeCodes[type] ?: 1
        val id = Random.nextInt(0, 0xFFFF)
        val packet = buildQuery(id, qname, qtype)
        val addr = InetAddress.getByName(server)
        val start = System.nanoTime()

        var resp = DatagramSocket().use { sock ->
            sock.soTimeout = timeoutMs
            sock.send(DatagramPacket(packet, packet.size, addr, 53))
            val buf = ByteArray(4096)
            val dp = DatagramPacket(buf, buf.size)
            while (true) {
                sock.receive(dp)
                val r = buf.copyOf(dp.length)
                if (r.size >= 2 && ((r[0].toInt() and 0xFF) shl 8 or (r[1].toInt() and 0xFF)) == id) return@use r
            }
            @Suppress("UNREACHABLE_CODE") ByteArray(0)
        }
        val truncated = resp.size > 3 && (resp[2].toInt() and 0x02) != 0
        if (truncated) resp = queryTcp(packet, addr, timeoutMs)
        val ms = (System.nanoTime() - start) / 1_000_000
        return parse(resp, ms, server)
    }

    private fun queryTcp(packet: ByteArray, addr: InetAddress, timeoutMs: Int): ByteArray =
        Socket().use { s ->
            s.connect(InetSocketAddress(addr, 53), timeoutMs)
            s.soTimeout = timeoutMs
            val out = DataOutputStream(s.getOutputStream())
            out.writeShort(packet.size); out.write(packet); out.flush()
            val inp = DataInputStream(s.getInputStream())
            val len = inp.readUnsignedShort()
            ByteArray(len).also { inp.readFully(it) }
        }

    /** Ответ целиком: флаги (AA, RA, AD), ответ и раздел полномочий. */
    data class Full(val status: String, val flags: Int, val answers: List<Record>, val authority: List<Record>, val ms: Long) {
        val aa get() = flags and 0x0400 != 0
        val ra get() = flags and 0x0080 != 0
        val ad get() = flags and 0x0020 != 0
    }

    /** Запрос с выбором рекурсии и бита DNSSEC OK; null — сервер не ответил. */
    fun ask(name: String, type: String, server: String, recursive: Boolean = true, dnssec: Boolean = false, timeoutMs: Int = 2000): Full? = try {
        val id = Random.nextInt(0, 0xFFFF)
        val packet = buildQuery(id, name, typeCodes[type] ?: 1, recursive, dnssec)
        val addr = InetAddress.getByName(server)
        val start = System.nanoTime()
        var resp = DatagramSocket().use { sock ->
            sock.soTimeout = timeoutMs
            sock.send(DatagramPacket(packet, packet.size, addr, 53))
            val buf = ByteArray(4096)
            val dp = DatagramPacket(buf, buf.size)
            while (true) {
                sock.receive(dp)
                val r = buf.copyOf(dp.length)
                if (r.size >= 2 && ((r[0].toInt() and 0xFF) shl 8 or (r[1].toInt() and 0xFF)) == id) return@use r
            }
            @Suppress("UNREACHABLE_CODE") ByteArray(0)
        }
        val ms = (System.nanoTime() - start) / 1_000_000
        if (resp.size > 3 && (resp[2].toInt() and 0x02) != 0) resp = queryTcp(packet, addr, timeoutMs)
        parseFull(resp, ms)
    } catch (e: Exception) { null }

    /** Попытка передачи зоны (AXFR по TCP): число полученных записей, 0 — передача закрыта. */
    fun axfr(zone: String, server: String, timeoutMs: Int = 3000): Int = try {
        val packet = buildQuery(Random.nextInt(0, 0xFFFF), zone, 252, recursive = false, edns = false)
        Socket().use { s ->
            s.connect(InetSocketAddress(InetAddress.getByName(server), 53), timeoutMs)
            s.soTimeout = timeoutMs
            val out = DataOutputStream(s.getOutputStream())
            out.writeShort(packet.size); out.write(packet); out.flush()
            val inp = DataInputStream(s.getInputStream())
            var count = 0; var soas = 0
            val deadline = System.currentTimeMillis() + 10_000
            // Зона идёт несколькими сообщениями и заканчивается повтором SOA.
            while (soas < 2 && count < 100_000 && System.currentTimeMillis() < deadline) {
                val buf = ByteArray(inp.readUnsignedShort()).also { inp.readFully(it) }
                val m = parseFull(buf, 0)
                if (m.status != "NOERROR" || m.answers.isEmpty()) break
                count += m.answers.size
                soas += m.answers.count { it.type == "SOA" }
            }
            if (soas >= 1) count else 0
        }
    } catch (e: Exception) { 0 }

    private fun parseFull(b: ByteArray, ms: Long): Full {
        val r = Reader(b)
        r.u16()
        val flags = r.u16()
        val qd = r.u16(); val an = r.u16(); val ns = r.u16(); r.u16()
        repeat(qd) { r.name(); r.u16(); r.u16() }
        val answers = mutableListOf<Record>(); val authority = mutableListOf<Record>()
        for (i in 0 until an + ns) {
            if (r.pos >= b.size) break
            val name = r.name()
            val type = r.u16(); r.u16()
            val ttl = r.u32()
            val len = r.u16()
            val end = r.pos + len
            val data = try { rdata(r, type, len) } catch (e: Exception) { "<ошибка разбора>" }
            r.pos = end
            val rec = Record(name, ttl, typeNames[type] ?: "TYPE$type", data)
            if (i < an) answers += rec else authority += rec
        }
        return Full(rcodes[flags and 0xF] ?: "RCODE ${flags and 0xF}", flags, answers, authority, ms)
    }

    private fun buildQuery(id: Int, name: String, qtype: Int, recursive: Boolean = true, dnssec: Boolean = false, edns: Boolean = true): ByteArray {
        val bos = ByteArrayOutputStream()
        val out = DataOutputStream(bos)
        out.writeShort(id)
        out.writeShort(if (recursive) 0x0100 else 0)          // RD — рекурсивный запрос
        out.writeShort(1); out.writeShort(0); out.writeShort(0); out.writeShort(if (edns) 1 else 0)
        for (label in name.trimEnd('.').split('.')) {
            if (label.isEmpty()) continue
            val bytes = java.net.IDN.toASCII(label).toByteArray()
            out.writeByte(bytes.size); out.write(bytes)
        }
        out.writeByte(0)
        out.writeShort(qtype); out.writeShort(1)
        // EDNS0 OPT: разрешаем UDP-ответы до 4096 байт
        if (edns) { out.writeByte(0); out.writeShort(41); out.writeShort(4096); out.writeShort(0); out.writeShort(if (dnssec) 0x8000 else 0); out.writeShort(0) }
        return bos.toByteArray()
    }

    private class Reader(val b: ByteArray) {
        var pos = 0
        fun u8() = b[pos++].toInt() and 0xFF
        fun u16() = (u8() shl 8) or u8()
        fun u32() = (u16().toLong() shl 16) or u16().toLong()

        fun name(): String {
            val labels = mutableListOf<String>()
            var p = pos
            var jumped = false
            var guard = 0
            while (guard++ < 128) {
                val len = b[p].toInt() and 0xFF
                when {
                    len == 0 -> { p++; break }
                    len and 0xC0 == 0xC0 -> {
                        val ptr = ((len and 0x3F) shl 8) or (b[p + 1].toInt() and 0xFF)
                        if (!jumped) pos = p + 2
                        jumped = true
                        p = ptr
                    }
                    else -> {
                        labels += String(b, p + 1, len, Charsets.UTF_8)
                        p += len + 1
                    }
                }
            }
            if (!jumped) pos = p
            return labels.joinToString(".") + "."
        }
    }

    private fun parse(b: ByteArray, ms: Long, server: String): Response {
        val r = Reader(b)
        r.u16()
        val flags = r.u16()
        val qd = r.u16(); val an = r.u16(); r.u16(); r.u16()
        repeat(qd) { r.name(); r.u16(); r.u16() }
        val status = rcodes[flags and 0xF] ?: "RCODE ${flags and 0xF}"
        val records = mutableListOf<Record>()
        repeat(an) {
            val name = r.name()
            val type = r.u16(); r.u16()
            val ttl = r.u32()
            val len = r.u16()
            val end = r.pos + len
            val data = try { rdata(r, type, len) } catch (e: Exception) { "<ошибка разбора>" }
            r.pos = end
            records += Record(name, ttl, typeNames[type] ?: "TYPE$type", data)
        }
        return Response(status, records, ms, server)
    }

    private fun rdata(r: Reader, type: Int, len: Int): String {
        val start = r.pos
        return when (type) {
            1 -> (0 until 4).joinToString(".") { r.u8().toString() }
            28 -> IPv6.compressed(r.b.copyOfRange(start, start + 16))
            2, 5, 12 -> r.name()
            15 -> { val pref = r.u16(); "$pref ${r.name()}" }
            16 -> {
                val parts = mutableListOf<String>()
                while (r.pos < start + len) {
                    val l = r.u8()
                    parts += "\"" + String(r.b, r.pos, l, Charsets.UTF_8) + "\""
                    r.pos += l
                }
                parts.joinToString(" ")
            }
            6 -> "${r.name()} ${r.name()} ${r.u32()} ${r.u32()} ${r.u32()} ${r.u32()} ${r.u32()}"
            33 -> "${r.u16()} ${r.u16()} ${r.u16()} ${r.name()}"
            257 -> {
                val f = r.u8(); val tl = r.u8()
                val tag = String(r.b, r.pos, tl, Charsets.US_ASCII); r.pos += tl
                val value = String(r.b, r.pos, start + len - r.pos, Charsets.UTF_8)
                "$f $tag \"$value\""
            }
            43 -> {
                val keyTag = r.u16(); val alg = r.u8(); val dt = r.u8()
                val digest = r.b.copyOfRange(r.pos, start + len).joinToString("") { String.format("%02X", it) }
                "$keyTag $alg $dt $digest"
            }
            48 -> {
                val f = r.u16(); val proto = r.u8(); val alg = r.u8()
                val key = Base64.getEncoder().encodeToString(r.b.copyOfRange(r.pos, start + len))
                "$f $proto $alg ${key.take(44)}…"
            }
            else -> r.b.copyOfRange(start, start + len).joinToString("") { String.format("%02x", it) }
        }
    }
}

/** Whois по TCP/43 с переходом по ссылкам refer / Registrar WHOIS Server (как утилита whois). */
object WhoisClient {
    fun query(q: String): String {
        val sb = StringBuilder()
        var server = "whois.iana.org"
        val visited = mutableSetOf<String>()
        repeat(3) {
            if (!visited.add(server)) return sb.toString()
            sb.append("% Сервер: $server\n")
            val text = ask(server, q)
            sb.append(text).append("\n")
            val next = Regex("(?im)^\\s*(refer|whois|Registrar WHOIS Server):\\s*(\\S+)").findAll(text)
                .map { it.groupValues[2].removePrefix("whois://").trimEnd('/') }
                .firstOrNull { it.contains('.') && it !in visited }
                ?: return sb.toString()
            server = next
        }
        return sb.toString()
    }

    private fun ask(server: String, q: String): String = try {
        Socket().use { s ->
            s.connect(InetSocketAddress(server, 43), 8000)
            s.soTimeout = 10000
            s.getOutputStream().write("$q\r\n".toByteArray())
            s.getInputStream().readBytes().toString(Charsets.UTF_8)
        }
    } catch (e: Exception) {
        "Ошибка запроса к $server: ${e.message}\n"
    }
}
