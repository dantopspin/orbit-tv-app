# Native repository migration and upgrade checks

The native Xcode project lives at `orbit/Orbit.xcodeproj`. The audited repository contains all 22 Swift files referenced by the project (19 app sources, 3 test sources), resources, the shared scheme and the pinned AndroidTVRemoteControl package. Its package manifest at revision `32393c3d672c285c4acbd1d42d6873e9b9a523e2` has no external package dependencies.

## Existing App Store app

The imported Xcode settings were preserved: bundle ID `com.dantopspin.orbitremote`, marketing version `1.0.2`, build `11`, minimum iOS 17, automatic signing. Verify these against the live App Store Connect record before an upload; choose the original developer team and the next valid build number locally. Never create a second app record to resolve a signing mismatch.

The native app recognizes `orbit.weekly`, `orbit.monthly`, `orbit.yearly`, and `orbit.lifetime`. The local StoreKit configuration is not proof these products are configured in App Store Connect. Verify IDs, subscription group, introductory offer and lifetime entitlement against the existing record.

## Upgrade gate

The original released binary/source and its storage schema were not available for comparison. Native UserDefaults use `orbit.*` keys; credentials are stored in Keychain. A previously initialized native install is preserved, and the initialization guard now also protects existing native state when the marker is absent. This is not a migration from an unknown Rork/React Native data store.

Before releasing, test an actual upgrade over the installed App Store version without uninstalling: saved TVs and room labels, pairing/reconnect including DHCP, onboarding/settings, Free slot, paid entitlements and restore purchases. Obtain the previous release's storage keys, Keychain access groups and IAP identifiers if it uses different formats; implement only verified migrations. Also test a fresh installation separately.

## Verification

Source/reference integrity and shell syntax can be checked outside Xcode. Run the root iOS Build workflow and verify Debug build, unit tests and Release simulator build. Sign and archive in Xcode, then validate on physical hardware and TestFlight. Repository cleanup alone is not a production-readiness certification.

The original supplied patch is archived under `patches/` and must not be applied again.
