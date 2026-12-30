import Foundation

// Отчёты инструментов для «Экспорта»: итоги, таблицы, графики и выводы.
// Пустой отчёт — инструмент ещё не запускали.

func msText(_ v: Double?) -> String { v.map { String(format: "%.1f мс", $0) } ?? "—" }

/// Цвет для процента потерь: до 1 % — норма, до 5 % — заметно, больше — плохо.
func lossTone(_ v: Double) -> RTone { v < 1 ? .good : v < 5 ? .warn : .bad }

/// Цвет для задержки: до 50 мс — хорошо, до 150 мс — терпимо.
func latencyTone(_ v: Double?) -> RTone {
    guard let v else { return .muted }
    return v < 50 ? .good : v < 150 ? .warn : .bad
}

extension PingModel {
    var report: Report {
        guard sent > 0 else { return Report() }
        var r = Report("Узел \(host)")
        r.metrics([
            RMetric("Отправлено", "\(sent)"),
            RMetric("Получено", "\(received)"),
            RMetric("Потери", String(format: "%.1f %%", loss), lossTone(loss)),
            RMetric("Средняя задержка", msText(avgT), latencyTone(avgT), note: "мин \(msText(minT)) · макс \(msText(maxT))"),
            RMetric("Джиттер", msText(jitter), (jitter ?? 0) > 30 ? .warn : .plain),
        ])
        r.chart(RChart(title: "Задержка по запросам", unit: "мс",
                       series: [RSeries(name: "", values: samples.map(\.time))],
                       xLabels: samples.map { "#\($0.seq)" },
                       marks: samples.enumerated().filter { $0.element.time == nil }.map(\.offset),
                       caption: samples.contains { $0.time == nil } ? "Красные линии — потерянные пакеты." : nil))
        var notes: [(RTone, String)] = []
        if received == 0 { notes.append((.bad, "Узел не ответил ни на один запрос.")) }
        else if loss >= 5 { notes.append((.bad, "Высокие потери — соединение нестабильно.")) }
        else if loss > 0 { notes.append((.warn, "Были единичные потери пакетов.")) }
        else { notes.append((.good, "Все пакеты дошли.")) }
        if let j = jitter, j > 30 { notes.append((.warn, "Большой разброс задержки — возможны проблемы со звонками и играми.")) }
        r.notes(notes)
        r.heading("Вывод команды")
        r.pre(runner.output)
        return r
    }
}

extension TracerouteModel {
    var report: Report {
        guard !runner.output.isEmpty else { return Report() }
        var r = Report("До \(host)")
        // Строки вида « 3  10.0.0.1  4.1 ms  3.9 ms *»
        var rows: [[RCell]] = []
        var avg: [Double?] = []
        var labels: [String] = []
        for line in runner.output.split(separator: "\n") {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            guard let ttl = parts.first.flatMap({ Int($0) }) else { continue }
            var times: [Double] = []
            for (i, p) in parts.enumerated() where p == "ms" { if i > 0, let v = Double(parts[i - 1]) { times.append(v) } }
            let host = parts.dropFirst().first { $0 != "*" && Double($0) == nil && $0 != "ms" } ?? "*"
            let lost = parts.filter { $0 == "*" }.count
            let a = times.isEmpty ? nil : times.reduce(0, +) / Double(times.count)
            rows.append([RCell("\(ttl)"), RCell(host, host == "*" ? .muted : .plain, mono: true),
                         RCell(msText(a), latencyTone(a)), RCell(times.map { String(format: "%.1f", $0) }.joined(separator: " / ")),
                         RCell(lost > 0 ? "\(lost)" : "—", lost > 0 ? .warn : .muted)])
            avg.append(a)
            labels.append("\(ttl)")
        }
        let last = avg.last ?? nil
        r.metrics([RMetric("Хопов", "\(rows.count)"), RMetric("Задержка до цели", msText(last), latencyTone(last))])
        r.chart(RChart(title: "Средняя задержка по хопам", unit: "мс", series: [RSeries(name: "", values: avg)], xLabels: labels, bars: true))
        r.table(["№", "Узел", ">Средняя", "Замеры, мс", ">Без ответа"], rows)
        r.heading("Вывод команды")
        r.pre(runner.output)
        return r
    }
}

