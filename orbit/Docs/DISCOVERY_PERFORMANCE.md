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
