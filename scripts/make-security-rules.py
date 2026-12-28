#!/usr/bin/env python3
"""Правила «Проверки безопасности», общие для macOS, Windows и Android.

Запуск: python3 scripts/make-security-rules.py -> Resources/security/security.json

Уровни: 2 — опасно, 1 — внимание, 0 — к сведению.
Настройки перед проверкой раскладываются в плоские строки «раздел | команда». Правило срабатывает, если
only нашлось (или не задано), unless не нашлось, а find нашлось (или не задано). Регистр не важен.
Выражения должны работать в ICU, .NET и Java одинаково.
"""
import json, os, re

def port(p, level, title, advice, **k): return dict(port=p, level=level, title=title, advice=advice, **k)
def hit(level, title, advice): return dict(level=level, title=title, advice=advice)
DB = "Разрешите подключение только с серверов, которым нужна база, и закройте порт брандмауэром для остальных."
def http(path): return f"GET {path} HTTP/1.0\r\n\r\n"

ports = [
    port(21, 1, "Открыт FTP", "FTP передаёт пароль и файлы без шифрования. Замените на SFTP или отключите."),
    port(22, None, "", "", expect=r"^SSH-1\.", hit=hit(2, "SSH старой версии 1", "Протокол SSH 1 взломан. Включите только версию 2 или обновите прошивку.")),
    port(23, 2, "Открыт Telnet", "Telnet передаёт пароль открытым текстом. Отключите его и управляйте по SSH."),
    port(513, 1, "Открыт rlogin", "Устаревший вход без шифрования. Отключите службу и используйте SSH."),
    port(514, 1, "Открыт rsh", "Устаревший удалённый запуск команд без шифрования. Отключите службу и используйте SSH."),
    port(873, 0, "Открыт rsync", "Проверьте, что для папок задан пароль и доступ разрешён только нужным адресам."),
    port(1433, 1, "База MS SQL доступна из сети", DB),
    port(1521, 1, "База Oracle доступна из сети", DB),
    port(1883, 0, "MQTT без шифрования", "Датчики и умный дом передают данные открытым текстом. По возможности включите TLS (порт 8883).",
         send="\x10\x0c\x00\x04MQTT\x04\x02\x00\x3c\x00\x00", expect=r"^\x20\x02[\x00\x01]\x00",
         hit=hit(2, "MQTT пускает без пароля", "Любой в сети может читать данные и управлять устройствами. Задайте пароль и запретите анонимный вход.")),
    port(2049, 0, "Открыт NFS", "Проверьте, что папки отданы только нужным адресам, а не всей сети."),
    port(2375, 1, "Открыт порт Docker без TLS", "Закройте порт 2375 или включите TLS с проверкой сертификата.", send=http("/version"), expect=r"ApiVersion",
         hit=hit(2, "Docker управляется без пароля", "Любой в сети получает полные права на этом сервере. Срочно закройте порт 2375 или включите TLS с проверкой сертификата.")),
    port(3306, 1, "База MySQL доступна из сети", DB),
    port(3389, 0, "Открыт удалённый рабочий стол (RDP)", "Разрешите RDP только с компьютеров администраторов, включите проверку подлинности на уровне сети (NLA). Не открывайте его в интернет."),
    port(4786, 2, "Открыт Cisco Smart Install", "Через него можно забрать и заменить настройки коммутатора без пароля. Выполните no vstack."),
    port(5432, 1, "База PostgreSQL доступна из сети", DB),
    port(5555, 1, "Похоже, открыта отладка Android (ADB)", "Через неё можно управлять устройством. Выключите «Отладку по Wi-Fi» в параметрах разработчика."),
    port(5900, 1, "Открыт VNC", "VNC слабо защищён. Разрешите его только с нужных адресов или включайте через VPN либо SSH.",
         send="RFB 003.008\n", expect=r"^RFB 003\.\d{3}\n[\x01-\x20][\s\S]*\x01",
         hit=hit(2, "VNC пускает без пароля", "Любой в сети видит экран и управляет компьютером. Задайте пароль или отключите VNC.")),
    port(5985, 0, "Открыто удалённое управление Windows (WinRM)", "Если оно не нужно, отключите. Если нужно, разрешите только с адресов администраторов."),
    port(6379, 1, "База Redis доступна из сети", DB, send="PING\r\n", expect=r"^\+PONG",
         hit=hit(2, "Redis отвечает без пароля", "Через открытый Redis можно захватить сервер. Задайте пароль (requirepass) и закройте порт для сети.")),
    port(7547, 0, "Открыто удалённое управление провайдера (TR-069)", "Обычно им пользуется провайдер. Если роутер ваш, отключите TR-069 (CWMP) в его настройках."),
    port(9200, 1, "Elasticsearch доступен из сети", DB, send=http("/"), expect=r"cluster_name",
         hit=hit(2, "Elasticsearch отвечает без пароля", "Любой в сети может читать и удалять данные. Включите вход по паролю и закройте порт.")),
    port(11211, 1, "Memcached доступен из сети", DB, send="version\r\n", expect=r"^VERSION ",
         hit=hit(2, "Memcached отвечает без пароля", "Любой в сети может читать данные из кэша. Оставьте доступ только с самого сервера (-l 127.0.0.1).")),
    port(27017, 1, "База MongoDB доступна из сети", DB + " Проверьте, что включён вход по паролю."),
]
web = dict(ports=[80, 81, 8000, 8080, 8081, 8888], level=1, title="Страница входа без шифрования",
           advice="Пароль уходит по сети открытым текстом. Включите на устройстве HTTPS и отключите вход по HTTP.")