extension WhoisModel {
    var report: Report {
        guard !runner.output.isEmpty else { return Report() }
        var r = Report("Запрос: \(query)")
        // Ключевые поля — наверх
        let keys = ["domain name", "registrar", "creation date", "registry expiry date", "expiry date", "paid-till",
                    "name server", "nserver", "org", "orgname", "netname", "country", "cidr", "inetnum", "origin"]
        var pairs: [(String, RCell)] = []
        var seen = Set<String>()
        for line in runner.output.split(separator: "\n") {
            guard let c = line.firstIndex(of: ":") else { continue }
            let k = line[..<c].trimmingCharacters(in: .whitespaces)
            let v = line[line.index(after: c)...].trimmingCharacters(in: .whitespaces)
            guard !v.isEmpty, keys.contains(k.lowercased()), !seen.contains(k.lowercased() + v) else { continue }
            seen.insert(k.lowercased() + v)
            if pairs.count < 16 { pairs.append((k, RCell(v))) }
        }
        if !pairs.isEmpty { r.heading("Главное"); r.pairs(pairs) }
        r.heading("Полный ответ")
        r.pre(runner.output)
        return r
    }
}

extension PortScanModel {
    var report: Report {
        guard !results.isEmpty else { return Report() }
        var r = Report("Узел \(host)")
        r.metrics([
            RMetric("Проверено", "\(scanned) из \(total)"),
            RMetric("Открыто", "\(openCount)", openCount > 0 ? .accent : .muted),
            RMetric("Время", elapsed.map { String(format: "%.1f с", $0) } ?? "—"),
        ])
        let list = results.sorted { $0.port < $1.port }.filter { $0.state == .open || !onlyOpen }
        r.table(["Порт", "Состояние", ">Отклик", "Служба"], list.map {
            [RCell("\($0.port)", mono: true), RCell($0.state.rawValue, $0.state == .open ? .good : .muted),
             RCell($0.latencyMs.map { "\($0) мс" } ?? "—"), RCell($0.service)]
        })
        return r
    }
}

extension DNSModel {
    var report: Report {
        guard !records.isEmpty || !compare.isEmpty || !raw.isEmpty else { return Report() }
        var r = Report("\(name) · \(type)")
        var m: [RMetric] = []
        if let s = status { m.append(RMetric("Статус", s, s == "NOERROR" ? .good : .bad)) }
        if let t = queryTime { m.append(RMetric("Время ответа", t)) }
        m.append(RMetric("Записей", "\(records.count)"))
        r.metrics(m)
        if !records.isEmpty {
            r.heading("Записи")
            r.table(["Имя", ">TTL", "Тип", "Значение"], records.map {
                [RCell($0.name, mono: true), RCell("\($0.ttl)"), RCell($0.type, .accent), RCell($0.data, mono: true)]
            })
        }
        if !compare.isEmpty {
            r.heading("Сравнение резолверов")
            r.chart(RChart(title: "Время ответа", unit: "мс",
                           series: [RSeries(name: "", values: compare.map { $0.timeMs.map(Double.init) })],
                           xLabels: compare.map(\.label), bars: true))
            r.table(["Резолвер", "Адрес", ">Время", "Статус", "Ответ"], compare.map {
                [RCell($0.label), RCell($0.server, mono: true), RCell($0.timeMs.map { "\($0) мс" } ?? "—", latencyTone($0.timeMs.map(Double.init))),
                 RCell($0.status, $0.status == "NOERROR" ? .good : .bad), RCell($0.answers.joined(separator: "\n"), mono: true)]
            })
        }
        if records.isEmpty && !raw.isEmpty { r.pre(raw) }
        return r
    }
}

