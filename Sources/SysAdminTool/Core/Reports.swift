import Foundation

// Текстовые отчёты инструментов для экспорта (TXT/PDF) из шапки страницы.
// Пустая строка — отчёта пока нет (инструмент не запускали).

private func pad(_ s: String, _ n: Int) -> String {
    s.padding(toLength: max(n, s.count), withPad: " ", startingAt: 0)
}

private func ms(_ v: Double?) -> String { v.map { String(format: "%.1f мс", $0) } ?? "—" }

extension PingModel {
    var report: String {
        guard sent > 0 else { return "" }
        var out = "Ping \(host)\n"
        out += "Отправлено \(sent), получено \(received), потери \(String(format: "%.1f", loss))%\n"
        out += "Задержка: мин \(ms(minT)), средн \(ms(avgT)), макс \(ms(maxT)), джиттер \(ms(jitter))\n\n"
        return out + runner.output
    }
}

extension TracerouteModel {
    var report: String { runner.output.isEmpty ? "" : "Traceroute \(host)\n\n" + runner.output }
}

extension WhoisModel {
    var report: String { runner.output.isEmpty ? "" : "Whois \(query)\n\n" + runner.output }
}

extension PortScanModel {
    var report: String {
        guard !results.isEmpty else { return "" }
        var out = "Сканирование портов \(host)\n"
        out += "Проверено \(scanned) из \(total), открыто \(openCount)"
        if let e = elapsed { out += String(format: " за %.1f с", e) }
        out += "\n\n"
        for r in results.sorted(by: { $0.port < $1.port }) where r.state == .open || !onlyOpen {
            out += pad(String(r.port), 7) + pad(r.state.rawValue, 13) + pad(r.latencyMs.map { "\($0) мс" } ?? "", 9) + r.service + "\n"
        }
        return out
    }
}

extension DNSModel {
    var report: String {
        guard !records.isEmpty || !compare.isEmpty || !raw.isEmpty else { return "" }
        var out = "DNS: \(name) \(type)\n"
        if let s = status { out += "Статус: \(s)" + (queryTime.map { ", \($0)" } ?? "") + "\n" }
        out += "\n"
        for r in records {
            out += pad(r.name, 32) + pad(String(r.ttl), 8) + pad(r.type, 8) + r.data + "\n"
        }
        if !compare.isEmpty {
            out += "\nСравнение резолверов:\n"
            for c in compare {
                out += pad(c.label, 20) + pad(c.server, 18) + pad(c.timeMs.map { "\($0) мс" } ?? "—", 9)
                    + pad(c.status, 10) + c.answers.joined(separator: ", ") + "\n"
            }
        }
        return out
    }
}

extension HTTPModel {
    var report: String {
        guard status != nil || error != nil else { return "" }
        var out = "HTTP \(method) \(url)\n\n"
        if let e = error { out += "Ошибка: \(e)\n" }
        if let s = status { out += "Ответ: \(s) \(statusText)\n" }
        if !httpVersion.isEmpty { out += "Протокол: \(httpVersion)\n" }
        if !tlsVersion.isEmpty { out += "TLS: \(tlsVersion)\n" }
        if !remoteAddress.isEmpty { out += "Адрес сервера: \(remoteAddress)\n" }
        if let t = totalMs { out += String(format: "Время: %.0f мс\n", t) }
        if let sz = size { out += "Размер: \(ByteCountFormatter.string(fromByteCount: Int64(sz), countStyle: .file))\n" }
        if !redirects.isEmpty { out += "\nПеренаправления:\n" + redirects.map { "  → \($0)" }.joined(separator: "\n") + "\n" }
        if !timings.isEmpty {
            out += "\nТайминги:\n"
            for t in timings { out += "  " + pad(t.name, 22) + String(format: "%.1f мс", t.ms) + "\n" }
        }
        if !certs.isEmpty {
            out += "\nСертификаты:\n"
            let f = DateFormatter()
            f.dateStyle = .medium
            for c in certs {
                out += "  \(c.subject) — выдан \(c.issuer)"
                if let d = c.notAfter { out += ", до \(f.string(from: d))" + (c.daysLeft.map { " (\($0) дн.)" } ?? "") }
                out += "\n"
            }
        }
        if !headers.isEmpty {
            out += "\nЗаголовки:\n"
            for h in headers { out += "  \(h.name): \(h.value)\n" }
        }
        return out
    }
}

