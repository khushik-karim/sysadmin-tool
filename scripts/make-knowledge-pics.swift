// Рисунки «Базы знаний»: swift scripts/make-knowledge-pics.swift [статьи]
// -> Resources/knowledge/pics/<статья>.png (светлый) и <статья>-dark.png (тёмный)
// Шрифт PT Sans свободный (OFL) и есть в macOS. Адреса и номера AS — из диапазонов для документации.
import AppKit

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let out = root.appendingPathComponent("Resources/knowledge/pics")
try! FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
let fontName = "PTSans-Regular", boldName = "PTSans-Bold"
guard NSFont(name: fontName, size: 10) != nil else { print("Нет шрифта PT Sans"); exit(1) }

func hex(_ v: Int, _ a: Double = 1) -> NSColor { NSColor(srgbRed: Double(v >> 16 & 255) / 255, green: Double(v >> 8 & 255) / 255, blue: Double(v & 255) / 255, alpha: a) }
var dark = false
var bg: NSColor { dark ? hex(0x1C2026) : hex(0xFFFFFF) }
var ink: NSColor { dark ? hex(0xF1F3F5) : hex(0x1B1F24) }
var muted: NSColor { dark ? hex(0xA3ABB5) : hex(0x5C6670) }
var edge: NSColor { dark ? hex(0x59636E) : hex(0xAAB2BB) }
var blue: NSColor { dark ? hex(0x5AA9FF) : hex(0x1668C7) }
var green: NSColor { dark ? hex(0x4CD07D) : hex(0x1B8A44) }
var orange: NSColor { dark ? hex(0xFFA940) : hex(0xB86200) }
var red: NSColor { dark ? hex(0xFF6B62) : hex(0xC9302C) }
var violet: NSColor { dark ? hex(0xBE95FF) : hex(0x7440C4) }
func tint(_ c: NSColor) -> NSColor { c.withAlphaComponent(dark ? 0.22 : 0.13) }

typealias P = (Double, Double)
let W = 760.0
enum Al { case c, l, r }

