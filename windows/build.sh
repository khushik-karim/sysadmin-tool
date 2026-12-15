#!/bin/bash
# Сборка Windows-версии: самодостаточный .exe в одном файле (x64 и ARM64), упакованный в zip.
# Работает на macOS/Linux/Windows с .NET SDK. Результат: build/SysAdminTool-Windows-x64.zip и -arm64.zip
set -euo pipefail
cd "$(dirname "$0")"
ROOT="$(cd .. && pwd)"
OUT="$ROOT/build"
mkdir -p "$OUT"
export DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_NOLOGO=1
[ -d /opt/homebrew/opt/dotnet/libexec ] && export DOTNET_ROOT="${DOTNET_ROOT:-/opt/homebrew/opt/dotnet/libexec}"

for RID in ${RIDS:-win-x64 win-arm64}; do
  ARCH="${RID#win-}"
  PUB="obj/publish/$RID"
  rm -rf "$PUB"
  dotnet publish -c Release -r "$RID" --self-contained true -o "$PUB" \
    -p:PublishSingleFile=true \
    -p:IncludeNativeLibrariesForSelfExtract=true \
    -p:EnableCompressionInSingleFile=true \
    -p:DebugType=none -p:DebugSymbols=false \
    -nologo -v quiet
  # в архив — только сам .exe
  STAGE="obj/stage/$RID/SysAdmin Tool"
  rm -rf "obj/stage/$RID"; mkdir -p "$STAGE"
  cp "$PUB/SysAdminTool.exe" "$STAGE/SysAdminTool.exe"
  ZIP="$OUT/SysAdminTool-Windows-$ARCH.zip"
  rm -f "$ZIP"
  (cd "obj/stage/$RID" && zip -qr -X "$ZIP" "SysAdmin Tool")
  echo "$ZIP ($(du -h "$ZIP" | cut -f1))"
done