snmp = [
    dict(community="public", level=1, title="SNMP отвечает на строку public", advice="Любой в сети видит сведения об устройстве. Задайте свою строку доступа, разрешите SNMP только с адреса мониторинга или отключите."),
    dict(community="private", level=2, title="SNMP отвечает на строку private", advice="Эта стандартная строка часто разрешает менять настройки. Смените её или отключите SNMP."),
]

R = []
def rule(kinds, id, level, title, advice, find=None, only=None, unless=None):
    r = dict(id=id, kinds=kinds.split(), level=level, title=title, advice=advice)
    for k, v in (("find", find), ("only", only), ("unless", unless)):
        if v: re.compile(v); r[k] = v
    R.append(r)
TEL = "Включён Telnet"; TELA = "Telnet передаёт пароль открытым текстом. "
COM = "Стандартная строка SNMP"; COMA = "Строку public или private пробуют первой. Задайте свою и ограничьте адреса, а лучше перейдите на SNMPv3."
RW = "SNMP разрешает менять настройки"; RWA = "Оставьте для SNMP только чтение."
ANY = "Вход на устройство не ограничен по адресам"

# MikroTik: /export показывает только то, что отличается от заводского, а службы на заводе включены.
svc = lambda s: rf"^/ip service \| set {s} (.*\s)?disabled=yes"
ros = r"^/(ip|interface|system)"
rule("mikrotik", "telnet", 2, TEL, TELA + "Выполните: /ip service set telnet disabled=yes", only=ros, unless=svc("telnet"))
rule("mikrotik", "ftp", 1, "Включён FTP", "FTP работает без шифрования. Выполните: /ip service set ftp disabled=yes", only=ros, unless=svc("ftp"))
rule("mikrotik", "http", 1, "Управление через веб без шифрования", "Пользуйтесь WinBox или HTTPS (www-ssl) и выполните: /ip service set www disabled=yes", only=ros, unless=svc("www"))
rule("mikrotik", "api", 0, "Включён API без шифрования", "Если API не нужен, выполните: /ip service set api disabled=yes", only=ros, unless=svc("api"))
drop = r"^/ip firewall filter \| add (?!.*disabled=yes)(?=.*action=(drop|reject))(?=.*chain=input)"
rule("mikrotik", "input", 2, "Нет правила, запрещающего вход на роутер", "В /ip firewall filter нет запрета в цепочке input, поэтому управление может быть видно из интернета. Разрешите нужное и добавьте последним правило drop для внешнего интерфейса.",
     only=r"^/ip firewall nat \| add (?!.*disabled=yes).*action=masquerade", unless=drop)
rule("mikrotik", "wan", 2, "Управление разрешено без ограничения по адресу", "Правило пускает на порт управления с любых адресов, возможно и из интернета. Укажите src-address-list или внутренний интерфейс, а извне заходите через VPN.",
     find=r"^/ip firewall filter \| add (?!.*disabled=yes)(?!.*src-address)(?!.*in-interface-list=LAN)(?!.*in-interface=\S*(bridge|vlan|lan))(?=.*action=accept)(?=.*chain=input).*[ ,]?dst-port=(\d+[,-])*(21|22|23|80|443|8291|8728|8729)(?!\d)")