func text(_ s: String, _ x: Double, _ y: Double, _ size: Double = 25, _ c: NSColor? = nil, bold: Bool = false, _ al: Al = .c, back: Bool = false) {
    let a = NSAttributedString(string: s, attributes: [.font: NSFont(name: bold ? boldName : fontName, size: size)!, .foregroundColor: c ?? ink])
    let z = a.size(), px = al == .c ? x - z.width / 2 : al == .l ? x : x - z.width
    if px < 4 || px + z.width > W - 4 { print("  не помещается по ширине: \(s)") }
    if back { bg.setFill(); NSRect(x: px - 6, y: y - z.height / 2, width: z.width + 12, height: z.height).fill() }
    a.draw(at: NSPoint(x: px, y: y - z.height / 2))
}
func rect(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ fill: NSColor? = nil, _ stroke: NSColor? = nil, r: Double = 10, lw: Double = 2.5, dash: Bool = false) {
    let p = NSBezierPath(roundedRect: NSRect(x: x, y: y, width: w, height: h), xRadius: r, yRadius: r)
    if let fill { fill.setFill(); p.fill() }
    if let stroke { stroke.setStroke(); p.lineWidth = lw; if dash { p.setLineDash([9, 7], count: 2, phase: 0) }; p.stroke() }
}
/// Прямоугольник с подписью и пояснением; предупреждает, если текст шире.
func box(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ t: String, _ sub: String? = nil, _ c: NSColor? = nil, size: Double = 25, r: Double = 10) {
    rect(x, y, w, h, c.map(tint) ?? tint(muted), c ?? edge, r: r)
    for (s, z) in [(t, size), (sub ?? "", 22.0)] where (s as NSString).size(withAttributes: [.font: NSFont(name: boldName, size: z)!]).width > w - 6 { print("  шире рамки: \(s)") }
    if let sub { text(t, x + w / 2, y + h / 2 - 15, size, bold: true); text(sub, x + w / 2, y + h / 2 + 15, 22, muted) } else { text(t, x + w / 2, y + h / 2, size, bold: true) }
}
func circle(_ x: Double, _ y: Double, _ r: Double, _ fill: NSColor?, _ stroke: NSColor?, dash: Bool = false) { rect(x - r, y - r, r * 2, r * 2, fill, stroke, r: r, dash: dash) }
func line(_ a: P, _ b: P, _ c: NSColor? = nil, lw: Double = 3, dash: Bool = false) {
    let p = NSBezierPath(); p.move(to: NSPoint(x: a.0, y: a.1)); p.line(to: NSPoint(x: b.0, y: b.1)); p.lineWidth = lw; p.lineCapStyle = .round
    if dash { p.setLineDash([9, 8], count: 2, phase: 0) }
    (c ?? edge).setStroke(); p.stroke()
}
func arrow(_ a: P, _ b: P, _ c: NSColor? = nil, lw: Double = 3, dash: Bool = false, both: Bool = false) {
    let c = c ?? muted
    func head(_ f: P, _ t: P) {
        let k = atan2(t.1 - f.1, t.0 - f.0), p = NSBezierPath(); p.move(to: NSPoint(x: t.0, y: t.1))
        for d in [2.7, -2.7] { p.line(to: NSPoint(x: t.0 + 17 * cos(k + d), y: t.1 + 17 * sin(k + d))) }
        p.close(); c.setFill(); p.fill()
    }
    let k = atan2(b.1 - a.1, b.0 - a.0), q = 11.0
    line(both ? (a.0 + q * cos(k), a.1 + q * sin(k)) : a, (b.0 - q * cos(k), b.1 - q * sin(k)), c, lw: lw, dash: dash)
    head(a, b); if both { head(b, a) }
}
/// Скобка под отрезком с подписью.
func brace(_ x1: Double, _ x2: Double, _ y: Double, _ s: String, _ c: NSColor? = nil, size: Double = 24) {
    let c = c ?? muted
    line((x1 + 3, y), (x1 + 3, y + 10), c, lw: 2.5); line((x1 + 3, y + 10), (x2 - 3, y + 10), c, lw: 2.5); line((x2 - 3, y + 10), (x2 - 3, y), c, lw: 2.5)
    text(s, (x1 + x2) / 2, y + 30, size, c)
}

let wire: [String: Int] = ["o": 0xF28C28, "g": 0x2FA84F, "b": 0x2F74D0, "k": 0x8B5A2B]
/// Жила витой пары: заглавная буква — сплошная, строчная — белая с полосами.
func strand(_ k: Character, _ x: Double, _ y: Double, _ w: Double, _ h: Double) {
    let c = hex(wire[String(k).lowercased()]!)
    if k.isUppercase { rect(x, y, w, h, c, edge, r: 4, lw: 1.5); return }
    rect(x, y, w, h, hex(0xFFFFFF), edge, r: 4, lw: 1.5)
    NSGraphicsContext.saveGraphicsState(); NSBezierPath(roundedRect: NSRect(x: x, y: y, width: w, height: h), xRadius: 4, yRadius: 4).addClip()
    c.setFill(); var t = y - w
    while t < y + h { let p = NSBezierPath(); p.move(to: NSPoint(x: x, y: t + w)); p.line(to: NSPoint(x: x + w, y: t)); p.line(to: NSPoint(x: x + w, y: t + 15)); p.line(to: NSPoint(x: x, y: t + w + 15)); p.close(); p.fill(); t += 34 }
    NSGraphicsContext.restoreGraphicsState()
}

/// Обмен сообщениями между двумя сторонами.
func dialog(_ l: String, _ r: String, _ m: [(Bool, String, String, NSColor)]) {
    box(20, 16, 190, 56, l); box(550, 16, 190, 56, r)
    let h = 86.0 + Double(m.count) * 82
    line((115, 72), (115, h), edge, dash: true); line((645, 72), (645, h), edge, dash: true)
    for (i, x) in m.enumerated() {
        let y = 132.0 + Double(i) * 82
        x.0 ? arrow((122, y), (638, y), x.3) : arrow((638, y), (122, y), x.3)
        text(x.1, 380, y - 20, 26, x.3, bold: true); text(x.2, 380, y + 19, 22, muted)
    }
}