extension OverviewModel {
    var report: String {
        guard loaded else { return "" }
        var out = "Обзор сети\n\n"
        out += "Шлюз: \(gateway ?? "—")" + (defaultInterface.map { " (\($0))" } ?? "") + "\n"
        out += "DNS: \(dnsServers.isEmpty ? "—" : dnsServers.joined(separator: ", "))\n"
        if !searchDomains.isEmpty { out += "Домены поиска: \(searchDomains.joined(separator: ", "))\n" }
        out += "Внешний IPv4: \(publicIPv4 ?? "—")\n"
        out += "Внешний IPv6: \(publicIPv6 ?? "—")\n\nИнтерфейсы:\n"
        for i in visibleInterfaces {
            out += "  \(i.name)\(i.displayName.map { " (\($0))" } ?? ""): \(i.isUp ? "включён" : "выключен")"
            if let m = i.mac { out += ", MAC \(m)" }
            out += "\n"
            for a in i.ipv4 { out += "    IPv4 \(a.address) / \(a.netmask)\n" }
            for a in i.ipv6 { out += "    IPv6 \(a)\n" }
        }
        return out
    }
}

extension WiFiModel {
    var report: String {
        guard current.connected || !networks.isEmpty else { return "" }
        var out = "Wi-Fi\n\n"
        let c = current
        if c.connected {
            out += "Подключение: \(c.ssid ?? "(имя скрыто)"), канал \(c.channel) (\(c.band), \(c.width) МГц), \(c.phy)\n"
            out += "Сигнал \(c.rssi) дБм, шум \(c.noise) дБм, SNR \(c.rssi - c.noise) дБ, скорость \(Int(c.txRate)) Мбит/с, защита \(c.security)\n"
        }
        if !networks.isEmpty {
            out += "\nСети вокруг (\(networks.count)):\n"
            for n in networks.sorted(by: { $0.rssi > $1.rssi }) {
                out += "  " + pad(n.ssid.isEmpty ? "(скрытая)" : n.ssid, 28) + pad("\(n.rssi) дБм", 9)
                    + pad("кан. \(n.channel)", 9) + pad(n.band, 9) + pad("\(n.width) МГц", 9) + n.security + "\n"
            }
        }
        return out
    }
}

extension IPCalcModel {
    var report: String {
        switch parsed {
        case .v4(let r):
            var out = "IP калькулятор: \(input)\n\n"
            out += "Адрес:        \(IPv4Calc.str(r.address))\n"
            out += "Маска:        \(IPv4Calc.str(r.mask)) (/\(r.prefix))\n"
            out += "Wildcard:     \(IPv4Calc.str(r.wildcard))\n"
            out += "Сеть:         \(IPv4Calc.str(r.network))\n"
            out += "Broadcast:    \(IPv4Calc.str(r.broadcast))\n"
            out += "Узлы:         \(IPv4Calc.str(r.firstHost)) – \(IPv4Calc.str(r.lastHost)) (\(r.hosts))\n"
            out += "Тип:          \(IPv4Calc.kind(r.address))\n"
            out += "Обратная зона: \(r.reverseZone)\n"
            let (rows, total) = subnets(of: r)
            if !rows.isEmpty {
                out += "\nРазбиение на /\(splitPrefix): \(total) подсетей\n"
                for row in rows { out += "  " + pad(row.network, 20) + pad(row.range, 34) + row.broadcast + "\n" }
            }
            return out
        case .v6(let addr, let prefix):
            return "IP калькулятор: \(input)\n\nАдрес: \(IPv6Calc.compressed(addr))/\(prefix)\nПолная запись: \(IPv6Calc.expanded(addr))\n"
        default:
            return ""
        }
    }
}

extension WOLModel {
    var report: String {
        guard !devices.isEmpty else { return "" }
        return "Wake-on-LAN: сохранённые устройства\n\n" + devices.map {
            pad($0.name, 24) + pad($0.mac, 19) + "\($0.broadcast):\($0.port)"
        }.joined(separator: "\n") + "\n"
    }
}
