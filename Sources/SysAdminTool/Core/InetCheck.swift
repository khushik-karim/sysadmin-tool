import Foundation

/// Выводы диагностики «Не работает интернет»: из собранных фактов — цепочка проверок и одна причина.
/// Та же логика и те же тексты в windows/Core/InetCheck.cs и android/…/core/InetCheck.kt.
enum Inet {
    enum St: String { case ok, warn, bad, skip, wait }
    enum Site: String { case ok, cert, fail }

    struct Step: Identifiable { let title: String, st: St, text: String; var id: String { title } }
    struct Verdict { let st: St, title: String, text: String; var advice: [String] = [] }

    struct Facts {
        // Подключение
        var link = false, wifi = false, cell = false, wifiOff = false, airplane = false
        var name = "", ip = "", v6 = false, gateway = "", vpn = false, proxy = "", privateDns = ""
        var rssi: Int?
        // Роутер
        var gwDone = false, gwAlive = false, gwMs: Double?, gwLoss = 0.0
        // Интернет по IP-адресам; netLoss = nil — на ping никто не отвечает
        var netDone = false, netOk: [String] = [], netMs: Double?, netLoss: Double?
        // DNS: ответы серверов системы, разбор имени самой системой, публичный сервер напрямую
        var dnsDone = false, dns: [(ip: String, ms: Double?)] = [], resolve = false, pub = false
        // Сайты: clean — пришёл ожидаемый ответ по HTTP, portal — чужой ответ; sys — через настройки системы, direct — мимо прокси
        var webDone = false, clean = false, portal = "", sys = Site.fail, direct = Site.fail, skew: Double?

        var noIp: Bool { (ip.isEmpty || ip.hasPrefix("169.254.")) && !v6 }
        var netUp: Bool { !netOk.isEmpty || netMs != nil }
        var dnsDead: [String] { dns.filter { $0.ms == nil }.map(\.ip) }
        var dnsUp: Bool { resolve && (dns.isEmpty || dnsDead.count < dns.count || !privateDns.isEmpty) }
        var captive: Bool { !clean && !portal.isEmpty }
        var clockOff: Bool { abs(skew ?? 0) > 300 }
        var done: Bool { !link || noIp || (gwDone && netDone && dnsDone && webDone) }
    }

    static let dev = "Компьютер", devAt = "на компьютере", devIns = "компьютером"
    static let titles = ["Подключение", "Адрес", "Роутер", "Интернет", "DNS", "Страница входа", "Сайты", "Дата и время"]

    static func ms(_ v: Double) -> String { v < 10 ? "\(v.fmt(1)) мс" : "\(v.fmt(0)) мс" }

    static func skewText(_ s: Double) -> String {
        let a = Int(abs(s)), t = a >= 172_800 ? "\(a / 86400) д" : a >= 7200 ? "\(a / 3600) ч" : "\(a / 60) мин"
        return s > 0 ? "спешат на \(t)" : "отстают на \(t)"
    }

