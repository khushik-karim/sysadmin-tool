package local.sysadmintool.core

import java.util.Locale
import kotlin.math.abs

/**
 * Выводы диагностики «Не работает интернет»: из собранных фактов — цепочка проверок и одна причина.
 * Та же логика и те же тексты в Sources/…/Core/InetCheck.swift и windows/Core/InetCheck.cs.
 */
object Inet {
    enum class St { OK, WARN, BAD, SKIP, WAIT }
    enum class Site { OK, CERT, FAIL }
    data class Step(val title: String, val st: St, val text: String)
    data class Verdict(val st: St, val title: String, val text: String, val advice: List<String>)
    data class DnsAnswer(val ip: String, val ms: Double?)

    data class Facts(
        // Подключение
        val link: Boolean = false, val wifi: Boolean = false, val cell: Boolean = false, val wifiOff: Boolean = false, val airplane: Boolean = false,
        val name: String = "", val ip: String = "", val v6: Boolean = false, val gateway: String = "", val vpn: Boolean = false,
        val proxy: String = "", val privateDns: String = "", val rssi: Int? = null,
        // Роутер
        val gwDone: Boolean = false, val gwAlive: Boolean = false, val gwMs: Double? = null, val gwLoss: Double = 0.0,
        // Интернет по IP-адресам; netLoss = null — на ping никто не отвечает
        val netDone: Boolean = false, val netOk: List<String> = emptyList(), val netMs: Double? = null, val netLoss: Double? = null,
        // DNS: ответы серверов системы, разбор имени самой системой, публичный сервер напрямую
        val dnsDone: Boolean = false, val dns: List<DnsAnswer> = emptyList(), val resolve: Boolean = false, val pub: Boolean = false,
        // Сайты: clean — пришёл ожидаемый ответ по HTTP, portal — чужой ответ; sys — через настройки системы, direct — мимо прокси
        val webDone: Boolean = false, val clean: Boolean = false, val portal: String = "", val sys: Site = Site.FAIL, val direct: Site = Site.FAIL, val skew: Double? = null,
    ) {
        val noIp get() = (ip.isEmpty() || ip.startsWith("169.254.")) && !v6
        val netUp get() = netOk.isNotEmpty() || netMs != null
        val dnsDead get() = dns.filter { it.ms == null }.map { it.ip }
        val dnsBest get() = dns.mapNotNull { it.ms }.minOrNull()
        val dnsUp get() = resolve && (dns.isEmpty() || dnsDead.size < dns.size || privateDns.isNotEmpty())
        val captive get() = !clean && portal.isNotEmpty()
        val clockOff get() = abs(skew ?: 0.0) > 300
        val done get() = !link || noIp || (gwDone && netDone && dnsDone && webDone)
    }

    private const val DEV = "Телефон"
    private const val DEV_LOW = "телефон"
    private const val DEV_AT = "на телефоне"
    private const val DEV_INS = "телефоном"
    private const val WAIT = "проверяю…"
    private val titles = listOf("Подключение", "Адрес", "Роутер", "Интернет", "DNS", "Страница входа", "Сайты", "Дата и время")

    private fun f(v: Double, d: Int = 0) = String.format(Locale.US, "%.${d}f", v)
    private fun ms(v: Double) = if (v < 10) "${f(v, 1)} мс" else "${f(v)} мс"

    private fun skewText(s: Double): String {
        val a = abs(s).toLong()
        val t = if (a >= 172_800) "${a / 86400} д" else if (a >= 7200) "${a / 3600} ч" else "${a / 60} мин"
        return if (s > 0) "спешат на $t" else "отстают на $t"
    }

