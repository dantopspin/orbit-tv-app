# Engine hardening — session lifecycle pass

This pass preserves the existing TV protocol adapters, bundle identifier, StoreKit products and storage schema.

- Each connection/control session owns its asynchronous responses. Switching, forgetting, canceling pairing, reconnecting or backgrounding invalidates old work.
- Queue cancellation signals running and queued tasks, rejects obsolete results and retains the serial ordering barrier until in-flight transport work returns. Previously transmitted commands cannot be recalled.
- The recent-TV history and last-reached record are updated only on successful connection/pairing, not on an initial PIN prompt.
- Manual, automatic and diagnostic discovery requests cannot overwrite results of a newer request.
- Long-press release suppression is canceled when another repeat begins or the control disappears.

Verification: new deterministic queue cancellation/ordering tests plus existing queue tests. Run the complete iOS workflow and test background/foreground, canceled PIN pairing, TV switching during an in-flight command, reconnect after DHCP changes and Free/Pro identity verification on physical Samsung, LG and Android TV hardware. Adapter-side cancellation and physical device behavior are not established by the queue tests.
