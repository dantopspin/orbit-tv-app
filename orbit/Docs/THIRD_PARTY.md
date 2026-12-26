# Third-party software

Orbit prefers Apple frameworks and keeps protocol dependencies narrow.

## AndroidTVRemoteControl

Repository: odyshewroman/AndroidTVRemoteControl

Pinned revision: `32393c3d672c285c4acbd1d42d6873e9b9a523e2`

License: MIT

Copyright (c) 2023 Roman Odyshew

Orbit uses this Swift package for Android / Google TV Remote Service v2 wire messages and session state. Orbit owns its surrounding device discovery, product state, certificate creation, pairing UX, persistence and capability routing.

The upstream MIT license is available at:
https://github.com/odyshewroman/AndroidTVRemoteControl/blob/main/LICENSE.md


## Discovery protocol research

The fixed Bonjour service types and manufacturer TXT-field strategy were
reviewed against [Smart-TV-Remote-Control](https://github.com/mazen-salah/Smart-TV-Remote-Control)
(MIT, copyright 2024 mazen-salah). Orbit implements its own Swift
classification, bounded browsing, protocol identity probes and cancellation;
no Dart code or Flutter dependency is incorporated.

Other references considered: WebOSClient (MIT), aiowebostv (Apache-2.0),
TVCommanderKit (MIT), tv-remote (MIT), androidtvremote2 (Apache-2.0),
androidtv-remote (MIT), BonjourPico (Unlicense, not MIT).
No source or binary dependencies from these projects were incorporated.


Reconnect design references: Home Assistant Core (Apache-2.0),
androidtvremote2 (Apache-2.0), PolyAI iOS SDK (Apache-2.0), and
dev-tunnels-swift (MIT). Repository licenses were checked; Orbit retains its
own Swift callbacks, session epoch, adapter boundary and reconnect policy.
No third-party source or new dependencies are incorporated in this change.


Live state and remote-key protocol references: aiowebostv (Apache-2.0),
LgConnectWs (MIT), WebOSClient (MIT), androidtv-remote (MIT),
androidtvremote2 (Apache-2.0), simple-wake-on-lan (MIT). Repository licenses
were checked; the LG endpoint and Android key-direction behavior were
cross-checked against upstream source. Orbit retains its independent Swift
state reducer, request routing and adapter implementation. No new dependency,
signed test manifest or GPL source is incorporated.


App-link and wake research references: the existing pinned AndroidTVRemoteControl
MIT package (public DeepLink and send APIs), androidtv-remote (MIT) RemoteError
and field-90 protocol definitions, aiowebostv (Apache-2.0) connection-manager
endpoint and interface fields, Awake (MIT), and BonjourPico (Unlicense). The
framing observer, validated local address cache, and nonblocking BSD socket
wake implementation are Orbit's Swift code. No vendor keys, additional
dependency, or third-party proprietary code is incorporated.
