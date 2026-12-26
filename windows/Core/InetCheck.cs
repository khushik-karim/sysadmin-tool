namespace SysAdminTool.Core;

/// <summary>
/// Выводы диагностики «Не работает интернет»: из собранных фактов — цепочка проверок и одна причина.
/// Та же логика и те же тексты в Sources/…/Core/InetCheck.swift и android/…/core/InetCheck.kt.
/// </summary>
public static class Inet
{
    public enum St { Ok, Warn, Bad, Skip, Wait }
    public enum Site { Fail, Cert, Ok }
    public sealed record Step(string Title, St State, string Text);
    public sealed record Verdict(St State, string Title, string Text, List<string> Advice);

    public sealed class Facts
    {
        // Подключение
        public bool Link, Wifi, Cell, WifiOff, Airplane, V6, Vpn;
        public string Name = "", Ip = "", Gateway = "", Proxy = "", PrivateDns = "";
        public int? Rssi;
        // Роутер
        public bool GwDone, GwAlive; public double? GwMs; public double GwLoss;
        // Интернет по IP-адресам; NetLoss = null — на ping никто не отвечает
        public bool NetDone; public List<string> NetOk = []; public double? NetMs, NetLoss;
        // DNS: ответы серверов системы, разбор имени самой системой, публичный сервер напрямую
        public bool DnsDone, Resolve, Pub; public List<(string Ip, double? Ms)> Dns = [];
        // Сайты: Clean — пришёл ожидаемый ответ по HTTP, Portal — чужой ответ; Sys — через настройки системы, Direct — мимо прокси
        public bool WebDone, Clean; public string Portal = ""; public Site Sys, Direct; public double? Skew;

        public bool NoIp => (Ip.Length == 0 || Ip.StartsWith("169.254.")) && !V6;
        public bool NetUp => NetOk.Count > 0 || NetMs != null;
        public List<string> DnsDead => Dns.Where(d => d.Ms == null).Select(d => d.Ip).ToList();
        public double? DnsBest => Dns.Min(d => d.Ms);
        public bool DnsUp => Resolve && (Dns.Count == 0 || DnsDead.Count < Dns.Count || PrivateDns.Length > 0);
        public bool Captive => !Clean && Portal.Length > 0;
        public bool ClockOff => Math.Abs(Skew ?? 0) > 300;
        public bool Done => !Link || NoIp || (GwDone && NetDone && DnsDone && WebDone);
        public Facts Copy() { var f = (Facts)MemberwiseClone(); f.NetOk = [.. NetOk]; f.Dns = [.. Dns]; return f; }
    }

    const string Dev = "Компьютер", DevLow = "компьютер", DevAt = "на компьютере", DevIns = "компьютером";
    static readonly string[] Titles = ["Подключение", "Адрес", "Роутер", "Интернет", "DNS", "Страница входа", "Сайты", "Дата и время"];

    static string Ms(double v) => v < 10 ? $"{v.F(1)} мс" : $"{v.F(0)} мс";

    static string SkewText(double s)
    {
        var a = (long)Math.Abs(s); var t = a >= 172_800 ? $"{a / 86400} д" : a >= 7200 ? $"{a / 3600} ч" : $"{a / 60} мин";
        return s > 0 ? $"спешат на {t}" : $"отстают на {t}";
    }

