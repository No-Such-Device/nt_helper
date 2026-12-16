# NTX-8CV routing

`core/routing/ntx8cv_routing.dart` reads the connected NT's confirmed Module
Settings. Routing shows all transmitted channels together in one NTX-8CV row
and one movable Canvas node. It never configures either module.

## Supported scope

In CV mode, the row shows **only enabled channels**, using their numbers on
the NT. Enabling 17–24 shows 17–24. Enabling 1, 17 and 24 shows those three
numbers together. There is no group selector or presumed expander count.

Each physical NTX-8CV independently receives a group of eight. Channels 1
and 17 both feed jack 1 on expanders set to their respective groups. The NT
can transmit channels even when no expander receives them. The separate
**Add-ons → NTX-8CV → Channel Group** control configures an expander over USB.

The observed NT 1.20.0beta hierarchy is Menu / Settings / Engine / NTX-8CV.
Routing finds the group and mode in the discovered schema. Setting IDs can
vary, and the test fixtures deliberately use different IDs from the capture.
Draft edits have no effect until the NT confirms them.

- In CV (8x8) mode, bit 0 enables channel 1 and bit 63 enables channel 64.
  Channels 1–44 map to Aux 1–44, 45–56 to Input 1–12 and 57–64 to Output 1–8.
  A zero mask leaves the row empty.
- Audio 32 bit (1x8) transmits Aux 1–8. Audio 16 bit (2x8) transmits Aux 1–16.
  Both modes ignore the CV mask. Local audio output enables remain unknown.

The standard extended profile maps Aux 17–24 to global buses 37–44. Routing
uses bus numbers even when a preset assigns duplicate names. Other profiles
and unrecognized metadata or modes produce no active taps. Each port ID
`ntx8cv_out_N` uses the one-based channel number, so changes elsewhere in the
mask leave its identity intact.

## Lifecycle and presentation

The existing DistingCubit Module Settings delegate owns connection-local state.
Opening routing requests its existing bounded/coalesced load once per supported
session. A hidden routing view in SynchronizedScreen's IndexedStack does not
initiate discovery. Settings-only emissions invalidate routing even with
identical slots. View changes reuse the cache without polling.
The existing Refresh Routing action refreshes settings after discovery has been
requested. Cached `show_routing` never discovers or refreshes settings.

The Canvas shows one port per transmitted channel and measures the floater
to keep long lists inside the canvas. Bus Lanes and Signal Flow place one
circle and channel number below each corresponding bus label, including
buses without writers. The reserved space for Aux 1–8 does not imply any
enabled channels. Accessible List presents the same channels in one
horizontally scrollable row.

While refreshing, previously observed ports stay in place and appear
unavailable. Their cables return only on confirmed readback. A new connection
starts without known channels. Disconnecting or switching to demo, offline
or unsupported firmware clears the old routes.

Each slot's cached `ntx8cv_outputs` lists its active taps with `channel`,
`channel_group` and group-local `jack`. Configurations confined to channels
1–8 preserve the `first_channel_group` scope. Other configurations use
`enabled_channels`. An empty preset still returns `[]`.

## Mutation safety

The editor derives NTX cables from bus assignments. Dragging, Delete and
ordinary bus-port actions cannot create or delete them. Their cable labels
are read-only. The source port retains its ordinary mode and bus controls.
Routing performs no settings writes, flash actions, resets, reboots or direct
NTX requests.

Transmitted channels join CV-reserved buses for AUX allocation, consolidation,
bus moves and smart deletion. During a refresh, routing reserves all eight
buses in each previously enabled group. Initial discovery and unresolved connections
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
