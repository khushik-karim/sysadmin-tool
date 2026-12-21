using Material.Icons;

namespace SysAdminTool.Core;

/// <summary>Тип устройства в локальной сети: для карты сети и инвентаризации (как в macOS-версии).</summary>
public enum DeviceKind { Router, Network, Computer, Server, Phone, Printer, Camera, Media, Iot, Other }

public static class DeviceKinds
{
    public static readonly DeviceKind[] All = Enum.GetValues<DeviceKind>();

    /// <summary>Порядок групп на карте (роутер рисуется отдельно).</summary>
    public static readonly DeviceKind[] GroupOrder =
        [DeviceKind.Network, DeviceKind.Computer, DeviceKind.Server, DeviceKind.Phone, DeviceKind.Printer, DeviceKind.Camera, DeviceKind.Media, DeviceKind.Iot, DeviceKind.Other];

    public static string Title(this DeviceKind k) => k switch
    {
        DeviceKind.Router => "Роутер", DeviceKind.Network => "Сетевое оборудование", DeviceKind.Computer => "Компьютеры",
        DeviceKind.Server => "Серверы и NAS", DeviceKind.Phone => "Телефоны и планшеты", DeviceKind.Printer => "Принтеры",
        DeviceKind.Camera => "Камеры", DeviceKind.Media => "ТВ и медиа", DeviceKind.Iot => "Умный дом", _ => "Прочее",
    };

    /// <summary>Название в единственном числе — для выбора типа вручную.</summary>
    public static string Single(this DeviceKind k) => k switch
    {
        DeviceKind.Router => "Роутер", DeviceKind.Network => "Сетевое устройство", DeviceKind.Computer => "Компьютер",
        DeviceKind.Server => "Сервер или NAS", DeviceKind.Phone => "Телефон или планшет", DeviceKind.Printer => "Принтер",
        DeviceKind.Camera => "Камера", DeviceKind.Media => "ТВ или медиа", DeviceKind.Iot => "Умный дом", _ => "Прочее",
    };

    public static MaterialIconKind Icon(this DeviceKind k) => k switch
    {
        DeviceKind.Router => MaterialIconKind.RouterWireless, DeviceKind.Network => MaterialIconKind.Lan,
        DeviceKind.Computer => MaterialIconKind.Monitor, DeviceKind.Server => MaterialIconKind.Nas,
        DeviceKind.Phone => MaterialIconKind.Cellphone, DeviceKind.Printer => MaterialIconKind.Printer,
        DeviceKind.Camera => MaterialIconKind.Cctv, DeviceKind.Media => MaterialIconKind.Television,
        DeviceKind.Iot => MaterialIconKind.LightbulbOutline, _ => MaterialIconKind.HelpCircleOutline,
    };

    /// <summary>Тип из сохранённой строки ("phone" и т. п.); null — определять автоматически.</summary>
    public static DeviceKind? Parse(string? s) =>
        s != null && Enum.TryParse<DeviceKind>(s, ignoreCase: true, out var k) ? k : null;

    public static string Key(this DeviceKind k) => k.ToString().ToLowerInvariant();
}

/// <summary>Определение типа устройства по шлюзу, открытым портам, имени и производителю.</summary>
public static class DeviceClassifier
{
    public static readonly int[] ProbePorts = [22, 80, 443, 445, 554, 631, 3389, 5000, 9100];

    public sealed record Input(string Mac, string Vendor, string Hostname, bool IsGateway = false, bool IsSelf = false, IReadOnlySet<int>? Ports = null);

    static bool Has(string s, params string[] words) => words.Any(s.Contains);

