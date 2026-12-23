#!/usr/bin/env bash
# Host-side inspection of the Henka release APK.
# Requires: sha256sum, zip/unzip or python3, readelf, JDK (apksigner), and an
# arm64-host aapt2 (Gradle's cached transform on this aarch64 machine).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APK="${1:-$ROOT/flutter_app/build/app/outputs/flutter-apk/app-release.apk}"
JAVA_HOME="${JAVA_HOME:-/root/.toolchains/jdk17}"
APKSIGNER="${APKSIGNER:-$JAVA_HOME/bin/apksigner}"
[ -x "$APKSIGNER" ] || APKSIGNER="/root/.toolchains/android-sdk/build-tools/36.0.0/apksigner"
AAPT2="${HENKA_AAPT2:-}"
if [ -z "$AAPT2" ] || [ ! -x "$AAPT2" ]; then
  AAPT2="$(find /root/.gradle/caches -type f -path '*aapt2-*-linux_arm64/aapt2' 2>/dev/null | head -n 1)"
fi
[ -x "$AAPT2" ] || { echo "aapt2 (linux_arm64) not found; set HENKA_AAPT2" >&2; exit 2; }
export JAVA_HOME
export PATH="$JAVA_HOME/bin:$PATH"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/henka-release-check.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

echo "artifact: flutter_app/build/app/outputs/flutter-apk/app-release.apk"
ls -l "$APK"
sha256sum "$APK"

echo "--- aapt2 dump permissions ---"
"$AAPT2" dump permissions "$APK"
if "$AAPT2" dump permissions "$APK" | grep -q "android.permission.INTERNET"; then
  echo "CHECK: INTERNET permission is PRESENT (used only for opt-in online processing)"
else
  echo "CHECK: INTERNET permission is ABSENT"
fi
if "$AAPT2" dump permissions "$APK" | grep -q "android.permission.VIBRATE"; then
  echo "CHECK: VIBRATE permission is PRESENT (optional haptic cues)"
else
  echo "CHECK: VIBRATE permission is ABSENT"
fi

echo "--- aapt2 dump badging ---"
"$AAPT2" dump badging "$APK" | grep -E '^(package:|targetSdkVersion:|application-label:|launchable-activity:|native-code:)' || true

echo "--- manifest xmltree components ---"
"$AAPT2" dump xmltree "$APK" --file AndroidManifest.xml | awk '
  /E: (activity|service|provider|receiver)/ {show=1}
  /E: intent-filter|E: meta-data/ {show=1}
  /A: http:\/\/schemas.android.com\/apk\/res\/android:name/ {if(show) print}
  /A: http:\/\/schemas.android.com\/apk\/res\/android:exported/ {if(show) print}
  /A: http:\/\/schemas.android.com\/apk\/res\/android:foregroundServiceType/ {if(show) print}
'

echo "--- native libs ---"
unzip -lv "$APK" 'lib/*' | awk 'NR>3 && $8 ~ /^lib\// {printf "%-66s size=%-9s method=%-7s cmpr=%s\n", $8, $1, $2, $4}'
echo "entries: $(unzip -Z1 "$APK" | wc -l)"

unzip -qq "$APK" 'lib/*' -d "$WORK"
echo "--- LOAD alignment of extracted libs ---"
find "$WORK/lib" -type f -name '*.so' | sort | while read -r so; do
  rel="${so#"$WORK"/}"
  aligns="$(readelf -lW "$so" | awk '/LOAD/{print $NF}' | sort -u | tr '\n' ',' | sed 's/,$//')"
  printf "%-55s LOAD-align=[%s]\n" "$rel" "$aligns"
done

echo "--- signing status ---"
"$APKSIGNER" verify --verbose "$APK" 2>&1 || true
