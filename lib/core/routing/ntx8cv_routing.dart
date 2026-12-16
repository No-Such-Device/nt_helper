import 'package:flutter/foundation.dart';
import 'package:nt_helper/domain/ntx_8cv/ntx_8cv_channel_group.dart';
import 'package:nt_helper/models/device_io_profile.dart';
import 'package:nt_helper/models/module_settings.dart';

import 'models/connection.dart';
import 'models/port.dart';

enum Ntx8cvRoutingMode { cv, audio32, audio16 }

/// All channels sent by the NT. The NT cannot identify which
/// expanders are listening or their local audio-output enables.
@immutable
class Ntx8cvRouting {
  Ntx8cvRouting({
    required this.mode,
    required this.channelEnables,
    this.available = true,
  }) : _groups = switch (mode) {
         Ntx8cvRoutingMode.cv when channelEnables != null =>
           Ntx8cvChannelGroup.values
               .where((group) => group.hasEnabledChannels(channelEnables))
               .toList(growable: false),
         Ntx8cvRoutingMode.audio32 => const [Ntx8cvChannelGroup.channels1To8],
         Ntx8cvRoutingMode.audio16 => const [
           Ntx8cvChannelGroup.channels1To8,
           Ntx8cvChannelGroup.channels9To16,
         ],
         _ => const [],
       };

  const Ntx8cvRouting.unresolved()
    : mode = null,
      channelEnables = null,
      _groups = const [],
      available = false;

  static const nodeId = 'ntx8cv_outputs';
  final Ntx8cvRoutingMode? mode;
  final BigInt? channelEnables;
  final List<Ntx8cvChannelGroup> _groups;
  final bool available;

  String get scopeLabel => 'NTX-8CV';
  String get description {
    if (!available) {
      return 'NTX configuration unavailable. Refresh NT Settings.';
    }
    if (_groups.isEmpty) return 'No NTX channels enabled.';
    return 'Channels sent by the NT. Connected expanders and local output enables are unknown.';
  }

  // NT manual, NTX-8CV settings: Aux 1–44, then inputs 1–12, then outputs 1–8.
  int _busForChannel(DeviceIoProfile profile, int channel) =>
      channel <= profile.auxBusCount
      ? profile.auxStart + channel - 1
      : channel - profile.auxBusCount;

  Iterable<int> _channels({bool reserveGroups = false}) sync* {
    for (final group in _groups) {
      for (var i = 0; i < 8; i++) {
        final channel = group.firstChannel + i;
        if (reserveGroups ||
            mode != Ntx8cvRoutingMode.cv ||
            (channelEnables! & (BigInt.one << (channel - 1))) != BigInt.zero) {
          yield channel;
        }
      }
    }
  }

  List<Port> ports(DeviceIoProfile profile) {
    if (!profile.hasSameBusLayout(DeviceIoProfile.distingExtended)) {
      return const [];
    }
    return [for (final channel in _channels()) _port(profile, channel)];
  }

  Port _port(DeviceIoProfile profile, int channel) {
    final bus = _busForChannel(profile, channel);
    return Port(
      id: 'ntx8cv_out_$channel',
      name: '$channel',
      type: PortType.audio,
      direction: PortDirection.input,
      role: PortRole.expanderOutputBus,
      channelNumber: channel - 1,
      hardwareIndex: (channel - 1) % 8 + 1,
      nodeId: nodeId,
      busValue: bus,
      isActive: available,
      description:
          'NTX-8CV $channel: ${profile.qualifiedLabelForBus(bus)}${!available
              ? ', unavailable'
              : mode == Ntx8cvRoutingMode.cv
              ? ', enabled'
              : ', transmitted; local audio enable unknown'}',
    );
  }

  Set<int> protectedBuses(DeviceIoProfile profile) {
    if (!profile.hasSameBusLayout(DeviceIoProfile.distingExtended)) {
      return const {};
    }
    return {
      if (!available && _groups.isEmpty)
        for (var i = 0; i < 8; i++) profile.auxStart + i,
      for (final channel in _channels(reserveGroups: !available))
        _busForChannel(profile, channel),
    };
  }

  Map<String, String> get scopeMetadata => {
    'scope':
        _groups.length == 1 && _groups.single == Ntx8cvChannelGroup.channels1To8
        ? 'first_channel_group'
        : 'enabled_channels',
    'hardware_presence': 'not_detected',
  };

  Map<String, Object?> outputJson(DeviceIoProfile profile, Port port) {
    final index = port.channelNumber!;
    return {
      'channel': index + 1,
      'channel_group': Ntx8cvChannelGroup.values[index ~/ 8].label,
      'jack': port.hardwareIndex,
      'bus': port.busValue,
      'bus_name': profile.qualifiedLabelForBus(port.busValue!),
    };
  }

  Map<String, Object?> toJson(DeviceIoProfile profile) => {
    ...scopeMetadata,
    'available': available,
    'mode': mode?.name,
    'outputs': [
      for (final port in ports(profile))
        {...outputJson(profile, port), 'enabled': port.isActive},
    ],
  };

  static Ntx8cvRouting? fromSettings(
    ModuleSettingsState state,
    DeviceIoProfile profile,
  ) {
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
      other.available == available;
  @override
  int get hashCode => Object.hash(mode, channelEnables, available);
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
