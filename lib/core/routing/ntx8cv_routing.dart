import 'package:flutter/foundation.dart';
import 'package:nt_helper/domain/ntx_8cv/ntx_8cv_channel_group.dart';
import 'package:nt_helper/models/device_io_profile.dart';
import 'package:nt_helper/models/module_settings.dart';

import 'models/connection.dart';
import 'models/port.dart';

enum Ntx8cvRoutingMode { cv, audio32, audio16 }

/// One group of eight transmitted channels. The NT cannot identify which
/// expanders are listening or their local audio-output enables.
@immutable
class Ntx8cvRouting {
  Ntx8cvRouting({
    required this.mode,
    required this.channelEnables,
    this._preferredGroup,
    this.available = true,
  }) : enabledGroups = mode == Ntx8cvRoutingMode.cv && channelEnables != null
           ? List.unmodifiable(
               Ntx8cvChannelGroup.values.where(
                 (group) => group.hasEnabledChannels(channelEnables),
               ),
             )
           : const [];

  const Ntx8cvRouting.unresolved()
    : mode = null,
      channelEnables = null,
      _preferredGroup = null,
      enabledGroups = const [],
      available = false;

  static const nodeId = 'ntx8cv_outputs';
  final Ntx8cvRoutingMode? mode;
  final BigInt? channelEnables;
  final Ntx8cvChannelGroup? _preferredGroup;
  final List<Ntx8cvChannelGroup> enabledGroups;
  final bool available;

  Ntx8cvChannelGroup get channelGroup => enabledGroups.contains(_preferredGroup)
      ? _preferredGroup!
      : enabledGroups.firstOrNull ?? Ntx8cvChannelGroup.channels1To8;

  String get scopeLabel => available
      ? 'NTX-8CV · channels ${channelGroup.label}'
      : 'NTX-8CV · unavailable';
  String get description => available
      ? 'Shows channels sent by the NT. NTX attachment and local output enables are unknown.'
      : 'NTX configuration unavailable. Refresh NT Settings.';

  // NT manual, NTX-8CV settings: Aux 1–44, then inputs 1–12, then outputs 1–8.
  int _busForChannel(DeviceIoProfile profile, int channel) =>
      channel <= profile.auxBusCount
      ? profile.auxStart + channel - 1
      : channel - profile.auxBusCount;

  bool _channelEnabled(int channel) =>
      mode != null &&
      (mode != Ntx8cvRoutingMode.cv ||
          channelEnables != null &&
              (channelEnables! & (BigInt.one << (channel - 1))) != BigInt.zero);

  bool enabled(int jack) =>
      available && _channelEnabled(channelGroup.firstChannel + jack - 1);

  List<Port> ports(DeviceIoProfile profile) =>
      List.generate(8, (i) => port(profile, i + 1));

  int busForJack(DeviceIoProfile profile, int jack) =>
      _busForChannel(profile, channelGroup.firstChannel + jack - 1);

