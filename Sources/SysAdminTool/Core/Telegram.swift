import Foundation

/// Сообщения о падениях и восстановлениях через собственного бота пользователя.
/// Недоставленное хранится и отправляется, когда появится связь: интернет часто падает вместе с узлами.
@MainActor
final class Telegram: ObservableObject {
    static let shared = Telegram()

    struct Chat: Identifiable, Hashable { let id: String; let title: String }
    private struct Item: Codable {
        var text: String, date: Date
        /// Не ждать конца тихих часов.
        var urgent: Bool?
        /// Не раньше этого времени: часы из правила узла.
        var after: Date?
        func ready(_ now: Date, quiet: Bool) -> Bool { (after ?? now) <= now && (!quiet || urgent == true) }
        func expired(_ now: Date) -> Bool { now.timeIntervalSince(max(date, after ?? date)) > 24 * 3600 }
    }
    private struct Failure: Error { var text: String; var retryAfter: Double?; var newChat: String? }

    @Published var on: Bool { didSet { UserDefaults.standard.set(on, forKey: "telegram.on"); restart() } }
    @Published var token: String { didSet { UserDefaults.standard.set(token, forKey: "telegram.token"); restart() } }
    @Published var chat: String { didSet { UserDefaults.standard.set(chat, forKey: "telegram.chat"); restart() } }
    @Published private(set) var status: String?
    @Published private(set) var failed = false
    @Published private(set) var busy = false
    @Published var found: [Chat] = []