    public static (DeviceKind Kind, string Reason) Classify(Input d)
    {
        if (d.IsGateway) return (DeviceKind.Router, "шлюз по умолчанию");
        if (d.IsSelf) return (DeviceKind.Computer, "этот компьютер");

        var p = d.Ports ?? new HashSet<int>();
        if (p.Contains(9100) || p.Contains(631)) return (DeviceKind.Printer, $"порт печати {(p.Contains(9100) ? 9100 : 631)}");
        if (p.Contains(554)) return (DeviceKind.Camera, "порт RTSP 554");

        var h = d.Hostname.ToLowerInvariant();
        if (h.Length > 0)
        {
            var why = $"имя {d.Hostname}";
            if (Has(h, "iphone", "ipad", "android", "galaxy", "redmi", "pixel", "phone", "honor-", "huawei-", "oppo", "realme", "poco")) return (DeviceKind.Phone, why);
            if (Has(h, "printer", "print", "epson", "canon", "brother", "kyocera", "xerox", "laserjet", "deskjet", "officejet")) return (DeviceKind.Printer, why);
            if (Has(h, "appletv", "apple-tv", "bravia", "webos", "chromecast", "roku", "firetv", "androidtv", "android-tv", "-tv", "tv-", "smarttv", "homepod", "playstation", "xbox"))
                return (DeviceKind.Media, why);
            if (Has(h, "cam", "ipc", "nvr", "dvr")) return (DeviceKind.Camera, why);
            if (Has(h, "nas", "synology", "diskstation", "qnap", "server", "srv")) return (DeviceKind.Server, why);
            if (Has(h, "macbook", "imac", "mac-mini", "macmini", "mac-pro", "desktop-", "laptop", "notebook", "-pc", "pc-", "workstation")) return (DeviceKind.Computer, why);
            if (Has(h, "router", "switch", "-ap", "ap-", "mikrotik", "keenetic", "unifi", "deco")) return (DeviceKind.Network, why);
        }

        var v = d.Vendor.ToLowerInvariant();
        if (v.Length > 0)
        {
            var why = $"производитель {d.Vendor}";
            (DeviceKind, string[])[] rules =
            [
                (DeviceKind.Camera, ["hikvision", "dahua", "ezviz", "uniview", "axis communications", "reolink", "vivotek", "samsung techwin", "hanwha"]),
                (DeviceKind.Printer, ["canon", "seiko epson", "brother industries", "kyocera", "xerox", "ricoh", "lexmark", "konica"]),
                (DeviceKind.Server, ["synology", "qnap", "western digital", "buffalo"]),
                (DeviceKind.Iot, ["espressif", "tuya", "shelly", "signify", "philips lighting", "itead", "lumi united", "sonoff"]),
                (DeviceKind.Media, ["roku", "sonos", "sony interactive", "nintendo", "amazon technologies", "google", "lg electronics", "sony"]),
                (DeviceKind.Phone, ["huawei device", "xiaomi communications", "beijing xiaomi mobile", "guangdong oppo", "vivo mobile", "oneplus",
                    "honor device", "realme", "motorola", "lenovo mobile", "hmd global", "zte"]),
                (DeviceKind.Network, ["routerboard", "mikrotik", "ubiquiti", "tp-link", "keenetic", "zyxel", "netgear", "d-link", "tenda", "mercusys",
                    "cisco", "juniper", "fortinet", "ruckus", "sagemcom", "huawei technologies", "aruba", "edimax", "cudy", "linksys"]),
                (DeviceKind.Computer, ["intel", "dell", "lenovo", "hewlett packard", "hp inc", "microsoft", "micro-star", "asrock", "giga-byte", "gigabyte",
                    "asustek", "hon hai", "azurewave", "liteon", "universal global scientific", "realtek", "raspberry pi", "vmware",
                    "parallels", "framework computer", "apple"]),
            ];
            foreach (var (kind, words) in rules)
            {
                if (!Has(v, words)) continue;
                if (kind == DeviceKind.Media && v.Contains("lg electronics (mobile")) return (DeviceKind.Phone, why);
                return (kind, why);
            }
            if (v.Contains("samsung")) return (h.Contains("tv") ? DeviceKind.Media : DeviceKind.Phone, why);
        }

        if (p.Contains(3389) || p.Contains(445) || p.Contains(22))
            return (DeviceKind.Computer, $"открыт порт {(p.Contains(3389) ? 3389 : p.Contains(445) ? 445 : 22)}");
        if (p.Contains(5000)) return (DeviceKind.Server, "порт 5000");
        if (Oui.IsLocallyAdministered(d.Mac)) return (DeviceKind.Phone, "частный MAC: обычно телефон или ноутбук");
        return (DeviceKind.Other, "не удалось определить");
    }
}