    fun steps(f: Facts): List<Step> {
        val r = mutableListOf<Step>()
        fun add(st: St, t: String) { r += Step(titles[r.size], st, t) }
        fun rest(st: St = St.SKIP, t: String = "не проверялось"): List<Step> { while (r.size < titles.size) add(st, t); return r }

        if (!f.link) { add(St.BAD, if (f.airplane) "включён режим полёта" else if (f.wifiOff) "Wi-Fi выключен" else "сеть не подключена"); return rest() }
        val weak = (f.rssi ?: 0) < -75
        add(if (weak) St.WARN else St.OK, f.name + (f.rssi?.let { ", сигнал $it dBm" + if (weak) " — слабый" else "" } ?: "") + if (f.vpn) ", включён VPN" else "")
        if (f.noIp) { add(St.BAD, if (f.ip.isEmpty()) "адреса нет" else "${f.ip} — $DEV_LOW назначил его себе сам"); return rest() }
        add(St.OK, f.ip.ifEmpty { "только IPv6" })

        when {
            f.cell -> add(St.SKIP, "в мобильной сети не нужен")
            f.gateway.isEmpty() -> if (f.netDone) add(if (f.netUp || f.sys == Site.OK) St.SKIP else St.BAD, "шлюз не указан") else add(St.WAIT, WAIT)
            !f.gwDone -> add(St.WAIT, WAIT)
            f.gwMs != null -> add(if (f.gwLoss >= 20 || f.gwMs > 100) St.WARN else St.OK, "${f.gateway} отвечает за ${ms(f.gwMs)}" + if (f.gwLoss > 0) ", потери ${f(f.gwLoss)} %" else "")
            f.gwAlive -> add(St.OK, "${f.gateway} работает, на ping не отвечает")
            !f.netDone -> add(St.WAIT, WAIT)
            else -> add(if (f.netUp) St.SKIP else St.BAD, if (f.netUp) "${f.gateway} не отвечает, но связь через него есть" else "${f.gateway} не отвечает")
        }

        if (!f.netDone) add(St.WAIT, WAIT)
        else if (!f.netUp) add(if (f.sys == Site.OK) St.SKIP else St.BAD, if (f.sys == Site.OK) "напрямую адреса не отвечают, но сайты открываются" else "ни один адрес в интернете не отвечает")
        else {
            val loss = f.netLoss ?: 0.0
            add(if (loss >= 20 || (f.netMs ?: 0.0) > 250) St.WARN else St.OK, "связь есть" + (f.netMs?.let { ", задержка ${ms(it)}" } ?: "") + if (loss > 0) ", потери ${f(loss)} %" else "")
        }

        if (!f.dnsDone) add(St.WAIT, WAIT)
        else {
            val list = f.dns.joinToString(", ") { "${it.ip} — " + (it.ms?.let(::ms) ?: "не отвечает") }
            val st = if (!f.dnsUp) (if (f.sys == Site.OK) St.WARN else St.BAD) else if (f.dnsDead.isNotEmpty() || (f.dnsBest ?: 0.0) > 500) St.WARN else St.OK
            add(st, (if (f.dnsUp) "имена сайтов находятся" else if (f.sys == Site.OK) "серверы не ответили" else "имена сайтов не находятся") + (if (list.isEmpty()) "" else ": $list") + if (f.privateDns.isEmpty()) "" else "; частный DNS ${f.privateDns}")
        }

        if (!f.webDone) return rest(St.WAIT, WAIT)
        add(if (f.captive) (if (f.sys == Site.OK) St.WARN else St.BAD) else if (f.clean) St.OK else St.SKIP, if (f.captive) "вместо сайта открывается ${f.portal}" else if (f.clean) "не требуется" else "проверить не удалось")
        add(if (f.sys == Site.OK) St.OK else St.BAD, if (f.sys == Site.OK) "открываются" else if (f.sys == Site.CERT) "ошибка сертификата" else if (f.direct == Site.OK) "открываются только мимо прокси ${f.proxy}" else "не открываются")
        add(if (f.skew == null) St.SKIP else if (f.clockOff) St.BAD else St.OK, f.skew?.let { if (f.clockOff) "часы ${skewText(it)}" else "верные" } ?: "сверить не с чем")
        return r
    }