    public static List<Step> Steps(Facts f)
    {
        var r = new List<Step>();
        void Add(St st, string t) => r.Add(new Step(Titles[r.Count], st, t));
        List<Step> Rest(St st = St.Skip, string t = "не проверялось") { while (r.Count < Titles.Length) Add(st, t); return r; }
        const string wait = "проверяю…";

        if (!f.Link) { Add(St.Bad, f.Airplane ? "включён режим полёта" : f.WifiOff ? "Wi-Fi выключен" : "сеть не подключена"); return Rest(); }
        var weak = f.Rssi < -75;
        Add(weak ? St.Warn : St.Ok, f.Name + (f.Rssi is { } db ? $", сигнал {db} dBm" + (weak ? " — слабый" : "") : "") + (f.Vpn ? ", включён VPN" : ""));
        if (f.NoIp) { Add(St.Bad, f.Ip.Length == 0 ? "адреса нет" : $"{f.Ip} — {DevLow} назначил его себе сам"); return Rest(); }
        Add(St.Ok, f.Ip.Length == 0 ? "только IPv6" : f.Ip);

        if (f.Cell) Add(St.Skip, "в мобильной сети не нужен");
        else if (f.Gateway.Length == 0) { if (f.NetDone) Add(f.NetUp || f.Sys == Site.Ok ? St.Skip : St.Bad, "шлюз не указан"); else Add(St.Wait, wait); }
        else if (!f.GwDone) Add(St.Wait, wait);
        else if (f.GwMs is { } m) Add(f.GwLoss >= 20 || m > 100 ? St.Warn : St.Ok, $"{f.Gateway} отвечает за {Ms(m)}" + (f.GwLoss > 0 ? $", потери {f.GwLoss.F(0)} %" : ""));
        else if (f.GwAlive) Add(St.Ok, $"{f.Gateway} работает, на ping не отвечает");
        else if (!f.NetDone) Add(St.Wait, wait);
        else Add(f.NetUp ? St.Skip : St.Bad, f.NetUp ? $"{f.Gateway} не отвечает, но связь через него есть" : $"{f.Gateway} не отвечает");

        if (!f.NetDone) Add(St.Wait, wait);
        else if (!f.NetUp) Add(f.Sys == Site.Ok ? St.Skip : St.Bad, f.Sys == Site.Ok ? "напрямую адреса не отвечают, но сайты открываются" : "ни один адрес в интернете не отвечает");
        else
        {
            double loss = f.NetLoss ?? 0; var slow = (f.NetMs ?? 0) > 250;
            Add(loss >= 20 || slow ? St.Warn : St.Ok, "связь есть" + (f.NetMs is { } n ? $", задержка {Ms(n)}" : "") + (loss > 0 ? $", потери {loss.F(0)} %" : ""));
        }

        if (!f.DnsDone) Add(St.Wait, wait);
        else
        {
            var list = string.Join(", ", f.Dns.Select(d => $"{d.Ip} — " + (d.Ms is { } v ? Ms(v) : "не отвечает")));
            var st = !f.DnsUp ? (f.Sys == Site.Ok ? St.Warn : St.Bad) : f.DnsDead.Count > 0 || (f.DnsBest ?? 0) > 500 ? St.Warn : St.Ok;
            Add(st, (f.DnsUp ? "имена сайтов находятся" : f.Sys == Site.Ok ? "серверы не ответили" : "имена сайтов не находятся") + (list.Length == 0 ? "" : $": {list}") + (f.PrivateDns.Length == 0 ? "" : $"; частный DNS {f.PrivateDns}"));
        }

        if (!f.WebDone) return Rest(St.Wait, wait);
        Add(f.Captive ? (f.Sys == Site.Ok ? St.Warn : St.Bad) : f.Clean ? St.Ok : St.Skip, f.Captive ? $"вместо сайта открывается {f.Portal}" : f.Clean ? "не требуется" : "проверить не удалось");
        Add(f.Sys == Site.Ok ? St.Ok : St.Bad, f.Sys == Site.Ok ? "открываются" : f.Sys == Site.Cert ? "ошибка сертификата" : f.Direct == Site.Ok ? $"открываются только мимо прокси {f.Proxy}" : "не открываются");
        Add(f.Skew == null ? St.Skip : f.ClockOff ? St.Bad : St.Ok, f.Skew is { } s ? (f.ClockOff ? $"часы {SkewText(s)}" : "верные") : "сверить не с чем");
        return r;
    }

