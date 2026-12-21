package local.sysadmintool.core

import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Cast
import androidx.compose.material.icons.filled.Computer
import androidx.compose.material.icons.filled.Dns
import androidx.compose.material.icons.filled.HelpOutline
import androidx.compose.material.icons.filled.Hub
import androidx.compose.material.icons.filled.Lightbulb
import androidx.compose.material.icons.filled.Print
import androidx.compose.material.icons.filled.Router
import androidx.compose.material.icons.filled.Smartphone
import androidx.compose.material.icons.filled.Videocam
import androidx.compose.ui.graphics.vector.ImageVector

/** Тип устройства в локальной сети: для карты сети и инвентаризации (как в macOS-версии). */
enum class DeviceKind(val title: String, val single: String, val icon: ImageVector) {
    ROUTER("Роутер", "Роутер", Icons.Filled.Router),
    NETWORK("Сетевое оборудование", "Сетевое устройство", Icons.Filled.Hub),
    COMPUTER("Компьютеры", "Компьютер", Icons.Filled.Computer),
    SERVER("Серверы и NAS", "Сервер или NAS", Icons.Filled.Dns),
    PHONE("Телефоны и планшеты", "Телефон или планшет", Icons.Filled.Smartphone),
    PRINTER("Принтеры", "Принтер", Icons.Filled.Print),
    CAMERA("Камеры", "Камера", Icons.Filled.Videocam),
    MEDIA("ТВ и медиа", "ТВ или медиа", Icons.Filled.Cast),
    IOT("Умный дом", "Умный дом", Icons.Filled.Lightbulb),
    OTHER("Прочее", "Прочее", @Suppress("DEPRECATION") Icons.Filled.HelpOutline);

    val key get() = name.lowercase()

    companion object {
        /** Порядок групп на карте (роутер рисуется отдельно). */
        val groupOrder = listOf(NETWORK, COMPUTER, SERVER, PHONE, PRINTER, CAMERA, MEDIA, IOT, OTHER)
        fun parse(s: String?): DeviceKind? = entries.firstOrNull { it.key == s?.lowercase() }
    }
}

/** Определение типа устройства по шлюзу, открытым портам, имени и производителю. */
object DeviceClassifier {
    val probePorts = listOf(22, 80, 443, 445, 554, 631, 3389, 5000, 9100)

    data class Input(
        val mac: String?, val vendor: String, val hostname: String,
        val isGateway: Boolean = false, val isSelf: Boolean = false, val ports: Set<Int> = emptySet(),
    )

    private fun String.has(vararg words: String) = words.any { contains(it) }

    fun classify(d: Input): Pair<DeviceKind, String> {
        if (d.isGateway) return DeviceKind.ROUTER to "шлюз по умолчанию"
        if (d.isSelf) return DeviceKind.PHONE to "это устройство"
        val p = d.ports
        if (9100 in p || 631 in p) return DeviceKind.PRINTER to "порт печати ${if (9100 in p) 9100 else 631}"
        if (554 in p) return DeviceKind.CAMERA to "порт RTSP 554"

        val h = d.hostname.lowercase()
        if (h.isNotEmpty()) {
            val why = "имя ${d.hostname}"
            if (h.has("iphone", "ipad", "android", "galaxy", "redmi", "pixel", "phone", "honor-", "huawei-", "oppo", "realme", "poco")) return DeviceKind.PHONE to why
            if (h.has("printer", "print", "epson", "canon", "brother", "kyocera", "xerox", "laserjet", "deskjet", "officejet")) return DeviceKind.PRINTER to why
            if (h.has("appletv", "apple-tv", "bravia", "webos", "chromecast", "roku", "firetv", "androidtv", "android-tv", "-tv", "tv-", "smarttv", "homepod", "playstation", "xbox"))
                return DeviceKind.MEDIA to why
            if (h.has("cam", "ipc", "nvr", "dvr")) return DeviceKind.CAMERA to why
            if (h.has("nas", "synology", "diskstation", "qnap", "server", "srv")) return DeviceKind.SERVER to why
            if (h.has("macbook", "imac", "mac-mini", "macmini", "mac-pro", "desktop-", "laptop", "notebook", "-pc", "pc-", "workstation")) return DeviceKind.COMPUTER to why
            if (h.has("router", "switch", "-ap", "ap-", "mikrotik", "keenetic", "unifi", "deco")) return DeviceKind.NETWORK to why
        }

        val v = d.vendor.lowercase()
        if (v.isNotEmpty()) {
            val why = "производитель ${d.vendor}"
            val rules = listOf(
                DeviceKind.CAMERA to listOf("hikvision", "dahua", "ezviz", "uniview", "axis communications", "reolink", "vivotek", "samsung techwin", "hanwha"),
                DeviceKind.PRINTER to listOf("canon", "seiko epson", "brother industries", "kyocera", "xerox", "ricoh", "lexmark", "konica"),
                DeviceKind.SERVER to listOf("synology", "qnap", "western digital", "buffalo"),
                DeviceKind.IOT to listOf("espressif", "tuya", "shelly", "signify", "philips lighting", "itead", "lumi united", "sonoff"),
                DeviceKind.MEDIA to listOf("roku", "sonos", "sony interactive", "nintendo", "amazon technologies", "google", "lg electronics", "sony"),
                DeviceKind.PHONE to listOf("huawei device", "xiaomi communications", "beijing xiaomi mobile", "guangdong oppo", "vivo mobile", "oneplus",
                    "honor device", "realme", "motorola", "lenovo mobile", "hmd global", "zte"),
                DeviceKind.NETWORK to listOf("routerboard", "mikrotik", "ubiquiti", "tp-link", "keenetic", "zyxel", "netgear", "d-link", "tenda", "mercusys",
                    "cisco", "juniper", "fortinet", "ruckus", "sagemcom", "huawei technologies", "aruba", "edimax", "cudy", "linksys"),
                DeviceKind.COMPUTER to listOf("intel", "dell", "lenovo", "hewlett packard", "hp inc", "microsoft", "micro-star", "asrock", "giga-byte", "gigabyte",
                    "asustek", "hon hai", "azurewave", "liteon", "universal global scientific", "realtek", "raspberry pi", "vmware",
                    "parallels", "framework computer", "apple"),
            )
            for ((kind, words) in rules) {
                if (words.none { v.contains(it) }) continue
                if (kind == DeviceKind.MEDIA && v.contains("lg electronics (mobile")) return DeviceKind.PHONE to why
                return kind to why
            }
            if (v.contains("samsung")) return (if (h.contains("tv")) DeviceKind.MEDIA else DeviceKind.PHONE) to why
        }

        if (3389 in p || 445 in p || 22 in p) return DeviceKind.COMPUTER to "открыт порт ${if (3389 in p) 3389 else if (445 in p) 445 else 22}"
        if (62078 in p) return DeviceKind.PHONE to "порт 62078 (iPhone / iPad)"
        if (5000 in p) return DeviceKind.SERVER to "порт 5000"
        if (d.mac != null && Oui.isLocallyAdministered(d.mac)) return DeviceKind.PHONE to "частный MAC: обычно телефон или ноутбук"
        return DeviceKind.OTHER to "не удалось определить"
    }
}
