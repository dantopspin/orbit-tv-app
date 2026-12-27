# Native repository migration and upgrade checks

The native Xcode project lives at `orbit/Orbit.xcodeproj`. The audited repository contains all 22 Swift files referenced by the project (19 app sources, 3 test sources), resources, the shared scheme and the pinned AndroidTVRemoteControl package. Its package manifest at revision `32393c3d672c285c4acbd1d42d6873e9b9a523e2` has no external package dependencies.

## Existing App Store app

The imported Xcode settings were preserved: bundle ID `com.dantopspin.orbitremote`, marketing version `1.0.2`, build `11`, minimum iOS 17, automatic signing. Verify these against the live App Store Connect record before an upload; choose the original developer team and the next valid build number locally. Never create a second app record to resolve a signing mismatch.

The native app recognizes `orbit.weekly`, `orbit.monthly`, `orbit.yearly`, and `orbit.lifetime`. The local StoreKit configuration is not proof these products are configured in App Store Connect. Verify IDs, subscription group, introductory offer and lifetime entitlement against the existing record.

## Upgrade gate

**Who can update (checked in App Store Connect on 2026-12-27):** no version of
Orbit has been approved for sale. 1.2.0 with build 1.0.1 (8) was rejected on
2026-10-21. The only people who can update are TestFlight testers with builds
of 1.0.0, 1.0.1, 1.0.2 or 1.2.0. This matters again from the first approved
version on.

**Compared with the oldest source in this repository (2cb6a30, 1.0.2):**

| Data | Result |
| --- | --- |
| Saved TVs, rooms, chosen TV, Free TV | Same names and format. Tested with records written by the old code. |
| Favorites, remote layout, settings, onboarding | Same names and format. Tested the same way. |
| Samsung, LG and Google TV pairing keys | Same Keychain service, names and contents. |
| Purchases | Kept by Apple. The four product IDs are unchanged. |
| Pinned TVs, list sorting, "don't reconnect after Forget" | No longer used. The old values are left alone. |

**Not verified:** builds 1.0.0, 1.0.1 and 1.2.0 (11 and 12). Their source and
storage are not in this repository. If one of them used other names, Orbit
starts as if new: nothing is deleted from its settings, but pairing keys under
the same Keychain service are cleared, as on any fresh install.

**Rork or React Native:** neither this repository nor the Mac holds such a
source or an old app file. How it stored data is unknown, so no migration was
written for it. Guessing could damage real data.

### Trying a real update (about 15 minutes, iPhone needed)

1. Install the older build from TestFlight (Previous Builds). Don't delete it later.
2. In it, pair two TVs, name them and their rooms, star an app, change a setting.
   Note whether Pro is active. Take screenshots.
3. Update to the new build in TestFlight, over the old one.
4. Open it with Wi-Fi off. Both TVs, names, rooms, stars and settings are there.
5. Turn Wi-Fi on. Both TVs connect without a code or a question on the TV.
6. Pro is still active. If not, tap Restore Purchases and note both results.
7. Close Orbit fully and open it again. Steps 4 to 6 still hold.

If something is missing, don't delete Orbit. Send Share Diagnostics first.

The original released binary/source and its storage schema were not available for comparison. Native UserDefaults use `orbit.*` keys; credentials are stored in Keychain. A previously initialized native install is preserved, and the initialization guard now also protects existing native state when the marker is absent. This is not a migration from an unknown Rork/React Native data store.

Before releasing, test an actual upgrade over the installed App Store version without uninstalling: saved TVs and room labels, pairing/reconnect including DHCP, onboarding/settings, Free slot, paid entitlements and restore purchases. Obtain the previous release's storage keys, Keychain access groups and IAP identifiers if it uses different formats; implement only verified migrations. Also test a fresh installation separately.

## Verification

Source/reference integrity and shell syntax can be checked outside Xcode. Run the root iOS Build workflow and verify Debug build, unit tests and Release simulator build. Sign and archive in Xcode, then validate on physical hardware and TestFlight. Repository cleanup alone is not a production-readiness certification.

The original supplied patch is archived under `patches/` and must not be applied again.

### Native baseline rollback compatibility

The RC adds session-derived native press/release and app-shortcut capabilities.
Those flags are not part of the previous native repository's closed capability
enum, so writing them into the existing saved-TV JSON array would make that
older decoder reject the entire array. Persist only the established baseline
capabilities; the current adapter rediscovers new flags on connection. Keep
room labels, identity, aliases and optional MAC fields intact. Regression
fixtures exercise the actual closed baseline capability set and verify that the
new runtime flags remain available in memory.

This is narrowly verified against the previous **native repository** schema,
not the unknown App Store/Rork binary. A replacement hotfix may still need
other compatibility work, and the physical upgrade test remains mandatory.

### Unreadable saved-TV data guard

Unknown capability strings in otherwise valid TV records are ignored by the
current decoder, without granting any unsupported feature. Required identity
fields and malformed capability types still fail decoding. If a native saved-TV
record cannot be decoded at all, automatic initialization does not rewrite the
blob, selection, or Free slot. An explicit replacement that reaches persistence
backs up the original local value and original selection/Free-slot metadata in
`orbit.savedDevicesRecovery` before writing; a different existing backup blocks
that replacement from being written. The backup contains local TV metadata,
not Keychain credentials, and is never included in diagnostics.

This is a loss-prevention mechanism, not a migration or automatic recovery flow.
Unrecoverable records with an existing backup conflict require recovery by a
future explicit user-facing repair flow; new in-memory changes in that case
are not persisted. Do not suggest deleting or reinstalling the app as a
migration fix. The published app's storage schema still needs verification.

The project is now at `1.2.0` build `13`, because App Store Connect already has `1.2.0` build `12`. Every new upload needs a higher build number.