extension HTTPModel {
    var report: Report {
        guard status != nil || error != nil else { return Report() }
        var r = Report("\(method) \(url)")
        if let e = error { r.notes([(.bad, "Ошибка: \(e)")]) }
        var m: [RMetric] = []
        if let s = status { m.append(RMetric("Ответ", "\(s) \(statusText)", s < 300 ? .good : s < 400 ? .accent : .bad)) }
        if let t = totalMs { m.append(RMetric("Время", String(format: "%.0f мс", t), t < 500 ? .good : t < 1500 ? .warn : .bad)) }
        if let sz = size { m.append(RMetric("Размер", ByteCountFormatter.string(fromByteCount: Int64(sz), countStyle: .file))) }
        if !httpVersion.isEmpty { m.append(RMetric("Протокол", httpVersion)) }
        if !tlsVersion.isEmpty { m.append(RMetric("TLS", tlsVersion)) }
        r.metrics(m)
        if !remoteAddress.isEmpty { r.pairs([("Адрес сервера", RCell(remoteAddress, mono: true))]) }
        if !timings.isEmpty {
            r.heading("Тайминги")
            r.chart(RChart(title: "Этапы запроса", unit: "мс", series: [RSeries(name: "", values: timings.map(\.ms))],
                           xLabels: timings.map(\.name), bars: true))
            r.table(["Этап", ">Время"], timings.map { [RCell($0.name), RCell(String(format: "%.1f мс", $0.ms))] })
        }
        if !redirects.isEmpty {
            r.heading("Перенаправления")
            r.table(["№", "Адрес"], redirects.enumerated().map { [RCell("\($0.offset + 1)"), RCell($0.element, mono: true)] })
        }
        if !certs.isEmpty {
            r.heading("Цепочка сертификатов")
            let f = DateFormatter(); f.locale = Locale(identifier: "ru_RU"); f.dateFormat = "d MMM yyyy"
            r.table(["Кому выдан", "Кем выдан", "Действует до", ">Осталось"], certs.map { c in
                let d = c.daysLeft
                return [RCell(c.subject), RCell(c.issuer), RCell(c.notAfter.map(f.string) ?? "—"),
                        RCell(d.map { "\($0) дн." } ?? "—", d.map { $0 < 0 ? .bad : $0 < 14 ? .warn : .good } ?? .muted)]
            })
        }
        if !headers.isEmpty {
            r.heading("Заголовки ответа")
            r.table(["Заголовок", "Значение"], headers.map { [RCell($0.name, .accent, mono: true), RCell($0.value, mono: true)] })
        }
        return r
    }
}

extension OverviewModel {
    var report: Report {
        guard loaded else { return Report() }
        var r = Report()
        r.metrics([
            RMetric("Шлюз", gateway ?? "—", note: defaultInterface),
            RMetric("Внешний IPv4", publicIPv4 ?? "—", .accent),
            RMetric("Внешний IPv6", publicIPv6 ?? "—"),
        ])
        var p: [(String, RCell)] = [("DNS-серверы", RCell(dnsServers.isEmpty ? "—" : dnsServers.joined(separator: ", "), mono: true))]
        if !searchDomains.isEmpty { p.append(("Домены поиска", RCell(searchDomains.joined(separator: ", ")))) }
        r.pairs(p)
        r.heading("Интерфейсы")
        r.table(["Интерфейс", "Состояние", "MAC", "IPv4", "IPv6"], visibleInterfaces.map { i in
            [RCell(i.name + (i.displayName.map { "\n\($0)" } ?? "")), RCell(i.isUp ? "включён" : "выключен", i.isUp ? .good : .muted),
             RCell(i.mac ?? "—", mono: true), RCell(i.ipv4.map { "\($0.address) / \($0.netmask)" }.joined(separator: "\n"), mono: true),
             RCell(i.ipv6.joined(separator: "\n"), mono: true)]
        })
        return r
    }
}

func signalTone(_ rssi: Int) -> RTone { rssi >= -60 ? .good : rssi >= -70 ? .warn : .bad }