rule("mikrotik", "dns", 1, "Роутер отвечает на DNS-запросы всем", "Без запрета в цепочке input его DNS могут использовать для атак. Закройте порт 53 со стороны интернета.",
     find=r"^/ip dns \| set .*allow-remote-requests=yes", unless=drop)
rule("mikrotik", "community", 2, COM, COMA, only=r"^/snmp \| set .*enabled=yes", unless=r"^/snmp community \| set .*name=(?!\"?(public|private)\"?(\s|$))")
rule("mikrotik", "rw", 2, RW, RWA, find=r"^/snmp community \| (add|set) .*write-access=yes", only=r"^/snmp \| set .*enabled=yes")
rule("mikrotik", "socks", 2, "Включён SOCKS-прокси", "Его часто включают взломщики. Если вы его не настраивали, проверьте роутер: пользователей, скрипты и расписание. Отключить: /ip socks set enabled=no", find=r"^/ip socks \| set .*enabled=yes")
rule("mikrotik", "proxy", 1, "Включён веб-прокси", "Убедитесь, что он нужен и закрыт со стороны интернета. Отключить: /ip proxy set enabled=no", find=r"^/ip proxy \| set .*enabled=yes")
rule("mikrotik", "upnp", 1, "Включён UPnP", "Программы в сети сами открывают порты в интернет. Отключить: /ip upnp set enabled=no", find=r"^/ip upnp \| set .*enabled=yes")
rule("mikrotik", "pptp", 1, "Включён сервер PPTP", "Защита PPTP взломана. Перейдите на WireGuard, L2TP/IPsec или SSTP.", find=r"^/interface pptp-server server \| set .*enabled=yes")
rule("mikrotik", "old", 1, "Старая версия RouterOS", "В ней есть известные уязвимости. Сделайте копию настроек и обновите до свежей версии.", find=r"by RouterOS ([3-5]\.|6\.(\d|[1-3]\d|4[0-7])(?!\d))")

rule("cisco", "telnet", 2, TEL, TELA + "В line vty задайте: transport input ssh", find=r"^line vty .*\| transport input .*\b(telnet|all)\b")
rule("cisco", "nologin", 2, "Удалённый вход без пароля", "В line vty задайте login local или aaa и создайте пользователя с паролем.", find=r"^line vty .*\| no login$")
rule("cisco", "enable", 1, "Пароль enable хранится ненадёжно", "Замените enable password на enable secret.", find=r"^enable password ")
rule("cisco", "weakpw", 1, "Пароли легко расшифровать", "Пароли типов 0 и 7 восстанавливаются за секунду. Используйте username … secret.", find=r"^(username .* password |line .*\| password )")
rule("cisco", "plain", 1, "Пароли хранятся открытым текстом", "Включите service password-encryption, а для пользователей используйте secret.", find=r"^no service password-encryption")
rule("cisco", "community", 2, COM, COMA, find=r"^snmp-server community (public|private)( |$)")
rule("cisco", "rw", 2, RW, RWA, find=r"^snmp-server community \S+ (view \S+ )?RW( |$)")
rule("cisco", "http", 1, "Управление через веб без шифрования", "Выполните no ip http server. Если веб нужен, оставьте ip http secure-server.", find=r"^ip http server$")
rule("cisco", "ssh1", 2, "SSH старой версии 1", "Выполните ip ssh version 2.", find=r"^ip ssh version 1$")
rule("cisco", "small", 1, "Включены устаревшие службы", "Отключите finger и small-servers: они не нужны и помогают атакующему.", find=r"^(ip finger|service (finger|tcp-small-servers|udp-small-servers))")
rule("cisco", "timeout", 1, "Сеанс управления никогда не закрывается", "Забытым сеансом может воспользоваться другой человек. Задайте, например, exec-timeout 10 0.", find=r"^line .*\| exec-timeout 0( 0)?$")
rule("cisco", "acl", 0, ANY, "Разрешите управление только из сети администраторов: access-class в line vty.", only=r"^line vty ", unless=r"^line vty .*\| (ipv6 )?access-class ")

