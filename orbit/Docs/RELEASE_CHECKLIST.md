# TestFlight and App Store checklist

What only the account owner can do, in order. Nothing here has been changed in
the Apple account. "Ready" means that the project side is finished.

## Needed before the first TestFlight upload

1. **Team.** In Xcode, open Signing & Capabilities and choose the same team for
   Orbit, OrbitWidgets and OrbitWatch. The project has automatic signing and no
   team saved.
2. **App IDs.** Xcode can register these when the team is chosen. Check them on
   developer.apple.com:
   - `com.dantopspin.orbitremote` (exists)
   - `com.dantopspin.orbitremote.widgets`
   - `com.dantopspin.orbitremote.watchkitapp`
3. **App Group.** `group.com.dantopspin.orbitremote` for the app and the widgets.
   Without it, widgets show no TV. The Watch app doesn't use it.
4. **Profiles.** Automatic signing makes them. The upload needs a distribution
   certificate, which Xcode can create.
5. **Archive.** Product > Archive, then Distribute App > TestFlight. The version
   is 1.2.0 (15). App Store Connect already has 11, 12, 13 and 14.
6. **Check the archive** before uploading:
   `./check-package.sh <archive>/Products/Applications/Orbit.app`

## Needed before App Review, not for TestFlight

- **Multicast networking.** Ask Apple for `com.apple.developer.networking.multicast`
  (see MULTICAST.md). Until then Orbit finds TVs through Bonjour and by address.
  Waking a TV over Wi-Fi may not work. Don't add the entitlement before Apple
  grants it: signing fails.
- **Products.** `orbit.weekly`, `orbit.yearly` and `orbit.lifetime` must be sent
  with this version. `orbit.monthly` stays unsold. Check the Paid Apps agreement.
- **Demo video** and its link in the review notes, then the reply to Apple about
  the October rejection.

## Ready in the project

- Privacy manifests: app (settings, App Group, system clock), widgets, Watch.
  Nothing is collected and nothing is tracked.
- Permission: Local Network only, with its explanation and Bonjour services.
  No microphone or notification request.
- Export compliance: standard encryption only is declared in Info.plist.
- The package check covers versions, manifests, test code and test-only brands.
