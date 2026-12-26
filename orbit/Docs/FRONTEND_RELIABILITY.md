# Frontend reliability pass

This pass preserves the remote geometry, screen hierarchy, native navigation, purchase configuration and existing capability/Pro policy.

The screens were later redesigned (see DESIGN_SYSTEM.md). The behavior below was carried over; where the look or feel changed, this file describes the current version.

- The command activity indicator is a small observed overlay rather than a conditional layout row. Fast taps no longer change the remote's measured height through that indicator.
- Common custom buttons respond immediately on press and animate only the release; primary buttons share the same compression token. Haptic generators are reused, and the haptics setting is respected.
- Arrow and volume keys send on touch down, then hold natively on TVs that support it or repeat on the others. They cancel when the scene becomes inactive. Error-toast timing and drag state are cleared on dismissal, device switch or view disappearance. A downgrade to Free restores the D-pad without opening a new paywall.
- Keyboard sends are single-flight, canceled on sheet departure, and clear only the submitted text if it hasn't changed. The pairing sheet supports explicit cancellation during submission and drops canceled focus/completion callbacks. PIN filtering matches the protocol's ASCII constraints.
- Apps & Inputs loads only the visible supported catalog, rejects obsolete loads after selection/device/connection changes, and does not dismiss until the requested action succeeds. Failed actions stay in the sheet with an error. Catalogs load again on tab change or explicit retry; no persistent cache was added.

## Verification
Three new pure PIN-normalization tests. Run iOS CI and inspect small/large iPhones, Dynamic Type, light/dark appearance, Reduced Motion, remote key bursts, fast tab switching, keyboard edits during sends, pairing cancellation, disabled buttons and haptics on real hardware. No rendered simulator or physical device performance measurements were performed in the editing environment.