    static func steps(_ f: Facts) -> [Step] {
        var r: [Step] = []
        func add(_ st: St, _ t: String) { r.append(Step(title: titles[r.count], st: st, text: t)) }
        func rest() -> [Step] { while r.count < titles.count { add(.skip, "не проверялось") }; return r }

        guard f.link else { add(.bad, f.airplane ? "включён режим полёта" : f.wifiOff ? "Wi-Fi выключен" : "сеть не подключена"); return rest() }
        let weak = (f.rssi ?? 0) < -75
        add(weak ? .warn : .ok, f.name + (f.rssi.map { ", сигнал \($0) dBm" + (weak ? " — слабый" : "") } ?? "") + (f.vpn ? ", включён VPN" : ""))
        if f.noIp { add(.bad, f.ip.isEmpty ? "адреса нет" : "\(f.ip) — \(dev.lowercased()) назначил его себе сам"); return rest() }
        add(.ok, f.ip.isEmpty ? "только IPv6" : f.ip)

        if f.cell { add(.skip, "в мобильной сети не нужен") }
        else if f.gateway.isEmpty { if f.netDone { add(f.netUp || f.sys == .ok ? .skip : .bad, "шлюз не указан") } else { add(.wait, "проверяю…") } }
        else if !f.gwDone { add(.wait, "проверяю…") }
        else if let m = f.gwMs { add(f.gwLoss >= 20 || m > 100 ? .warn : .ok, "\(f.gateway) отвечает за \(ms(m))" + (f.gwLoss > 0 ? ", потери \(f.gwLoss.fmt(0)) %" : "")) }
        else if f.gwAlive { add(.ok, "\(f.gateway) работает, на ping не отвечает") }
        else if !f.netDone { add(.wait, "проверяю…") }
        else { add(f.netUp ? .skip : .bad, f.netUp ? "\(f.gateway) не отвечает, но связь через него есть" : "\(f.gateway) не отвечает") }

        if !f.netDone { add(.wait, "проверяю…") }
        else if !f.netUp { add(f.sys == .ok ? .skip : .bad, f.sys == .ok ? "напрямую адреса не отвечают, но сайты открываются" : "ни один адрес в интернете не отвечает") }
        else {
            let loss = f.netLoss ?? 0, slow = (f.netMs ?? 0) > 250
            add(loss >= 20 || slow ? .warn : .ok, "связь есть" + (f.netMs.map { ", задержка \(ms($0))" } ?? "") + (loss > 0 ? ", потери \(loss.fmt(0)) %" : ""))
        }

        if !f.dnsDone { add(.wait, "проверяю…") }
        else {
            let best = f.dns.compactMap(\.ms).min(), list = f.dns.map { "\($0.ip) — " + ($0.ms.map(ms) ?? "не отвечает") }.joined(separator: ", ")
            let st: St = !f.dnsUp ? (f.sys == .ok ? .warn : .bad) : !f.dnsDead.isEmpty || (best ?? 0) > 500 ? .warn : .ok
            add(st, (f.dnsUp ? "имена сайтов находятся" : f.sys == .ok ? "серверы не ответили" : "имена сайтов не находятся") + (list.isEmpty ? "" : ": \(list)") + (f.privateDns.isEmpty ? "" : "; частный DNS \(f.privateDns)"))
        }

        if !f.webDone { while r.count < titles.count { add(.wait, "проверяю…") }; return r }
        add(f.captive ? (f.sys == .ok ? .warn : .bad) : f.clean ? .ok : .skip, f.captive ? "вместо сайта открывается \(f.portal)" : f.clean ? "не требуется" : "проверить не удалось")
        add(f.sys == .ok ? .ok : .bad, f.sys == .ok ? "открываются" : f.sys == .cert ? "ошибка сертификата" : f.direct == .ok ? "открываются только мимо прокси \(f.proxy)" : "не открываются")
        add(f.skew == nil ? .skip : f.clockOff ? .bad : .ok, f.skew.map { f.clockOff ? "часы \(skewText($0))" : "верные" } ?? "сверить не с чем")
        return r
    }

