# Orbit architecture

Orbit is intentionally split into three layers:

1. **SwiftUI product UI** — onboarding, remote, device management, settings and StoreKit.
2. **Capability model** — the UI asks for remote capabilities instead of knowing manufacturer-specific protocols.
3. **Protocol adapters** — one adapter per TV platform.

`TVControlling` is the boundary between the product UI and vendor protocols. `TVAdapterFactory` chooses the implementation for a saved TV.

## Compatibility roadmap

Initial adapter included in this foundation: Roku ECP (manual local-IP connection for development).

Released adapters: Samsung Tizen, LG webOS, Google/Android TV, and in Beta Vizio, Philips and Vestel. Not released: Roku, Fire TV. See `COMPATIBILITY.md`.

Automatic discovery will live behind `DiscoveryService` so adding protocols does not change onboarding or the remote UI.

## Local-only control

Remote commands are sent over the local network. Pairing credentials required by TV vendors should be stored with `KeychainStore`, never in plain UserDefaults.

## Widgets, Control Center and Apple Watch

Only the iPhone app talks to TVs. Everything else asks it to:

- **Widgets and Control Center** (`OrbitWidgets`) use an `AudioPlaybackIntent`, which iOS runs in the iPhone app, also when Orbit is closed. The widget's own copy of the intent does nothing (`ORBIT_WIDGETS`).
- **Apple Watch** (`OrbitWatch`) sends each press with `sendMessageData`, which starts Orbit in the background.

Both end in `runShortcut`, the same path as Siri and Shortcuts. `TVShortcutSession` keeps the TV connection for 8 seconds so a row of presses stays quick. Power is never sent twice.

`OrbitSnapshot` is all they know: the TV's name, its favorite apps, whether the user has Pro, and which buttons the TV lacks. Addresses and pairing keys stay in the iPhone app. Widgets read it from the App Group; the Watch receives it as application context and with every answer.

In a Lock Screen widget, don't put `AccessoryWidgetBackground` inside a button. It takes the touches, and iOS opens the app instead.
