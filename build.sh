#!/bin/bash
# Сборка SysAdmin Tool.app
set -euo pipefail
cd "$(dirname "$0")"

APP="build/SysAdmin Tool.app"
BIN_NAME="SysAdminTool"

# Универсальная сборка (Apple Silicon + Intel). Одну архитектуру можно задать так:
#   ARCHS=arm64 ./build.sh
ARCHS=(${ARCHS:-arm64 x86_64})
MIN_MACOS=$(/usr/libexec/PlistBuddy -c "Print :LSMinimumSystemVersion" Resources/Info.plist)

mkdir -p .build
BIN_STAGE=.build/universal
rm -rf "$BIN_STAGE" && mkdir -p "$BIN_STAGE"

build() { swift build -c release "$@" > .build/build.log 2>&1; }

SDK_ARGS=()
for arch in "${ARCHS[@]}"; do
    TRIPLE=(--triple "$arch-apple-macosx$MIN_MACOS")
    echo "==> Компиляция ($arch)"
    if ! build "${TRIPLE[@]}" "${SDK_ARGS[@]+"${SDK_ARGS[@]}"}"; then
        # В Command Line Tools без Xcode у новейшего SDK нет плагина макросов SwiftUI —
        # пробуем более старые SDK (найденный SDK используется и для остальных архитектур).
        [ ${#SDK_ARGS[@]} -eq 0 ] || { grep -E "error:" .build/build.log | head -20; echo "Сборка не удалась (полный лог: .build/build.log)"; exit 1; }
        ok=0
        for sdk in $(ls -d /Library/Developer/CommandLineTools/SDKs/MacOSX[0-9]*.sdk 2>/dev/null | sort -rV); do
            echo "==> Повтор с SDK: $sdk"
            if build "${TRIPLE[@]}" --sdk "$sdk"; then SDK_ARGS=(--sdk "$sdk"); ok=1; break; fi
        done
        [ "$ok" = 1 ] || { grep -E "error:" .build/build.log | head -20; echo "Сборка не удалась (полный лог: .build/build.log)"; exit 1; }
    fi
    # Папка с результатом может быть общей для архитектур — сразу забираем бинарник.
    BIN_DIR=$(swift build -c release --show-bin-path "${TRIPLE[@]}" "${SDK_ARGS[@]+"${SDK_ARGS[@]}"}")
    cp "$BIN_DIR/$BIN_NAME" "$BIN_STAGE/$BIN_NAME-$arch"
done

echo "==> Упаковка .app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
lipo -create "$BIN_STAGE"/$BIN_NAME-* -output "$APP/Contents/MacOS/$BIN_NAME"
# Убираем отладочную карту и локальные символы: в них пути к исходникам на машине сборки.
strip -S -x "$APP/Contents/MacOS/$BIN_NAME"
cp Resources/Info.plist "$APP/Contents/"

if [ ! -f Resources/AppIcon.icns ]; then
    echo "==> Генерация иконки"
    TMP=$(mktemp -d)
    swift scripts/make_icon.swift "$TMP/AppIcon.iconset" || true
    [ -d "$TMP/AppIcon.iconset" ] && iconutil -c icns "$TMP/AppIcon.iconset" -o Resources/AppIcon.icns || true
    rm -rf "$TMP"
fi
[ -f Resources/AppIcon.icns ] && cp Resources/AppIcon.icns "$APP/Contents/Resources/"
# База производителей по MAC (общая с Android, собирается scripts/make-oui.py)
cp Resources/oui/oui.deflate "$APP/Contents/Resources/"
# Правила «Проверки безопасности» (общие, собираются scripts/make-security-rules.py)
cp Resources/security/security.json "$APP/Contents/Resources/"
# Статьи «Базы знаний» (общие для трёх систем)
cp Resources/knowledge/knowledge.json "$APP/Contents/Resources/"
cp -R Resources/knowledge/pics "$APP/Contents/Resources/"

echo "==> Подпись (ad-hoc)"
# Требование по идентификатору (а не по хэшу) — чтобы разрешения macOS
# (геолокация, локальная сеть) не сбрасывались после каждой пересборки.
BUNDLE_ID=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" Resources/Info.plist)
codesign --force --deep --sign - -r="designated => identifier \"$BUNDLE_ID\"" "$APP"

echo "Готово: $APP ($(lipo -archs "$APP/Contents/MacOS/$BIN_NAME"))"
echo "Запуск: open \"$APP\""
