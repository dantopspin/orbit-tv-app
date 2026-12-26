# Adapter and StoreKit reliability pass

This is a continuation of session-level hardening. No protocol wire messages, product IDs, configured prices, bundle identifier, or on-disk schema were changed.

- Android TV callback waits now have an exactly-once, cancellation-aware completion gate. Disconnect releases pending pairing/remote waits; old managers cannot complete a newer connection or save pairing state after cancellation. PIN validation accepts only ASCII hexadecimal.
- Samsung and LG connection setup validates lifecycle ownership after suspension, before updating device state or persisting credentials. Partial failed connections are closed without disconnecting newer sessions.
- LG registration and pointer requests reject stale responses. Shared transport rejects new waits after close, identifies pending timeout/cancellation callbacks by token, and bounds heartbeat waits to ten seconds. Already-transmitted network commands cannot be recalled.
- StoreKit current-entitlement reads are serialized; catalog requests don't overlap. Only known Orbit products are processed, and an unrelated transaction or an existing subscription cannot clear a pending upgrade. Entitlement changes reapply the existing Free TV selection rule while the app is open. The current entitlement interpretation and plan priority are unchanged.

## Verification

Run the complete iOS workflow. Added four deterministic callback gate tests and a closed-transport test that does not access the network. Validate on physical TVs: cancel a PIN/prompt and immediately reconnect, switch during registration, background/foreground during pairing, interrupt Wi-Fi during a command and test automatic recovery. Validate StoreKit sandbox purchase, restore, pending approval, expiration, cancellation and legacy monthly entitlement (including an update from the existing App Store build). Review subscription grace-period handling and App Store product metadata separately against the live configuration.
