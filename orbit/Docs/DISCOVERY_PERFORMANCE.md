# Discovery performance and task lifetime

This pass retains protocol detection precedence, existing retry timeouts, production compatibility, and the UI layout. No identifiers, product metadata, or storage schema changed.

- Manual IP probes overlap Android, Samsung and LG checks; the Android quick and slow fallback each probe both of its ports concurrently. Negative Samsung/LG early results are checked again after the fallback window to accommodate waking TVs.
- Saved-TV reachability stops on the first answering protocol port.
- Diagnostics check at most four ports concurrently, deduplicate ports and preserve the canonical report order. The legacy Bonjour check overlaps these probes. With twelve silent ports, the nominal TCP deadline budget is about 3.6 seconds rather than 14.4 seconds (not measured end-to-end). Retry retains the original behavior of only rechecking previous negative findings.
- Bonjour resolution is capped at eight connections; shared browse and TCP waits cancel and release network objects on completion or cancellation. Legacy Bonjour count reports the current browse snapshot, not the peak count during browsing.
- SSDP cancellation propagates to the detached worker; its receive timeout bounds cancellation polling to roughly 200 ms once the socket is active. Uses monotonic uptime for its deadline.
- Discovery view cancels automatic scans, selection, reconnect, and manual tasks on departure/background. Obsolete saved-record probes are discarded after a forget. Recent-TV status probes use the same cancellable TCP implementation.

## Validation
Two deterministic tests exercise the bounded diagnostics scheduler and empty batches with injected probes. Physical-device performance measurements are still required. Test rapid scan/cancel/rescan, manual IP on each supported platform, waking Android boxes, cancellation on background/sheet dismissal, and diagnostics on a silent address. Do not treat these estimated deadline budgets as measured latency.


# TVs shown as they are found

## Problems and causes
- `startScan` awaited all five searches before publishing, so a TV that
  answered at once stayed hidden for the whole five-second window.
- Each Bonjour scanner browsed for its full window before it resolved anything.
  Address recovery after a DHCP change therefore always cost three seconds.
- `NWConnection` reports a refused port as `.waiting`, which the TCP probe
  ignored. A closed port on a live device used its entire timeout.
- Manual entry ran the slower Android wake-up check before it looked at a
  Samsung or LG TV that had already answered.
- SSDP kept only the last reply per device. If that one didn't name the brand,
  the TV was dropped, depending on packet order.
- The Samsung/LG search checked at most eight advertisements, and one TV can
  send three. Checks are now one per address, up to 16 addresses.

## Changes
- `TVDiscoveryStream` reports results as they land, checks at most eight inputs
  at a time per search, and retries one failure later in the window for TVs
  still waking up. `first(where:from:)` stops all remaining work after a match.
- `DiscoveredTVList` gives one row per TV. Rows never move, and a confirmed TV
  replaces a weaker row at the same address without inheriting its ID.
- Choosing a TV ends the scan, so its row can't change while connecting.
- Only `ECONNREFUSED` ends a probe early. Other waits, such as the Local
  Network prompt, still get the full timeout.
- A box that wakes slowly still gets the 2.5-second Android check, also when
  another brand's port answered but that TV couldn't be identified.

## Measured
iPhone 17e simulator (iOS 27.2), Debug, three runs each, with simulated TVs on
the Mac's loopback interface. These are not Wi-Fi or real-TV figures. For the
"before" Samsung numbers, the TXT request for `_samsungmsf` was turned off,
because loopback-only services don't return TXT records to `NWBrowser`.

| | Before | After |
| --- | --- | --- |
| First TV shown | 5.10–5.13 s | 0.10–0.11 s |
| Both TVs shown | 5.10–5.13 s | 0.11–0.12 s |
| Saved TV found at a new address | 3.1–3.4 s | 0.09–0.23 s |
| Quick plus slow check of a refused address | 3.75–3.81 s | under 0.01 s |

The scan still listens for five seconds in total to find slower TVs.

## Still to check on hardware
Real Samsung, LG and Google TVs, several TVs at once, a TV waking from standby,
an address change on a real router, and the first Local Network prompt.