#if os(macOS)
extension WiFiModel {
    var report: Report {
        guard current.connected || !networks.isEmpty else { return Report() }
        let c = current
        var r = Report(c.connected ? "Сеть \(c.ssid ?? "(имя скрыто)")" : "")
        if c.connected {
            r.metrics([
                RMetric("Канал", "\(c.channel)", note: "\(c.band) · \(c.width) МГц"),
                RMetric("Сигнал", "\(c.rssi) dBm", signalTone(c.rssi)),
                RMetric("Шум", "\(c.noise) dBm"),
                RMetric("SNR", "\(c.rssi - c.noise) dB", c.rssi - c.noise >= 25 ? .good : c.rssi - c.noise >= 15 ? .warn : .bad),
                RMetric("Скорость", "\(Int(c.txRate)) Мбит/с", note: c.phy),
                RMetric("Защита", c.security),
            ])
        }
        if samples.count > 1 {
            let f = DateFormatter(); f.dateFormat = "HH:mm:ss"
            r.chart(RChart(title: "Сигнал и шум", unit: "dBm",
                           series: [RSeries(name: "Сигнал", values: samples.map { Double($0.rssi) }, tone: .good),
                                    RSeries(name: "Шум", values: samples.map { Double($0.noise) }, tone: .bad)],
                           xLabels: samples.map { f.string(from: $0.t) }, zero: false))
        }
        if !networks.isEmpty {
            r.heading("Сети вокруг", "Найдено: \(networks.count)")
            let chans = Array(Set(networks.map(\.channel))).sorted()
            r.chart(RChart(title: "Сетей на канале", unit: "шт.",
                           series: [RSeries(name: "", values: chans.map { ch in Double(networks.filter { $0.channel == ch }.count) })],
                           xLabels: chans.map(String.init), bars: true))
            r.table(["Сеть", "BSSID", ">Сигнал", ">Канал", "Диапазон", ">Ширина", "Защита"],
                    networks.sorted { $0.rssi > $1.rssi }.map { n in
                        [RCell((n.ssid.isEmpty ? "(скрытая)" : n.ssid) + (n.isCurrent ? " ●" : ""), n.isCurrent ? .accent : .plain),
                         RCell(n.bssid, mono: true), RCell("\(n.rssi) dBm", signalTone(n.rssi)), RCell("\(n.channel)"),
                         RCell(n.band), RCell("\(n.width) МГц"), RCell(n.security)]
                    })
        }
        return r
    }
}
#endif

extension IPCalcModel {
    var report: Report {
        switch parsed {
        case .v4(let x):
            var r = Report(input)
            r.metrics([
                RMetric("Сеть", "\(IPv4Calc.str(x.network))/\(x.prefix)", .accent),
                RMetric("Узлов", "\(x.hosts)"),
                RMetric("Тип", IPv4Calc.kind(x.address)),
            ])
            r.pairs([
                ("Адрес", RCell(IPv4Calc.str(x.address), mono: true)),
                ("Маска", RCell("\(IPv4Calc.str(x.mask)) (/\(x.prefix))", mono: true)),
                ("Wildcard", RCell(IPv4Calc.str(x.wildcard), mono: true)),
                ("Broadcast", RCell(IPv4Calc.str(x.broadcast), mono: true)),
                ("Диапазон узлов", RCell("\(IPv4Calc.str(x.firstHost)) – \(IPv4Calc.str(x.lastHost))", mono: true)),
                ("Обратная зона", RCell(x.reverseZone, mono: true)),
            ])
            let (rows, total) = subnets(of: x)
            if !rows.isEmpty {
                r.heading("Разбиение на /\(splitPrefix)", "Подсетей: \(total)" + (UInt64(rows.count) < total ? ", показаны первые \(rows.count)" : ""))
                r.table(["Сеть", "Узлы", "Broadcast"], rows.map { [RCell($0.network, mono: true), RCell($0.range, mono: true), RCell($0.broadcast, mono: true)] })
            }
            return r
        case .v6(let addr, let prefix):
            var r = Report(input)
            r.pairs([("Адрес", RCell("\(IPv6Calc.compressed(addr))/\(prefix)", mono: true)),
                     ("Полная запись", RCell(IPv6Calc.expanded(addr), mono: true))])
            return r
        default:
            return Report()
        }
    }
}

extension WOLModel {
    var report: Report {
        guard !devices.isEmpty else { return Report() }
        var r = Report("Сохранённые устройства")
        r.table(["Имя", "MAC", "Broadcast", ">Порт"], devices.map {
            [RCell($0.name), RCell($0.mac, mono: true), RCell($0.broadcast, mono: true), RCell("\($0.port)")]
        })
        return r
    }
}