    /** Одна причина. Порядок важен: сначала то, без чего остальное не работает. */
    fun verdict(f: Facts): Verdict? {
        fun bad(title: String, text: String, vararg advice: String) = Verdict(St.BAD, title, text, advice.toList())
        if (!f.done) return null
        if (!f.link) {
            if (f.airplane) return bad("Включён режим полёта", "Пока он включён, сети нет.", "Выключите режим полёта.", "Если сеть не появилась сама, включите Wi-Fi или мобильный интернет.")
            if (f.wifiOff) return bad("Wi-Fi выключен", "Мобильный интернет тоже не подключён, поэтому сети нет.", "Включите Wi-Fi и выберите свою сеть.", "Если нужен мобильный интернет, включите передачу данных и проверьте SIM-карту.")
            return bad("Нет подключения к сети", "$DEV не подключён ни к Wi-Fi, ни к другой сети.", "Выберите свою сеть Wi-Fi и проверьте пароль.", "Если сети нет в списке, проверьте, включён ли роутер, и подойдите ближе.", "Если нужен мобильный интернет, включите передачу данных и проверьте SIM-карту.")
        }
        if (f.noIp)
            return bad("Роутер не выдал адрес", "$DEV подключён (${f.name}), но не получил адрес в сети.", "Отключитесь от сети и подключитесь снова.", "Перезагрузите роутер: выключите его из розетки на 30 секунд.", "Если не помогло, проверьте на роутере, включён ли DHCP и не закончились ли свободные адреса.")
        if (f.sys == Site.OK) return working(f)
        if (f.captive)
            return bad("Сеть требует входа", "Вместо обычного сайта открывается страница ${f.portal}. Так бывает в гостиницах и кафе, а дома — когда провайдер отключил доступ, например, за неоплату.", "Откройте в браузере http://neverssl.com — появится страница входа или сообщение провайдера.", "Войдите, примите условия или пополните счёт.", "Если страница не открывается, выключите VPN и попробуйте ещё раз.")
        if (!f.netUp) {
            if (f.vpn) return bad("Интернет не работает через VPN", "Трафик идёт через VPN, и ни один адрес не отвечает." + if (f.gwAlive) " Роутер при этом работает." else "", "Выключите VPN и повторите проверку.", "Если без VPN всё работает, смените сервер VPN или обратитесь в его поддержку.")
            if (f.cell) return bad("Мобильный интернет не работает", "Телефон в сети оператора, но данные не проходят.", "Включите и выключите режим полёта.", "Проверьте баланс и остаток трафика.", "Если вы в роуминге, разрешите передачу данных в роуминге.", "Если не помогло, обратитесь к оператору.")
            if (f.gateway.isEmpty()) return bad("Не указан шлюз", "Адрес есть (${f.ip}), но $DEV_LOW не знает, через какое устройство выходить в интернет.", "Если адрес задан вручную, переключите настройки сети на автоматические (DHCP).", "Если они уже автоматические, перезагрузите роутер.")
            if (!f.gwAlive) return bad("Роутер не отвечает", "$DEV подключён (${f.name}), но роутер ${f.gateway} не отвечает.", "Перезагрузите роутер: выключите его из розетки на 30 секунд и подождите 2–3 минуты.", if (f.wifi) "Отключитесь от Wi-Fi и подключитесь снова, лучше ближе к роутеру." else "Проверьте кабель до роутера или замените его.", "Если адрес $DEV_AT задан вручную, переключите настройки сети на автоматические (DHCP).")
            return bad("Нет интернета от провайдера", "Роутер ${f.gateway} работает, но за ним связи нет: не отвечает ни один адрес в интернете.", "Проверьте кабель провайдера в порту WAN (Internet) роутера и индикатор на нём.", "Перезагрузите роутер и подождите 2–3 минуты.", "Проверьте баланс и нет ли аварии у провайдера.", "Если не помогло, позвоните провайдеру и скажите: «Роутер доступен, внешние адреса не отвечают».")
        }
        if (!f.dnsUp) {
            if (f.privateDns.isNotEmpty() && (f.pub || f.dnsDead.size < f.dns.size))
                return bad("Не работает частный DNS", "Интернет есть, но сервер имён ${f.privateDns}, заданный в настройках, не отвечает. Поэтому сайты не открываются.", "Откройте настройки сети, раздел «Частный DNS» или «Персональный DNS-сервер».", "Выберите «Автоматически» или «Отключить».")
            if (f.pub) {
                val who = if (f.dnsDead.isEmpty()) "Система не может найти имена сайтов" else "Серверы имён (${f.dnsDead.joinToString(", ")}) не отвечают"
                val v = bad("Не работает DNS", "Интернет есть, но адреса сайтов не находятся. $who, а публичный сервер отвечает.", "Впишите в настройках сети DNS-серверы 1.1.1.1 и 8.8.8.8.", "Если DNS раздаёт роутер, перезагрузите его или смените DNS в его настройках.")
                return if (f.vpn) v.copy(advice = v.advice + "Выключите VPN и повторите проверку: он может подменять DNS.") else v
            }
            return bad("DNS заблокирован", "Связь с интернетом есть, но не отвечают ни ваши серверы имён, ни публичные.", "Выключите VPN, антивирус и брандмауэр и повторите проверку.", "Перезагрузите роутер.", "Если не помогло, узнайте у провайдера или администратора сети, не блокируют ли они DNS.")
        }
        if (f.clockOff && (f.sys == Site.CERT || f.direct == Site.CERT))
            return bad("Неверные дата и время", "Часы $DEV_AT ${skewText(f.skew ?: 0.0)}. Из-за этого сертификаты сайтов считаются недействительными, и сайты не открываются.", "Включите автоматическую установку даты и времени в настройках.", "Проверьте часовой пояс.")
        if (f.direct == Site.OK)
            return bad("Мешает прокси", "Напрямую сайты открываются, а через прокси из настроек системы${if (f.proxy.isEmpty()) "" else " (${f.proxy})"} — нет.", "Отключите прокси в настройках сети.", "Если прокси нужен для работы, узнайте у администратора, работает ли он.", "Если вы его не настраивали, проверьте $DEV_LOW антивирусом.")
        if (f.sys == Site.CERT)
            return bad("Подменяются сертификаты сайтов", "Сайты отвечают, но с чужим сертификатом. Обычно это антивирус, фильтр в рабочей сети или вход в публичный Wi-Fi, реже — перехват трафика.", "Не вводите пароли и данные карт в этой сети.", "Выключите проверку HTTPS в антивирусе и VPN и повторите проверку.", "Проверьте другую сеть, например, мобильный интернет. Если там всё работает, дело в этой сети.")
        return bad("Сайты заблокированы", "Интернет и DNS работают, но сайты не открываются: соединения не проходят.", "Выключите VPN, антивирус и брандмауэр и повторите проверку.", "Перезагрузите роутер.", "Проверьте другую сеть. Если там всё работает, обратитесь к провайдеру или администратору этой сети.")
    }

