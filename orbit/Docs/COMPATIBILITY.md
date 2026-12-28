# Compatibility engineering notes

Orbit isolates TV ecosystems behind protocol adapters and exposes only runtime capabilities that the current device supports.

## Production support policy

A platform is not advertised as supported until:

1. Discovery/manual connection and pairing work on real hardware.
2. Core remote commands are reliable.
3. Credentials and reconnect behavior survive app relaunches.
4. DHCP/address changes do not create duplicate TVs or break the Free slot.
5. Vendor terms and current platform policy permit a third-party iOS remote.
6. The capability set is tested across representative models/firmware.

## Samsung Tizen

Release candidate adapter:
- HTTP `/api/v2/` metadata probe for side-effect-free identity
- secure WebSocket control on port 8002
- token persistence
- pairing revocation handling
- D-pad, text, playback, volume and input commands according to reported capability

Needs hardware validation across model years. Older models that only expose the legacy insecure WebSocket path are not part of the initial production claim.

## LG webOS

Release candidate adapter:
- secure WebSocket registration on port 3001
- generic prompt-based permission manifest
- client-key persistence
- stable device UUID identity
- pointer-input socket with liveness supervision
- apps, inputs, keyboard, playback and navigation endpoints

Orbit does not fall back to plaintext `ws://` for production credentials. Current webOS 26 ecosystem reports also make old signed/test manifests a compatibility risk, so the release candidate uses prompt-approved generic permissions rather than a baked-in LG test signature.

Needs hardware validation on multiple webOS versions.

## Google / Android TV

Release candidate adapter for Remote Service v2, using the pinned AndroidTVRemoteControl package for key codes:
- messages are framed and read by field number, so replies may be split, joined or leave out fields
- volume, current-app and start reports are optional
- an unpaired TV that refuses, hangs up or stays silent is offered pairing when its pairing service answers
- persistent client certificate identity
- bounded pairing and reconnect lifecycle
- stable identity derived from the TV server key
- provisional IP/Bonjour names are never treated as durable TV identity
- background pairing recovery
- D-pad, power, volume, playback and channel/input key codes where the receiver honors them

Needs hardware validation across Google and OEM Android TV implementations.

Known not to work: one X96Q PRO box (Allwinner H313, December 2023 firmware)
whose remote service is installed but keeps its ports closed. Google's own app
fails on it too. See [X96Q_PRO_INVESTIGATION.md](X96Q_PRO_INVESTIGATION.md).

## Roku

Development-only.

A Roku ECP adapter exists for internal work, but Release builds compile it out. Roku's current ECP documentation/policy for third-party mobile applications remains a release concern. Do not market Roku compatibility until policy and hardware validation are resolved.

## Fire TV

Development-only.

Orbit contains an experimental Fire TV interoperability adapter based on community protocol research. Release builds compile it out. Do not market or ship Fire TV support until protocol stability, hardware behavior and Amazon policy are validated.

## Out of 1.0 scope

VIDAA and Apple TV are not part of the 1.0 release scope. Vizio, Philips, Vestel and older Panasonic TVs ship as Beta, see below.


## Optional LG live state and native holds

LG registers independent, optional SSAP subscriptions for power, volume,
mute, foreground app, sound output, launch points and external inputs.
The remote is available without these subscriptions; unsupported/denied
subscriptions do not invalidate the client key. State is held only for the
current connection. The volume control reflects observed volume and mute
when available; app and input lists use a full subscribed snapshot or the
existing explicit request. Firmware-specific response shapes require
physical-TV validation.

Samsung and Android TV D-pad/volume long presses use the native press/release
protocol after the hold threshold. LG and other platforms retain the 120ms
coalesced tap-repeat fallback. Gestures end on release, drag-off, disappearance,
scene inactivity or session invalidation; adapter disconnect attempts to
flush any outstanding releases on the old socket. Delivery cannot be
guaranteed once the TV/network has disconnected. Android key frames are
submitted as one length-prefixed write using the pinned package's public
data-send method; the package does not acknowledge server delivery.

The subsequent app-link and wake work is described below and in MULTICAST.md.


## Android TV app shortcuts

Remote Service v2 supports an app-link request. Orbit uses the pinned
AndroidTVRemoteControl package's DeepLink command for a fixed set of HTTPS
shortcuts (YouTube, Netflix, Disney+, Prime Video). These are not an installed
app inventory or a guarantee that a web link resolves to the expected app.
A bounded, correlated remote-error observer can report explicit rejection;
absence of an error is not proof of launch. Hardware and firmware validation
remain required.

## Regional expansion gates

