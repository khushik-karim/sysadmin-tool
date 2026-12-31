import Foundation

/// Тип устройства в локальной сети: для карты сети и инвентаризации.
enum DeviceKind: String, CaseIterable, Codable, Identifiable {
    case router, network, computer, server, phone, printer, camera, media, iot, other

    var id: String { rawValue }

    var title: String {
        switch self {
        case .router: "Роутер"
        case .network: "Сетевое оборудование"
        case .computer: "Компьютеры"
        case .server: "Серверы и NAS"
        case .phone: "Телефоны и планшеты"
        case .printer: "Принтеры"
        case .camera: "Камеры"
        case .media: "ТВ и медиа"
        case .iot: "Умный дом"
        case .other: "Прочее"
        }
    }

    /// Название в единственном числе — для выбора типа вручную.
    var single: String {
        switch self {
        case .router: "Роутер"
        case .network: "Сетевое устройство"
        case .computer: "Компьютер"
        case .server: "Сервер или NAS"
        case .phone: "Телефон или планшет"
        case .printer: "Принтер"
        case .camera: "Камера"
        case .media: "ТВ или медиа"
        case .iot: "Умный дом"
        case .other: "Прочее"
        }
    }

    var icon: String {
        switch self {
        case .router: "wifi.router"
        case .network: "network"
        case .computer: "desktopcomputer"
        case .server: "externaldrive.connected.to.line.below"
        case .phone: "iphone"
        case .printer: "printer"
        case .camera: "video"
        case .media: "tv"
        case .iot: "lightbulb"
        case .other: "questionmark.circle"
        }
    }
}

/// Порты, по которым уточняется тип устройства.
enum DeviceClassifier {
    static let probePorts: [UInt16] = [22, 80, 443, 445, 554, 631, 3389, 5000, 9100]

    struct Input {
        var mac: String
        var vendor: String
        var hostname: String
        var isGateway = false
        var isSelf = false
        var ports: Set<Int> = []
    }

    /// Тип и причина, по которой он выбран.
    static func classify(_ d: Input) -> (DeviceKind, String) {
        if d.isGateway { return (.router, "шлюз по умолчанию") }
        if d.isSelf { return Platform.isPhone ? (.phone, "это устройство") : (.computer, "этот компьютер") }

        let p = d.ports
        if !p.isDisjoint(with: [9100, 631]) { return (.printer, "порт печати \(p.contains(9100) ? 9100 : 631)") }
        if p.contains(554) { return (.camera, "порт RTSP 554") }

        let h = d.hostname.lowercased()
        func has(_ words: [String], in s: String) -> Bool { words.contains { s.contains($0) } }
        if !h.isEmpty {
            if has(["iphone", "ipad", "android", "galaxy", "redmi", "pixel", "phone", "honor-", "huawei-", "oppo", "realme", "poco"], in: h) {
                return (.phone, "имя \(d.hostname)")
            }
            if has(["printer", "print", "epson", "canon", "brother", "kyocera", "xerox", "laserjet", "deskjet", "officejet"], in: h) {
                return (.printer, "имя \(d.hostname)")
            }
            if has(["appletv", "apple-tv", "bravia", "webos", "chromecast", "roku", "firetv", "androidtv", "android-tv", "-tv", "tv-", "smarttv", "homepod", "playstation", "xbox"], in: h) {
                return (.media, "имя \(d.hostname)")
            }
            if has(["cam", "ipc", "nvr", "dvr"], in: h) { return (.camera, "имя \(d.hostname)") }
            if has(["nas", "synology", "diskstation", "qnap", "server", "srv"], in: h) { return (.server, "имя \(d.hostname)") }
            if has(["macbook", "imac", "mac-mini", "macmini", "mac-pro", "desktop-", "laptop", "notebook", "-pc", "pc-", "workstation"], in: h) {
                return (.computer, "имя \(d.hostname)")
            }
            if has(["router", "switch", "-ap", "ap-", "mikrotik", "keenetic", "unifi", "deco"], in: h) {
                return (.network, "имя \(d.hostname)")
            }
        }

        let v = d.vendor.lowercased()
        if !v.isEmpty {
            let rules: [(DeviceKind, [String])] = [
                (.camera, ["hikvision", "dahua", "ezviz", "uniview", "axis communications", "reolink", "vivotek", "samsung techwin", "hanwha"]),
                (.printer, ["canon", "seiko epson", "brother industries", "kyocera", "xerox", "ricoh", "lexmark", "konica"]),
                (.server, ["synology", "qnap", "western digital", "buffalo"]),
                (.iot, ["espressif", "tuya", "shelly", "signify", "philips lighting", "itead", "lumi united", "sonoff"]),
                (.media, ["roku", "sonos", "sony interactive", "nintendo", "amazon technologies", "google", "lg electronics", "sony"]),
                (.phone, ["huawei device", "xiaomi communications", "beijing xiaomi mobile", "guangdong oppo", "vivo mobile", "oneplus",
                          "honor device", "realme", "motorola", "lenovo mobile", "hmd global", "zte"]),
                (.network, ["routerboard", "mikrotik", "ubiquiti", "tp-link", "keenetic", "zyxel", "netgear", "d-link", "tenda", "mercusys",
                            "cisco", "juniper", "fortinet", "ruckus", "sagemcom", "huawei technologies", "aruba", "edimax", "cudy", "linksys"]),
                (.computer, ["intel", "dell", "lenovo", "hewlett packard", "hp inc", "microsoft", "micro-star", "asrock", "giga-byte", "gigabyte",
                             "asustek", "hon hai", "azurewave", "liteon", "universal global scientific", "realtek", "raspberry pi", "vmware",
                             "parallels", "framework computer", "apple"]),
            ]
            for (kind, words) in rules where has(words, in: v) {
                if kind == .media, v.contains("lg electronics (mobile") { return (.phone, "производитель \(d.vendor)") }
                return (kind, "производитель \(d.vendor)")
            }
            if v.contains("samsung") {
                return h.contains("tv") ? (.media, "производитель \(d.vendor)") : (.phone, "производитель \(d.vendor)")
            }
        }

        if !p.isDisjoint(with: [3389, 445, 22]) { return (.computer, "открыт порт \(p.contains(3389) ? 3389 : p.contains(445) ? 445 : 22)") }
        if p.contains(5000) { return (.server, "порт 5000") }
        if OUI.isLocallyAdministered(d.mac) { return (.phone, "частный MAC: обычно телефон или ноутбук") }
        return (.other, "не удалось определить")
    }
}
