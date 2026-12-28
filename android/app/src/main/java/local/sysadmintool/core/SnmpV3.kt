package local.sysadmintool.core

import org.json.JSONObject
import java.security.MessageDigest
import java.security.SecureRandom
import javax.crypto.Cipher
import javax.crypto.Mac
import javax.crypto.spec.IvParameterSpec
import javax.crypto.spec.SecretKeySpec

// SNMPv3: пользователь, проверка подлинности и шифрование (USM, RFC 3414, 3826, 7860).

/** size — длина подписи в сообщении, hash — длина хеша. */
enum class SnmpAuth(val id: String, val title: String, val size: Int, val hash: Int, val digest: String, val mac: String) {
    SHA1("sha1", "SHA-1", 12, 20, "SHA-1", "HmacSHA1"), SHA256("sha256", "SHA-256", 24, 32, "SHA-256", "HmacSHA256"), SHA384("sha384", "SHA-384", 32, 48, "SHA-384", "HmacSHA384"),
    SHA512("sha512", "SHA-512", 48, 64, "SHA-512", "HmacSHA512"), MD5("md5", "MD5", 12, 16, "MD5", "HmacMD5"), NONE("none", "без проверки", 0, 0, "", "")
}

enum class SnmpPriv(val id: String, val title: String) { AES128("aes128", "AES-128"), AES256("aes256", "AES-256"), DES("des", "DES"), NONE("none", "без шифрования") }

data class SnmpV3(val user: String = "", val auth: SnmpAuth = SnmpAuth.SHA1, val authPass: String = "", val priv: SnmpPriv = SnmpPriv.AES128, val privPass: String = "") {
    /** Без проверки подлинности шифрования не бывает. */
    val cipher get() = if (auth == SnmpAuth.NONE) SnmpPriv.NONE else priv

    /** Текст ошибки или null. */
    val problem: String? get() = when {
        user.isEmpty() -> "Введите имя пользователя SNMPv3"
        user.toByteArray().size > 32 -> "Имя пользователя SNMPv3 — не длиннее 32 байт"
        auth != SnmpAuth.NONE && authPass.toByteArray().size < 8 -> "Пароль проверки SNMPv3 — не короче 8 символов"
        cipher != SnmpPriv.NONE && privPass.toByteArray().size < 8 -> "Пароль шифрования SNMPv3 — не короче 8 символов"
        else -> null
    }

    fun json(): JSONObject = JSONObject().put("user", user).put("auth", auth.id).put("authPass", authPass).put("priv", priv.id).put("privPass", privPass)

    companion object {
        fun auth(id: String?) = SnmpAuth.entries.firstOrNull { it.id == id } ?: SnmpAuth.SHA1
        fun priv(id: String?) = SnmpPriv.entries.firstOrNull { it.id == id } ?: SnmpPriv.AES128
        fun of(o: JSONObject) = SnmpV3(o.optString("user"), auth(o.optString("auth")), o.optString("authPass"), priv(o.optString("priv")), o.optString("privPass"))
    }
}

/** Защита сообщений одного узла: помнит его номер, часы и ключи. */
class SnmpUsm(private val access: SnmpV3) {
    /** again — узел сообщил номер или часы, запрос надо повторить. Пусто — чужое, повреждённое или неподписанное. */
    class Opened(val pdu: Ber.Reader? = null, val again: Boolean = false)

    private val auth = access.auth
    private val cipher = access.cipher
    private var engine = ByteArray(0)
    private var boots = 0L
    private var time = 0L
    private var at = 0L
    private var authKey = ByteArray(0)
    private var privKey = ByteArray(0)
    private var salt = SecureRandom().nextLong()
    // Ключ AES-256 из короткого хеша производители удлиняют двумя способами: пробуем оба, пока устройство не ответит.
    private var cisco = true
    private var settled = false
    private var rejected = false

    val ambiguous get() = !settled && engine.isNotEmpty() && cipher == SnmpPriv.AES256 && auth.hash < 32
    fun flip() { cisco = !cisco; derive() }

