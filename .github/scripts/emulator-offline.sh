#!/usr/bin/env bash
# Offline walk through the app on an emulator. Installs the debug APK, gives it a dummy
# signed-in profile with a few chats (emulator-test-data.py), switches the network off and
# opens the chat list, the tabs, the chats with their menus and the settings screens,
# Nagram's own included.
#
# emulator-smoke.sh cannot get past the login screen, because Telegram's test servers
# reject their documented codes. This script needs no login: without a network nothing can
# tell the app that the profile is not real, so every screen that works offline opens.
#
# Fails if the app crashes, freezes or does not start, if a screen does not open or lacks
# something it should show, or if a label of Nagram's settings has no text. Screenshots and
# logcat go to $OUT.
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

# No call may wait forever; adb logcat, for one, does when the emulator is gone.
adb() { timeout --foreground $((120 * SLOW)) adb "$@"; }
report() { echo "| $1 | $2 |" >> "$SUMMARY"; [ "$SUMMARY" = /dev/stdout ] || echo "$1: $2"; }
pause() { sleep $(($1 * SLOW)); }
pid() { adb shell pidof "$PKG" | tr -d '\r'; }
shot() { STEP=$((STEP + 1)); adb exec-out screencap -p > "$OUT/$(printf '%02d' $STEP)-$1.png"; }

# A phone-sized screen of 360 x 720 dp, whatever the emulator has. Its default is so small that menus have to scroll.
W=640; H=1280
finish() {
  kill "$LOGCAT" 2>/dev/null
  adb shell "wm size reset; wm density reset"
  adb shell svc wifi enable 2>/dev/null
  adb shell cmd connectivity airplane-mode disable 2>/dev/null
}
command adb logcat -b all > "$OUT/logcat.txt" 2>/dev/null & LOGCAT=$! # kept up to the last line if the emulator crashes
trap finish EXIT
adb shell "wm size ${W}x$H; wm density 284"

