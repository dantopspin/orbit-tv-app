# X96Q PRO: why no remote app can control it

28 December 2026. One real box, the owner's measurements, repeated port tests
from a Mac, and public sources. Nothing was changed on the box.

## Short answer

The box is on and reachable, but nothing on it is listening for a remote. Orbit
and Google's own app fail at the same point, before any pairing. The most likely
cause is firmware that contains Google's remote service without the system parts
it depends on. That is **not proven** until the checks in "On the box" are done.

Orbit's Android TV engine needs no change for this. Its explanations did, and
those are improved. The box also belongs to a family with documented
preinstalled malware, which matters more than the remote.

## Confirmed and not confirmed

| Confirmed | How |
| --- | --- |
| The box answers pings, with uneven delays (once up to 4.9 s) | Owner's tests; repeated: 5 of 5, 8 to 343 ms |
| Ports 6465, 6466, 6467 and 5555 are refused, not silent | Owner's tests and a repeat. 8008, 8009 (Cast) and 7000 are refused too |
| No Android TV, ADB or Cast service was announced | Bonjour, owner's test and a repeat |
| Google TV for iPhone can't find it either | Owner's test |
| Android 10 starts its TV remote support only on builds marked as a TV, and accepts one app, named in the firmware. The standard value is empty | Android 10 source, below |

| Likely, not confirmed | Why |
| --- | --- |
| It really runs Android 10, not 11 | The December 2019 security patch is older than Android 11. Other X96Q boxes with the same `eros-p1` name report "11", "12" and "16.1" while their API level is 29, which is Android 10 |
| It isn't Google certified | 19 public X96Q builds are all signed with test keys. Play Store can confirm it for this box |
| The firmware lacks the setup that the remote service needs | It fits everything measured, but nobody has read this box's logs |

| Unknown | |
| --- | --- |
| Whether this box carries malware | Nothing measured here shows it either way |
| Whether the maker has its own network remote | No documentation or project for one was found |

## Why a service can be "enabled" and still closed

"Installed and enabled" in settings only means that the app isn't switched off.
Android 10 has three more conditions:

1. The build must be marked as a TV (`leanback`). Otherwise the system's TV
   remote support is never started (`SystemServer.java`, line 1733).
2. The firmware must name the remote app it trusts
   (`config_tvRemoteServicePackage`). In standard Android this is empty, and each
   maker has to fill it in (`config.xml`, line 3443).
3. The app needs `TV_VIRTUAL_REMOTE_CONTROLLER`, which only apps built into the
   firmware can get.

If one is missing, Android ignores the app and writes "Ignoring atv remote
provider service" to its log. Whether Google's app then keeps its ports closed
is a reasonable conclusion, not something Google documents. A crash at start
would look the same from outside.

So updating or reinstalling the app probably won't help: conditions 1 and 2 are
in the firmware. Of 18 X96Q builds with a readable app list, one had the
service at all.

Source: `aosp-mirror/platform_frameworks_base`, `android10-release`,
`37a24f52e6be75e7f7db461e3bee465152318c99`, Apache-2.0. Read, not copied.

## Security of this kind of box

- Kaspersky (May 2026) names X96Q among no-name brands to be wary of.
- One X96Q was found with the Katana botnet, sending about 27 Mbit/s. Another
  firmware silently installed ad apps and gave anyone on the Wi-Fi full control.
- The FBI (I-060525-PSA, June 2025) names no model, but lists missing Play
  Protect certification and unknown brands as warning signs.

These are other boxes. For this one: use the guest Wi-Fi if the router has one,
don't sign in with an important Google account, and look at its upload traffic
in the router. A factory reset may not remove something built into the firmware.

## What to try

**Without risk, in this order**

1. Unplug the box for 30 seconds, start it, wait two minutes, try Orbit again.
2. In Play Store on the box: Settings, About. Note whether it says certified.
3. In the settings of Android TV Remote Service: Force stop, Clear data,
   restart. In Play Store, install its update if one is offered.
