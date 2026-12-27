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

## Every TV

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

## For one brand

- **Daewoo / Vestel:** is it found by itself? Do the buttons work? What happens
  5 and 30 minutes after it was turned off? Can Reconnect turn it on? This
  depends on the model and on a setting in the TV's menu, so note both.
- **X96Q PRO:** the first connection after the box starts can take longer. Does
  the message about the remote service appear when that service is stopped?
- **Samsung:** which input does the TV show, and does
  `http://<TV address>:7676/` answer at all? (See COMPATIBILITY.md.)
- **LG:** both ways to pair, "Allow" and a code. Leave the remote open for
  15 minutes: does the volume still follow the TV's own remote?