    /// <summary>Одна причина. Порядок важен: сначала то, без чего остальное не работает.</summary>
    public static Verdict? Conclude(Facts f)
    {
        static Verdict Bad(string title, string text, params string[] advice) => new(St.Bad, title, text, [.. advice]);
        if (!f.Done) return null;
        if (!f.Link)
        {
            if (f.Airplane) return Bad("Включён режим полёта", "Пока он включён, сети нет.", "Выключите режим полёта.", "Если сеть не появилась сама, включите Wi-Fi или мобильный интернет.");
            if (f.WifiOff) return Bad("Wi-Fi выключен", "Кабель тоже не подключён, поэтому сети нет.", "Включите Wi-Fi и выберите свою сеть.", "Если сеть проводная, проверьте кабель с обеих сторон.");
            return Bad("Нет подключения к сети", $"{Dev} не подключён ни к Wi-Fi, ни к другой сети.", "Выберите свою сеть Wi-Fi и проверьте пароль.", "Если сети нет в списке, проверьте, включён ли роутер, и подойдите ближе.", "Если сеть проводная, проверьте кабель с обеих сторон.");
        }
        if (f.NoIp)
            return Bad("Роутер не выдал адрес", $"{Dev} подключён ({f.Name}), но не получил адрес в сети.", "Отключитесь от сети и подключитесь снова.", "Перезагрузите роутер: выключите его из розетки на 30 секунд.", "Если не помогло, проверьте на роутере, включён ли DHCP и не закончились ли свободные адреса.");
        if (f.Sys == Site.Ok) return Working(f);
        if (f.Captive)
            return Bad("Сеть требует входа", $"Вместо обычного сайта открывается страница {f.Portal}. Так бывает в гостиницах и кафе, а дома — когда провайдер отключил доступ, например, за неоплату.", "Откройте в браузере http://neverssl.com — появится страница входа или сообщение провайдера.", "Войдите, примите условия или пополните счёт.", "Если страница не открывается, выключите VPN и попробуйте ещё раз.");
        if (!f.NetUp)
        {
            if (f.Vpn) return Bad("Интернет не работает через VPN", "Трафик идёт через VPN, и ни один адрес не отвечает." + (f.GwAlive ? " Роутер при этом работает." : ""), "Выключите VPN и повторите проверку.", "Если без VPN всё работает, смените сервер VPN или обратитесь в его поддержку.");
            if (f.Cell) return Bad("Мобильный интернет не работает", "Телефон в сети оператора, но данные не проходят.", "Включите и выключите режим полёта.", "Проверьте баланс и остаток трафика.", "Если вы в роуминге, разрешите передачу данных в роуминге.", "Если не помогло, обратитесь к оператору.");
            if (f.Gateway.Length == 0) return Bad("Не указан шлюз", $"Адрес есть ({f.Ip}), но {DevLow} не знает, через какое устройство выходить в интернет.", "Если адрес задан вручную, переключите настройки сети на автоматические (DHCP).", "Если они уже автоматические, перезагрузите роутер.");
            if (!f.GwAlive) return Bad("Роутер не отвечает", $"{Dev} подключён ({f.Name}), но роутер {f.Gateway} не отвечает.", "Перезагрузите роутер: выключите его из розетки на 30 секунд и подождите 2–3 минуты.", f.Wifi ? "Отключитесь от Wi-Fi и подключитесь снова, лучше ближе к роутеру." : "Проверьте кабель до роутера или замените его.", $"Если адрес {DevAt} задан вручную, переключите настройки сети на автоматические (DHCP).");
            return Bad("Нет интернета от провайдера", $"Роутер {f.Gateway} работает, но за ним связи нет: не отвечает ни один адрес в интернете.", "Проверьте кабель провайдера в порту WAN (Internet) роутера и индикатор на нём.", "Перезагрузите роутер и подождите 2–3 минуты.", "Проверьте баланс и нет ли аварии у провайдера.", "Если не помогло, позвоните провайдеру и скажите: «Роутер доступен, внешние адреса не отвечают».");
        }
        if (!f.DnsUp)
        {
            if (f.PrivateDns.Length > 0 && (f.Pub || f.DnsDead.Count < f.Dns.Count))
                return Bad("Не работает частный DNS", $"Интернет есть, но сервер имён {f.PrivateDns}, заданный в настройках, не отвечает. Поэтому сайты не открываются.", "Откройте настройки сети, раздел «Частный DNS» или «Персональный DNS-сервер».", "Выберите «Автоматически» или «Отключить».");
            if (f.Pub)
            {
                var who = f.DnsDead.Count == 0 ? "Система не может найти имена сайтов" : $"Серверы имён ({string.Join(", ", f.DnsDead)}) не отвечают";
                var v = Bad("Не работает DNS", $"Интернет есть, но адреса сайтов не находятся. {who}, а публичный сервер отвечает.", "Впишите в настройках сети DNS-серверы 1.1.1.1 и 8.8.8.8.", "Если DNS раздаёт роутер, перезагрузите его или смените DNS в его настройках.");
                if (f.Vpn) v.Advice.Add("Выключите VPN и повторите проверку: он может подменять DNS.");
                return v;
            }
            return Bad("DNS заблокирован", "Связь с интернетом есть, но не отвечают ни ваши серверы имён, ни публичные.", "Выключите VPN, антивирус и брандмауэр и повторите проверку.", "Перезагрузите роутер.", "Если не помогло, узнайте у провайдера или администратора сети, не блокируют ли они DNS.");
        }
        if (f.ClockOff && (f.Sys == Site.Cert || f.Direct == Site.Cert))
            return Bad("Неверные дата и время", $"Часы {DevAt} {SkewText(f.Skew ?? 0)}. Из-за этого сертификаты сайтов считаются недействительными, и сайты не открываются.", "Включите автоматическую установку даты и времени в настройках.", "Проверьте часовой пояс.", "Если часы сбиваются после каждого выключения, пора менять батарейку на материнской плате.");
        if (f.Direct == Site.Ok)
            return Bad("Мешает прокси", $"Напрямую сайты открываются, а через прокси из настроек системы{(f.Proxy.Length == 0 ? "" : $" ({f.Proxy})")} — нет.", "Отключите прокси в настройках сети.", "Если прокси нужен для работы, узнайте у администратора, работает ли он.", $"Если вы его не настраивали, проверьте {DevLow} антивирусом.");
        if (f.Sys == Site.Cert)
            return Bad("Подменяются сертификаты сайтов", "Сайты отвечают, но с чужим сертификатом. Обычно это антивирус, фильтр в рабочей сети или вход в публичный Wi-Fi, реже — перехват трафика.", "Не вводите пароли и данные карт в этой сети.", "Выключите проверку HTTPS в антивирусе и VPN и повторите проверку.", "Проверьте другую сеть, например, мобильный интернет. Если там всё работает, дело в этой сети.");
        return Bad("Сайты заблокированы", "Интернет и DNS работают, но сайты не открываются: соединения не проходят.", "Выключите VPN, антивирус и брандмауэр и повторите проверку.", "Перезагрузите роутер.", "Проверьте другую сеть. Если там всё работает, обратитесь к провайдеру или администратору этой сети.");
    }

