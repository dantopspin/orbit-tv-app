# Engine contracts — stacked release-candidate review

Baseline: PR #12, commit a54c0d6edd2fba83132336b5a330e1c466500fd6.
The pinned macOS CI run 51967238479 passed Debug build, 118 tests and Release build.
The changes after that baseline require their own green build.

## Session lifecycle

The previous disconnect event marked the UI unavailable without invalidating
the queue or its session epoch. A pending key or a late power-state event
could outlive the disconnection. The same gap existed in transport-error
handling. Now failed sessions cancel queued work, invalidate the epoch,
stop event monitoring and serialize disconnect before any subsequent connect.
An in-flight command cannot be recalled. Adapter disconnect drains its own
native press ledger and attempts releases on the original transport; physical
transport loss can prevent delivery. Never replay a hold on a replacement TV.
Text input now requires a connected session.

## Contract matrix

| Contract | Evidence / remaining limitation |
| --- | --- |
| Identity / recycled IP | Canonical-ID match tests cover Samsung, LG, Android, Vizio and Philips; Samsung and Philips HTTP fixture coverage and Android server-key checks already exist. Full vendor WebSocket/TLS fixture coverage is still outstanding. |
| Auth vs standby | Explicit pairing-revoked events park retry; transport failure retires the session and backs off. Optional command permission errors must not trigger re-pairing. Connect failures check endpoint recovery before declaring repair. Vendor-specific 401/403 classification and TLS rejection need hardware/transport fixtures. |
| Mid-hold cancellation | Queue-generation and stale-command fixture tests; vendor ledgers drain on teardown. Physical release after a broken socket is impossible to guarantee. |
| IPv6 | Shared URL authority normalization has unit coverage; scoped IPv6 and self-signed trust on IPv6 are not supported. Vizio, Philips and Sony are restricted to private IPv4. |
| Background/network return | Scene/network handlers cancel pending reconnect and event tasks, invalidate session ownership, and disconnect. Verify foreground immediate reconnect and browser/ping teardown on real devices. |
| Concurrency | All app/test Debug and Release target builds use complete strict-concurrency checking in Swift 5 language mode. This is not a Swift 6 language-mode certification. |

### Remaining unchecked Sendable boundaries

- Samsung metadata, Sony and JointSpace redirect delegates: stateless.
- Samsung, LG and Debug Fire trust delegates: immutable host, no mutable shared state.
- SmartCastTrust: immutable host/port, lock-protected first-leaf fingerprint.
- AndroidTVServerKeyBox: lock-protected key slot.
- AdapterCallbackGate: lock-protected one-shot result, timeout and continuation.
- AndroidTVAppLinkObserver: lock-protected observer bookkeeping.
- BonjourBrowseSnapshot: lock-protected snapshot and lifecycle bookkeeping.

These are source-review explanations, not proof of race freedom. Keep Swift 6
language-mode migration separate from this release; audit the pinned dependency
and compiler diagnostics before changing the language version.

## Sony supplement (Debug only)

Independently implemented public Sony REST read-only metadata and dynamic IRCC
table requests, based on the official
[Sony Pro BRAVIA REST guide](https://pro-bravia.sony.net/remote-display-control/rest-api/guide/).
No external code or dependency is included. Requests are IPv4-local only, bounded,
credential-free, reject redirects and refuse stale Android session ownership.
The adapter exposes an explicit research hook, not an automatic discovery path.
A REST serial observed at the same address is not cryptographic proof of
identity equivalence with the Android remote service. Do not persist it, attach
new capabilities, send credentials or create a separate TV from this probe.
PSK/PIN, power, HDMI switching, IRCC writes and two-step wake are deferred until
explicit consent, a verified binding and actual supported hardware are available.
Sony REST authorization behavior varies by model; public reads may be denied.

## Required physical release checks

- Signed iPhone with provisioned multicast capability: SSDP and broadcast WoL;
  repeat without entitlement to validate degradation.
- Samsung and LG: standby, physical remote changes, reconnection, firmware revocation,
  LG webOS 25/26 prompt acceptance and optional permission denial.
- Android/Google TV and Sony: server identity after IP change, native hold cancel,
  remote service disconnect, public REST behavior; validate PIN challenge lifecycle
  separately before implementing credential exchange.
- Do not advertise Debug-only vendors or Sony REST enhancement as production support.
