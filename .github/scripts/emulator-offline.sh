#!/usr/bin/env bash
# Offline walk through the app on an emulator. Installs the debug APK, gives it a dummy
# signed-in profile, switches the network off and opens the chat list, the tabs, a chat
# and the settings screens, Nagram's own included.
#
# emulator-smoke.sh cannot get past the login screen, because Telegram's test servers
# reject their documented codes. This script needs no login: without a network nothing can
# tell the app that the profile is not real, so every screen that works offline opens.
#
# Fails if the app crashes, freezes or does not start. Screenshots and logcat go to $OUT.
# Run it after emulator-smoke.sh: it reinstalls the app and switches the network off.
set -u
PKG=nu.gpu.nagram
OUT=${OUT:-smoke-offline}
APK=${APK:-$(ls TMessagesProj/build/outputs/apk/debug/*x86_64*.apk 2>/dev/null | head -1)}
# Multiplies every wait; raise it on an emulator without hardware acceleration. Freezes are
# only reported there, as everything is too slow for Android's five-second limit.
SLOW=${SLOW:-1}
SUMMARY=${GITHUB_STEP_SUMMARY:-/dev/stdout}
STEP=0
FAILED=0
mkdir -p "$OUT"

report() { echo "| $1 | $2 |" >> "$SUMMARY"; [ "$SUMMARY" = /dev/stdout ] || echo "$1: $2"; }
pause() { sleep $(($1 * SLOW)); }
pid() { adb shell pidof "$PKG" | tr -d '\r'; }
shot() { STEP=$((STEP + 1)); adb exec-out screencap -p > "$OUT/$(printf '%02d' $STEP)-$1.png"; }
SCREEN=$(adb shell wm size | grep -oE '[0-9]+x[0-9]+' | tail -1)
W=${SCREEN%x*}; H=${SCREEN#*x}
tap() { adb shell input tap $((W * $1 / 100)) $((H * $2 / 100)); }

# Takes a screenshot of what the previous step opened and checks that the same process is
# still alive and that no exception or freeze was logged since the last check.
PID=""
CRASH="Process: $PKG|>>> $PKG" # Java and native crashes of the app, not of other apps
check() {
  shot "$1"
  local now log
  now=$(pid)
  log=$(adb logcat -d -b main,system,crash 2>/dev/null)
  adb logcat -b all -c 2>/dev/null
  echo "$log" >> "$OUT/logcat.txt"
  if echo "$log" | grep -qE "$CRASH"; then
    report "$1" "**crash**"
    echo "$log" | grep -E -A25 "$CRASH" | head -60
    FAILED=1
  elif [ "$SLOW" = 1 ] && echo "$log" | grep -q "ANR in $PKG"; then
    report "$1" "**frozen**"
    echo "$log" | grep -A25 "ANR in $PKG" | head -40
    FAILED=1
  elif [ -z "$now" ]; then
    report "$1" "**app not running**"
    FAILED=1
  elif [ -n "$PID" ] && [ "$now" != "$PID" ]; then
    report "$1" "**app restarted**"
    FAILED=1
  else
    report "$1" "ok"
  fi
  PID=$now
  [ -n "$now" ] || launch
}
launch() {
  adb shell am start -W -n "$PKG/org.telegram.ui.LaunchActivity" >/dev/null 2>&1
  pause 8
  PID=$(pid)
}
open_link() { # name url
  adb shell am start -W -a android.intent.action.VIEW -d "$2" -p "$PKG" >/dev/null 2>&1
  pause 4
  check "$1"
}
back() { adb shell input keyevent KEYCODE_BACK; pause 1; }
# Taps the row with this text. Fails if the screen shows none or never holds still.
tap_text() {
  local b
  for _ in 1 2 3; do
    adb shell uiautomator dump /sdcard/ui.xml 2>&1 | grep -q "dumped to" && break
    pause 1
  done
  b=$(adb shell cat /sdcard/ui.xml | tr '>' '\n' | grep -E "(text|content-desc)=\"$1" | grep -oE 'bounds="[^"]*"' | head -1 | grep -oE '[0-9]+' | tr '\n' ' ')
  adb shell rm -f /sdcard/ui.xml
  [ -n "$b" ] || return 1
  set -- $b
  adb shell input tap $((($1 + $3) / 2)) $((($2 + $4) / 2))
}

# Opens and closes the screen behind the row with this text, scrolling down to find it.
open_row() { # name text
  local _
  for _ in 1 2 3 4 5 6 7 8; do
    if tap_text "$2"; then
      pause 3
      check "$1"
      back
      return
    fi
    adb shell input swipe $((W / 2)) $((H * 7 / 10)) $((W / 2)) $((H * 3 / 10)) 600; pause 1
  done
  report "$1" "**row \"$2\" not found**"
  FAILED=1
}

echo "## Offline walk through" >> "$SUMMARY"
echo "" >> "$SUMMARY"
echo "| Screen | Result |" >> "$SUMMARY"
echo "|---|---|" >> "$SUMMARY"

[ -n "${SKIP_INSTALL:-}" ] || adb uninstall "$PKG" >/dev/null 2>&1
[ -n "${SKIP_INSTALL:-}" ] || adb install -r -g "$APK" >/dev/null || { report "Install" "**failed**"; exit 1; }
adb shell cmd connectivity airplane-mode enable 2>/dev/null
adb shell svc wifi disable 2>/dev/null
adb shell svc data disable 2>/dev/null

# The profile is a serialized TL_user (self, access_hash, first_name, phone), as
# UserConfig.saveConfig writes it. The constructor changes with the API layer, so read it
# from the source.
python3 - > "$OUT/userconfing.xml" <<'PY'
import base64, re, struct
src = open('TMessagesProj/src/main/java/org/telegram/tgnet/TLRPC.java', encoding='utf-8').read()
constructor = int(re.search(r'class TL_user extends User \{\s*public static final int constructor = (0x[0-9A-Fa-f]+)', src)[1], 16)
def string(s):
    b = s.encode()
    b = bytes([len(b)]) + b
    return b + b'\0' * (-len(b) % 4)
flags = 1 << 10 | 1 << 0 | 1 << 1 | 1 << 4
user = struct.pack('<IIIqq', constructor, flags, 0, 5000000001, 1) + string('Nagram') + string('10000000001')
print("<?xml version='1.0' encoding='utf-8' standalone='yes' ?>")
print('<map><string name="user">%s</string><int name="selectedAccount" value="0" />' % base64.b64encode(user).decode())
print('<boolean name="syncContacts" value="false" /></map>')
PY
adb shell am force-stop "$PKG"
adb shell run-as "$PKG" mkdir -p shared_prefs
adb shell run-as "$PKG" "sh -c 'cat > shared_prefs/userconfing.xml'" < "$OUT/userconfing.xml"

adb logcat -b all -c 2>/dev/null
launch
pause 8
check "chat-list"
if ! adb shell run-as "$PKG" cat shared_prefs/userconfing.xml | grep -q 'name="user"'; then
  report "Dummy profile" "**not accepted, the app logged out**"
  FAILED=1
fi

# Bottom tabs, left to right.
for t in 38 62 86 14; do tap $t 95; pause 3; check "tab-at-$t"; done

# A chat: Saved Messages. The message stays "sending", which is enough to draw its cell.
open_link "chat" "tg://settings/saved-messages"
tap 45 95; pause 2
adb shell input text "Offline%stest%smessage"; pause 2
check "chat-typing"
tap 93 95; pause 2
adb shell input keyevent KEYCODE_ENTER; pause 2
check "chat-sent"
back; back

# Nagram's settings.
for s in "" /general /chat /experimental /translator /emoji /about; do
  open_link "nagram-settings${s/\//-}" "tg://neko$s"
  adb shell input swipe $((W / 2)) $((H * 3 / 4)) $((W / 2)) $((H / 4)) 300; pause 1
  check "nagram-settings${s/\//-}-scrolled"
  back
done

# Nagram's screens that have no link.
open_link "nagram-settings" "tg://neko"
open_row "nagram-passcode" "Passcode"
back
open_link "nagram-experimental" "tg://neko/experimental"
open_row "nagram-ghost-mode" "Ghost Mode"
open_row "nagram-message-filters" "Message Filters"
back

# The datacenter list pings all datacenters when it opens; without a network each ping has
# to end by itself after 10 seconds.
open_link "about" "tg://neko/about"
if tap_text "Datacenter Status"; then
  pause 4
  check "datacenter-status"
  sleep 12
  check "datacenter-status-timeout"
  back
else
  report "datacenter-status" "**row not found**"
  FAILED=1
fi
back

# Telegram's settings screens that Nagram changes.
for s in "" /notifications /privacy /privacy/blocked/list /devices /folders /data \
         /data/storage/usage /data/proxy/list /appearance /appearance/themes \
         /appearance/stickers-and-emoji/all /appearance/stickers-and-emoji/emoji/suggest \
         /language /power-saving /qr-code /my-profile /my-profile/edit /calls; do
  open_link "settings${s//\//-}" "tg://settings$s"
  back
done
check "end"

adb shell svc wifi enable 2>/dev/null
adb shell cmd connectivity airplane-mode disable 2>/dev/null
report "Result" "$([ $FAILED = 0 ] && echo ok || echo '**failed**')"
exit $FAILED
