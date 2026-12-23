#!/usr/bin/env bash
# Checks that the resource shrinker has not removed any of the fork's strings from an APK. The settings look up
# their labels by name; a string that is missing shows up as "LOC_ERR:<key>" in the app.
#
# Usage: check-apk-strings.sh APK...
set -euo pipefail

aapt2=$(find "$ANDROID_HOME/build-tools" -name aapt2 | sort -V | tail -1)
expected=$(grep -ho '<string name="[^"]*"' TMessagesProj/src/main/res/values/strings_*.xml | cut -d'"' -f2 | sort -u)
[ -n "$expected" ] || { echo "::error::No strings found in TMessagesProj/src/main/res/values/strings_*.xml"; exit 1; }

failed=0
for apk in "$@"; do
  present=$("$aapt2" dump resources "$apk" | grep -oE '^ +resource 0x[0-9a-f]+ string/[^ ]+' | cut -d/ -f2 | sort -u)
  missing=$(comm -23 <(echo "$expected") <(echo "$present"))
  if [ -n "$missing" ]; then
    echo "::error::$(basename "$apk") lacks $(echo "$missing" | wc -l) of the fork's strings: $(echo "$missing" | head -10 | paste -sd' ')"
    failed=1
  else
    echo "$(basename "$apk"): all $(echo "$expected" | wc -l) strings of the fork are present"
  fi
done
exit $failed
