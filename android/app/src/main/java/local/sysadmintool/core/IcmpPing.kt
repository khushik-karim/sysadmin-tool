package local.sysadmintool.core

import android.system.Os
import android.system.OsConstants
import android.system.StructPollfd
import java.io.Closeable
import java.io.FileDescriptor
import java.net.Inet6Address
import java.net.InetAddress

/**
 * ICMP Echo через «ping-сокет» (SOCK_DGRAM + IPPROTO_ICMP), который Linux/Android
 * разрешает обычным приложениям без root. Время замеряем сами.
 */
class IcmpPinger(private val addr: InetAddress) : Closeable {
    private val v6 = addr is Inet6Address
    private val fd: FileDescriptor = Os.socket(
        if (v6) OsConstants.AF_INET6 else OsConstants.AF_INET,
        OsConstants.SOCK_DGRAM,
        if (v6) OsConstants.IPPROTO_ICMPV6 else OsConstants.IPPROTO_ICMP,
    )
    private val sent = mutableSetOf<Int>()

    /** Возвращает время ответа в мс или null при таймауте. */
    fun ping(seq: Int, timeoutMs: Int, payloadSize: Int = 56): Double? {
        val pkt = ByteArray(8 + payloadSize)
        pkt[0] = (if (v6) 128 else 8).toByte()          // Echo Request
        pkt[6] = (seq shr 8).toByte(); pkt[7] = seq.toByte()
        for (i in 8 until pkt.size) pkt[i] = i.toByte()
        // Контрольную сумму и идентификатор ядро заполняет само.
        sent += seq
        val t0 = System.nanoTime()
        Os.sendto(fd, pkt, 0, pkt.size, 0, addr, 0)
        val deadline = t0 + timeoutMs * 1_000_000L
        val buf = ByteArray(2048)
        while (true) {
            val left = ((deadline - System.nanoTime()) / 1_000_000L).toInt()
            if (left <= 0) return null
            val pfd = StructPollfd().apply { fd = this@IcmpPinger.fd; events = OsConstants.POLLIN.toShort() }
            if (Os.poll(arrayOf(pfd), left) <= 0) continue
            val n = Os.recvfrom(fd, buf, 0, buf.size, 0, null)
            val t1 = System.nanoTime()
            if (n < 8) continue
            val type = buf[0].toInt() and 0xFF
            if (type != (if (v6) 129 else 0)) continue  // нужен Echo Reply
            val rseq = ((buf[6].toInt() and 0xFF) shl 8) or (buf[7].toInt() and 0xFF)
            // Ответ на наш текущий запрос; запоздалые ответы на прошлые запросы пропускаем.
            if (rseq == seq || rseq !in sent) return (t1 - t0) / 1e6
        }
    }

    override fun close() { try { Os.close(fd) } catch (_: Exception) {} }
}
