#!/bin/bash
# Сборка SysAdmin Tool.app
set -euo pipefail
cd "$(dirname "$0")"

APP="build/SysAdmin Tool.app"
BIN_NAME="SysAdminTool"

mkdir -p .build
build() { swift build -c release "$@" > .build/build.log 2>&1; }

echo "==> Компиляция"
SDK_ARGS=()
if ! build; then
    # В Command Line Tools без Xcode у новейшего SDK нет плагина макросов SwiftUI —
    # пробуем более старые SDK.
    ok=0
    for sdk in $(ls -d /Library/Developer/CommandLineTools/SDKs/MacOSX[0-9]*.sdk 2>/dev/null | sort -rV); do
        echo "==> Повтор с SDK: $sdk"
        if build --sdk "$sdk"; then SDK_ARGS=(--sdk "$sdk"); ok=1; break; fi
    done
    [ "$ok" = 1 ] || { grep -E "error:" .build/build.log | head -20; echo "Сборка не удалась (полный лог: .build/build.log)"; exit 1; }
fi
BIN_DIR=$(swift build -c release --show-bin-path "${SDK_ARGS[@]+"${SDK_ARGS[@]}"}")

echo "==> Упаковка .app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/$BIN_NAME" "$APP/Contents/MacOS/"
cp Resources/Info.plist "$APP/Contents/"

if [ ! -f Resources/AppIcon.icns ]; then
    echo "==> Генерация иконки"
    TMP=$(mktemp -d)
    swift scripts/make_icon.swift "$TMP/AppIcon.iconset" || true
    [ -d "$TMP/AppIcon.iconset" ] && iconutil -c icns "$TMP/AppIcon.iconset" -o Resources/AppIcon.icns || true
    rm -rf "$TMP"
fi
[ -f Resources/AppIcon.icns ] && cp Resources/AppIcon.icns "$APP/Contents/Resources/"

echo "==> Подпись (ad-hoc)"
# Требование по идентификатору (а не по хэшу) — чтобы разрешения macOS
# (геолокация, локальная сеть) не сбрасывались после каждой пересборки.
BUNDLE_ID=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" Resources/Info.plist)
codesign --force --deep --sign - -r="designated => identifier \"$BUNDLE_ID\"" "$APP"

echo "Готово: $APP"
echo "Запуск: open \"$APP\""
