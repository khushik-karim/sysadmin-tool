# SysAdmin Tool

[![Последний релиз](https://img.shields.io/github/v/release/khushik-karim/sysadmin-tool?label=%D1%80%D0%B5%D0%BB%D0%B8%D0%B7)](https://github.com/khushik-karim/sysadmin-tool/releases/latest)
[![macOS 14+](https://img.shields.io/badge/macOS-14%2B-000000?logo=apple&logoColor=white)](#скачать)
[![Android 8.0+](https://img.shields.io/badge/Android-8.0%2B-3DDC84?logo=android&logoColor=white)](#скачать)
[![Windows 10/11](https://img.shields.io/badge/Windows-10%2F11-0078D4?logo=windows&logoColor=white)](#скачать)

Нативные приложения с набором инструментов системного администратора:

- **macOS** — SwiftUI (корень репозитория);
- **Android** — Kotlin + Jetpack Compose (папка [`android/`](android));
- **Windows** — C# + Avalonia (папка [`windows/`](windows)).

## Скачать

Готовые сборки — на странице **[последнего релиза](https://github.com/khushik-karim/sysadmin-tool/releases/latest)**:

| Платформа | Файл | Требования |
|---|---|---|
| macOS | [SysAdminTool-macOS.zip](https://github.com/khushik-karim/sysadmin-tool/releases/latest/download/SysAdminTool-macOS.zip) | macOS 14+, Apple Silicon и Intel |
| Android | [SysAdminTool.apk](https://github.com/khushik-karim/sysadmin-tool/releases/latest/download/SysAdminTool.apk) | Android 8.0+ |
| Windows | [SysAdminTool-Windows-x64.zip](https://github.com/khushik-karim/sysadmin-tool/releases/latest/download/SysAdminTool-Windows-x64.zip) | Windows 10/11, x64 |
| Windows ARM | [SysAdminTool-Windows-arm64.zip](https://github.com/khushik-karim/sysadmin-tool/releases/latest/download/SysAdminTool-Windows-arm64.zip) | Windows 11 на ARM |

Приложение для macOS не нотаризовано Apple, поэтому при первом запуске его нужно разрешить: «Системные настройки → Конфиденциальность и безопасность → Всё равно открыть». APK подписан отладочным ключом, поэтому Android может показать предупреждение при установке. Программа для Windows не подписана сертификатом разработчика: SmartScreen может показать «Система Windows защитила ваш компьютер» — нажмите «Подробнее → Выполнить в любом случае». Установка не нужна: распакуйте архив и запустите `SysAdminTool.exe`.

## Скриншоты

### macOS

![Ping: задержка, потери и джиттер с графиком](docs/screenshots/mac-ping.png)

<table>
  <tr>
    <td><img src="docs/screenshots/mac-http.png" alt="HTTP / SSL: статус, тайминги и цепочка сертификатов"></td>
    <td><img src="docs/screenshots/mac-ipcalc.png" alt="IP калькулятор: подсеть, двоичное представление и разбиение"></td>
  </tr>
  <tr>
    <td align="center">HTTP / SSL</td>
    <td align="center">IP калькулятор</td>
  </tr>
  <tr>
    <td><img src="docs/screenshots/mac-mtr.png" alt="MTR: потери и задержка на каждом узле маршрута до 8.8.8.8"></td>
    <td><img src="docs/screenshots/mac-mail.png" alt="Проверка почты: MX, SPF, DKIM и DMARC домена gmail.com"></td>
  </tr>
  <tr>
    <td align="center">MTR (адреса своей сети и провайдера скрыты)</td>
    <td align="center">Проверка почты</td>
  </tr>
  <tr>
    <td><img src="docs/screenshots/mac-speedtest.png" alt="Тест скорости: скачивание, отдача, задержка под нагрузкой и график"></td>
    <td><img src="docs/screenshots/mac-monitor.png" alt="Мониторинг: узлы по группам с комментариями, доступностью и историей проверок"></td>
  </tr>
  <tr>
    <td align="center">Тест скорости</td>
    <td align="center">Мониторинг</td>
  </tr>
  <tr>
    <td><img src="docs/screenshots/mac-certs.png" alt="Сроки сертификатов: сколько дней осталось, издатель и ошибки доверия"></td>
    <td><img src="docs/screenshots/mac-propagation.png" alt="Распространение DNS: ответы 21 публичного DNS-сервера для example.com"></td>
  </tr>
  <tr>
    <td align="center">Сроки сертификатов</td>
    <td align="center">Распространение DNS</td>
  </tr>
  <tr>
    <td><img src="docs/screenshots/mac-dnsbl.png" alt="Спам-списки: проверка домена gmail.com и его адресов по чёрным спискам"></td>
    <td><img src="docs/screenshots/mac-interference.png" alt="Помехи Wi-Fi: соседние сети на канале и двухминутное наблюдение за эфиром"></td>
  </tr>
  <tr>
    <td align="center">Спам-списки</td>
    <td align="center">Помехи Wi-Fi</td>
  </tr>
  <tr>
    <td><img src="docs/screenshots/mac-netmap.png" alt="Карта сети: роутер и устройства, разложенные по типам, со своими именами"></td>
    <td><img src="docs/screenshots/mac-zone.png" alt="Проверка DNS-зоны example.com: серверы имён, делегирование и безопасность"></td>
  </tr>
  <tr>
    <td align="center">Карта сети</td>
    <td align="center">Проверка DNS-зоны</td>
  </tr>
</table>

Любой результат можно сохранить как отчёт в PDF или HTML, с карточками, таблицами и графиками:

<img src="docs/screenshots/mac-report.png" width="450" alt="PDF-отчёт Ping: карточки с итогами, график задержки и выводы">

### Android

<table>
  <tr>
    <td><img src="docs/screenshots/android-home.png" width="260" alt="Боковое меню со списком инструментов"></td>
    <td><img src="docs/screenshots/android-ping.png" width="260" alt="Ping с графиком задержки"></td>
    <td><img src="docs/screenshots/android-wifi.png" width="260" alt="Wi-Fi анализатор с графиком каналов"></td>
  </tr>
  <tr>
    <td align="center">Боковое меню</td>
    <td align="center">Ping</td>
    <td align="center">Wi-Fi анализатор</td>
  </tr>
  <tr>
    <td><img src="docs/screenshots/android-mail.png" width="260" alt="Проверка почты: MX, SPF, DKIM и DMARC домена gmail.com"></td>
    <td><img src="docs/screenshots/android-speedtest.png" width="260" alt="Тест скорости с графиком скачивания и отдачи"></td>
    <td><img src="docs/screenshots/android-monitor.png" width="260" alt="Мониторинг: узлы по группам с комментариями и историей проверок"></td>
  </tr>
  <tr>
    <td align="center">Проверка почты</td>
    <td align="center">Тест скорости</td>
    <td align="center">Мониторинг</td>
  </tr>
  <tr>
    <td><img src="docs/screenshots/android-certs.png" width="260" alt="Сроки сертификатов: дни до окончания и ошибки"></td>
    <td><img src="docs/screenshots/android-propagation.png" width="260" alt="Распространение DNS по публичным серверам"></td>
    <td><img src="docs/screenshots/android-dnsbl.png" width="260" alt="Спам-списки: проверка домена gmail.com"></td>
  </tr>
  <tr>
    <td align="center">Сроки сертификатов</td>
    <td align="center">Распространение DNS</td>
    <td align="center">Спам-списки</td>
  </tr>
  <tr>
    <td><img src="docs/screenshots/android-zone.png" width="260" alt="Проверка DNS-зоны: открытая передача зоны, SOA и DNSSEC"></td>
  </tr>
  <tr>
    <td align="center">Проверка DNS-зоны</td>
  </tr>
</table>

### Windows

<table>
  <tr>
    <td><img src="docs/screenshots/win-ping.png" alt="Ping: задержка, потери и джиттер с графиком"></td>
    <td><img src="docs/screenshots/win-monitor.png" alt="Мониторинг: узлы по группам с комментариями, доступностью и историей проверок"></td>
  </tr>
  <tr>
    <td align="center">Ping</td>
    <td align="center">Мониторинг</td>
  </tr>
  <tr>
    <td><img src="docs/screenshots/win-http.png" alt="HTTP / SSL: статус, тайминги и цепочка сертификатов microsoft.com"></td>
    <td><img src="docs/screenshots/win-mail.png" alt="Проверка почты: MX, SPF, DKIM и DMARC домена gmail.com"></td>
  </tr>
  <tr>
    <td align="center">HTTP / SSL</td>
    <td align="center">Проверка почты</td>
  </tr>
  <tr>
    <td><img src="docs/screenshots/win-certs.png" alt="Сроки сертификатов: сколько дней осталось, издатель и ошибки доверия"></td>
    <td><img src="docs/screenshots/win-propagation.png" alt="Распространение DNS: ответы 21 публичного DNS-сервера для example.com"></td>
  </tr>
  <tr>
    <td align="center">Сроки сертификатов</td>
    <td align="center">Распространение DNS</td>
  </tr>
  <tr>
    <td><img src="docs/screenshots/win-ipcalc.png" alt="IP калькулятор: подсеть, двоичное представление и разбиение"></td>
    <td><img src="docs/screenshots/win-zone.png" alt="Проверка DNS-зоны zonetransfer.me: открытая передача зоны на обоих серверах"></td>
  </tr>
  <tr>
    <td align="center">IP калькулятор</td>
    <td align="center">Проверка DNS-зоны</td>
  </tr>
</table>

Показано содержимое окна. В Windows сверху будет обычная системная рамка окна.

## Инструменты

| Раздел | Инструмент | Что умеет |
|---|---|---|
| Сеть | **Обзор сети** | Интерфейсы (IPv4/IPv6/MAC/маска), шлюз, DNS-серверы, домены поиска, внешний IP |
| | **Wi-Fi анализатор** | Текущее подключение (RSSI, шум, SNR, канал, ширина, PHY, скорость, безопасность), живой график сигнала, сканирование сетей, графики загрузки каналов 2.4/5/6 ГГц, рекомендация канала |
| | **Тепловая карта Wi-Fi** | Покрытие сети на плане помещения: загрузите план (или работайте на сетке), щёлкайте там, где стоите, — приложение замеряет сигнал, шум (macOS) и задержку до роутера и раскрашивает план от красного к зелёному. Карты по сигналу, SNR и ping, удаление и отмена точек, сохранение в PNG и текстовый отчёт |
| | **Помехи Wi-Fi** | Соседние сети на вашем и перекрывающихся каналах с оценкой влияния и советом свободного канала; наблюдение за эфиром от 1 до 30 минут: провалы сигнала, обрывы связи, всплески шума (macOS), скачки задержки и потери до роутера с отметками на графике и выводами о причине |
| | **Сканер LAN / ARP** | ARP-sweep подсети, ARP-таблица ядра, MAC-адреса и их производители, обратный DNS, фильтр proxy ARP роутера; история устройств с пометкой «Новое» для незнакомых; своё имя, тип и заметка для любого устройства (хранятся только на этом компьютере или телефоне) |
| | **Карта сети** | Схема сети: Интернет → роутер → устройства, разложенные по типам (компьютеры, телефоны, принтеры, камеры, ТВ, умный дом, серверы). Тип определяется по имени, производителю (MAC) и открытым портам, с пояснением «почему»; неверный тип можно задать вручную. Известные устройства не в сети показываются по запросу |
| | **Сервисы в сети** | Bonjour/mDNS (все типы сервисов в сети: адрес, порт, TXT) и UPnP/SSDP (имя и модель устройства): принтеры, AirPlay, Chromecast, NAS, умный дом |
| Диагностика | **Ping** | Потоковый вывод, потери, min/avg/max, джиттер, график задержек, IPv6 |
| | **Traceroute** | ICMP/UDP, число хопов, резолв имён |
| | **MTR** | Traceroute и ping вместе: потери, последняя/средняя/лучшая/худшая задержка и разброс по каждому узлу, история ответов |
| | **Тест скорости** | Скачивание и отдача в 4 потока через Cloudflare, задержка, джиттер, задержка под нагрузкой (bufferbloat), живой график |
| | **Мониторинг** | Ping, TCP-порт или HTTP(S) по расписанию (10 с – 5 мин): история, доступность в %, комментарии и группы узлов, журнал падений (когда, сколько и почему), импорт и экспорт списка в CSV, уведомления о падении и восстановлении |
| | **Сканер портов** | TCP connect: популярные порты / диапазон / список, таймаут, параллельность |
| DNS и веб | **DNS Lookup** | Записи A, AAAA, MX, TXT, NS, SOA, PTR, SRV, CAA и др.; выбор сервера; параллельное сравнение 7 публичных резолверов |
| | **Whois** | Домены, IP, AS |
| | **Распространение DNS** | Одна запись у 21 публичного DNS-сервера в разных странах: обновилась ли она везде |
| | **Проверка DNS-зоны** | Здоровье зоны домена: NS у регистратора и в зоне, ответ каждого сервера имён (авторитетность, время, серийный номер SOA), таймеры SOA, открытая передача зоны (AXFR), открытая рекурсия, DNSSEC и CAA — с подсказками по исправлению |
| | **HTTP / SSL** | Статус, заголовки, редиректы, тайминги (DNS/TCP/TLS/TTFB), версия TLS, цепочка сертификатов и срок действия |
| | **Сроки сертификатов** | Список сайтов и TLS-серверов (любой порт): дни до окончания, издатель, ошибки доверия; проверка при запуске и раз в 12 часов, уведомления за 30, 14, 7 и 1 день |
| | **Проверка почты** | MX и PTR почтовых серверов, SPF (политика, лимит 10 DNS-запросов с учётом include), DKIM (поиск по распространённым селекторам, длина ключа), DMARC (политика, отчёты), MTA-STS, TLS-RPT, BIMI — с подсказками по исправлению |
| | **Спам-списки** | IP и домен в 15 IP- и 3 доменных чёрных списках (Spamhaus, Barracuda, SpamCop, SURBL и др.) с расшифровкой кодов и причинами из TXT |
| Утилиты | **IP калькулятор** | IPv4 (маска, wildcard, broadcast, диапазон, тип, двоичный вид, разбиение на подсети) и IPv6 |
| | **Wake-on-LAN** | Отправка magic-пакета, сохранённый список устройств |
| | **Конвертеры** | Base64, хэши (MD5, SHA-1/256/512, в том числе файлов), разбор JWT, Unix-время, генератор паролей с оценкой стойкости, UUID — всё локально |

**Во всех инструментах:**

- **Экспорт отчёта**: на macOS и Windows меню «Экспорт» в шапке (скопировать, сохранить как TXT или PDF), на Android кнопка «Поделиться» (отправить, сохранить как TXT или PDF).
- **Действия с устройством** в сканере LAN, на карте сети и в списке сервисов (правый клик на macOS и Windows, нажатие на Android): открыть в браузере, SSH, удалённый рабочий стол (Windows), ping, MTR, сканирование портов, добавить в мониторинг, Wake-on-LAN, скопировать IP или MAC.

## Сборка

Нужны Xcode или Command Line Tools (`xcode-select --install`), macOS 14+.

```bash
./build.sh
open "build/SysAdmin Tool.app"
```

Скрипт сам подберёт SDK: в Command Line Tools без Xcode у новейшего SDK нет плагина макросов SwiftUI, поэтому при ошибке используется предыдущий SDK.

Получается универсальное приложение (Apple Silicon + Intel). Для более быстрой сборки только под свою архитектуру:

```bash
ARCHS=arm64 ./build.sh
```

## Android

Те же 24 инструмента, Android 8.0+ (API 26). Нужны JDK 17+ и Android SDK (platform 35, build-tools 35); Gradle скачивается сам через wrapper.

```bash
android/build.sh            # release-APK → build/SysAdminTool.apk
android/build.sh debug      # debug-APK → build/SysAdminTool-debug.apk
android/build.sh install    # собрать и установить на подключённый телефон или эмулятор
```

Скрипт сам находит JDK (Homebrew, Android Studio) и SDK (`~/Library/Android/sdk`), либо берёт `JAVA_HOME` и `ANDROID_HOME`. Если чего-то не хватает, он подскажет команду для установки:

```bash
brew install openjdk@17
brew install --cask android-commandlinetools
sdkmanager --sdk_root=$HOME/Library/Android/sdk "platform-tools" "platforms;android-35" "build-tools;35.0.0"
```

Особенности Android-версии:

- **Wi-Fi**: имена сетей и сканирование доступны только с разрешением на точную геолокацию и включённым «Местоположением»; Android разрешает не больше 4 сканирований за 2 минуты.
- **LAN**: с Android 10 приложениям недоступна таблица ARP и MAC-адреса соседей, поэтому устройства ищутся TCP-пробами и ping.
- **Traceroute**: системной утилиты нет, маршрут строится через `ping` с растущим TTL.
- **MTR**: Android не отдаёт приложению адрес узла из ICMP «TTL exceeded», поэтому маршрут находится через `ping` с растущим TTL, а затем каждый узел пингуется напрямую (как `pathping` в Windows). На macOS MTR настоящий: запросы с растущим TTL отправляются из приложения без root.
- **DNS и Whois**: собственные клиенты (UDP/TCP 53 и TCP 43), без внешних утилит.
- **История LAN** ведётся по IP-адресу: MAC-адреса соседей Android не отдаёт.
- **Мониторинг и сроки сертификатов** работают, пока запущено приложение; в фоне Android может приостанавливать проверки ради экономии батареи. Для уведомлений Android 13+ спросит разрешение.
- **Сервисы в сети**: на время поиска включается приём multicast в Wi-Fi (разрешение `CHANGE_WIFI_MULTICAST_STATE`).
- **Тепловая карта Wi-Fi**: Android не сообщает уровень шума, поэтому карт две — по сигналу и по задержке. Удалить точку — долгое нажатие на неё.
- **Помехи Wi-Fi**: ширину канала Android сообщает только в результатах сканирования, поэтому для разбора соседних сетей нужен доступ к геолокации. Наблюдение за эфиром работает и без него.

## Windows

Те же 24 инструмента и боковое меню, как на macOS. Windows 10/11, x64 и ARM64. Программа собрана в один самодостаточный `.exe` с встроенным .NET, поэтому ставить ничего не нужно. Интерфейс написан на [Avalonia](https://avaloniaui.net).

Сборка (нужен .NET SDK 11; на Windows — через Git Bash или WSL):

```bash
windows/build.sh    # → build/SysAdminTool-Windows-x64.zip и build/SysAdminTool-Windows-arm64.zip
```

Только под одну архитектуру: `RIDS=win-x64 windows/build.sh`. Для отладки на любой системе: `dotnet run --project windows`.

Особенности Windows-версии:

- **Wi-Fi**: сети и текущее подключение читаются через Native Wifi API (`wlanapi.dll`), без разбора вывода `netsh`, поэтому язык системы не важен. Ширина канала, защита и поколение Wi-Fi определяются по маякам точек доступа. В Windows 11 24H2 и новее для списка сетей нужно разрешить доступ к расположению: «Параметры → Конфиденциальность и защита → Расположение → Разрешить классическим приложениям доступ к расположению».
- **Ping, Traceroute и MTR** работают через системный ICMP API (`IcmpSendEcho`), права администратора не нужны.
- **Сканер LAN**: ping-опрос подсети и ARP-таблица (`arp -a`). Имена берутся из обратного DNS, а для компьютеров Windows — из NetBIOS.
- **Сервисы в сети**: при первом поиске брандмауэр Windows может спросить разрешение. Разрешите доступ в частных сетях.
- **Тепловая карта Wi-Fi**: сигнал берётся из драйвера через Native Wifi API; шум Windows не сообщает, поэтому карт две — по сигналу и по задержке. Удалить точку — правый щелчок. План хранится в `%APPDATA%\SysAdminTool\heatmap-plan.png`.
- **Помехи Wi-Fi**: шум Windows не сообщает, поэтому помехи не от Wi-Fi видны только по задержке и потерям. Для списка соседних сетей в Windows 11 24H2+ нужен доступ к расположению, как и для Wi-Fi анализатора.
- **Уведомления** мониторинга и сроков сертификатов приходят как обычные уведомления Windows.
- **Действия с устройством**: SSH открывается во встроенном OpenSSH (`cmd` → `ssh`), удалённый рабочий стол — через `mstsc`.
- **Настройки**, списки мониторинга, сертификатов и устройств хранятся в `%APPDATA%\SysAdminTool\settings.json`.

## Примечания

- **Имена Wi-Fi сетей**: macOS отдаёт SSID/BSSID только приложениям с доступом к геолокации. Нажмите «Запросить доступ» в Wi-Fi анализаторе или включите приложение в «Системные настройки → Конфиденциальность → Службы геолокации».
- **Сканер LAN / ARP**: нужен доступ «Локальная сеть» (системный запрос при первом открытии; позже — «Системные настройки → Конфиденциальность и безопасность → Локальная сеть»). ARP-таблица читается внутри приложения через `sysctl`: запущенный приложением `/usr/sbin/arp` macOS видит пустую таблицу даже с разрешением. Если роутер отвечает своим MAC за все адреса (proxy ARP), такие записи скрываются. `build.sh` подписывает приложение с требованием по идентификатору, поэтому разрешения не сбрасываются при пересборке.
- **Производитель по MAC** берётся из реестра IEEE (MA-L), встроенного в обе версии (`Resources/oui/oui.deflate`). Обновить базу: скачать `https://standards-oui.ieee.org/oui/oui.csv` и выполнить `python3 -I scripts/make-oui.py oui.csv Resources/oui/oui.deflate`. Случайные «частные» MAC телефонов и ноутбуков помечаются отдельно.
- Приложение подписано ad-hoc. При первом запуске на другом Mac может понадобиться: правый клик → «Открыть».
- **Мониторинг и сроки сертификатов** работают, пока приложение открыто (окно можно свернуть), и продолжаются после перезапуска. Уведомления включаются переключателем в инструменте; macOS спросит разрешение.
- **Тепловая карта Wi-Fi**: в каждой точке 5 замеров сигнала и шума за 2 секунды и 4 ping до роутера. Удалить точку — правый щелчок. Точки и план сохраняются между запусками.
- **Помехи Wi-Fi**: обычный адаптер не видит радиоспектр, поэтому микроволновка, Bluetooth и другие источники помех не из Wi-Fi заметны косвенно — по росту шума (его сообщает только macOS), скачкам задержки и потерям. Ping до роутера отправляется из приложения без прав администратора.
- **Тест скорости** использует серверы Cloudflare (`speed.cloudflare.com`) и передаёт заметный объём данных — на быстром канале сотни мегабайт.
- **Сервисы в сети** тоже требуют доступа «Локальная сеть»; multicast не проходит через роутеры, поэтому видны только устройства своего сегмента.
- Сканер портов используйте только для своих узлов или с разрешения владельца.
