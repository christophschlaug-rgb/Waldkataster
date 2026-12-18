#!/usr/bin/env bash
# Start-Test im Android-Emulator: installiert die APK, startet die App und
# prueft, dass sie nicht abstuerzt. Ergebnisse (Bildschirmfoto, Protokoll)
# liegen im Ordner smoke_out.

PKG=de.meinforstrevier.app
APK=Mein_Forstrevier.apk
OUT=smoke_out
mkdir -p "$OUT"

adb wait-for-device
adb shell getprop ro.build.version.release > "$OUT/android_version.txt"
echo "Android-Version: $(cat "$OUT/android_version.txt")"
echo "Speicherseitengroesse: $(adb shell getconf PAGE_SIZE | tr -d '\r')"

if ! adb install -r "$APK"; then
  echo "FEHLER: Installation fehlgeschlagen"
  exit 1
fi

adb shell pm grant "$PKG" android.permission.ACCESS_FINE_LOCATION
adb shell pm grant "$PKG" android.permission.ACCESS_COARSE_LOCATION

adb logcat -c
adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1 > /dev/null 2>&1
sleep 35

adb exec-out screencap -p > "$OUT/start.png" || true
adb logcat -d > "$OUT/logcat.txt" || true

PID=$(adb shell pidof "$PKG" | tr -d '\r')
if [ -z "$PID" ]; then
  echo "FEHLER: Die App laeuft nicht mehr (abgestuerzt oder beendet)."
  grep -E "FATAL EXCEPTION|AndroidRuntime|UnsatisfiedLinkError" "$OUT/logcat.txt" | head -n 40
  exit 1
fi
if grep -q "FATAL EXCEPTION" "$OUT/logcat.txt"; then
  echo "FEHLER: Absturz im Protokoll gefunden."
  grep -A 12 "FATAL EXCEPTION" "$OUT/logcat.txt" | head -n 60
  exit 1
fi
echo "OK: Die App laeuft (Prozess $PID)."