    private fun derive() {
        if (auth == SnmpAuth.NONE) return
        authKey = key(access.authPass.toByteArray(), engine, auth)
        if (cipher == SnmpPriv.NONE) return
        privKey = key(access.privPass.toByteArray(), engine, auth)
        if (cipher == SnmpPriv.AES256 && privKey.size < 32) privKey += if (cisco) key(privKey, engine, auth) else MessageDigest.getInstance(auth.digest).digest(privKey)
    }

    private fun sign(d: ByteArray): ByteArray = Mac.getInstance(auth.mac).run { init(SecretKeySpec(authKey, auth.mac)); doFinal(d).copyOf(auth.size) }
    private fun clock() = System.nanoTime() / 1_000_000_000

    /** Готовое сообщение. Пока номер узла неизвестен — запрос знакомства без имени и данных. */
    fun seal(pdu: ByteArray, id: Int): ByteArray {
        val known = engine.isNotEmpty(); val size = if (known) auth.size else 0; val c = if (known) cipher else SnmpPriv.NONE
        val now = if (known) time + clock() - at else 0L
        val none = ByteArray(0)
        val body = if (known) pdu else Ber.tlv(0xA0, Ber.int(id) + Ber.int(0) + Ber.int(0) + Ber.tlv(0x30, none))
        var data = Ber.tlv(0x30, Ber.tlv(4, engine) + Ber.tlv(4, none) + body); var salted = none
        if (c != SnmpPriv.NONE) {
            salt++
            salted = if (c == SnmpPriv.DES) be(boots, 4) + be(salt, 4) else be(salt, 8)
            if (c == SnmpPriv.DES) data += ByteArray((8 - data.size % 8) % 8)
            data = Ber.tlv(4, crypt(data, salted, boots, now, true))
        }
        val flags = 4 or (if (size == 0) 0 else 1) or (if (c == SnmpPriv.NONE) 0 else 2)
        val head = Ber.tlv(0x30, Ber.int(id) + Ber.int(65507) + Ber.tlv(4, byteArrayOf(flags.toByte())) + Ber.int(3))
        val tail = Ber.tlv(4, salted)
        val usm = Ber.tlv(0x30, Ber.tlv(4, engine) + Ber.int((if (known) boots else 0L).toInt()) + Ber.int(now.toInt()) + Ber.tlv(4, if (known) access.user.toByteArray() else none) + Ber.tlv(4, ByteArray(size)) + tail)
        val msg = Ber.tlv(0x30, Ber.int(3) + head + Ber.tlv(4, usm) + data)
        // Подпись стоит перед солью и данными и считается по сообщению с нулями на её месте.
        if (size > 0) sign(msg).copyInto(msg, msg.size - data.size - tail.size - size)
        return msg
    }

    fun open(d: ByteArray, id: Int): Opened {
        val m = Ber.Reader(d).expect(0x30)
        if (m.expect(2).signed != 3L) return Opened()
        val head = m.expect(0x30)
        if (head.expect(2).signed != id.toLong()) return Opened()
        head.expect(2)
        val flags = head.expect(4).unsigned.toInt()
        val u = m.expect(4).expect(0x30)
        val from = u.expect(4).bytes; val b = u.expect(2).signed; val t = u.expect(2).signed
        u.expect(4)
        val given = u.expect(4); val salted = u.expect(4).bytes
        var verified = false
        if (flags and 1 != 0 && auth != SnmpAuth.NONE && engine.isNotEmpty() && from.contentEquals(engine)) {
            val s = given.bytes
            if (s.size != auth.size) return Opened()
            val z = d.copyOf(); z.fill(0, given.position, given.position + s.size)
            if (!MessageDigest.isEqual(sign(z), s)) return Opened()
            verified = true
        }
        val scoped = if (flags and 2 != 0) {
            if (!verified || cipher == SnmpPriv.NONE) return Opened()
            Ber.Reader(crypt(m.expect(4).bytes, salted, b, t, false)).expect(0x30)
        } else m.expect(0x30)
        scoped.expect(4); scoped.expect(4)
        val (tag, pdu) = scoped.next()
        if (tag == 0xA8) return Opened(again = report(pdu, from, b, t))
        // Защита ответа не слабее запрошенной.
        if (tag != 0xA2 || auth != SnmpAuth.NONE && !verified || cipher != SnmpPriv.NONE && flags and 2 == 0) return Opened()
        settled = true
        return Opened(pdu)
    }

