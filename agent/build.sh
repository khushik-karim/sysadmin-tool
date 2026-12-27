#!/bin/bash
# Сборка агента «Скорость LAN»: build/SysAdminAgent-macOS.zip, build/SysAdminAgent-Windows-x64.zip и -arm64.zip
# Только одна система: agent/build.sh macos  или  agent/build.sh windows
set -euo pipefail
cd "$(dirname "$0")"
ROOT="$(cd .. && pwd)"; OUT="$ROOT/build"; WHAT="${1:-all}"
mkdir -p "$OUT" "$ROOT/.build/agent"

if [ "$WHAT" != windows ]; then
  STAGE="$ROOT/.build/agent"; CORE="$ROOT/Sources/SysAdminTool/Core"
  MIN=$(/usr/libexec/PlistBuddy -c "Print :LSMinimumSystemVersion" "$ROOT/Resources/Info.plist")
  rm -rf "$STAGE/zip" && mkdir -p "$STAGE/zip/SysAdmin Agent"
  for a in arm64 x86_64; do
    swiftc -O -swift-version 5 -target "$a-apple-macosx$MIN" -o "$STAGE/agent-$a" macos/main.swift "$CORE/LanSpeed.swift" "$CORE/NetInfo.swift" "$CORE/Shell.swift"
  done
  BIN="$STAGE/zip/SysAdmin Agent/sysadmin-agent"
  lipo -create "$STAGE/agent-arm64" "$STAGE/agent-x86_64" -output "$BIN"
  strip -S -x "$BIN"
  codesign --force --sign - --identifier local.sysadmintool.agent "$BIN"
  rm -f "$OUT/SysAdminAgent-macOS.zip"
  (cd "$STAGE/zip" && zip -qr -X "$OUT/SysAdminAgent-macOS.zip" "SysAdmin Agent")
  echo "$OUT/SysAdminAgent-macOS.zip ($(du -h "$OUT/SysAdminAgent-macOS.zip" | cut -f1))"
fi

if [ "$WHAT" != macos ]; then
  export DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_NOLOGO=1
  [ -d /opt/homebrew/opt/dotnet/libexec ] && export DOTNET_ROOT="${DOTNET_ROOT:-/opt/homebrew/opt/dotnet/libexec}"
  ver() { sed -n "s:.*<$1>\(.*\)</$1>.*:\1:p" "$ROOT/windows/SysAdminTool.csproj"; }
  for RID in ${RIDS:-win-x64 win-arm64}; do
    PUB="windows/obj/publish/$RID"; STAGE="windows/obj/stage/$RID"; ZIP="$OUT/SysAdminAgent-Windows-${RID#win-}.zip"
    rm -rf "$PUB" "$STAGE"; mkdir -p "$STAGE/SysAdmin Agent"
    dotnet publish windows/SysAdminAgent.csproj -c Release -r "$RID" --self-contained true -o "$PUB" \
      -p:PublishSingleFile=true -p:PublishTrimmed=true -p:EnableCompressionInSingleFile=true \
      -p:Version="$(ver Version)" -p:FileVersion="$(ver FileVersion)" -p:InformationalVersion="$(ver InformationalVersion)" \
      -p:DebugType=none -p:DebugSymbols=false -nologo -v quiet
    cp "$PUB/SysAdminAgent.exe" "$STAGE/SysAdmin Agent/"
    rm -f "$ZIP"
    (cd "$STAGE" && zip -qr -X "$ZIP" "SysAdmin Agent")
    echo "$ZIP ($(du -h "$ZIP" | cut -f1)); файлов в сборке: $(ls "$PUB" | wc -l | tr -d ' ')"
  done
fi
