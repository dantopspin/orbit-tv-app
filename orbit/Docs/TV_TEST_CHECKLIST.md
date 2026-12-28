# Checking Orbit on real TVs

Everything else in this project was tested with pretend TVs. Only a filled-in
copy of this page counts as a hardware test.

## Order

1. Daewoo TV (made by Vestel, Beta)
2. X96Q PRO box (Android TV)
3. A Samsung TV, 2016 or newer
4. An LG TV with webOS
5. The other Betas: Vizio, Philips, older Panasonic

## How to keep the evidence

After each part, open Settings › Help › **Share Diagnostics** and save the text
next to the result. It holds the app and iOS version, the TV's brand, what it
can do, how long presses took and the last 40 events ("connected in 840 ms",
"no connection: notReady"). It never holds names, addresses, codes or typed
text. Write down the TV's model and software version yourself.

A crash or a stuck button counts as a failure even when it happens once.

## Getting this version onto the iPhone

1. Connect the iPhone to the Mac and open `Orbit.xcodeproj` in Xcode.
2. Choose the scheme **Orbit** and your iPhone at the top.
3. If Xcode shows a signing error, open Signing & Capabilities and choose your
   team for Orbit, OrbitWidgets and OrbitWatch. Xcode then registers what the
   widgets and the Watch app need.
4. Choose Product › Scheme › Edit Scheme › Run and set Build Configuration to
   **Release**. Debug also contains brands that aren't in the App Store. Don't
   commit this change.
5. Press Run.

It takes the place of the App Store version and keeps your TVs. Deleting Orbit
first, as step 1 of the long list asks, removes them.

A build started from Xcode uses the test store, so nothing you buy there is
real. Real purchases and Pro ending can only be checked with TestFlight.

## First session: Daewoo, then X96Q PRO (about 30 minutes)

iPhone, TV and box on the same Wi-Fi. No VPN on the iPhone.

**Daewoo** (Beta, no code, no Power button, no typing)

| # | Do this | It passes when |
|---|---|---|
| D1 | Find TV | It appears once, as a Vestel TV. If not, enter its address by hand and note that |
| D2 | Choose it | The remote opens. Or Orbit names the Virtual Remote setting: turn that on and try again |
| D3 | Press the arrows, OK, Back, Volume, Mute, Channel | The TV does each once. Write down every button that does nothing |
| D4 | Hold Volume Up for 3 seconds, then let go | It stops when you let go |
| D5 | Open Apps, start one | It opens. Note which apps are listed |
| D6 | Go to the Home Screen for 1 minute, come back, press Volume | It works without a wait |
| D7 | Turn the TV off with its own remote, press a button in Orbit | Orbit says it can't reach the TV, not that it is connected |
| D8 | Tap Reconnect while it is off | Note whether the TV turns on. It probably won't: iOS needs Apple's multicast permission for this |
| D9 | Turn the TV on | Orbit connects by itself |

**X96Q PRO** (Android TV, shows a code)

| # | Do this | It passes when |
|---|---|---|
| X1 | Find TV | It appears once |
| X2 | Choose it, type a wrong code | Orbit explains it and asks for the new code |
| X3 | Type the right code | "Connected", and the remote opens |
| X4 | Press the arrows, OK, Back, Home, Volume, Mute | Each does its job once |
| X5 | Hold Down in a long list, then let go | It stops when you let go |
| X6 | Hold Down and go to the Home Screen | The list stops within a second |
| X7 | Open a search field on the box and type in Orbit | The text arrives |
| X8 | Close Orbit fully and open it, 5 times | It connects each time without a code |
| X9 | Restart the box with Orbit open | Orbit explains the wait, then connects by itself |
| X10 | Unplug the box | Orbit says so within about 20 seconds |

**Result, 28 December 2026: X1 fails, the rest can't be tested.** The box is on
but refuses every remote port, and Google's own app can't find it either. See
[X96Q_PRO_INVESTIGATION.md](X96Q_PRO_INVESTIGATION.md).

**Both** need Orbit Pro. Hold an arrow on one and switch to the other: the
second one must not move.

Send the text from Share Diagnostics after D9 and after X10.

## Every TV

Skip steps for something the TV doesn't have, such as a code or Power.

