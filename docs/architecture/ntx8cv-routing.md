# NTX-8CV routing

`core/routing/ntx8cv_routing.dart` derives one eight-jack sink from the connected
NT's observed Module Settings. It does not configure or connect to the NTX.

## Supported scope

Routing shows **one eight-channel group at a time**. In CV mode the NT reports
which channels it transmits. Each NTX independently chooses which group to
receive, and the NT cannot report that choice.

With only channels 17–24 enabled, the floater shows 17–24 automatically.
Jack 1 receives Aux 17 and jack 8 receives Aux 24. Aux 1–8 remain available
for internal routing. When more than one group has enabled channels, the
lowest enabled group appears first. Choose a different group from the
NTX-8CV header on the Canvas or in Accessible List. The choice follows the
current connection across views and refreshes while the group is enabled.
Reconnecting resets the choice. It never changes either module. The separate
**Add-ons → NTX-8CV → Channel Group** control configures the expander over USB.

The observed NT 1.20.0beta hierarchy is Menu / Settings / Engine / NTX-8CV.
Groups, setting IDs and the Mode enumeration are matched from the discovered
schema, not numeric setting IDs. Fixture IDs intentionally differ from capture.
Only confirmed/observed values are used; drafts do not alter routing.

- In CV (8x8) mode, bit 0 enables channel 1 and bit 63 enables channel 64.
  Channels 1–44 map to Aux 1–44, 45–56 to Input 1–12 and 57–64 to Output 1–8.
  Each bit keeps its fixed jack position within the group. With all channels
  disabled, the first group appears with all eight jacks disabled.
- Audio 32 bit (1x8): all eight transmit channels map to AUX 1–8.
- Audio 16 bit (2x8): the supported first group also receives AUX 1–8. The
  independently selected second audio bank is outside this feature's scope.
- Audio output enables live on the NTX, not in the NT CV mask. Audio ports
  indicate transmitted routes; their local audio enable is not detected.

The standard extended profile maps Aux 17–24 to global buses 37–44. Routing
uses bus numbers even when a preset assigns duplicate names. Other profiles
and unrecognized metadata or modes fail closed. The eight `ntx8cv_out_N`
ports keep their read-only role and jack IDs across group changes.

## Lifecycle and presentation

The existing DistingCubit Module Settings delegate owns connection-local state.
Opening routing requests its existing bounded/coalesced load once per supported
session. A hidden routing view in SynchronizedScreen's IndexedStack does not
initiate discovery. Settings-only emissions invalidate routing even with
identical slots. View changes reuse the cache; there is no polling or new service.
The existing Refresh Routing action refreshes settings after discovery has been
requested. Cached `show_routing` never discovers or refreshes settings.

The Canvas reuses the movable physical-output renderer and existing cable
renderer and ES-5 intrinsic header sizing. Bus Lanes and Signal Flow share one
circle-and-number assignment row immediately below the corresponding bus labels,
inside the scrolled content. There are no stems crossing those labels and no
separate footer/legend. Accessible List exposes the same eight-port configuration. Ports
remain in place when disabled or during same-session reads/uncertain writes;
uncertain routes are not presented as active. Supported connections start with
an explicitly unresolved configuration, never an assumed unused first group.
Disconnect, offline/demo, old firmware and new connections cannot retain
authoritative old-device routes. Signal Flow reserves its endpoint area before
discovery, including when content is hidden, so the viewport and headers do not
move on initial completion or failure.

Per-slot cached API records gain `ntx8cv_outputs` for that slot's active output
bus taps. Slot-list shape and the empty-preset `[]` response are unchanged. The
API reports the displayed `channel_group` and retains `first_channel_group`
scope for 1–8. Other groups have `selected_channel_group` scope. Hardware
presence remains unknown.

## Mutation safety

Tap edges are derived, not independently editable cables. They cannot be
created/deleted by dragging, Delete, or ordinary bus-port actions. Tap cable
labels have no output-mode callback or interactive overlay; the source port's
own ordinary mode editing remains available. Algorithm bus
assignments remain editable through existing controls. No setting/mode/mask
write, flash action, reset, reboot or direct NTX request is triggered by routing.

Enabled channels in **every** CV group join CV-reserved buses for AUX allocation,
consolidation, bus moves and smart deletion. Changing the displayed group leaves
those protections intact. During a refresh, routing reserves all eight buses in
each previously enabled group. Initial discovery and unresolved connections
without known groups retain the existing Aux 1–8 reservation. Confirmed unused
channels can be reused. Older unsupported firmware keeps its legacy allocation.
Automatic assignments validate both endpoint ranges before their first write,
so firmware clamping cannot redirect an allocated bus onto a protected channel.
Reader-only fanout is retained where no writer bus or mode changes.

Move guards compare the actual proposed slot permutation. They reject changed
relative writer order involving Replace or changed writer/reader ordering on
protected buses, not unrelated slot moves. Add-only pairs can commute. Existing
CV snapshot protections remain unchanged. Composite operations without a known
permutation retain conservative checks. Disabled channels are not
reported as active voltages; their actual analog behavior is unspecified.

## Sources and limits

- The [disting NT 1.20 manual, pp. 52–53](https://www.expert-sleepers.co.uk/downloads/manuals/disting_NT_user_manual_1.20.pdf#page=52)
  defines the fixed transmit-channel order and mode rules.
- Official NTX-8CV 1.1 manual, pp. 40–41: local mode/enables and channel groups.
- Os' NT preset editor `82c23673b7e63371df60a59951ab13182cf703ca`:
  dynamic settings discovery and little-endian 64-bit mask encoding.
- Os' NTX configurator `6addf424c454aac20b26661d00384e6292401b18`: the existing
  app already implements its latest local-settings protocol; no protocol update
  was needed here. NT product `0x6D` settings are not NTX product `0x6A` settings.
- Sanitized existing-session catalogue captured 2026-11-24: NT Mode enum and
  Channel enables Bits64 metadata; cached CV mode and mask `0xff`.

No hardware queries, edits, application restart or live voltage validation were
performed for implementation. Cached values are last observed, not telemetry or
proof of flash persistence. Wayfinder research informed the feature; the pstack
route failed on quota before classification and is not claimed as successful.
