# Third-party software

Orbit prefers Apple frameworks and keeps protocol dependencies narrow.

## AndroidTVRemoteControl

Repository: odyshewroman/AndroidTVRemoteControl

Pinned revision: `32393c3d672c285c4acbd1d42d6873e9b9a523e2`

License: MIT

Copyright (c) 2023 Roman Odyshew

Orbit uses this Swift package for Android / Google TV Remote Service v2 key codes, key-press messages and app-link messages. Orbit owns the pairing and remote connections (`AndroidTVLink.swift`), whose message formats follow this package, and its surrounding device discovery, product state, certificate creation, pairing UX, persistence and capability routing.

The upstream MIT license is available at:
https://github.com/odyshewroman/AndroidTVRemoteControl/blob/main/LICENSE.md


## samsung-tv-mcp

Repository: [alvarengajr1/samsung-tv-mcp](https://github.com/alvarengajr1/samsung-tv-mcp)

License: MIT

Copyright (c) 2026 Marcelo Alvarenga Junior

`SamsungApps.swift` follows this project's approach of asking a Samsung TV
about one known app at a time, and uses app IDs from its catalog. The Swift
code is Orbit's own. The MIT text below under "vizaio MIT notice" applies here
too, with the copyright line above.

## Android TV typing

The text-field counters and the insert message in `AndroidTVLink.swift` follow
the behavior documented by
[androidtvremote2](https://github.com/tronikos/androidtvremote2) (Apache-2.0).
Orbit's Swift implementation is independent; no source is incorporated.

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


Swipe step distances and checking a TV's saved key: ideas from
[OpenTV-Remote](https://github.com/levhakobyan/OpenTV-Remote) (MIT), independently
implemented.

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

## SmartCast and regional protocol references

Orbit's Debug-only SmartCast implementation uses protocol behavior and keycode mappings documented by [raman325/vizaio](https://github.com/raman325/vizaio) (MIT, Copyright (c) 2026 Raman Gupta). It is independently implemented with Foundation, CryptoKit, and Security, not a bundled Python client. License: https://github.com/raman325/vizaio/blob/main/LICENSE

Reviewed possible future references: [Drafteed/pybravia](https://github.com/Drafteed/pybravia), [bitfocus/companion-module-sony-bravia-simpleip](https://github.com/bitfocus/companion-module-sony-bravia-simpleip), and [danielperna84/ha-philipsjs](https://github.com/danielperna84/ha-philipsjs) (MIT repository metadata). No Sony or Philips code or vendor secrets are imported.

### vizaio MIT notice

Copyright (c) 2026 Raman Gupta

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.

## Additional reliability references

Reviewed MIT repository metadata: jareksedy/WebOSClient,
Trugamr/bravia, DeniKucevic/sony-remote, danielperna84/ha-philipsjs,
bedirhanyildirim/philips-titan-os-55pml9019-remote, KaneCheshire/Peasy,
mgopsill/TestURLProtocol and alpozcan/iOSAgentSkills. Orbit uses an
independent Foundation URLProtocol test harness and its existing transport,
not bundled copies of these packages. Sony sources remain reference material only. The Philips v1 adapter independently implements publicly documented system, input key and sources endpoints using Foundation; no vendor manifests, PSKs, keys or certificate material were imported.

## Engine hardening references, December 2026

Protocol facts were checked against these projects. Orbit's Swift code was written
independently and no package was added.

MIT:

- [jareksedy/WebOSClient](https://github.com/jareksedy/WebOSClient), Copyright (c) 2023 Yaroslav Sedyshev: LG pairing with a code (`ssap://pairing/setPin`).
- [neoge/vestel_vr_remote](https://github.com/neoge/vestel_vr_remote), Copyright (c) 2025 neoge: Vestel key codes.
- [Seagey/couch-tv](https://github.com/Seagey/couch-tv), Copyright (c) 2026 Seagey: Vestel key codes and app names, Panasonic cross-check.
- [bahorn/DIALScan](https://github.com/bahorn/DIALScan), Copyright (c) 2018 B Horn: DIAL app discovery.
- [florianholzapfel/panasonic-viera](https://github.com/florianholzapfel/panasonic-viera), Copyright (c) 2016 Florian Holzapfel: Panasonic requests and key names for TVs without encryption.

Vizio inputs use raman325/vizaio, credited above. The MIT notice printed above
applies to each of these projects with its own copyright line.

Apache-2.0:

- [tronikos/androidtvremote2](https://github.com/tronikos/androidtvremote2): Android TV power and volume messages.
- [AntonioMeireles/homebridge-vieramatic](https://github.com/AntonioMeireles/homebridge-vieramatic): Panasonic app list format.
- [hyttysmyrkky/node-red-contrib-vestel-tv](https://github.com/hyttysmyrkky/node-red-contrib-vestel-tv): Vestel key codes.

Shopify/toxiproxy (MIT) and apple/swift-protobuf (Apache-2.0) were considered and
not used: the faulty TVs are small test classes, and Orbit reads only a few message
fields. Panasonic's encrypted pairing was left out because it needs a value taken
from Panasonic's own library.

## Engine phase two references, December 2026

Facts about messages and addresses were checked against these revisions. All
Swift code is Orbit's own; no source was copied and no package was added.

| Project | License | Revision | Used for |
| --- | --- | --- | --- |
| [tronikos/androidtvremote2](https://github.com/tronikos/androidtvremote2) | Apache-2.0 | `387de891bd7d` | Voice messages 30 to 32, sound format and piece size (`AndroidTVVoice.swift`) |
| [Stoeckie/smartthings-samsung-tv-local](https://github.com/Stoeckie/smartthings-samsung-tv-local) | Apache-2.0 | `f37a397be8bb` | Samsung volume and mute over UPnP, power state (`TVSoundReader.swift`) |
| [StevenLooman/async_upnp_client](https://github.com/StevenLooman/async_upnp_client) | Apache-2.0 | `51c155d8759a` | UPnP request shape |
| [AntonioMeireles/homebridge-vieramatic](https://github.com/AntonioMeireles/homebridge-vieramatic) | Apache-2.0 | reviewed December 2026 | Panasonic volume and mute address |
| [raman325/vizaio](https://github.com/raman325/vizaio) | MIT | `5131743ecc62` | Separate on, off and mute keys, power, volume and mute readings |
| [jareksedy/WebOSClient](https://github.com/jareksedy/WebOSClient) | MIT | `46f708bfe908` | LG pointer messages, address for what is playing |
| [Drafteed/pybravia](https://github.com/Drafteed/pybravia) | MIT | `83aa9ca78c22` | Sony power and volume questions (Debug only) |

swift-clocks, swift-property-based, toxiproxy and swift-protobuf were
considered and not added. The tests use a small clock and a repeatable random
generator of their own, and Orbit reads only a few protobuf fields.

## Engine stabilization references, December 2026

Read at these revisions. No code was copied and no package was added.

| Project | License | Revision | Result |
| --- | --- | --- | --- |
| [tronikos/androidtvremote2](https://github.com/tronikos/androidtvremote2) | Apache-2.0 | `387de891bd7d` | Text counters, cursor and key bytes: Orbit already does the same |
| [home-assistant-libs/aiowebostv](https://github.com/home-assistant-libs/aiowebostv) | Apache-2.0 | `1e2f8c9080a2` | Shutdown notice and longer wait for an answer: already the same |
| [jareksedy/WebOSClient](https://github.com/jareksedy/WebOSClient) | MIT | `46f708bfe908` | Pairing without a signed manifest: Orbit never had one |
| [wdesimini/TVCommanderKit](https://github.com/wdesimini/TVCommanderKit) | MIT | `4c7b27aefe30` | Typing uses the same message as Orbit |
| [danielperna84/ha-philipsjs](https://github.com/danielperna84/ha-philipsjs) | MIT | `6113917b8c56` | Changes concern Ambilight and v6, which Orbit doesn't offer |
| [raman325/vizaio](https://github.com/raman325/vizaio) | MIT | `5131743ecc62` | Recent changes concern soundbars |
| [RevenueCat/purchases-ios](https://github.com/RevenueCat/purchases-ios) | MIT | `653c46210763` | Idea: start the test store before anything else asks, in its own process |

Shopify/toxiproxy (MIT, `b8b62b6238c2`), pointfreeco/swift-clocks (MIT,
`73807e1965e3`), apple/swift-nio (Apache-2.0, `f033a1d06891`), WeTransfer/Mocker
(MIT, `77b5abb4c803`) and wiremock/wiremock (Apache-2.0, `750a4e3d66ef`) were
considered for the pretend TVs. A few small test classes were enough.

## Engine phase three references, December 2026

No code was copied and no package was added. Read for comparison:

- CreatureSurvive/LocalNetworkAccess (MIT, 2dba296b70ce): that a "denied" while
  iOS still shows its question isn't an answer yet.
- casperboone/homey-samsung-smart-tv, `samsung.md`: reference only.
- Apple TN3179, "Understanding local network privacy".

Looked at and not needed: danielsaidi/GestureButton,
dropbox/StoreKitTestHelpers, avnerbarr/FlockKit and apple/swift-async-algorithms.
Apple's StoreKitTest and the project's own test helpers cover the same ground.

Read for the last pass, again without copying code or adding a package:

| Project | License | Revision | Result |
| --- | --- | --- | --- |
| [tronikos/androidtvremote2](https://github.com/tronikos/androidtvremote2) | Apache-2.0 | `387de891bd7d` | A lost connection has to reach whoever pressed (issue 20) |
| [kud/androidtv-remote](https://github.com/kud/androidtv-remote) | MIT | `38bd46530211` | File list only |
| [home-assistant/core](https://github.com/home-assistant/core) | Apache-2.0 | `fa71362ae97e` | One announcement can carry another box's address (issue 109314); a new address counts only after the box itself was asked |
| [StevenLooman/async_upnp_client](https://github.com/StevenLooman/async_upnp_client) | Apache-2.0 | `51c155d8759a` | License and revision only |
| [pupnp/pupnp](https://github.com/pupnp/pupnp) | BSD-3-Clause | `194908b61d11` | License and revision only |
| [neoge/vestel_vr_remote](https://github.com/neoge/vestel_vr_remote) | MIT | `2a02c4f3384f` | Never checks who is there, and tests with a key press. Orbit does neither |
| [florianholzapfel/panasonic-viera](https://github.com/florianholzapfel/panasonic-viera) | MIT | `4f2cf51d3058` | File list only |

## ashhart/Orbit, December 2026

[ashhart/Orbit](https://github.com/ashhart/Orbit) at
`8440ff243a18fb6cb7f99271cfe21acf4279d271`, an app that controls computers. Its
owner allowed the reuse of their original code. **No file, passage or picture was
copied.** Each item below is Orbit's own code for the same need.

| Read there | Orbit's own answer |
| --- | --- |
| `Orbit/Model/ConnectionReport.swift` | `Orbit/Core/TVConnectionReport.swift`: eight steps, proven or not, for Share Diagnostics |
| `Orbit/Model/WatchBridge.swift` and the Watch store | `WatchNews` in `Shared/WatchMessages.swift`: older news never replaces newer |
| Status measurements and `StatusTests` | `TVKnownState`: answers have an age, and a missing answer isn't "off" |
| `Orbit/Views/ProfileTransfer.swift` | `Orbit/Core/OrbitSettingsFile.swift`: size, version and content checks; no screen yet |
| `OrbitUITests` with local test servers | `OrbitUITests/RemoteUITests.swift` with Orbit's own pretend Android TV |

Before anything is ever copied from it:

- The repository has no license file at this revision. A public repository
  without one gives no rights by itself, so the owner's permission has to be in
  writing, or a license has to be added.
- Commit `8cd967b` is by another author (`0xmerkle`), whose permission the owner
  can't give alone. It touches the status measurements.
- `Packages/rootshell-vnc`, which holds the swipe recognizer, is a vendored
  package with its own license and isn't the owner's original code.
- The origin of its artwork is not stated.
