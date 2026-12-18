#!/usr/bin/env bash
# Start-Test im Android-Emulator: installiert die APK, startet die App und
# prueft, dass sie weiterlaeuft. Ergebnisse (Bildschirmfoto, Protokolle)
# liegen im Ordner smoke_out.

PKG=de.meinforstrevier.app
APK=Mein_Forstrevier.apk
OUT=smoke_out
mkdir -p "$OUT"

adb wait-for-device
echo "Android-Version: $(adb shell getprop ro.build.version.release | tr -d '\r')"
echo "Speicherseitengroesse: $(adb shell getconf PAGE_SIZE | tr -d '\r')"

if ! adb install -r "$APK"; then
  echo "FEHLER: Installation fehlgeschlagen"
  exit 1
fi

adb shell pm grant "$PKG" android.permission.ACCESS_FINE_LOCATION
adb shell pm grant "$PKG" android.permission.ACCESS_COARSE_LOCATION

adb logcat -c
adb shell am start -W -n "$PKG/.MainActivity" | tee "$OUT/am_start.txt"

sleep 30
PID1=$(adb shell pidof "$PKG" | tr -d '\r')
sleep 15
PID2=$(adb shell pidof "$PKG" | tr -d '\r')

adb exec-out screencap -p > "$OUT/start.png" || true
adb logcat -d > "$OUT/logcat_alles.txt" || true
adb logcat -d -b crash > "$OUT/logcat_absturz.txt" || true

if [ -z "$PID2" ]; then
  echo "FEHLER: Die App laeuft nicht mehr (nach 30 s: '$PID1', nach 45 s: '$PID2')."
  echo "--- Start der Oberflaeche ---"
  cat "$OUT/am_start.txt"
  echo "--- Absturz-Protokoll (letzte Zeilen) ---"
  tail -n 60 "$OUT/logcat_absturz.txt"
  echo "--- Hinweise im Protokoll ---"
  grep -E "Fatal signal|SIGSEGV|SIGABRT|has died|ANR in|UnsatisfiedLinkError|$PKG" "$OUT/logcat_alles.txt" | tail -n 60
  exit 1
fi
echo "OK: Die App laeuft (Prozess $PID2)."
