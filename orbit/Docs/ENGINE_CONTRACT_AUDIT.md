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

## Follow-up: WebSocket fixture matrix

The shared Samsung/LG JSON WebSocket transport has an injectable channel with
a production URLSession implementation. No app runtime dependencies have been
added. Synthetic tests exercise out-of-order correlated responses, push events,
pre-handler buffered events, completed/cancelled duplicate replies, write
callback loss, explicit disconnect during pending writes and event waits,
and unexpected send errors. This is shared-transport coverage, not an end-to-end
simulation of Samsung authorization, LG registration or Android TV TLS.

All JSON writes now have a default 3-second callback deadline (explicit tighter
pairing/release deadlines remain in force). Write failure closes the channel,
cancels pending callbacks and reports a single unexpected-close event. Pending
request write tasks are tracked and cancelled with their request. A bounded
recent-ID tombstone list drops duplicate late replies; IDs are monotonic in the
LG adapter. No queued frame can be recalled after the OS has accepted it.

AppModel obtains adapter event streams before starting connect or pairing, so
early disconnects are buffered until session ownership has been established.
User selection and forget share the disconnect barrier. Text-input transport
failure uses the same retirement path as remote-key transport failure.

LG's pointer socket must target the exact selected host on its expected port
(secure 3001 or legacy pointer-only 3000). Host switches, userinfo, fragments,
unexpected protocols and ports are rejected. Pointer sends use a 3-second
deadline. This deliberately excludes unusual firmware returning alternate
hosts/ports; validate both pointer variants on hardware before broadening.
The plaintext pointer variant is existing behavior, not an authenticated
transport for pairing credentials.

### Physical performance verification (not yet measured)

Collect local-only elapsed times on a signed iPhone with Samsung, LG and Android
TV hardware. Use monotonic clock measurements and Instruments; do not log TV
names/IPs, credentials or typed content. Record p50/p95 across at least 30 warm
key presses, 10 cold/reconnect attempts and a 20-minute idle session per model.

- Tap to adapter write completion, and separately visible TV reaction.
- Foreground/network return to connected; DHCP recovery of the same ID.
- Idle CPU, memory, network requests, wakeups and battery impact.
- No stale key burst after a device switch or a reconnect.
- No reconnect work while offline or backgrounded (except teardown).

Proposed engineering budgets: a warm command must not wait behind a stuck
write beyond the configured timeout; compare actual median and p95 against the
prior shipped version before setting a public latency claim. A synthetic write
callback is not evidence of visible remote latency or battery consumption.

## RC self-check

The pre-rollback-fix stack at 49222fc8713d8e63e6ad92a1092070d475ec1c46
passed 136 tests, Debug and Release builds in CI run 51971449608.
The subsequent rollback compatibility head's static checks passed but its
macOS job was cancelled before compilation; the latest head must be built
and tested independently.

The singleton diagnostics accessor is now main-actor isolated because its
callers (app, purchase and adapter code) are main-actor isolated. MetricKit
callbacks still run nonisolated and read only the immutable logger. Verify
this removes the previous Swift 6 warning on the pinned compiler; the
app still uses Swift 5 language mode. See MIGRATION.md for saved-device
forward compatibility and the non-destructive unreadable-record guard.

## Engine hardening, December 2026

- A connection whose reader stops for any reason Orbit didn't ask for is closed
  and reported, instead of staying open with nobody listening.
- Samsung: messages that say nothing about permission no longer end pairing.
  A message from an old connection can't remove the current pairing. The
  ownership idea came from the open pull request 16.
- Taps wait at most 4 seconds behind a slow connection, then are dropped.
  Releases are never dropped. Shortcuts keep their own time limit.
- `EngineFaultTests` has pretend TVs that lose connections, answer out of order,
  refuse codes, change identity at the same address and send garbage. They are
  in the test target only.

Not covered: real Wi-Fi loss, sleep and wake, and real TVs. These need hardware.

## Engine phase two, December 2026

- `TVControlling.delivery` says what a finished `send` proves: `transmitted`
  for sockets, `acknowledged` for TVs that answer each request. Only a matching
  report within 3 seconds makes a press `verified`.
- `readState()` returns nil when the TV can't be asked. That is never "off".
- A TV either reports by itself or answers questions. `TVKnownState.report`
  relies on that: a repeated value counts as old news.
- `AppModel.makeAdapter` lets tests stand in for TVs. The app never sets it.
- `RemoteCommandPolicy` replaces the single 4-second limit. Releases of held
  buttons never expire.

## Engine phase three, December 2026

**Purchases.** `ProAccess` turns verified purchases into rights and knows when
the next one ends; `PurchaseManager` looks again at that moment. Refreshes run
one after the other, so an old answer can't replace a newer one. A purchase
Apple has just verified counts until Apple lists it. Without a Free TV on
record, the selected TV becomes it. A shortcut checks Pro again after waiting.

**Held buttons.** A repeat needs a real press on the same connection
(`pressEpoch`). A native hold ends after `AppModel.longestHold`. Releases go to
the connection that got the press or nowhere: `disconnect()` sends them from
the adapter's own `NativePressLedger`, inside a background task when the user
leaves. A connection that is already gone can't deliver a release.

**Reasons.** `TVConnectionProblem` holds only what there is evidence for. After
a failed connection Orbit makes one more attempt to the TV's port and reads the
state Apple documents in TN3179 (`unsatisfiedReason == .localNetworkDenied`,
`kDNSServiceErr_PolicyDenied`). Silence stays "unreachable".

**Who runs a command.** Widgets, Control Center, Siri, Shortcuts and the Action
button all run inside the iPhone app (`AudioPlaybackIntent` or an app intent),
and the Watch asks the iPhone. There is one `AppModel` and one queue. The App
Group store has one writer, the app; widgets only read it. So no lock between
processes is needed, and none was added.

**What the network can say.** An SSDP reply must be under 4 KB and its address
must be plain HTTP on the sender itself. An announced Bonjour service must lead
to an address inside the home. Answers from a TV are cut off at a fixed size.
