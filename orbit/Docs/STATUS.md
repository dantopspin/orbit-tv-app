# Build status

Orbit is in release-candidate stabilization. Feature scope for 1.0 is frozen.

## Implemented in code

- SwiftUI iOS 17 native app shell with light-first design and persisted Dark Mode
- Onboarding and direct-to-remote return flow
- Remote controls: D-pad, touchpad, Home/Back, volume/mute, playback, keyboard, apps and inputs when supported
- Device persistence, switching, capped reconnect backoff, network-return recovery and protocol event streams
- Automatic Android TV Bonjour discovery
- SSDP discovery for Samsung/LG plus manual local-IP fallback; physical-iPhone SSDP requires Apple’s multicast networking entitlement
- Samsung Tizen adapter with metadata identity, secure WebSocket control and token persistence
- LG webOS adapter with secure WebSocket control, prompt or on-screen code pairing, pointer socket supervision and client-key persistence
- Google / Android TV Remote Service v2 adapter with persistent client identity, bounded pairing and stable server-key identity
- StoreKit 2 subscriptions for `orbit.weekly`, `orbit.monthly`, and `orbit.yearly`, plus `orbit.lifetime` (non-consumable)
- Free plan: one TV with the complete essential remote
- Orbit Pro: multiple TVs, room labels, Custom Remote and favorite apps/inputs
- Free/Pro identity verification so a different TV cannot inherit the Free slot through a reused IP or Bonjour name
- Free users can reopen discovery/manual IP to recover the same saved TV after a DHCP/IP-address change without deleting its metadata or credentials
- Pro data preservation across subscription expiry
- Valid 1024x1024 RGB app icon with CI validation
- Privacy manifest, acknowledgements and in-app legal screens
- In-app Support screen with privacy-safe diagnostic sharing
- MetricKit and unified logging using coarse, non-sensitive error categories
- CI secret/signing-material scan plus hardened `.gitignore`
- Vizio, Philips, Vestel and older Panasonic Viera adapters, marked Beta in the app until they pass on real TVs
- Home Screen and Lock Screen widgets, Control Center buttons (iOS 18 and later) and an Apple Watch app. Basic buttons are free, favorite apps need Pro
- Release builds compile Roku and Fire TV adapters out; those platforms remain experimental/debug-only
- Debug build, unit tests and Release iPhone build with package check in CI

### Engine phase two (December 2026)

- One record of what is known about the TV (`TVKnownState`): each value is
  confirmed, estimated, stale or unknown. A lost connection is never "off".
- Each kind of press has its own time limit and queue length. Power never waits
  twice and isn't offered again after an uncertain failure.
- Watch and widget presses name their TV, count once, expire, and are reported
  as done only once they were sent.
- An Android TV voice engine without any button or microphone request. It
  waits for an approved design.
- `check-package.sh` checks a finished app: versions, widgets, Watch app, and
  no test code inside.

All of this was tested with pretend TVs only. No real TV has confirmed it.

### Engine phase three (December 2026)

- Pro ends when the subscription does, even while Orbit stays open. It lasts
  through Apple's payment grace period, and only Apple's verified transactions
  decide (`ProAccess`).
- The Free place is taken only once a TV has worked. A wrong pick doesn't lead
  to the paywall.
- Pro is offered once, four seconds after the first presses the TV took, and
  never before the App Store has said whether the customer already owns it.
- Entering an address with Local Network off says so and opens Settings.
- The Free TV connects without waiting for the App Store. Other TVs wait until
  Pro is confirmed.
- A held button stops after 30 seconds at the latest, never repeats on another
  TV, and gets a few seconds to let go when the user leaves Orbit.
- Orbit says that Local Network is off only when iOS says so.
- A search reply only counts when the device points at itself.
- Every finished Release build is checked in CI with `check-package.sh`.
- `TV_TEST_CHECKLIST.md` is ready for real TVs. None has been checked yet.

Measured on a MacBook Air M4 against a pretend TV that answers at once:
Orbit's own part of a press takes 0.06 ms, changing TVs 1 ms. Each Samsung
search or connection used to leave 6.6 KB behind, now 0.3 KB. Discovery,
pairing, battery and real delays can only be measured on an iPhone.

### Engine stabilization (December 2026)

