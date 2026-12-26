# Local network discovery and multicast

Orbit has an SSDP scanner for Samsung/LG discovery and a Bonjour scanner for Google / Android TV.

Apple requires the multicast networking entitlement on physical iPhone/iPad hardware for apps that directly send or receive multicast/broadcast packets. Orbit intentionally does **not** commit that entitlement yet because device signing can fail until the Apple developer team has been granted the capability.

## Production checklist

1. Request Apple's `com.apple.developer.networking.multicast` entitlement for the Orbit App ID.
2. After Apple grants it, enable the capability for the App ID and regenerate the provisioning profile.
3. Add an Orbit entitlements file to the target and set `CODE_SIGN_ENTITLEMENTS`.
4. Test SSDP on a signed physical iPhone against Samsung and LG hardware.
5. Keep manual local-IP connection as a fallback for guest, mesh and multicast-isolated networks.

Until the entitlement is granted, Android TV Bonjour discovery can still work on device, while Samsung/LG users may need manual IP connection.


## Additional system Bonjour discovery

Orbit also browses fixed Samsung, LG, AirPlay and Cast Bonjour services
through Network.framework without issuing raw multicast packets. Local
Network permission is still required. Generic advertisements are filtered
by manufacturer metadata, then the TV must respond to the existing
Samsung metadata or LG hello identity probe before being listed.
Bonjour names and IP addresses are not durable identity. Not all models
advertise compatible records, and IPv6-only Bonjour endpoints are not
yet supported by these adapters. Keep the SSDP and manual IPv4 fallbacks.

Physical iPhone testing is required before claiming improved coverage.
Raw SSDP and broadcast Wake-on-LAN still require the applicable capability;
this change does not add Wake-on-LAN or automatic DHCP address migration.


## Saved-device endpoint recovery

After a saved TV connection fails, Orbit can run a rate-limited system Bonjour
scan. It updates only the matching saved record after a fresh protocol identity
probe (Samsung metadata ID, LG device UUID or Android TV server-key fingerprint).
Discovery aliases and friendly names alone cannot authorize a saved endpoint
change. A recycled address is treated as a transport/identity failure, not proof
that the original TV revoked its pairing. The original ID, name, room, favorites
and Free slot remain intact.

Network.framework path loss cancels the reconnect delay and in-flight session
and parks the remote until a path returns; explicit TV authorization failures
stop background retry attempts for that device until the user requests Reconnect
(in the current app session). A satisfied general network path is not proof
that the TV's local Wi-Fi network is reachable. DHCP recovery requires the TV
to advertise a discoverable service, and does not implement IPv6-only recovery
or raw multicast/Wake-on-LAN. Physical TV testing remains required.