    private var queue: [Item]
    private var worker: Task<Void, Never>?
    /// Отправлять пока нечего: ждём нужных часов.
    private var idle = false
    private let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 20
        return URLSession(configuration: c)
    }()

    private init() {
        let d = UserDefaults.standard
        on = d.bool(forKey: "telegram.on")
        token = d.string(forKey: "telegram.token") ?? ""
        chat = d.string(forKey: "telegram.chat") ?? ""
        queue = Store.load("telegram.queue", as: [Item].self) ?? []
    }

    private var cleanToken: String { token.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var cleanChat: String { chat.trimmingCharacters(in: .whitespacesAndNewlines) }
    // Токен попадает в адрес запроса, поэтому лишних символов в нём быть не должно.
    var tokenOK: Bool { cleanToken.range(of: "^[0-9]{3,20}:[A-Za-z0-9_-]{20,100}$", options: .regularExpression) != nil }
    var chatOK: Bool { cleanChat.range(of: "^(-?[0-9]{1,20}|@[A-Za-z0-9_]{4,40})$", options: .regularExpression) != nil }

    // MARK: Тексты

    private static let time: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.dateFormat = "dd.MM HH:mm"
        return f
    }()

    func down(_ o: MonitorOutage, group: String?, behind: Int, rule: AlertRule) {
        send(Self.head("🔴 Недоступен", o, group) + "\nПричина: \(o.reason)\nНачало: \(Self.time.string(from: o.start))" + (behind > 0 ? "\nЗа ним недоступны ещё узлы: \(behind)" : ""), rule)
    }

    func up(_ o: MonitorOutage, group: String?, rule: AlertRule) {
        send(Self.head("🟢 Снова доступен", o, group)
            + "\nНе работал: \(o.durationText) (\(Self.time.string(from: o.start)) – \(Self.time.string(from: o.end ?? Date())))", rule)
    }

    /// Готовый текст: скорость LAN до агента упала или восстановилась.
    func note(_ text: String) { send(text) }
    func note(_ text: String, rule: AlertRule) { send(text, rule) }

    private static func head(_ title: String, _ o: MonitorOutage, _ group: String?) -> String {
        "\(title): \(o.label)" + (o.comment.map { "\nКомментарий: \($0)" } ?? "") + (group.map { "\nГруппа: \($0)" } ?? "")
    }

    // MARK: Очередь

    private func send(_ text: String, _ rule: AlertRule? = nil) {
        if let rule, !rule.channel.toTelegram { return }
        guard on, tokenOK, chatOK else { return }
        queue.append(Item(text: String(text.prefix(3400)), date: Date(), urgent: rule?.always == true ? true : nil, after: rule?.nextOpen()))
        saveQueue()
        // Очередь могла ждать конца тихих часов, а это сообщение не ждёт.
        if rule?.always == true, idle { worker?.cancel(); worker = nil }
        resume()
    }

    private func saveQueue() { Store.save("telegram.queue", queue) }

    /// Настройки изменились: повторить сразу, а не после долгой паузы.
    private func restart() {
        worker?.cancel()
        worker = nil
        if !on, !queue.isEmpty { queue = []; saveQueue() }
        resume()
    }

    func resume() {
        guard worker == nil, on, tokenOK, chatOK, !queue.isEmpty else { return }
        worker = Task { [weak self] in await self?.deliver() }
    }

    private func deliver() async {
        // Небольшая пауза собирает падения одной проверки в одно сообщение.
        var wait = 3.0, backoff = 15.0
        idle = false
        while !queue.isEmpty {
            try? await Task.sleep(for: .seconds(wait))
            if Task.isCancelled { return }
            queue.removeAll { $0.expired(Date()) }
            if queue.count > 200 { queue.removeFirst(queue.count - 200) }
            if queue.isEmpty { break }
            // Пока идёт отправка, новые сообщения добавляются только в конец, поэтому номера не сдвинутся.
            var pick: [Int] = [], length = 0
            let now = Date(), quiet = QuietHours.active
            for (i, q) in queue.enumerated() where q.ready(now, quiet: quiet) {
                length += q.text.utf16.count + 2
                if !pick.isEmpty, length > 3500 { break }
                pick.append(i)
            }
            idle = pick.isEmpty
            if idle { wait = 30; continue }
            let r = await call("sendMessage", ["chat_id": cleanChat, "text": pick.map { queue[$0].text }.joined(separator: "\n\n"),
                                               "link_preview_options": ["is_disabled": true]])
            if Task.isCancelled { return }
            switch r {
            case .success:
                for i in pick.reversed() { queue.remove(at: i) }
                saveQueue()
                show("Последнее сообщение доставлено в \(Self.time.string(from: Date()))", false)
                wait = 1.5
                backoff = 15
            case .failure(let f):
                show("\(f.text). Ждут отправки: \(queue.count)", true)
                if let c = f.newChat { saveQueue(); chat = c; return }
                wait = f.retryAfter ?? backoff
                backoff = min(backoff * 2, 300)
            }
        }
        saveQueue()
        worker = nil
    }

    private func show(_ s: String?, _ bad: Bool) { status = s; failed = bad }

    // MARK: Настройка

    func test() async {
        guard tokenOK else { return show("Токен выглядит так: 123456789:ABC… Его выдаёт @BotFather", true) }
        guard chatOK else { return show("Укажите чат: нажмите «Найти чат» или введите его номер", true) }
        busy = true
        defer { busy = false }
        switch await call("sendMessage", ["chat_id": cleanChat, "text": "✅ SysAdmin Tool: сообщения будут приходить сюда."]) {
        case .success: show("Проверочное сообщение отправлено", false)
        case .failure(let f):
            if let c = f.newChat { chat = c; show("Номер группы изменился и обновлён. Повторите проверку", true) } else { show(f.text, true) }
        }
    }

    /// Чаты, из которых боту недавно писали.
    func findChats() async {
        guard tokenOK else { return show("Токен выглядит так: 123456789:ABC… Его выдаёт @BotFather", true) }
        busy = true
        defer { busy = false }
        found = []
        switch await call("getUpdates", ["timeout": 0]) {
        case .failure(let f): show(f.text, true)
        case .success(let any):
            var list: [Chat] = []
            for u in (any as? [[String: Any]] ?? []).reversed() {
                for k in ["message", "edited_message", "channel_post", "my_chat_member"] {
                    guard let c = (u[k] as? [String: Any])?["chat"] as? [String: Any], let id = (c["id"] as? NSNumber)?.int64Value else { continue }
                    let name = [c["first_name"], c["last_name"]].compactMap { $0 as? String }.joined(separator: " ")
                    let title = c["title"] as? String ?? (name.isEmpty ? c["username"] as? String ?? "\(id)" : name)
                    if !list.contains(where: { $0.id == "\(id)" }) { list.append(Chat(id: "\(id)", title: title)) }
                }
            }
            if list.isEmpty { show("Боту ещё никто не писал. Отправьте ему любое сообщение (в группе — /start) и повторите", true) }
            else if list.count == 1 { chat = list[0].id; show("Найден чат: \(list[0].title)", false) }
            else { found = list; show("Найдено чатов: \(list.count). Выберите нужный", false) }
        }
    }

    // MARK: Запрос

    /// В текст ошибки не попадает адрес запроса: в нём токен.
    private func call(_ method: String, _ body: [String: Any]) async -> Result<Any, Failure> {
        let base = UserDefaults.standard.string(forKey: "telegram.api") ?? "https://api.telegram.org"
        guard let url = URL(string: "\(base)/bot\(cleanToken)/\(method)"), let data = try? JSONSerialization.data(withJSONObject: body) else {
            return .failure(Failure(text: "Некорректный токен"))
        }
        var r = URLRequest(url: url)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = data
        guard let (d, resp) = try? await session.data(for: r) else { return .failure(Failure(text: "Нет связи с Telegram")) }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
        if code == 200, j?["ok"] as? Bool == true { return .success(j?["result"] ?? [:]) }
        let p = j?["parameters"] as? [String: Any]
        let text: String
        switch code {
        case 401, 404: text = "Telegram не принял токен"
        case 403: text = "Бот не может писать в этот чат: он заблокирован, удалён или ему ещё не писали"
        case 409: text = "Сообщения бота уже читает другая программа. Введите номер чата вручную"
        case 429: text = "Telegram просит подождать"
        case 400: text = "Telegram не нашёл такой чат или отклонил сообщение"
        default: text = "Telegram ответил ошибкой \(code)"
        }
        return .failure(Failure(text: text, retryAfter: (p?["retry_after"] as? NSNumber)?.doubleValue, newChat: (p?["migrate_to_chat_id"] as? NSNumber).map { "\($0.int64Value)" }))
    }
}