# Takes a screenshot of what the previous step opened and checks that the same process is
# still alive and that no exception or freeze was logged since the last check.
PID=""
CRASH="Process: $PKG|>>> $PKG" # Java and native crashes of the app, not of other apps
check() {
  if [ "$(adb get-state 2>/dev/null)" != device ]; then
    report "$1" "**the emulator is gone**"
    exit 1
  fi
  shot "$1"
  local now log
  now=$(pid)
  log=$(adb logcat -d -b main,system,crash 2>/dev/null)
  adb logcat -b all -c 2>/dev/null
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
# Starts the app with the dummy profile. The network engine remembers the user id, finds no
# key for it at the next start and signs the user out, so its file goes before every start.
launch() {
  adb shell am force-stop "$PKG"
  adb shell run-as "$PKG" "sh -c 'mkdir -p shared_prefs; rm -f files/tgnet.dat*; cat > shared_prefs/userconfing.xml'" < "$OUT/userconfing.xml"
  adb shell am start -W -n "$PKG/org.telegram.ui.LaunchActivity" >/dev/null 2>&1
  pause 8
  PID=$(pid)
}
# Reads the views on the screen into VIEWS, one per line. Leaves it empty if the screen never holds still.
look() {
  local _
  VIEWS=""
  for _ in 1 2 3; do
    if adb shell uiautomator dump /sdcard/ui.xml 2>&1 | grep -q "dumped to"; then
      VIEWS=$(adb shell cat /sdcard/ui.xml | tr '>' '\n')
      break
    fi
    pause 1
  done
  adb shell rm -f /sdcard/ui.xml
}
fail() { report "$1" "**$2**"; FAILED=1; } # name reason
# Checks the screen that the last step opened. VIEWS has to hold what was on the screen before it.
opened() { # name
  local _ before=$VIEWS
  for _ in 1 2 3 4 5; do
    pause 2
    look
    if [ -n "$VIEWS" ] && [ "$VIEWS" != "$before" ]; then
      check "$1"
      return
    fi
  done
  check "$1"
  fail "$1" "did not open"
}
# Finds the first view whose text or description starts with this text; its centre goes to X and Y.
find_view() { # text
  local b
  look
  b=$(grep -E "(text|content-desc)=\"$1" <<< "$VIEWS" | grep -oE 'bounds="[^"]*"' | head -1 | grep -oE '[0-9]+' | tr '\n' ' ')
  [ -n "$b" ] || return 1
  set -- $b
  X=$((($1 + $3) / 2)); Y=$((($2 + $4) / 2))
}
# Tries again a few times, as the screen may still be opening.
expect_view() { # name text
  local _
  for _ in 1 2 3 4 5; do
    find_view "$2" && return
    pause 2
  done
  fail "$1" "\"$2\" not found"
  return 1
}
open_view() { # name text
  expect_view "$1" "$2" || return
  adb shell input tap $X $Y
  opened "$1"
}
open_link() { # name url
  look
  adb shell am start -W -a android.intent.action.VIEW -d "$2" -p "$PKG" >/dev/null 2>&1
  opened "$1"
}
scroll() { # from to, in percent of the height
  adb shell input swipe $((W / 2)) $((H * $1 / 100)) $((W / 2)) $((H * $2 / 100)) 500
  pause 1
}
# Opens and closes the screen behind the row with this text, scrolling down to find it.
open_row() { # name text
  local _
  for _ in 1 2 3 4 5 6 7 8; do
    if find_view "$2" && [ $Y -lt $((H * 88 / 100)) ]; then # not under the navigation bar
      adb shell input tap $X $Y
      opened "$1"
      back
      return
    fi
    scroll 70 30
  done
  fail "$1" "row \"$2\" not found"
}
back() { adb shell input keyevent KEYCODE_BACK; pause 1; }
# Types into the field with the cursor. Android drops key presses that wait too long for the
# keyboard, as they may while it is starting, so this looks at the result and tries again.
type_text() { # text
  local _
  for _ in 1 2 3 4; do
    adb shell input text "${1// /%s}"
    pause 2
    find_view "$1" && return
    adb shell input keyevent KEYCODE_MOVE_END $(printf 'KEYCODE_DEL %.0s' {1..30})
    pause 2
  done
}
# A label without a text is shown as LOC_ERR:<name>.
check_labels() { # name
  local missing
  missing=$(grep -oE 'LOC_ERR[^"]*' <<< "$VIEWS" | sort -u | paste -sd' ')
  [ -z "$missing" ] || fail "$1" "labels without a text: $missing"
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

DATA="python3 .github/scripts/emulator-test-data.py"
$DATA profile > "$OUT/userconfing.xml" || exit 1

# The first start creates the database; the chats are added to it while the app is stopped.
adb logcat -b all -c 2>/dev/null
launch
pause 8
check "first-start"
adb shell am force-stop "$PKG"
for f in cache4.db cache4.db-wal cache4.db-shm; do
  adb exec-out "run-as $PKG cat files/$f 2>/dev/null" > "$OUT/$f"
  [ -s "$OUT/$f" ] || rm -f "$OUT/$f"
done
if $DATA chats "$OUT/cache4.db"; then
  adb shell run-as "$PKG" "sh -c 'rm -f files/cache4.db-wal files/cache4.db-shm; cat > files/cache4.db'" < "$OUT/cache4.db"
else
  fail "Test chats" "not written"
fi
rm -f "$OUT"/cache4.db*

adb logcat -b all -c 2>/dev/null
launch
pause 8
check "chat-list"
if ! adb shell run-as "$PKG" cat shared_prefs/userconfing.xml | grep -q 'name="user"'; then
  fail "Dummy profile" "not accepted, the app logged out"
fi

# The tabs of the main screen. The contacts come from the database, long account ids included.
open_view "tab-contacts" "Contacts"
expect_view "tab-contacts" "Alice"
open_view "tab-settings" "Settings"
open_view "tab-profile" "Profile"
open_view "tab-chats" "Chats"

# A chat with its menus and panels. The new message stays "sending" without a network.
# Links open on top of the current screen, so it only has to go back from menus and panels.
open_link "chat" "tg://openmessage?user_id=5000000002"
open_view "chat-message-menu" "See you tomorrow"
open_view "chat-message-details" "Details"
back
open_view "chat-menu" "More options"
back
open_view "chat-attach" "Attach media"
back
open_view "chat-emoji" "Emoji, stickers"
back
expect_view "chat-keyboard" "Message" && adb shell input tap $X $Y
pause 3
check "chat-keyboard"
type_text "Offline test message"
expect_view "chat-typed" "Offline test message"
# The send button is wider than its circle, and the button of the input menu covers its left half.
expect_view "chat-sent" "Send" && adb shell input tap $((W * 92 / 100)) $Y
opened "chat-sent"
expect_view "chat-sent" "Message" # the field is empty again
expect_view "chat-sent" "Offline test message"
# With its closing quote the text fits only the name, not the whole header, whose centre can be in the status bar.
open_view "chat-profile" 'Alice"'

for c in "group 2000000001 Bob&#10;Last_message_in_the_group Test_group" \
         "channel 2000000002 Last_post_in_the_channel Test_channel"; do
  set -- $c
  open_link "$1" "tg://openmessage?chat_id=$2"
  open_view "$1-message-menu" "${3//_/ }"
  back
  open_view "$1-profile" "${4//_/ }\""
done

# Nagram's settings.
for s in "" /general /chat /experimental /translator /emoji /about; do
  n="nagram-settings${s/\//-}"
  open_link "$n" "tg://neko$s"
  check_labels "$n"
  scroll 75 25
  check "$n-scrolled"
  look
  check_labels "$n-scrolled"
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
# to end by itself after 10 seconds. Only the new network engine does that; debug builds use it.
open_link "about" "tg://neko/about"
open_view "datacenter-status" "Datacenter Status"
sleep 12
expect_view "datacenter-status-timeout" "Unavailable"
check "datacenter-status-timeout"
back; back

# Telegram's settings screens that Nagram changes.
for s in "" /notifications /privacy /privacy/blocked/list /devices /folders /data \
         /data/storage/usage /data/proxy/list /appearance /appearance/themes \
         /appearance/stickers-and-emoji/all /appearance/stickers-and-emoji/emoji/suggest \
         /language /power-saving /qr-code /my-profile /my-profile/edit /calls; do
  open_link "settings${s//\//-}" "tg://settings$s"
  back
done

# Premium accounts have News in the place of the Contacts tab.
$DATA premium > "$OUT/userconfing.xml"
launch
pause 8
open_view "tab-news" "News"
check "end"

report "Result" "$([ $FAILED = 0 ] && echo ok || echo '**failed**')"
exit $FAILED