- Roku remains Debug-only. The [official ECP documentation](https://developer.roku.com/dev/docs/external-control-api)
  explicitly restricts third-party mobile ECP commands, regardless of whether
  a permissively licensed client library exists.
- Fire TV remains experimental. No ADB/debugging workaround ships.
- VIDAA is not shipped; extracted vendor certificates/keys are not suitable
  for an independent App Store adapter. Seek documented third-party access.
- Vizio SmartCast, Philips JointSpace, and Sony Simple IP Control are separate
  candidates for documented protocol, licensing, pairing and real hardware
  review. Do not claim a brand is universally supported across OS variants.
- Advertise TV operating systems rather than all models sold under a brand.

## Beta brands

Vizio, Philips, Vestel and Panasonic (`TVPlatform.isBeta`) are included in Release builds. Orbit marks them "Beta" in the TV list and, before the first connection, says that some buttons may not work and that the basic buttons are free to try. None of them has been tested on a real TV yet, so do not advertise them as supported. Take a brand out of Beta only after it passes on real hardware.

## Regional expansion — Vizio SmartCast (Beta)

A Swift SmartCast adapter now accepts a manually supplied private IPv4 address or bounded _viziocast._tcp Bonjour candidates, checks HTTPS ports 7345 and 9000, and requires the actual TV settings namespace plus a durable serial identity. Open ports, Cast names and soundbar metadata alone do not qualify. It implements on-screen four-digit PIN authorization, installation-stable device ID, Keychain-scoped token and leaf-certificate fingerprint, and the essential keypress remote. Authentication failure is handled both at HTTP and SmartCast response-envelope level. A changed leaf certificate requires deliberate user intervention rather than sending the previous token. Initial trust is local trust-on-first-use with an on-TV pairing confirmation, not public PKI authentication. Inputs come from the TV's own list and are switched with the number it gives for the current input. No app catalog, standby state tracking, or hardware-verified automatic discovery is claimed yet. The reconnect scan matches the canonical serial identity before changing an endpoint; token use still requires the saved certificate pin.

Release builds cannot enable Roku, Fire TV, VIDAA or unknown devices. Hardware validation on at least a recent and a legacy Vizio TV, TLS certificate behavior and platform policy review are required before Vizio leaves Beta.

## Sony and Philips follow-up

Sony Bravia HTTP JSON-RPC and Simple IP are candidate optional capabilities, not separate default TV identities. Verify that the secondary endpoint belongs to the same physical TV, obtain explicit user authorization for IP Control, and verify discrete inputs and power on real hardware before surfacing controls. Do not interrupt the existing Android TV v2 connection.

Philips JointSpace v1 public endpoints now have a Beta implementation and still require separate hardware validation; a responding 1925 port alone is not proof of Philips because other portal platforms reuse it. Do not embed extracted Philips application secrets to implement v6 pairing. Existing Android/Google TV compatibility continues to apply to supported models.

## Capability surface

The existing Codable Set<TVCapability> is the registry, rather than introducing a parallel OptionSet. Native press/release and app-shortcut semantics have explicit capability flags; adapters report them and the remote consumes them without checking brand. Additional discrete power, volume setting, inputs and subscriptions should be exposed only when backed by implemented, validated commands.

## Pairing and transport stabilization

The LG registration attempt is correlated to its own request ID and has
one monotonic deadline (eight seconds for a stored key; up to sixty seconds
if the TV explicitly prompts). Unrelated response IDs do not complete
pairing or revoke credentials. When the TV
shows a code instead, the same connection stays open for it: the code is sent
with `ssap://pairing/setPin` and only a `registered` reply saves a pairing.
A wrong or expired code needs a new one from the TV. Prompt rejection and
timeout are recoverable user actions; a matched registration authorization
failure with a stored token and no new prompt invalidates that token.
Ordinary endpoint failures, including response envelopes with
`returnValue: false`, do not count as success. Certificate and firmware
behavior still need actual TV testing, including firmware that may differ in
registration response IDs.

Samsung metadata probes reject redirects, malformed JSON, missing or blank
stable identity, non-Tizen responses and recycled-IP identity mismatch;
cancellation is propagated separately from reachability errors.

### Additional regional research boundaries

Sony JSON-RPC uses `/sony/system` for power and `/sony/avContent` for sources
and discrete input selection. A PSK may be sent as an HTTP header on some TV
models. Do not send a stored PSK to a discovered IP based solely on the
Android TV service hostname or Sony manufacturer name. A verified link from
the existing Android server-key identity to the Sony API identity and
explicit user authorization are required before enabling the optional
controls. No new Sony TV record or PSK field is mounted yet.

Legacy JointSpace v1 can expose clear serial/model data at `/1/system`, but
some later v1 sets expose encrypted identity fields, and 1925 is also used
by other TV platforms. The adapter is scoped to confirmed Philips v1
models with clear durable identity; do not decrypt vendor data using
extracted keys or fall back to port-only identity. No Philips v6 or Titan
MQTT implementation is included.


## Philips JointSpace v1 (Beta)

Orbit can probe a manually entered RFC1918 IPv4 address on TCP 1925
using `GET /1/system`. Only a clear hardware serial, a narrowly recognized
Philips retail model and a nonempty firmware version qualify. Reject
port-only matches, missing/placeholder serials, encrypted-only metadata and
explicit API versions other than v1. The serial is hashed into a canonical
platform-specific ID. The adapter never sends credentials, follows redirects,
or contacts v6/Titan endpoints.

An ephemeral, reusable URLSession supports basic directional navigation,
touchpad key simulation, power toggle, volume/mute and channels. Discrete
source selection is exposed only when a valid source list was returned and
the chosen source is listed again immediately before selection. App launching,
text input, playback, live subscriptions, automatic discovery and background
DHCP scanning are not supported by this adapter. It verifies the serial
before each mutation, not just when connecting; this narrows recycled-IP
risk but cannot cryptographically authenticate legacy plain HTTP or eliminate
a race between two requests. It is in Beta and must not be marketed as
supported until tested on legacy Philips hardware and reviewed for release.

Synthetic fixture tests exercise the actual HTTP path, optional source
permission rejection, identity recheck, source allowlist and explicit legacy
write acknowledgement. They do not simulate a physical TV.

## Panasonic Viera (Beta)

Only older TVs, about 2012 to 2017, that accept a phone remote without
encryption. Orbit reads `/nrc/ddd.xml` and `/nrc/sdd_0.xml` on port 55000
without pressing anything, and requires the maker's name, a UUID and
`X_SendKey`. If the TV lists `X_GetEncryptSessionId`, Orbit says it isn't
supported: that pairing needs a value extracted from Panasonic's own library,
which must not be added. Buttons, the Source button, and the TV's own app list
(when offered) work through `/nrc/control_0`. A press is never sent twice, and
the TV's identity is checked again right before each one. Plain HTTP
can't prove a TV's identity. Wake-on-LAN is off. Not tested on a real TV.

## Vestel buttons and apps (Beta)

Channel, playback and Source codes agree in three independent projects. Power
stays out because its behaviour differs between TVs. Netflix, Prime Video and
YouTube are listed only when the TV's DIAL service says they are installed.
Orbit never contacts the ports that run system commands.

## Android TV state (Google TV / Android TV)

Volume, mute and power are read from messages the TV already sends. "Off" is
only believed from a TV that has also said "on". After its first ping, 16
seconds of silence ends the connection so Orbit can reconnect. Voice is not
included: it needs microphone permission and an approved button first.

## What each TV can tell Orbit

Read or reported only; an empty field is shown as unknown, never guessed.

| Brand | Power | Volume and mute | Input | App on screen | Playback |
| --- | --- | --- | --- | --- | --- |
| LG | reported | reported | reported (HDMI) | reported | reported |
| Android / Google TV | reported | reported | no | reported | no |
| Samsung | asked | asked, not with a soundbar | no | only an app Orbit opened | no |
| Vizio (Beta) | asked | asked | asked | no | no |
| Philips v1 (Beta) | no | asked | asked | no | no |
| Panasonic (Beta) | no | asked | no | no | no |
| Vestel (Beta) | no | no | no | no | no |

"Asked" means once after connecting and once after a press that changes it.
Orbit doesn't ask on a timer.

### Needs a real TV

- LG: the exact playback answer, and pointer speed.
- Samsung: port 9197 per model year, and `PowerState` right after Power.
- Vizio: the separate on and off keys, and `power_mode` on older firmware.
- Vestel: waking by hardware address, which many sets may ignore on standby.
- Panasonic and Philips: whether sound answers on standby.
- Android TV: whether a box takes voice from Orbit. Nothing starts it yet.

### Looked at and left out

- Samsung direct input selection: no local answer proves which input is shown.
- Philips Ambilight and channel lists: they need a screen of their own, which
  isn't designed, and a TV to verify them on.
- Sony power, inputs and volume control: these need a key the user enters on
  the TV. There is no design for that. Debug builds can read power and volume.
- Newer Panasonic and Philips protocols: they need secrets taken from the
  makers' apps.
- **Samsung's current input** (`MainTVAgent2`, `GetCurrentExternalSource`, port
  7676): the only evidence is from a 2013 model, which Orbit doesn't support.
  Nothing shows that TVs from 2016 on answer it, so the input stays unknown.
  The checklist asks for the answer from a real TV.
- **Waking a Vestel TV:** Orbit sends one round of wake messages, each three
  times, for a saved TV it has connected to before. This happens only when the
  user asks to connect, at most every 30 seconds. Whether the TV listens
  depends on the model and its settings, and iOS may not let the message out
  without Apple's multicast permission.
