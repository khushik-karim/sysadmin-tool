# SysAdmin Tool

[![Последний релиз](https://img.shields.io/github/v/release/khushik-karim/sysadmin-tool?label=%D1%80%D0%B5%D0%BB%D0%B8%D0%B7)](https://github.com/khushik-karim/sysadmin-tool/releases/latest)
[![macOS 14+](https://img.shields.io/badge/macOS-14%2B-000000?logo=apple&logoColor=white)](#скачать)
[![Android 8.0+](https://img.shields.io/badge/Android-8.0%2B-3DDC84?logo=android&logoColor=white)](#скачать)

Нативные приложения с набором инструментов системного администратора:

- **macOS** — SwiftUI (корень репозитория);
- **Android** — Kotlin + Jetpack Compose (папка [`android/`](android)).

## Скачать

Готовые сборки — на странице **[последнего релиза](https://github.com/khushik-karim/sysadmin-tool/releases/latest)**:

| Платформа | Файл | Требования |
|---|---|---|
| macOS | [SysAdminTool-macOS.zip](https://github.com/khushik-karim/sysadmin-tool/releases/latest/download/SysAdminTool-macOS.zip) | macOS 14+, Apple Silicon и Intel |
| Android | [SysAdminTool.apk](https://github.com/khushik-karim/sysadmin-tool/releases/latest/download/SysAdminTool.apk) | Android 8.0+ |

Приложение для macOS не нотаризовано Apple, поэтому при первом запуске его нужно разрешить: «Системные настройки → Конфиденциальность и безопасность → Всё равно открыть». APK подписан отладочным ключом, поэтому Android может показать предупреждение при установке.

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
</table>

### Android

<table>
  <tr>
    <td><img src="docs/screenshots/android-home.png" width="260" alt="Главный экран со списком инструментов"></td>
    <td><img src="docs/screenshots/android-ping.png" width="260" alt="Ping с графиком задержки"></td>
    <td><img src="docs/screenshots/android-wifi.png" width="260" alt="Wi-Fi анализатор с графиком каналов"></td>
  </tr>
  <tr>
    <td align="center">Главный экран</td>
    <td align="center">Ping</td>
    <td align="center">Wi-Fi анализатор</td>
  </tr>
  <tr>
    <td><img src="docs/screenshots/android-mail.png" width="260" alt="Проверка почты: MX, SPF, DKIM и DMARC домена gmail.com"></td>
  </tr>
  <tr>
    <td align="center">Проверка почты</td>
  </tr>
</table>

## Инструменты

| Раздел | Инструмент | Что умеет |
|---|---|---|
| Сеть | **Обзор сети** | Интерфейсы (IPv4/IPv6/MAC/маска), шлюз, DNS-серверы, домены поиска, внешний IP |
| | **Wi-Fi анализатор** | Текущее подключение (RSSI, шум, SNR, канал, ширина, PHY, скорость, безопасность), живой график сигнала, сканирование сетей, графики загрузки каналов 2.4/5/6 ГГц, рекомендация канала |
| | **Сканер LAN / ARP** | ARP-sweep подсети, ARP-таблица ядра, MAC-адреса и их производители, обратный DNS, фильтр proxy ARP роутера |
| Диагностика | **Ping** | Потоковый вывод, потери, min/avg/max, джиттер, график задержек, IPv6 |
| | **Traceroute** | ICMP/UDP, число хопов, резолв имён |
| | **MTR** | Traceroute и ping вместе: потери, последняя/средняя/лучшая/худшая задержка и разброс по каждому узлу, история ответов, отчёт для копирования |
| | **Сканер портов** | TCP connect: популярные порты / диапазон / список, таймаут, параллельность |
| DNS и веб | **DNS Lookup** | Записи A, AAAA, MX, TXT, NS, SOA, PTR, SRV, CAA и др.; выбор сервера; параллельное сравнение 7 публичных резолверов |
| | **Whois** | Домены, IP, AS |
| | **HTTP / SSL** | Статус, заголовки, редиректы, тайминги (DNS/TCP/TLS/TTFB), версия TLS, цепочка сертификатов и срок действия |
| | **Проверка почты** | MX и PTR почтовых серверов, SPF (политика, лимит 10 DNS-запросов с учётом include), DKIM (поиск по распространённым селекторам, длина ключа), DMARC (политика, отчёты), MTA-STS, TLS-RPT, BIMI — с подсказками по исправлению |
| Утилиты | **IP калькулятор** | IPv4 (маска, wildcard, broadcast, диапазон, тип, двоичный вид, разбиение на подсети) и IPv6 |
| | **Wake-on-LAN** | Отправка magic-пакета, сохранённый список устройств |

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

Те же 13 инструментов, Android 8.0+ (API 26). Нужны JDK 17+ и Android SDK (platform 35, build-tools 35); Gradle скачивается сам через wrapper.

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

## Примечания

- **Имена Wi-Fi сетей**: macOS отдаёт SSID/BSSID только приложениям с доступом к геолокации. Нажмите «Запросить доступ» в Wi-Fi анализаторе или включите приложение в «Системные настройки → Конфиденциальность → Службы геолокации».
- **Сканер LAN / ARP**: нужен доступ «Локальная сеть» (системный запрос при первом открытии; позже — «Системные настройки → Конфиденциальность и безопасность → Локальная сеть»). ARP-таблица читается внутри приложения через `sysctl`: запущенный приложением `/usr/sbin/arp` macOS видит пустую таблицу даже с разрешением. Если роутер отвечает своим MAC за все адреса (proxy ARP), такие записи скрываются. `build.sh` подписывает приложение с требованием по идентификатору, поэтому разрешения не сбрасываются при пересборке.
- **Производитель по MAC** берётся из реестра IEEE (MA-L), встроенного в обе версии (`Resources/oui/oui.deflate`). Обновить базу: скачать `https://standards-oui.ieee.org/oui/oui.csv` и выполнить `python3 -I scripts/make-oui.py oui.csv Resources/oui/oui.deflate`. Случайные «частные» MAC телефонов и ноутбуков помечаются отдельно.
- Приложение подписано ad-hoc. При первом запуске на другом Mac может понадобиться: правый клик → «Открыть».
- Сканер портов используйте только для своих узлов или с разрешения владельца.