The list of brands, rules and fixed faults is in ENGINE_CONTRACT_AUDIT.md.
Measured on a MacBook Air M4 against pretend TVs that answer at once, so this is
only Orbit's own part (`EngineSpeedTests` prints it on every run):

| | First connection | Connecting again | One press |
| --- | --- | --- | --- |
| Samsung | 7.6 ms | 3.0 ms | 0.03 ms |
| LG | 0.9 ms | 0.6 ms | 0.02 ms |
| Vizio | 10.2 ms | 8.4 ms | 2.7 ms |
| Philips | 6.2 ms | 5.4 ms | 5.6 ms |
| Panasonic | 6.8 ms | 5.5 ms | 5.4 ms (2.8 before) |
| Vestel | 6.5 ms | 6.0 ms | 6.1 ms (2.6 before) |

Vizio, Philips, Panasonic and Vestel take a new request per press. Panasonic and
Vestel now also ask who is there first, so on a real TV a press takes about
twice as long as its answer; that isn't measured. An announced TV is listed
within 0.1 ms. A moved Android TV box was found again in 0.2 s. 100 failed
connections left 1.6 MB (LG) and nothing (the others). An open
remote that nobody touches used 0.16 % of one processor core. 200 more
connections added 0.3 MB (Samsung) and 0.7 MB (LG). Battery, Wi-Fi and real
delays are not measured.

### Connection steps, state and interface tests (December 2026)

- Share Diagnostics lists the eight steps of the last connection, with the time
  each took, where it stopped and one setting worth trying. "Stopped here" means
  something said so; silence is written as "reason not known". It has no names,
  addresses or codes.
- Samsung, Vizio, Panasonic and Philips TVs are asked for their volume and power
  again every 30 seconds while the remote is open, so the TV's own remote is
  noticed. An answer older than 75 seconds is no longer shown as known. After a
  held volume button the volume is read again.
- The Watch ignores news from the iPhone that is older than what it shows.
- A settings file (remote layout, names, rooms, favorites) can be made and read,
  but no screen offers it. It adds no TV: a description waits until Orbit has
  connected to that very TV.
- `OrbitUITests` touches the real app on the simulator and checks the keys that
  arrive at pretend Android TVs. Watch, widgets and Control Center are only
  covered below the interface, by unit tests. A real TV may behave differently.

Every pull request runs the unit tests, the purchase tests on their own, the
interface tests, and a Release build with its package check. `long-run.yml` lives 400 random days once a
week, or by hand with a chosen number.

## Remaining before internal TestFlight

Items requiring repository work:
- Keep CI green on the final stabilization head
- Complete any fixes exposed by real-TV hardware testing, especially D-pad long-press behavior and LG app/input permissions

Items requiring Apple/developer-account setup:
- Request and receive Apple's multicast networking entitlement before promising Samsung/LG SSDP discovery on physical iPhone
- Add the granted multicast capability to the App ID, provisioning profile and target entitlements
- Register the App IDs `com.dantopspin.orbitremote.widgets` and `com.dantopspin.orbitremote.watchkitapp`, and the App Group `group.com.dantopspin.orbitremote` for the app and its widgets
- Set the Apple Developer team for signing
- Verify the existing App Store Connect record and exact product IDs. Ensure `orbit.weekly`, `orbit.monthly`, and `orbit.yearly` are in one subscription group, `orbit.lifetime` is non-consumable, and the Paid Apps agreement is active. Do not replace existing live product IDs.
- Configure privacy-policy URL, Terms/EULA metadata and TestFlight beta details
- Enable a GitHub `main` branch rule requiring PRs + the `iOS Build` status check and blocking force pushes

## Hardware validation required

Do not advertise a TV platform as production-supported until it passes the hardware matrix.

The steps are in [TV_TEST_CHECKLIST.md](TV_TEST_CHECKLIST.md).

Priority matrix:
1. Samsung Tizen — at least two model years
2. LG webOS — at least two webOS versions
3. Google TV / Android TV — at least one Google streamer and one TV-vendor implementation

Also: Vizio, Philips, Vestel and Panasonic before they leave Beta, and the widgets and Watch app on a real iPhone and Watch, with the iPhone locked and Orbit closed.

Validate pairing, relaunch/reconnect, DHCP address changes, background/foreground recovery, rapid navigation, keyboard/apps/inputs where exposed, power behavior and subscription gating.