let pics: [(String, Double, () -> Void)] = [
("rj45", 400, {
    for (n, x0, s) in [("T568B", 28.0, "oOgBbGkK"), ("T568A", 404.0, "gGoBbOkK")] {
        text(n, x0 + 164, 30, 30, bold: true)
        rect(x0, 58, 328, 236, tint(muted), edge, r: 14)
        for (i, k) in s.enumerated() {
            let x = x0 + 14 + Double(i) * 38
            rect(x + 6, 70, 22, 50, hex(0xE0B040), nil, r: 3); strand(k, x + 2, 126, 30, 200)
            text("\(i + 1)", x + 17, 348, 26, bold: true)
        }
    }
    text("контакты к себе, защёлка от себя, кабель вниз", 380, 382, 22, muted)
}),
("fiber", 430, {
    for (y, n, core, sub, c, multi) in [(20.0, "Многомод", 50.0, "сердцевина 50 мкм: лучей много, до сотен метров", orange, true), (225.0, "Одномод", 9.0, "сердцевина около 9 мкм: луч один, километры", blue, false)] {
        let cy = y + 82, r = 72.0, k = r / 62.5
        circle(100, cy, r, tint(muted), edge); circle(100, cy, core / 2 * k, c, nil)
        rect(210, cy - r * 0.75, 530, r * 1.5, tint(muted), edge, r: 6)
        let hc = core / 2 * k * 1.2; rect(211, cy - hc, 528, hc * 2, tint(c), nil, r: 0)
        if multi { for (n0, st) in [(3, 0.0), (5, 1.0)] {
            let p = NSBezierPath(); p.move(to: NSPoint(x: 214, y: cy)); let step = 520.0 / Double(n0)
            for i in 0..<n0 { p.line(to: NSPoint(x: 214 + step * (Double(i) + 0.5), y: cy + ((i % 2 == 0) == (st == 0) ? -hc : hc))) }
            p.line(to: NSPoint(x: 734, y: cy)); p.lineWidth = 3; c.setStroke(); p.stroke()
        } }
        line((214, cy), (734, cy), c)
        text(n, 210, y + 8, 26, bold: true, .l); text(sub, 400, y + 178, 23, muted)
    }
}),
("poe", 430, {
    box(20, 50, 200, 110, "Коммутатор", "даёт 30 Вт", blue); box(540, 50, 200, 110, "Камера", "получает 25,5 Вт", green, size: 25)
    line((220, 105), (540, 105), orange, lw: 7); text("кабель до 100 м", 380, 78, 23); text("теряется до 4,5 Вт", 380, 134, 23, orange)
    text("Пример для PoE+ (802.3at)", 380, 24, 23, muted)
    text("По каким контактам идёт питание", 380, 212, 25, bold: true)
    for (y, n, on) in [(240.0, "Режим A", [1, 2, 3, 6]), (322.0, "Режим B", [4, 5, 7, 8])] {
        text(n, 40, y + 32, 25, bold: true, .l)
        for i in 1...8 { let x = 180 + Double(i - 1) * 68, o = on.contains(i); rect(x, y, 58, 64, o ? tint(orange) : nil, o ? orange : edge, r: 8); text("\(i)", x + 29, y + 32, 27, o ? orange : muted, bold: o) }
    }
    text("в 802.3bt (60 и 90 Вт) работают все четыре пары", 380, 410, 22, muted)
}),
("frame", 410, {
    for (y, tag, total) in [(50.0, false, "до 1518 байт"), (250.0, true, "до 1522 байт")] {
        text(tag ? "С меткой VLAN" : "Обычный кадр", 20, y - 24, 25, bold: true, .l)
        var x = 20.0
        let cells: [(String, String, Double, NSColor)] = [("Кому", "6", 105, blue), ("От кого", "6", 105, blue)] + (tag ? [("802.1Q", "4", 100, orange)] : []) + [("Тип", "2", 75, violet), ("Данные", tag ? "42–1500" : "46–1500", tag ? 173 : 285, green), ("FCS", "4", 90, muted)]
        for c in cells { rect(x, y, c.2 + 10, 84, tint(c.3), c.3, r: 6); text(c.0, x + 5 + c.2 / 2, y + 27, 24, bold: true); text(c.1, x + 5 + c.2 / 2, y + 58, 22, muted); x += c.2 + 12 }
        brace(20, x - 2, y + 92, total)
    }
}),
("mac", 420, {
    for (i, b) in ["00", "00", "5E", "00", "53", "01"].enumerated() {
        let x = 38 + Double(i) * 116, c = i < 3 ? blue : green
        rect(x, 20, 102, 70, tint(c), c, r: 8); text(b, x + 51, 55, 34, bold: true)
        if i < 5 { text(":", x + 109, 53, 30, muted) }
    }
    brace(38, 372, 98, "производитель (OUI)", blue); brace(386, 720, 98, "номер устройства", green)
    text("Первый байт по битам", 38, 186, 25, bold: true, .l)
    for i in 0..<8 { let x = 38 + Double(i) * 58, c = i == 7 ? orange : i == 6 ? violet : edge
        rect(x, 210, 50, 58, i > 5 ? tint(c) : nil, c, r: 6); text("0", x + 25, 239, 28, i > 5 ? c : muted, bold: i > 5) }
    line((411, 272), (411, 372), violet); line((411, 372), (426, 372), violet)
    line((469, 272), (469, 316), orange); line((469, 316), (484, 316), orange)
    text("0 — одно, 1 — группа", 492, 316, 23, orange, .l)
    text("0 — заводской, 1 — локальный", 434, 372, 23, violet, .l)
}),
("wifi24", 330, {
    let x = { (f: Double) in 30 + (f - 2400) * 8.4 }
    func hump(_ ch: Int, _ on: Bool) {
        let c = 2407 + Double(ch) * 5, l = x(c - 10), r = x(c + 10), t = on ? 70.0 : 130.0, p = NSBezierPath()
        p.move(to: NSPoint(x: l, y: 250)); p.curve(to: NSPoint(x: r, y: 250), controlPoint1: NSPoint(x: l + 22, y: t - (250 - t) / 3), controlPoint2: NSPoint(x: r - 22, y: t - (250 - t) / 3)); p.lineWidth = on ? 4 : 2
        if on { let k = ch == 1 ? blue : ch == 6 ? green : orange; tint(k).setFill(); p.fill(); k.setStroke() } else { edge.setStroke() }
        p.stroke()
    }
    for ch in 1...13 where ![1, 6, 11].contains(ch) { hump(ch, false) }
    for (ch, c) in [(1, blue), (6, green), (11, orange)] { hump(ch, true); text("\(ch)", x(2407 + Double(ch) * 5), 36, 36, c, bold: true); text("\(2407 + ch * 5) МГц", x(2407 + Double(ch) * 5), 276, 23) }
    line((20, 250), (740, 250), muted)
    text("каналы 1, 6 и 11 не мешают друг другу", 380, 312, 23, muted)
}),
("wifi5", 480, {
    let w = 54.0
    func group(_ x0: Double, _ y: Double, _ chs: [Int], _ dfs: (Int) -> Bool, _ wide: [(Int, String, Double)]) {
        for (i, c) in chs.enumerated() { let k = dfs(c) ? orange : green; rect(x0 + Double(i) * w, y, w - 5, 44, tint(k), k, r: 6, lw: 2); text("\(c)", x0 + Double(i) * w + (w - 5) / 2, y + 22, 23, bold: true) }
        for (row, z) in [2, 4, 8].enumerated() { for i in stride(from: 0, to: chs.count - z + 1, by: z) where z < 8 || chs[0] != 149 {
            let xx = x0 + Double(i) * w, yy = y + 50 + Double(row) * 40; rect(xx, yy, w * Double(z) - 5, 34, tint(blue), blue, r: 6, lw: 2)
            text(z == 2 ? "40" : z == 4 ? "80 МГц" : "160 МГц", xx + (w * Double(z) - 5) / 2, yy + 17, 22) } }
    }
    group(15, 14, Array(stride(from: 36, through: 64, by: 4)), { $0 > 48 }, []); group(478, 14, Array(stride(from: 149, through: 165, by: 4)), { _ in false }, [])
    group(15, 214, Array(stride(from: 100, through: 144, by: 4)), { _ in true }, [])
    rect(150, 412, 30, 30, tint(green), green, r: 6); text("без DFS", 190, 427, 24, nil, .l)
    rect(400, 412, 30, 30, tint(orange), orange, r: 6); text("DFS: уступает радару", 440, 427, 24, nil, .l)
}),
("wifi-signal", 380, {
    for (i, r) in [("от −50", "отличный", 1.0, green), ("−50…−60", "хороший", 0.84, green), ("−60…−67", "достаточный", 0.66, blue), ("−67…−70", "слабый", 0.5, orange), ("−70…−80", "плохой", 0.34, red), ("ниже −80", "почти нет", 0.15, red)].enumerated() {
        let y = 14 + Double(i) * 54; text(r.0, 165, y + 22, 26, bold: true, .r); rect(185, y, 370 * r.2, 44, tint(r.3), r.3, r: 8); text(r.1, 185 + 370 * r.2 + 14, y + 22, 25, nil, .l)
    }
    text("уровень сигнала, dBm", 380, 358, 22, muted)
}),
("roaming", 420, {
    circle(265, 185, 170, tint(blue), blue); circle(495, 185, 170, tint(green), green)
    box(140, 130, 150, 84, "Точка 1", "канал 1", blue); box(470, 130, 150, 84, "Точка 2", "канал 6", green)
    text("−67", 380, 145, 28, bold: true); text("dBm", 380, 175, 23); text("переход", 380, 215, 23)
    rect(120, 366, 28, 46, tint(muted), ink, r: 6); arrow((165, 389), (600, 389), ink); rect(615, 366, 28, 46, tint(muted), ink, r: 6)
}),
("osi", 460, {
    text("OSI", 235, 24, 26, bold: true); text("TCP/IP", 625, 24, 26, bold: true)
    for (i, r) in [("Прикладной", "HTTP, DNS", blue), ("Представления", "TLS", blue), ("Сеансовый", "RPC, SMB", blue), ("Транспортный", "TCP, UDP", violet), ("Сетевой", "IP, ICMP", green), ("Канальный", "Ethernet, VLAN", orange), ("Физический", "кабель, радио", orange)].enumerated() {
        let y = 48 + Double(i) * 58; rect(20, y, 450, 52, tint(r.2), r.2, r: 8); text("\(7 - i)", 45, y + 26, 27, r.2, bold: true); text(r.0, 72, y + 26, 25, bold: true, .l); text(r.1, 458, y + 26, 22, muted, .r)
    }
    for (n, a, b, c) in [("Прикладной", 0.0, 3.0, blue), ("Транспортный", 3, 4, violet), ("Сетевой", 4, 5, green), ("Канальный", 5, 7, orange)] { box(510, 48 + a * 58, 230, (b - a) * 58 - 6, n, nil, c) }
}),
("masks", 340, {
    for (i, r) in [("/24", 1, blue), ("/25", 2, green), ("/26", 4, orange), ("/27", 8, violet)].enumerated() {
        let y = 14 + Double(i) * 70; text(r.0, 48, y + 29, 28, bold: true); let w = 648.0 / Double(r.1)
        for k in 0..<r.1 { rect(96 + Double(k) * w, y, w - 5, 58, tint(r.2), r.2, r: 7); text(r.1 == 1 ? ".0 – .255, 256 адресов" : r.1 == 2 ? ".\(k * 128) – .\(k * 128 + 127)" : ".\(k * 256 / r.1)", 96 + Double(k) * w + (w - 5) / 2, y + 29, 25) }
    }
    text("каждый шаг делит подсеть пополам", 420, 314, 23, muted)
}),
("ipv6", 260, {
    for (x, w, s, t, n, c) in [(15.0, 270.0, "2001:0db8:1234", "48 бит", "организация", blue), (293, 112, "0001", "16 бит", "подсеть", orange), (413, 332, "0000:0000:0000:0010", "64 бита", "устройство", green)] {
        rect(x, 16, w, 66, tint(c), c, r: 8); text(s, x + w / 2, 49, s.count > 16 ? 29 : 31, bold: true); brace(x, x + w, 90, t, c); text(n, x + w / 2, 148, 23)
    }
    text("коротко:", 170, 218, 24, muted); text("2001:db8:1234:1::10", 410, 218, 31, bold: true)
}),
("vlan", 420, {
    box(130, 130, 190, 90, "Коммутатор 1", nil, nil, size: 24); box(440, 130, 190, 90, "Коммутатор 2", nil, nil, size: 24)
    line((320, 166), (440, 166), blue, lw: 6); line((320, 184), (440, 184), green, lw: 6)
    text("trunk", 380, 108, 27, bold: true); text("VLAN 10 и 20 с метками", 380, 60, 23, muted)
    for (x, sx, n, c) in [(20.0, 170.0, "10", blue), (195, 280, "20", green), (415, 480, "10", blue), (590, 590, "20", green)] { line((x + 75, 310), (sx, 220), c, lw: 5); box(x, 310, 150, 80, "ПК", "VLAN " + n, c) }
    text("access", 380, 268, 25, bold: true)
}),
("stp", 410, {
    line((330, 106), (170, 270), green, lw: 6); line((430, 106), (590, 270), green, lw: 6); line((240, 310), (520, 310), red, lw: 5, dash: true)
    box(250, 16, 260, 90, "Корень", "приоритет 4096", green); box(40, 270, 200, 80, "Коммутатор 2", nil, nil, size: 24); box(520, 270, 200, 80, "Коммутатор 3", nil, nil, size: 24)
    circle(380, 310, 27, bg, red); line((369, 299), (391, 321), red, lw: 5); line((391, 299), (369, 321), red, lw: 5)
    text("порт закрыт,", 380, 206, 23, red); text("петли нет", 380, 236, 23, red); text("если рабочая линия оборвётся, порт откроется", 380, 386, 23, muted)
}),
("lacp", 290, {
    box(20, 60, 190, 130, "Коммутатор 1", nil, nil, size: 24); box(550, 60, 190, 130, "Коммутатор 2", nil, nil, size: 24)
    arrow((214, 95), (546, 95), blue, lw: 5); arrow((214, 155), (546, 155), green, lw: 5)
    text("клиент А", 320, 74, 23, blue); text("клиент Б", 320, 179, 23, green); rect(420, 48, 64, 154, nil, orange, r: 32, lw: 3)
    text("LACP: одна линия из двух", 380, 24, 25, orange, bold: true); text("каждое соединение идёт только по одному кабелю", 380, 252, 23, muted)
}),
("ospf", 330, {
    rect(15, 50, 225, 190, tint(green), green, r: 18); rect(260, 50, 240, 190, tint(blue), blue, r: 18); rect(520, 50, 225, 190, tint(violet), violet, r: 18)
    text("Область 1", 110, 84, 26, green, bold: true); text("Область 0", 380, 84, 26, blue, bold: true); text("Область 2", 650, 84, 26, violet, bold: true)
    line((75, 165), (685, 165), muted)
    for (x, n) in [(75.0, "R"), (250, "ABR"), (380, "R"), (510, "ABR"), (685, "R")] { circle(x, 165, n == "R" ? 27 : 36, bg, ink); text(n, x, 165, 24, bold: true) }
    text("все области подключаются к области 0", 380, 278, 24); text("ABR — роутер на границе областей", 380, 310, 22, muted)
}),
("bgp", 430, {
    rect(20, 250, 720, 160, tint(blue), blue, r: 18); text("Ваша сеть, AS 64496", 380, 386, 25, blue, bold: true)
    box(100, 130, 220, 76, "Провайдер 1", "AS 64497", green); box(440, 130, 220, 76, "Провайдер 2", "AS 64498", violet); box(255, 14, 250, 60, "Интернет")
    line((210, 130), (330, 74)); line((550, 130), (430, 74)); arrow((210, 206), (210, 282), orange, both: true); arrow((550, 206), (550, 282), orange, both: true); arrow((244, 316), (516, 316), muted, both: true)
    for (x, n) in [(210.0, "R1"), (550, "R2")] { circle(x, 316, 33, bg, ink); text(n, x, 316, 25, bold: true) }
    text("eBGP", 262, 228, 24, orange, bold: true); text("eBGP", 498, 228, 24, orange, bold: true); text("iBGP", 380, 294, 24, muted, bold: true)
}),
("vrrp", 430, {
    box(30, 16, 270, 90, "Роутер 1: основной", "192.0.2.2, приоритет 110", green, size: 25); box(460, 16, 270, 90, "Роутер 2: запасной", "192.0.2.3, приоритет 100", nil, size: 25)
    rect(210, 172, 340, 84, tint(orange), orange); text("Общий адрес шлюза", 380, 198, 23, muted); text("192.0.2.1", 380, 230, 29, bold: true)
    line((165, 106), (300, 172), green, lw: 6); line((595, 106), (460, 172), edge, lw: 4, dash: true); line((380, 256), (380, 298), muted)
    line((130, 298), (630, 298), muted); for x: Double in [130, 380, 630] { line((x, 298), (x, 324), muted); box(x - 75, 324, 150, 54, "ПК") }
    text("шлюз у всех 192.0.2.1", 380, 406, 23, muted)
}),
("tcp", 582, { dialog("Клиент", "Сервер", [(true, "SYN", "хочу подключиться", blue), (false, "SYN-ACK", "порт открыт, готов", green), (true, "ACK", "соединение открыто", blue), (true, "FIN", "данных больше нет", orange), (false, "ACK, FIN", "и у меня тоже", orange), (true, "ACK", "соединение закрыто", orange)]) }),
("dhcp-options", 420, { dialog("Клиент", "Сервер", [(true, "Discover", "всем: кто выдаёт адреса?", blue), (false, "Offer", "возьми 192.0.2.50", green), (true, "Request", "всем: беру 192.0.2.50", blue), (false, "Ack", "адрес твой, вот маска, шлюз и DNS", green)]) }),
("vpn", 400, {
    box(20, 40, 170, 100, "Офис", "192.168.1.0/24", green, size: 25); box(570, 40, 170, 100, "Дом", "192.168.2.0/24", green, size: 25)
    rect(190, 66, 380, 48, tint(blue), blue, r: 24); text("туннель через интернет", 380, 90, 25, blue, bold: true)
    text("Что видит провайдер", 20, 194, 25, bold: true, .l)
    rect(20, 220, 720, 104, nil, edge); box(32, 234, 150, 76, "Новый IP", nil, muted, size: 24); box(190, 234, 130, 76, "VPN", nil, blue, size: 24)
    rect(328, 234, 400, 76, tint(red), red); text("Ваш пакет", 528, 258, 25, bold: true); text("зашифрован", 528, 288, 22, red)
    text("лишние заголовки уменьшают MTU", 380, 364, 23, muted)
}),
]