vty = r"^user-interface vty .*\| "
rule("huawei", "telnet", 2, TEL, TELA + "Выполните undo telnet server enable и в user-interface vty задайте protocol inbound ssh.", find=r"^(telnet (ipv6 )?server enable|user-interface vty .*\| protocol inbound (telnet|all))")
rule("huawei", "nologin", 2, "Удалённый вход без пароля", "В user-interface vty задайте authentication-mode aaa.", find=vty + r"authentication-mode none")
rule("huawei", "simple", 2, "Пароль хранится открытым текстом", "Задайте пароль заново с irreversible-cipher.", find=r"password simple ")
rule("huawei", "community", 2, COM, COMA, find=r"^snmp-agent community (read |write )?(simple )?(public|private)( |$)")
rule("huawei", "rw", 2, RW, RWA, find=r"^snmp-agent community write ")
rule("huawei", "snmpver", 0, "SNMP без шифрования", "Версии v1 и v2c передают строку доступа открытым текстом. По возможности оставьте только v3.", find=r"^snmp-agent sys-info version .*(v1|v2c|all)")
rule("huawei", "ftp", 1, "Включён FTP", "Выполните undo ftp server и используйте SFTP.", find=r"^ftp (ipv6 )?server enable")
rule("huawei", "http", 1, "Управление через веб без шифрования", "Выполните undo http server enable и оставьте только http secure-server.", find=r"^http server enable")
rule("huawei", "acl", 0, ANY, "Разрешите управление только из сети администраторов: acl … inbound в user-interface vty.", only=r"^user-interface vty ", unless=vty + r"acl .*inbound")

rule("juniper", "telnet", 2, TEL, TELA + "Выполните delete system services telnet.", find=r"^set system services telnet")
rule("juniper", "ftp", 1, "Включён FTP", "Выполните delete system services ftp и используйте SCP.", find=r"^set system services ftp")
rule("juniper", "http", 1, "Управление через веб без шифрования", "Удалите web-management http и оставьте https.", find=r"^set system services web-management http(?!s)")
rule("juniper", "ssh1", 2, "SSH старой версии 1", "Оставьте только protocol-version v2.", find=r"^set system services ssh protocol-version v1")
rule("juniper", "root", 1, "Разрешён вход root по SSH", "Задайте root-login deny и заходите под личной учётной записью.", find=r"^set system services ssh root-login allow")
rule("juniper", "community", 2, COM, COMA, find=r"^set snmp community \"?(public|private)\"?( |$)")
rule("juniper", "rw", 2, RW, RWA, find=r"^set snmp community \S+ authorization read-write")
rule("juniper", "wan", 2, "Управление открыто со стороны интернета", "Уберите управление из внешней зоны, заходите через VPN.",
     find=r"^set security zones security-zone \S*(untrust|wan|internet)\S* .*host-inbound-traffic system-services (all|any-service|telnet|ssh|http|https|ftp|snmp)( |$)")

fi = r"(^|\| )config system interface \| edit "
rule("fortigate", "telnet", 2, TEL, TELA + "Уберите telnet из allowaccess интерфейса.", find=fi + r".*\| set allowaccess .*\btelnet\b")
rule("fortigate", "wan", 2, "Управление открыто со стороны интернета", "Уберите https, ssh и http из allowaccess внешнего интерфейса, заходите через VPN.", find=fi + r"\"?\S*(wan|internet|ppp)\S* \| set allowaccess .*\b(https?|ssh|telnet|snmp)\b")
rule("fortigate", "http", 1, "Управление через веб без шифрования", "Уберите http из allowaccess и оставьте https.", find=fi + r".*\| set allowaccess .*\bhttp\b")
rule("fortigate", "community", 2, COM, COMA, find=r"(^|\| )config system snmp community \| .*\| set name \"?(public|private)\"?$")
rule("fortigate", "crypto", 1, "Разрешено слабое шифрование", "Выполните set strong-crypto enable в config system global.", find=r"(^|\| )config system global \| set strong-crypto disable")
rule("fortigate", "acl", 1, "Вход администратора не ограничен по адресам", "Задайте администраторам доверенные адреса (trusthost).", only=r"(^|\| )config system admin \| edit ", unless=r"(^|\| )config system admin \| .*\| set trusthost\d+ ")