    static Verdict Working(Facts f)
    {
        List<string> w = [], a = [];
        if (f.GwMs is { } g && (f.GwLoss >= 20 || g > 100))
        {
            w.Add($"Связь между {DevIns} и роутером плохая: " + (f.GwLoss >= 20 ? $"теряется {f.GwLoss.F(0)} % пакетов." : $"ответ идёт {Ms(g)}."));
            a.Add(f.Wifi ? "Подойдите ближе к роутеру или перейдите на 5 ГГц. Инструмент «Помехи Wi-Fi» покажет, что мешает." : "Замените кабель до роутера или включите его в другой порт.");
        }
        else if (f.NetLoss is { } l and >= 20)
        {
            w.Add($"Теряется {l.F(0)} % пакетов " + (f.Cell ? "в сети оператора." : "за роутером, на стороне провайдера."));
            a.Add(f.Cell ? "Перейдите туда, где связь лучше, или включите и выключите режим полёта." : "Запустите MTR до 1.1.1.1 и покажите результат провайдеру.");
        }
        else if (f.NetMs is { } n and > 250)
        {
            w.Add($"Большая задержка: {Ms(n)}.");
            a.Add(f.Vpn ? "Выключите VPN или выберите сервер ближе." : "Проверьте, не занят ли канал загрузками. Помогут «Тест скорости» и MTR.");
        }
        if (f.Rssi < -75 && (a.Count == 0 || f.GwLoss < 20)) { w.Add($"Слабый сигнал Wi-Fi: {f.Rssi} dBm."); a.Add("Подойдите ближе к роутеру или переставьте его."); }
        // Сайты могут ещё открываться по сохранённым адресам. Через прокси имена ищет он сам, там это не помеха.
        if (!f.DnsUp && f.DnsDead.Count > 0 && f.Proxy.Length == 0 && f.DnsDead.Count == f.Dns.Count)
        {
            w.Add($"DNS-серверы {string.Join(", ", f.DnsDead)} не отвечают, поэтому часть сайтов может не открываться."); a.Add("Впишите в настройках сети DNS-серверы 1.1.1.1 и 8.8.8.8.");
        }
        else if (f.DnsDead.Count > 0 && f.DnsDead.Count < f.Dns.Count)
        {
            w.Add($"Не отвечает DNS-сервер {string.Join(", ", f.DnsDead)}, поэтому сайты могут открываться с задержкой."); a.Add("Уберите его из настроек сети или замените на 1.1.1.1.");
        }
        else if (f.DnsBest is { } m and > 500) { w.Add($"DNS отвечает медленно: {Ms(m)}."); a.Add("Попробуйте DNS-серверы 1.1.1.1 и 8.8.8.8."); }
        if (f.ClockOff) { w.Add($"Часы {DevAt} {SkewText(f.Skew!.Value)}: часть сайтов и программ может не работать."); a.Add("Включите автоматическую установку даты и времени."); }
        if (w.Count > 0) return new Verdict(St.Warn, "Интернет работает, но есть проблемы", string.Join(' ', w), a);
        a = ["Если не открывается один сайт, проверьте его инструментом «HTTP / SSL»: скорее всего, дело в самом сайте.", "Если всё открывается медленно, запустите «Тест скорости»."];
        if (f.Vpn) a.Add("Если не работают отдельные сайты или программы, выключите VPN и проверьте снова.");
        return new Verdict(St.Ok, "Интернет работает", "Сайты открываются, неполадок не видно." + (f.Vpn ? " Трафик идёт через VPN." : ""), a);
    }
}