var files: [String] = []
let only = CommandLine.arguments.dropFirst()
for (id, h, draw) in pics where only.isEmpty || only.contains(id) {
    for d in [false, true] {
        dark = d; print(d ? "" : id, terminator: d ? "" : "\n")
        let k = 1.5, rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(W * k), pixelsHigh: Int(h * k), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let g = NSGraphicsContext(bitmapImageRep: rep)!.cgContext
        g.translateBy(x: 0, y: h * k); g.scaleBy(x: k, y: -k)
        NSGraphicsContext.current = NSGraphicsContext(cgContext: g, flipped: true)
        bg.setFill(); NSRect(x: 0, y: 0, width: W, height: h).fill(); draw()
        NSGraphicsContext.current?.flushGraphics()
        let f = out.appendingPathComponent(id + (d ? "-dark" : "") + ".png"); files.append(f.path)
        try! rep.representation(using: .png, properties: [:])!.write(to: f)
    }
}
// Сжатие до 256 цветов, частями одновременно.
let jobs = stride(from: 0, to: files.count, by: 11).map { i -> Process in
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/python3"); p.arguments = [root.appendingPathComponent("scripts/png8.py").path] + files[i..<min(i + 11, files.count)]; try! p.run(); return p
}
jobs.forEach { $0.waitUntilExit(); if $0.terminationStatus != 0 { print("Ошибка сжатия, ширина"); exit(1) } }