    /// Одна причина. Порядок важен: сначала то, без чего остальное не работает.
    static func verdict(_ f: Facts) -> Verdict? {
        guard f.done else { return nil }
        if !f.link {
            if f.airplane { return Verdict(st: .bad, title: "Включён режим полёта", text: "Пока он включён, сети нет.", advice: ["Выключите режим полёта.", "Если сеть не появилась сама, включите Wi-Fi или мобильный интернет."]) }
            if f.wifiOff { return Verdict(st: .bad, title: "Wi-Fi выключен", text: "Кабель тоже не подключён, поэтому сети нет.", advice: ["Включите Wi-Fi и выберите свою сеть.", "Если сеть проводная, проверьте кабель с обеих сторон."]) }
            return Verdict(st: .bad, title: "Нет подключения к сети", text: "\(dev) не подключён ни к Wi-Fi, ни к другой сети.", advice: ["Выберите свою сеть Wi-Fi и проверьте пароль.", "Если сети нет в списке, проверьте, включён ли роутер, и подойдите ближе.", "Если сеть проводная, проверьте кабель с обеих сторон."])
        }
        if f.noIp {
            return Verdict(st: .bad, title: "Роутер не выдал адрес", text: "\(dev) подключён (\(f.name)), но не получил адрес в сети.", advice: ["Отключитесь от сети и подключитесь снова.", "Перезагрузите роутер: выключите его из розетки на 30 секунд.", "Если не помогло, проверьте на роутере, включён ли DHCP и не закончились ли свободные адреса."])
        }
        if f.sys == .ok { return working(f) }
        if f.captive {
            return Verdict(st: .bad, title: "Сеть требует входа", text: "Вместо обычного сайта открывается страница \(f.portal). Так бывает в гостиницах и кафе, а дома — когда провайдер отключил доступ, например, за неоплату.", advice: ["Откройте в браузере http://neverssl.com — появится страница входа или сообщение провайдера.", "Войдите, примите условия или пополните счёт.", "Если страница не открывается, выключите VPN и попробуйте ещё раз."])
        }
        if !f.netUp {
            if f.vpn {
                return Verdict(st: .bad, title: "Интернет не работает через VPN", text: "Трафик идёт через VPN, и ни один адрес не отвечает." + (f.gwAlive ? " Роутер при этом работает." : ""), advice: ["Выключите VPN и повторите проверку.", "Если без VPN всё работает, смените сервер VPN или обратитесь в его поддержку."])
            }
            if f.cell {
                return Verdict(st: .bad, title: "Мобильный интернет не работает", text: "Телефон в сети оператора, но данные не проходят.", advice: ["Включите и выключите режим полёта.", "Проверьте баланс и остаток трафика.", "Если вы в роуминге, разрешите передачу данных в роуминге.", "Если не помогло, обратитесь к оператору."])
            }
            if f.gateway.isEmpty {
                return Verdict(st: .bad, title: "Не указан шлюз", text: "Адрес есть (\(f.ip)), но \(dev.lowercased()) не знает, через какое устройство выходить в интернет.", advice: ["Если адрес задан вручную, переключите настройки сети на автоматические (DHCP).", "Если они уже автоматические, перезагрузите роутер."])
            }
            if !f.gwAlive {
                return Verdict(st: .bad, title: "Роутер не отвечает", text: "\(dev) подключён (\(f.name)), но роутер \(f.gateway) не отвечает.", advice: ["Перезагрузите роутер: выключите его из розетки на 30 секунд и подождите 2–3 минуты.", f.wifi ? "Отключитесь от Wi-Fi и подключитесь снова, лучше ближе к роутеру." : "Проверьте кабель до роутера или замените его.", "Если адрес \(devAt) задан вручную, переключите настройки сети на автоматические (DHCP).", "Проверьте, что программе разрешён доступ: «Системные настройки → Конфиденциальность и безопасность → Локальная сеть». Без него роутер ей не виден."])
            }
            return Verdict(st: .bad, title: "Нет интернета от провайдера", text: "Роутер \(f.gateway) работает, но за ним связи нет: не отвечает ни один адрес в интернете.", advice: ["Проверьте кабель провайдера в порту WAN (Internet) роутера и индикатор на нём.", "Перезагрузите роутер и подождите 2–3 минуты.", "Проверьте баланс и нет ли аварии у провайдера.", "Если не помогло, позвоните провайдеру и скажите: «Роутер доступен, внешние адреса не отвечают»."])
        }
        if !f.dnsUp {
            if !f.privateDns.isEmpty && (f.pub || f.dnsDead.count < f.dns.count) {
                return Verdict(st: .bad, title: "Не работает частный DNS", text: "Интернет есть, но сервер имён \(f.privateDns), заданный в настройках, не отвечает. Поэтому сайты не открываются.", advice: ["Откройте настройки сети, раздел «Частный DNS» или «Персональный DNS-сервер».", "Выберите «Автоматически» или «Отключить»."])
            }
            if f.pub {
                let who = f.dnsDead.isEmpty ? "Система не может найти имена сайтов" : "Серверы имён (\(f.dnsDead.joined(separator: ", "))) не отвечают"
                return Verdict(st: .bad, title: "Не работает DNS", text: "Интернет есть, но адреса сайтов не находятся. \(who), а публичный сервер отвечает.", advice: ["Впишите в настройках сети DNS-серверы 1.1.1.1 и 8.8.8.8.", "Если DNS раздаёт роутер, перезагрузите его или смените DNS в его настройках."] + (f.vpn ? ["Выключите VPN и повторите проверку: он может подменять DNS."] : []))
            }
            return Verdict(st: .bad, title: "DNS заблокирован", text: "Связь с интернетом есть, но не отвечают ни ваши серверы имён, ни публичные.", advice: ["Выключите VPN, антивирус и брандмауэр и повторите проверку.", "Перезагрузите роутер.", "Если не помогло, узнайте у провайдера или администратора сети, не блокируют ли они DNS."])
        }
        if f.clockOff, f.sys == .cert || f.direct == .cert {
            return Verdict(st: .bad, title: "Неверные дата и время", text: "Часы \(devAt) \(skewText(f.skew ?? 0)). Из-за этого сертификаты сайтов считаются недействительными, и сайты не открываются.", advice: ["Включите автоматическую установку даты и времени в настройках.", "Проверьте часовой пояс.", "Если часы сбиваются после каждого выключения, пора менять батарейку на материнской плате."].dropLast(dev == "Компьютер" ? 0 : 1))
        }
        if f.direct == .ok {
            return Verdict(st: .bad, title: "Мешает прокси", text: "Напрямую сайты открываются, а через прокси из настроек системы\(f.proxy.isEmpty ? "" : " (\(f.proxy))") — нет.", advice: ["Отключите прокси в настройках сети.", "Если прокси нужен для работы, узнайте у администратора, работает ли он.", "Если вы его не настраивали, проверьте \(dev.lowercased()) антивирусом."])
        }
        if f.sys == .cert {
            return Verdict(st: .bad, title: "Подменяются сертификаты сайтов", text: "Сайты отвечают, но с чужим сертификатом. Обычно это антивирус, фильтр в рабочей сети или вход в публичный Wi-Fi, реже — перехват трафика.", advice: ["Не вводите пароли и данные карт в этой сети.", "Выключите проверку HTTPS в антивирусе и VPN и повторите проверку.", "Проверьте другую сеть, например, мобильный интернет. Если там всё работает, дело в этой сети."])
        }
        return Verdict(st: .bad, title: "Сайты заблокированы", text: "Интернет и DNS работают, но сайты не открываются: соединения не проходят.", advice: ["Выключите VPN, антивирус и брандмауэр и повторите проверку.", "Перезагрузите роутер.", "Проверьте другую сеть. Если там всё работает, обратитесь к провайдеру или администратору этой сети."])
    }