rule("edgeos", "telnet", 2, TEL, TELA + "Выполните delete service telnet.", find=r"^set service telnet")
rule("edgeos", "ssh1", 2, "SSH старой версии 1", "Задайте protocol-version v2.", find=r"^set service ssh protocol-version '?(v1|all)")
rule("edgeos", "community", 2, COM, COMA, find=r"^set service snmp community '?(public|private)'?( |$)")
rule("edgeos", "rw", 2, RW, RWA, find=r"^set service snmp community \S+ authorization '?rw")
rule("edgeos", "upnp", 1, "Включён UPnP", "Программы в сети сами открывают порты в интернет. Если он не нужен, удалите службу.", find=r"^set service upnp")
rule("edgeos", "default", 1, "Осталась заводская учётная запись", "Имена ubnt и vyos пробуют первыми. Создайте свою учётную запись и удалите заводскую.", find=r"^set system login user '?(ubnt|vyos)'? authentication")
rule("edgeos", "plain", 2, "Пароль хранится открытым текстом", "Задайте пароль заново и примените настройки: останется только его хэш.", find=r"plaintext-password ('[^']+'|\"[^\"]+\"|[^'\"\s]\S*)")
rule("edgeos", "input", 1, "Нет защиты самого роутера", "На внешнем интерфейсе не задан firewall local, поэтому управление может быть видно из интернета.",
     only=r"^set (service nat|nat source) ", unless=r"^set (interfaces .* firewall local|firewall (ipv4 )?input|firewall ipv4 name|firewall interface .* local|zone-policy|firewall zone)")

rule("openwrt", "wan", 2, "Роутер открыт со стороны интернета", "В зоне wan задайте input REJECT.", find=r"^firewall \| config zone\b.*\|(?=.*name '?wan'?( |$))(?=.*input '?ACCEPT)")
rule("openwrt", "manage", 2, "Управление открыто со стороны интернета", "Удалите правило и заходите через VPN.",
     find=r"^firewall \| config rule\b.*\|(?!.*enabled '?0)(?!.*src_ip )(?!.*option dest )(?=.*src '?wan)(?=.*dest_port '?(\d+[ ,-])*(22|23|80|443|8080|8443)(?!\d))(?=.*target '?ACCEPT)")
rule("openwrt", "wifiopen", 2, "Wi-Fi без пароля", "Включите WPA2 или WPA3. Для гостей лучше отдельная сеть с паролем.", find=r"^wireless \| config wifi-iface\b.*\|(?!.*disabled '?1)(?=.*mode '?ap)(?=.*encryption '?none)")
rule("openwrt", "wifiold", 2, "Устаревшая защита Wi-Fi", "WEP и WPA первой версии взламываются. Задайте psk2 или sae-mixed.", find=r"^wireless \| config wifi-iface\b.*\|(?!.*disabled '?1)(?=.*encryption '?(wep|psk(?!2|3)))")
rule("openwrt", "http", 1, "Управление через веб без шифрования", "Установите поддержку HTTPS для LuCI и включите redirect_https.", find=r"^uhttpd \| config uhttpd\b.*\|(?=.*listen_http )(?!.*redirect_https '?1)")
rule("openwrt", "community", 2, COM, COMA, find=r"^snmpd \| .*community '?(public|private)'?( |$)")
rule("openwrt", "upnp", 1, "Включён UPnP", "Программы в сети сами открывают порты в интернет. Если он не нужен, отключите upnpd.", find=r"^upnpd \| .*option enabled '?1")
rule("openwrt", "sshpw", 0, "Вход по SSH с паролем", "Надёжнее вход по ключу: добавьте ключ и выключите PasswordAuth.", find=r"^dropbear \| .*option PasswordAuth '?(on|1)")

# Тип по содержимому: для устройств со «своей командой».
detect = [dict(kind=k, find=f) for k, f in [
    ("mikrotik", r"^(# .*by RouterOS|/ip (address|service|firewall))"), ("juniper", r"^set (version \d|system (services|root-authentication) |interfaces \S+ unit )"), ("fortigate", r"^config system (global|interface)"),
    ("openwrt", r"^package (network|system|firewall)$"), ("edgeos", r"^set (interfaces ethernet eth|system login user) ?"), ("huawei", r"^(sysname |user-interface |snmp-agent)"), ("cisco", r"^(hostname |line vty |service timestamps)")]]
# Всё, что идёт после этих слов, на экран и в отчёт не попадает.
mask = r"(?<![a-z])(password|passwd|passphrase|secret|psksecret|community|psk|key|cipher|token|hash)(?![a-z]|-encryption)[ =:]+\S.*$"

out = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "Resources", "security", "security.json")
assert len({(k, r["id"]) for r in R for k in r["kinds"]}) == sum(len(r["kinds"]) for r in R)
json.dump(dict(ports=[{k: v for k, v in p.items() if v is not None} for p in ports], web=web, snmp=snmp, rules=R, detect=detect, mask=mask), open(out, "w", encoding="utf-8"), ensure_ascii=False, indent=1)
print(f"портов {len(ports)}, правил {len(R)}: {out}")