  Port port(DeviceIoProfile profile, int jack) {
    final bus = busForJack(profile, jack);
    final active = enabled(jack);
    return Port(
      id: 'ntx8cv_out_$jack',
      name: '$jack',
      type: PortType.audio,
      direction: PortDirection.input,
      role: PortRole.expanderOutputBus,
      hardwareIndex: jack,
      nodeId: nodeId,
      busValue: bus,
      isActive: active,
      description:
          'NTX-8CV $jack: ${profile.qualifiedLabelForBus(bus)}${!available
              ? ', unavailable'
              : !active
              ? ', disabled'
              : mode == Ntx8cvRoutingMode.cv
              ? ', enabled'
              : ', transmitted; local audio enable unknown'}',
    );
  }

  Set<int> protectedBuses(DeviceIoProfile profile) => {
    for (final group in enabledGroups.isEmpty ? [channelGroup] : enabledGroups)
      for (var i = 0; i < 8; i++)
        if (!available || _channelEnabled(group.firstChannel + i))
          _busForChannel(profile, group.firstChannel + i),
  };

  Map<String, String> get scopeMetadata => {
    'scope': channelGroup == Ntx8cvChannelGroup.channels1To8
        ? 'first_channel_group'
        : 'selected_channel_group',
    'channel_group': channelGroup.label,
    'hardware_presence': 'not_detected',
  };

  Map<String, Object?> toJson(DeviceIoProfile profile) => {
    ...scopeMetadata,
    'available': available,
    'mode': mode?.name,
    'outputs': [
      for (final port in ports(profile))
        {
          'jack': port.hardwareIndex,
          'bus': port.busValue,
          'bus_name': profile.qualifiedLabelForBus(port.busValue!),
          'enabled': port.isActive,
        },
    ],
  };

  static Ntx8cvRouting? fromSettings(
    ModuleSettingsState state,
    DeviceIoProfile profile, {
    Ntx8cvChannelGroup? preferredGroup,
  }) {
    if (state.unavailableReason != null ||
        !profile.hasSameBusLayout(DeviceIoProfile.distingExtended)) {
      return null;
    }
    final groups = state.tree?.groups;
    if (groups == null) return null;
    ModuleSettingsGroup? child(ModuleSettingsGroup? parent, String name) {
      if (parent == null) return null;
      final matches = parent.children
          .where((c) => c.isGroup)
          .map((c) => groups[c.id])
          .whereType<ModuleSettingsGroup>()
          .where((g) => g.name == name)
          .toList();
      return matches.length == 1 ? matches.single : null;
    }

    final group = child(
      child(child(groups[0], 'Settings'), 'Engine'),
      'NTX-8CV',
    );
    if (group == null) return null;
    ModuleSettingEdit? setting(String name) {
      final matches = group.children
          .where((c) => !c.isGroup)
          .map((c) => state.settings[c.id])
          .whereType<ModuleSettingEdit>()
          .where((e) => e.info.name == name)
          .toList();
      return matches.length == 1 ? matches.single : null;
    }

    final mode = setting('Mode');
    final enables = setting('Channel enables');
    if (mode == null ||
        enables == null ||
        !mode.info.isNumeric ||
        mode.info.unit != 1 ||
        enables.info.type != 6 ||
        enables.observed.value is! BigInt ||
        !listEquals(mode.info.enums, const [
          'CV (8x8)',
          'Audio 32 bit (1x8)',
          'Audio 16 bit (2x8)',
        ]) ||
        mode.info.min != 0 ||
        mode.info.max != 2) {
      return null;
    }
    final value = mode.observed.value;
    final mask = enables.observed.value as BigInt;
    final valid =
        value is int &&
        value >= 0 &&
        value <= 2 &&
        !mask.isNegative &&
        mask.bitLength <= 64;
    return Ntx8cvRouting(
      mode: valid ? Ntx8cvRoutingMode.values[value] : null,
      channelEnables: valid ? mask : null,
      preferredGroup: preferredGroup,
      available:
          valid &&
          !state.busy &&
          !state.actionUncertain &&
          !mode.needsRefresh &&
          !enables.needsRefresh,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is Ntx8cvRouting &&
      other.mode == mode &&
      other.channelEnables == channelEnables &&
      other.channelGroup == channelGroup &&
      other.available == available;
  @override
  int get hashCode =>
      Object.hash(mode, channelEnables, channelGroup, available);
}

/// Read-only physical taps supplement ordinary AUX and CV connections.
List<Connection> ntx8cvConnections({
  required List<Port> ports,
  required Iterable<({String id, int index, List<Port> outputs})> algorithms,
}) => [
  for (final algorithm in algorithms)
    for (final output in algorithm.outputs)
      for (final sink in ports)
        if (sink.isActive &&
            output.isActive &&
            output.busValue == sink.busValue &&
            output.busParam != 'es5_direct')
          Connection(
            id: 'ntx8cv_${output.id}_to_${sink.id}',
            sourcePortId: output.id,
            destinationPortId: sink.id,
            connectionType: ConnectionType.hardwareOutput,
            busNumber: sink.busValue,
            algorithmId: algorithm.id,
            algorithmIndex: algorithm.index,
            parameterNumber: output.parameterNumber,
            signalType: SignalType.audio,
            isOutput: true,
            outputMode: output.outputMode,
          ),
];