4. **Try the Daewoo's own remote on the box.** Turn on HDMI-CEC on both. If the
   TV remote's arrows move the box, the TV passes buttons on. Orbit's Beta
   support for Vestel TVs might then reach the box through the TV. Nobody has
   tested that.
5. Use a network cable once, to rule out weak Wi-Fi. It won't open the ports.

**Not recommended:** other firmware (owners report dead boxes), remote service
files from download sites, or leaving network debugging on.

**If a phone remote matters most:** a Google certified box is the dependable
answer. Orbit already speaks its protocol.

## Other ways to control such boxes

| Way | What it could do | Verdict |
| --- | --- | --- |
| Maker's own protocol | Unknown | Nothing documented. Don't guess |
| ADB (Android's debugging) | Everything, about 70 to 300 ms per press | Not for customers |
| Orbit receiver app on the box | Limited on Android 10 | Not now |
| Through the TV with HDMI-CEC | Arrows, OK, Back, if both support it | Free to test |
| Bluetooth or infrared from iPhone | Nothing | iOS doesn't let apps act as a Bluetooth remote, and iPhones have no infrared |

**ADB.** Encrypted pairing with a code came with Android 11. On Android 10, it
usually takes a USB cable to switch on, then runs unencrypted. ADB gives far
more than a remote: apps, files and settings. On some X96Q firmware it asks for
no permission at all. This box refuses port 5555 today, which is the safer
state. Customers would have to weaken their box to use it, so it doesn't fit
Orbit's rules. Apple's guidelines don't mention ADB; how App Review would react
is unknown.

**Receiver app.** What Android allows a normal app:

| Feature | Android 10 | Android 13 and later |
| --- | --- | --- |
| Home, Back | Yes, as an accessibility service | Yes |
| Arrows and OK | **No** general way | Yes |
| Volume | Mostly | Mostly |
| Play and pause | With notification access, which some X96Q firmware blocks | Same |
| Typing | Only as the chosen keyboard | Same |
| Any key (`INJECT_EVENTS`) | No, only the maker's own apps | No |

Arrows are the heart of a remote, and they are missing exactly where the
receiver is needed. It would also be a second product: a Google Play
accessibility declaration, its own pairing and security, and support for boxes
that may be infected. Apple's rule 4.2.3 says an app must work without another
app, so it could only ever be an extra. Worth another look only if many
customers have boxes with Android 13 or later and no remote service.

## Business view

Orbit can't honestly promise "works with any Android box", and shouldn't
advertise the X96Q PRO. What pays off is telling people early and clearly that
the box is the cause. That avoids refunds and bad reviews. Free users find out
before they buy, because connecting one TV is free.

## What changed in Orbit

| Situation | Before | Now |
| --- | --- | --- |
| On, port closed | "Nothing answered … off, asleep, or on a different network" in the details | "Closed. The device is on, but this service isn't running on it" |
| On, but slow to answer | Checked for 1.2 s, then called absent | One 5 s look runs beside the others |
| Nothing answers | "No TV services answered" | Unchanged |
| Pairing or permission failure | Its own message | Unchanged |
| Advice | Restart, check the service | Also: if Google TV can't find it either, the cause is in the box |

Same screen and layout, no new brand, no change to connecting, pairing or
security. Not added: a line for "never announces itself", because the advice
would be the same.

**Tests.** Six new ones copy this box: every port closed, no announcement,
answers after 3.4 s, never an answer, wording, no TV added, no code asked for,
no repeated checks. Five are simulated and one uses real closed ports on a Mac.
Mac suite: 445 run, 1 skipped, 0 failures. The iPhone app compiles. The new
wording hasn't been seen on an iPhone or tried against the box.

## More checks

**From the Mac.** Replace `BOX` with the box's address.

```bash
for p in 6465 6466 6467 5555 8008 8009; do nc -vz -G 5 BOX $p; done
```

```bash
ping -c 30 BOX
```

```bash
dns-sd -B _androidtvremote2._tcp local.
```

Run the last one while the box restarts, and stop it with Control-C. A service
that appears briefly and goes away means a crash, not a missing part.

**On the box, the deciding checks.** They need `adb` on the Mac and a USB
connection to the box (H313 boxes usually need a USB-A to USB-A cable). They
only read. Switch USB debugging off afterwards.

```bash
adb shell getprop ro.build.version.sdk
```

```bash
adb shell pm list features | grep leanback
```

```bash
adb shell dumpsys package com.google.android.tv.remote.service | grep -E "codePath|versionName|TV_VIRTUAL_REMOTE"
```

```bash
adb logcat -d | grep -iE "TvRemoteProv|tv.remote.service"
```

| Result | Meaning |
| --- | --- |
| `29` | Android 10, whatever the settings say |
| No `leanback` | Condition 1 fails. Only firmware can fix it |
| "has not been set and/or whitelisted" | Condition 2 fails. Only firmware can fix it |
| `codePath` starts with `/data` and there is no system copy | It was added later, so condition 3 fails |
| Crash lines | A different version of the service might help |

## Sources

| Repository | Revision | License | Used for |
| --- | --- | --- | --- |
| [tronikos/androidtvremote2](https://github.com/tronikos/androidtvremote2) | `387de891bd7d0cacf44ede7841470db153c53009` | Apache-2.0 | The protocol Orbit already speaks |
| [amrakshay/android-tv-remote](https://github.com/amrakshay/android-tv-remote) | `8610e2f5c356942169bdf4d29be3ba5c07983f2f` | MIT | A TV without the service, controlled with ADB; speed figures |
| [cgutman/AdbLib](https://github.com/cgutman/AdbLib) | `d6937951eb98557c76ee2081e383d50886ce109a` | BSD-3-Clause | ADB reference |
| [JeffLIrion/adb_shell](https://github.com/JeffLIrion/adb_shell) | `149ffbcff47b5a7fbd476cfdb26931e85be0c09c` | Apache-2.0 | ADB reference |
| [Genymobile/scrcpy](https://github.com/Genymobile/scrcpy) | `04ef9f60945843dd14b3a10ae8c1c6d40d71a224` | Apache-2.0 | Control with ADB rights |
| [udhaykumarbala/cleanyourtv-app](https://github.com/udhaykumarbala/cleanyourtv-app) | `03ad20ebec68284a362b9d90690876c18e212286` | MIT | Owners' X96Q reports, for example [3382](https://github.com/udhaykumarbala/cleanyourtv-app/issues/3382), [6089](https://github.com/udhaykumarbala/cleanyourtv-app/issues/6089), [7109](https://github.com/udhaykumarbala/cleanyourtv-app/issues/7109), [10368](https://github.com/udhaykumarbala/cleanyourtv-app/issues/10368) |
| [mehdii000/x96q-recovery-research](https://github.com/mehdii000/x96q-recovery-research) | `692240439d8d6a45cfa34ef8422cd2ed823aa904` | Apache-2.0 | Infected X96Q |
| [dark-knight-soul/x96q-tv-launcher](https://github.com/dark-knight-soul/x96q-tv-launcher) | `07353fdea98f219c30b2c647699178bb8442e450` | MIT | X96Q firmware notes |
| [glitch-in-the-box/tv98-pro-preinstalled-malware](https://github.com/glitch-in-the-box/tv98-pro-preinstalled-malware) | `05fd09345cdbc9a705242caf533fbc05cef17311` | None, so read only | Same chip, false Android version |

No code was copied from any of them. Also read:
[Kaspersky](https://www.kaspersky.com/blog/android-tv-botnet/55799/),
[FBI](https://www.ic3.gov/PSA/2025/PSA250605),
[Play Protect certification](https://support.google.com/android/answer/7165974),
[Google Play accessibility rules](https://support.google.com/googleplay/android-developer/answer/10964491),
[ADB](https://developer.android.com/tools/adb),
[Apple's guidelines](https://developer.apple.com/app-store/review/guidelines/).
HUMAN Security's list of BADBOX models could not be opened.