    private static func working(_ f: Facts) -> Verdict {
        var w: [String] = [], a: [String] = []
        let weak = (f.rssi ?? 0) < -75
        if f.gwMs != nil, f.gwLoss >= 20 || f.gwMs! > 100 {
            w.append("Связь между \(devIns) и роутером плохая: " + (f.gwLoss >= 20 ? "теряется \(f.gwLoss.fmt(0)) % пакетов." : "ответ идёт \(ms(f.gwMs!))."))
            a.append(f.wifi ? "Подойдите ближе к роутеру или перейдите на 5 ГГц. Инструмент «Помехи Wi-Fi» покажет, что мешает." : "Замените кабель до роутера или включите его в другой порт.")
        } else if (f.netLoss ?? 0) >= 20 {
            w.append("Теряется \(f.netLoss!.fmt(0)) % пакетов " + (f.cell ? "в сети оператора." : "за роутером, на стороне провайдера."))
            a.append(f.cell ? "Перейдите туда, где связь лучше, или включите и выключите режим полёта." : "Запустите MTR до 1.1.1.1 и покажите результат провайдеру.")
        } else if (f.netMs ?? 0) > 250 {
            w.append("Большая задержка: \(ms(f.netMs!)).")
            a.append(f.vpn ? "Выключите VPN или выберите сервер ближе." : "Проверьте, не занят ли канал загрузками. Помогут «Тест скорости» и MTR.")
        }
        if weak, a.isEmpty || f.gwLoss < 20 { w.append("Слабый сигнал Wi-Fi: \(f.rssi!) dBm."); a.append("Подойдите ближе к роутеру или переставьте его.") }
        // Сайты могут ещё открываться по сохранённым адресам. Через прокси имена ищет он сам, там это не помеха.
        if !f.dnsUp, !f.dnsDead.isEmpty, f.proxy.isEmpty, f.dnsDead.count == f.dns.count {
            w.append("DNS-серверы \(f.dnsDead.joined(separator: ", ")) не отвечают, поэтому часть сайтов может не открываться."); a.append("Впишите в настройках сети DNS-серверы 1.1.1.1 и 8.8.8.8.")
        } else if !f.dnsDead.isEmpty, f.dnsDead.count < f.dns.count {
            w.append("Не отвечает DNS-сервер \(f.dnsDead.joined(separator: ", ")), поэтому сайты могут открываться с задержкой."); a.append("Уберите его из настроек сети или замените на 1.1.1.1.")
        } else if let m = f.dns.compactMap(\.ms).min(), m > 500 {
            w.append("DNS отвечает медленно: \(ms(m))."); a.append("Попробуйте DNS-серверы 1.1.1.1 и 8.8.8.8.")
        }
        if f.clockOff { w.append("Часы \(devAt) \(skewText(f.skew!)): часть сайтов и программ может не работать."); a.append("Включите автоматическую установку даты и времени.") }
        if w.isEmpty {
            return Verdict(st: .ok, title: "Интернет работает", text: "Сайты открываются, неполадок не видно." + (f.vpn ? " Трафик идёт через VPN." : ""), advice: ["Если не открывается один сайт, проверьте его инструментом «HTTP / SSL»: скорее всего, дело в самом сайте.", "Если всё открывается медленно, запустите «Тест скорости»."] + (f.vpn ? ["Если не работают отдельные сайты или программы, выключите VPN и проверьте снова."] : []))
        }
        return Verdict(st: .warn, title: "Интернет работает, но есть проблемы", text: w.joined(separator: " "), advice: a)
    }
}