    /** Служебный ответ: узел сообщает свой номер и часы или объясняет отказ. */
    private fun report(p: Ber.Reader, from: ByteArray, b: Long, t: Long): Boolean {
        p.expect(2); p.expect(2); p.expect(2)
        val oid = p.expect(0x30).expect(0x30).expect(6).oid()
        if (oid.size <= USM.size || oid.subList(0, USM.size) != USM) throw SnmpException("Устройство отклонило запрос SNMPv3")
        when (oid[USM.size]) {
            2L, 4L -> {
                if (from.isEmpty() || b < 0 || t < 0) return false
                boots = b; time = t; at = clock()
                if (!from.contentEquals(engine)) { engine = from; derive() }
                return true
            }
            1L -> throw SnmpException("Устройство не принимает такую защиту. Проверьте, какие проверка и шифрование заданы для этого пользователя")
            3L -> throw SnmpException("На устройстве нет пользователя SNMPv3 «${access.user}»")
            5L -> throw SnmpException("Не подошёл пароль проверки SNMPv3 или выбран другой алгоритм")
            6L -> {
                if (ambiguous && !rejected) { rejected = true; flip(); return true }
                throw SnmpException("Не подошёл пароль шифрования SNMPv3 или выбран другой алгоритм")
            }
            else -> throw SnmpException("Устройство отклонило запрос SNMPv3")
        }
    }

    /** Молчание на первый же защищённый запрос почти всегда означает неверный пароль шифрования. */
    fun silence() = SnmpException(when {
        engine.isEmpty() -> "Устройство не ответило по SNMPv3. Проверьте, что версия 3 на нём включена, а опрос с этого адреса разрешён."
        !settled && cipher != SnmpPriv.NONE -> "Устройство отвечает, но не принимает зашифрованный запрос: скорее всего, не подошёл пароль шифрования или выбран другой алгоритм"
        else -> "Устройство перестало отвечать по SNMPv3"
    })

    private fun crypt(d: ByteArray, salted: ByteArray, b: Long, t: Long, encrypt: Boolean): ByteArray {
        val des = cipher == SnmpPriv.DES; val n = if (cipher == SnmpPriv.AES256) 32 else 16
        if (salted.size != 8 || privKey.size < n || des && d.size % 8 != 0) throw SnmpException.bad()
        val iv = if (des) ByteArray(8) { (privKey[8 + it].toInt() xor salted[it].toInt()).toByte() } else be(b, 4) + be(t, 4) + salted
        return Cipher.getInstance(if (des) "DES/CBC/NoPadding" else "AES/CFB/NoPadding").run {
            init(if (encrypt) Cipher.ENCRYPT_MODE else Cipher.DECRYPT_MODE, SecretKeySpec(privKey.copyOf(if (des) 8 else n), if (des) "DES" else "AES"), IvParameterSpec(iv)); doFinal(d)
        }
    }

    companion object {
        private val USM = SnmpClient.parse("1.3.6.1.6.3.15.1.1")
        private fun be(v: Long, n: Int) = ByteArray(n) { (v ushr (8 * (n - 1 - it))).toByte() }

        fun key(pass: ByteArray, engine: ByteArray, a: SnmpAuth): ByteArray {
            if (pass.isEmpty()) return pass
            val h = MessageDigest.getInstance(a.digest)
            val ku = h.digest(ByteArray(1_048_576) { pass[it % pass.size] })
            return h.digest(ku + engine + ku)
        }
    }
}
