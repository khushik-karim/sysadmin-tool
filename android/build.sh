#!/bin/bash
# Сборка SysAdmin Tool для Android.
#
#   ./build.sh            release-APK → build/SysAdminTool.apk
#   ./build.sh debug      debug-APK (быстрее, без минификации)
#   ./build.sh install    собрать release и установить на подключённое устройство / эмулятор
#
# Нужны JDK 17+ и Android SDK (platform 35, build-tools 35). Gradle скачается сам (wrapper).
set -euo pipefail
cd "$(dirname "$0")"

MODE="${1:-release}"
case "$MODE" in
    release|install) TASK=assembleRelease; VARIANT=release ;;
    debug)           TASK=assembleDebug;   VARIANT=debug ;;
    *) echo "Неизвестный режим: $MODE (release | debug | install)"; exit 1 ;;
esac

die() { echo "Ошибка: $*" >&2; exit 1; }

# --- JDK 17+ -------------------------------------------------------------------
java_major() {
    local v
    v=$("$1/bin/java" -version 2>&1 | awk -F'"' '/version/ {split($2, a, "."); print a[1]; exit}')
    echo "${v:-0}"
}
if [ -z "${JAVA_HOME:-}" ] || [ ! -x "$JAVA_HOME/bin/java" ] || [ "$(java_major "$JAVA_HOME")" -lt 17 ]; then
    JAVA_HOME=""
    for c in \
        "$(/usr/libexec/java_home -v 17+ 2>/dev/null || true)" \
        /opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home \
        /usr/local/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home \
        "/Applications/Android Studio.app/Contents/jbr/Contents/Home"; do
        if [ -n "$c" ] && [ -x "$c/bin/java" ] && [ "$(java_major "$c")" -ge 17 ]; then JAVA_HOME="$c"; break; fi
    done
    [ -n "$JAVA_HOME" ] || die "не найден JDK 17+. Установите: brew install openjdk@17"
fi
export JAVA_HOME

# --- Android SDK ---------------------------------------------------------------
SDK="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
if [ -z "$SDK" ] || [ ! -d "$SDK/platforms" ]; then
    for c in "$HOME/Library/Android/sdk" "$HOME/Android/Sdk"; do
        [ -d "$c/platforms" ] && { SDK="$c"; break; }
    done
fi
[ -n "$SDK" ] && [ -d "$SDK/platforms" ] || die "не найден Android SDK. Укажите ANDROID_HOME или установите SDK:
  brew install --cask android-commandlinetools
  sdkmanager --sdk_root=\$HOME/Library/Android/sdk \"platform-tools\" \"platforms;android-35\" \"build-tools;35.0.0\""
[ -d "$SDK/platforms/android-35" ] || die "в SDK нет платформы android-35: sdkmanager --sdk_root=$SDK \"platforms;android-35\""
export ANDROID_HOME="$SDK"
echo "sdk.dir=$SDK" > local.properties

echo "==> JDK: $JAVA_HOME"
echo "==> SDK: $SDK"
echo "==> Сборка ($VARIANT)"
./gradlew --no-daemon --console=plain -q "$TASK"

SRC="app/build/outputs/apk/$VARIANT/app-$VARIANT.apk"
[ -f "$SRC" ] || die "APK не найден: $SRC"
if [ "$VARIANT" = debug ]; then OUT=../build/SysAdminTool-debug.apk; else OUT=../build/SysAdminTool.apk; fi
mkdir -p ../build
cp "$SRC" "$OUT"
echo "Готово: build/$(basename "$OUT") ($(du -h "$OUT" | cut -f1 | tr -d ' '))"

if [ "$MODE" = install ]; then
    ADB="$SDK/platform-tools/adb"
    [ -x "$ADB" ] || die "нет adb: sdkmanager --sdk_root=$SDK \"platform-tools\""
    [ "$("$ADB" devices | grep -c 'device$')" -gt 0 ] || die "нет подключённого устройства или эмулятора (adb devices)"
    echo "==> Установка"
    "$ADB" install -r "$OUT"
    "$ADB" shell am start -n local.sysadmintool/.MainActivity >/dev/null
    echo "Приложение установлено и запущено"
fi