| # | Do this | It passes when |
|---|---|---|
| 1 | Delete Orbit, install it, tap Find TV and allow Local Network | The TV appears within 10 seconds, once |
| 2 | Do the same, but don't allow Local Network | Orbit says to turn it on, with a button to Settings |
| 3 | Turn Local Network on, block nothing else, and search with the TV unplugged | Orbit says "No TVs Found", not that Local Network is off |
| 4 | Pair. Type one wrong code first where there is a code | The wrong code is explained, a new one works |
| 5 | Press every button on the remote once | The TV does it once |
| 6 | Tap Volume Up 10 times quickly | The volume goes up 10 steps |
| 7 | Hold an arrow for 3 seconds in a long list, then let go | It moves, and stops when you let go |
| 8 | Hold an arrow, and while holding: open Control Center; lock the iPhone; receive a call; go to the Home Screen (four tries) | The TV stops moving within a second each time |
| 9 | Hold an arrow and turn off Wi-Fi | Note how long the TV keeps moving. Orbit can't reach it any more, so this is measured, not passed |
| 10 | Go to the Home Screen for 5 seconds, 1 minute and 10 minutes | Orbit reconnects by itself within 3 seconds |
| 11 | Turn Wi-Fi off and on | The same |
| 12 | Close Orbit fully and open it, 10 times | It connects each time without pairing again |
| 13 | Turn the TV off with its own remote, wait 1 minute, open Orbit, turn the TV on | Orbit explains the wait, then connects by itself |
| 14 | Give the TV another address in the router, restart it | Orbit finds the same TV, keeps its name and needs no pairing |
| 15 | Give the old address to another device | Orbit says that another device answered and sends it nothing |
| 16 | Remove Orbit in the TV's own menu | Orbit says so and offers to pair again |
| 17 | Press from the Watch, a widget, Control Center and Siri, with the iPhone locked | Each press arrives once, on the right TV |

## Two TVs, with Orbit Pro

| # | Do this | It passes when |
|---|---|---|
| 18 | Hold an arrow on TV 1 and switch to TV 2 with the other hand | TV 2 gets no press |
| 19 | Press on the Watch while the iPhone switches TVs | The press reaches the TV the Watch showed, or none |
| 20 | With a TestFlight subscription, use TV 2 until it ends | Orbit goes back to the Free TV without being reopened, and TV 2 stays saved |
| 21 | Buy Pro again | TV 2 works without pairing |

## What only a real iPhone and TV can show

The Simulator and the pretend TVs can't tell anything about these:

| # | Do this | It passes when |
|---|---|---|
| 22 | Find TV on the home Wi-Fi, with Samsung and LG TVs on | They appear by themselves, or only by address: note which. Searching the whole network needs Apple's multicast permission |
| 23 | Turn the TV off for 10 minutes, then press Power in Orbit | Note whether it wakes, by Wi-Fi and by cable. Depends on the TV |
| 24 | Let the TV install a software update, open Orbit | It connects without pairing, or explains why not |
| 25 | Press on the Watch with the iPhone locked in another room, then with it out of reach | It arrives once, or the Watch says it can't. Never later |
| 26 | Choose another TV in Orbit, then use a Control Center button at once | The new TV, or the one the button was made for. Never both |
| 27 | Leave Orbit open for 20 minutes and look at Settings › Battery | Note the share. Nothing was measured yet |
| 28 | Vestel and Panasonic: press an arrow 20 times quickly, then hold Volume up | Every press counts. Note whether it feels slower than the TV's own remote |
| 29 | Android TV: press an arrow while you pull the TV's plug | Orbit says that the connection is lost. After the restart nothing is pressed by itself |

## Measuring with Instruments

A Mac with Xcode, the iPhone on a cable, and a Release build (Product › Profile).

1. **Battery:** choose Power Profiler. Leave Orbit open and untouched for 20
   minutes, then press buttons for 5. Do the same with the Home Screen instead of
   Orbit, and write down both numbers.
2. **Speed:** choose Network and Time Profiler. Press an arrow 30 times, one per
   second. Note the usual and the slowest time of a request.
3. **Memory:** choose Allocations. Turn the TV off, leave Orbit open for 10 minutes,
   turn the TV on, and repeat three times. The line has to come back down each time.
4. **Moved TV:** give the TV another address in the router and time how long Orbit
   takes until "Connected". Three times per TV.

## For one brand

- **Daewoo / Vestel:** is it found by itself? Do the buttons work? What happens
  5 and 30 minutes after it was turned off? Can Reconnect turn it on? This
  depends on the model and on a setting in the TV's menu, so note both.
- **X96Q PRO:** the first connection after the box starts can take longer. Does
  the message about the remote service appear when that service is stopped?
- **Samsung:** which input does the TV show, and does
  `http://<TV address>:7676/` answer at all? (See COMPATIBILITY.md.)
- **Google TV:** does typing work in YouTube and in Settings? Does opening an app work?
- **Vizio:** does the code appear, and does the TV keep working after a restart?
- **Philips:** only models with the older, code-free interface. Which model and year?
- **Panasonic:** only older Viera. If it asks for a code, note the model: not supported.
- **LG:** both ways to pair, "Allow" and a code. Leave the remote open for
  15 minutes: does the volume still follow the TV's own remote?
