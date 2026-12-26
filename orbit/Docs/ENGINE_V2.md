# Engine 2.0 — bounded Samsung and socket hardening

Baseline: merged engine RC, main commit 78a21416a13cddcdcde0f4dac01b819489265467.
This pass changes no SwiftUI layout, pricing, product IDs, signing settings,
dependencies, or experimental platform release gates.

## Confirmed defects

- Samsung previously treated the first non-connect event as permission
  denial. An unrelated or malformed frame could therefore incorrectly
  require re-pairing. A monotonic 8-second saved-key / 60-second initial
  pairing budget now accepts only explicit channel connect or unauthorized
  events; irrelevant traffic cannot reset that deadline. A timeout is a
  reachability failure, not evidence of revoked credentials. Identity
  checks still precede opening the control socket.
- Samsung text injection now retains the same verified transport and
  generation for both frames. A retired connection cannot send the
  trailing input-end message on its replacement. Already-transmitted
  frames cannot be recalled.
- Samsung's post-handshake authorization callback now verifies transport
  ownership and generation before removing credentials or emitting revocation.
- A shared JSON WebSocket channel throwing a cancellation error without
  the reader task being cancelled previously left a live-looking socket
  with no reader. Active-channel failure now retires it and fails pending
  operations; intentional disconnect still suppresses a close event.

## Regression coverage

Six new deterministic test cases exercise the real Samsung adapter with
mock HTTP and WebSocket channels (no real credentials or network), explicit
denial, recycled addresses, bounded timeout, cancellation, input framing,
and shared unexpected reader cancellation. Existing regression cases remain.
The expected test count is 149; exact CI results are recorded in the PR.
No physical timing or firmware compatibility claim follows from mock tests.

## Hardware and release checks

- Samsung: fresh approval, saved token, rejected approval, standby, TV
  disconnection mid-text and native hold, IP reuse with another TV, and
  Wi-Fi restoration. Verify user-facing re-pair state only on real denial.
- LG and Google/Android TV: verify normal commands, background/foreground,
  network loss and recovery; LG optional permissions remain non-terminal.
- Signed iPhone: validate Bonjour, entitlement-gated SSDP/WoL and fallback.
- Preserve App Store bundle identity, all existing product IDs and user
  data; test an in-place upgrade and purchase/restore before submission.
- Integrate Opus's design independently; run CI on the combined final head.
- Do not promote experimental adapters or publish a release from this pass.

## Next engine priorities

Vendor-specific LG registration and pointer fixtures; Android server
identity and TLS failure fixtures; measured physical latency, DHCP healing,
and capability expansion backed by actual supported commands.
