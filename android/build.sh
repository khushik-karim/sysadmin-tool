#!/bin/bash
# Сборка APK SysAdmin Tool для Android.
# Нужны JDK 17, Android SDK (platform 35, build-tools 35) и Gradle 8.11+.
set -euo pipefail
cd "$(dirname "$0")"

export JAVA_HOME="${JAVA_HOME:-/opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home}"
export ANDROID_HOME="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
echo "sdk.dir=$ANDROID_HOME" > local.properties

GRADLE="${GRADLE:-$(command -v gradle || echo "$HOME/.gradle/dists/gradle-8.11.1/bin/gradle")}"
"$GRADLE" --no-daemon -q assembleRelease

mkdir -p ../build
cp app/build/outputs/apk/release/app-release.apk "../build/SysAdminTool.apk"
echo "Готово: build/SysAdminTool.apk"
