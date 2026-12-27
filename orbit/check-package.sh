#!/bin/bash
# Checks a finished Orbit.app before it goes to the App Store: the widgets and
# the Watch app are inside, all carry the same version and a privacy manifest,
# and nothing meant only for tests or test builds is. Usage: ./check-package.sh path/to/Orbit.app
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
for inside in . PlugIns/OrbitWidgets.appex Watch/OrbitWatch.app; do
  [ -f "$app/$inside/PrivacyInfo.xcprivacy" ] || { echo "No privacy manifest: $inside"; exit 1; }
done

if [ -n "$(find "$app" -name '*.storekit')" ]; then
  echo "The test store's product list is inside the app"; exit 1
fi
# Debug builds keep their code in a library next to the app.
if [ -n "$(find "$app" -name '*.debug.dylib')" ]; then
  echo "This is a Debug build"; exit 1
fi

code="$(strings "$app/Orbit")"
has() { grep -E "$1" <<<"$code" >/dev/null; }
# Finding nothing only means something when the names can be read at all.
has 'SamsungTizenAdapter' || { echo "The app's code can't be read"; exit 1; }
if has 'RokuAdapter|FireTVAdapter|SonyBraviaSupplement'; then
  echo "A brand meant only for test builds is inside the app"; exit 1
fi
if has 'TVHTTPFixture|FaultyChannel|FakeViera|Pretend(TV|Home|Set|Wire|Channel|Store)|FakeAndroidBox|makeTestSession|isUnderTest|triesUnfinishedBrands'; then
  echo "Test code is inside the app"; exit 1
fi
# Apple wants a reason for reading the clock that counts from the last restart.
if has 'systemUptime' && ! grep -q 'SystemBootTime' <<<"$(plutil -convert xml1 -o - "$app/PrivacyInfo.xcprivacy")"; then
  echo "The privacy manifest doesn't declare the system clock"; exit 1
fi
echo "OK: $(read_key "$app" CFBundleShortVersionString) ($(read_key "$app" CFBundleVersion))"
