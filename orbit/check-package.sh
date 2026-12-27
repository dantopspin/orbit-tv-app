#!/bin/bash
# Checks a finished Orbit.app before it goes to the App Store: the widgets and
# the Watch app are inside, all carry the same version, and no pretend TV from
# the tests is. Usage: ./check-package.sh path/to/Orbit.app
set -euo pipefail
app="${1:?Give the path to Orbit.app}"

read_key() { plutil -extract "$2" raw -o - "$1/Info.plist"; }

for inside in "PlugIns/OrbitWidgets.appex" "Watch/OrbitWatch.app"; do
  [ -d "$app/$inside" ] || { echo "Missing: $inside"; exit 1; }
  for key in CFBundleShortVersionString CFBundleVersion; do
    [ "$(read_key "$app" $key)" = "$(read_key "$app/$inside" $key)" ] ||
      { echo "$inside has another $key"; exit 1; }
  done
done

if strings "$app/Orbit" | grep -qE 'TVHTTPFixture|FaultyChannel|FakeViera|PretendTV|FakeAndroidBox'; then
  echo "Test code is inside the app"; exit 1
fi
echo "OK: $(read_key "$app" CFBundleShortVersionString) ($(read_key "$app" CFBundleVersion))"