    private fun working(f: Facts): Verdict {
        val w = mutableListOf<String>(); val a = mutableListOf<String>()
        if (f.gwMs != null && (f.gwLoss >= 20 || f.gwMs > 100)) {
            w += "Связь между $DEV_INS и роутером плохая: " + if (f.gwLoss >= 20) "теряется ${f(f.gwLoss)} % пакетов." else "ответ идёт ${ms(f.gwMs)}."
            a += if (f.wifi) "Подойдите ближе к роутеру или перейдите на 5 ГГц. Инструмент «Помехи Wi-Fi» покажет, что мешает." else "Замените кабель до роутера или включите его в другой порт."
        } else if (f.netLoss != null && f.netLoss >= 20) {
            w += "Теряется ${f(f.netLoss)} % пакетов " + if (f.cell) "в сети оператора." else "за роутером, на стороне провайдера."
            a += if (f.cell) "Перейдите туда, где связь лучше, или включите и выключите режим полёта." else "Запустите MTR до 1.1.1.1 и покажите результат провайдеру."
        } else if (f.netMs != null && f.netMs > 250) {
            w += "Большая задержка: ${ms(f.netMs)}."
            a += if (f.vpn) "Выключите VPN или выберите сервер ближе." else "Проверьте, не занят ли канал загрузками. Помогут «Тест скорости» и MTR."
        }
        if ((f.rssi ?: 0) < -75 && (a.isEmpty() || f.gwLoss < 20)) { w += "Слабый сигнал Wi-Fi: ${f.rssi} dBm."; a += "Подойдите ближе к роутеру или переставьте его." }
        val best = f.dnsBest
        // Сайты могут ещё открываться по сохранённым адресам. Через прокси имена ищет он сам, там это не помеха.
        if (!f.dnsUp && f.dnsDead.isNotEmpty() && f.proxy.isEmpty() && f.dnsDead.size == f.dns.size) {
            w += "DNS-серверы ${f.dnsDead.joinToString(", ")} не отвечают, поэтому часть сайтов может не открываться."; a += "Впишите в настройках сети DNS-серверы 1.1.1.1 и 8.8.8.8."
        } else if (f.dnsDead.isNotEmpty() && f.dnsDead.size < f.dns.size) {
            w += "Не отвечает DNS-сервер ${f.dnsDead.joinToString(", ")}, поэтому сайты могут открываться с задержкой."; a += "Уберите его из настроек сети или замените на 1.1.1.1."
        } else if (best != null && best > 500) { w += "DNS отвечает медленно: ${ms(best)}."; a += "Попробуйте DNS-серверы 1.1.1.1 и 8.8.8.8." }
        if (f.clockOff) { w += "Часы $DEV_AT ${skewText(f.skew!!)}: часть сайтов и программ может не работать."; a += "Включите автоматическую установку даты и времени." }
        if (w.isNotEmpty()) return Verdict(St.WARN, "Интернет работает, но есть проблемы", w.joinToString(" "), a)
        a += "Если не открывается один сайт, проверьте его инструментом «HTTP / SSL»: скорее всего, дело в самом сайте."
        a += "Если всё открывается медленно, запустите «Тест скорости»."
        if (f.vpn) a += "Если не работают отдельные сайты или программы, выключите VPN и проверьте снова."
        return Verdict(St.OK, "Интернет работает", "Сайты открываются, неполадок не видно." + if (f.vpn) " Трафик идёт через VPN." else "", a)
    }
}
