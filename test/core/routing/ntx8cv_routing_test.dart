import 'package:flutter_test/flutter_test.dart';
import 'package:nt_helper/core/routing/algorithm_routing.dart';
import 'package:nt_helper/core/routing/connection_discovery_service.dart';
import 'package:nt_helper/core/routing/models/port.dart';
import 'package:nt_helper/core/routing/ntx8cv_routing.dart';
import 'package:nt_helper/models/device_io_profile.dart';
import 'package:nt_helper/models/module_settings.dart';
import 'package:nt_helper/ui/widgets/routing/connection_validator.dart';

import '../../test_helpers/ntx8cv_routing_fixture.dart';
import '../../test_helpers/cv_routing_fixture.dart';

void main() {
  const profile = DeviceIoProfile.distingExtended;
  Ntx8cvRouting config(ModuleSettingsState state) =>
      Ntx8cvRouting.fromSettings(state, profile)!;
  test(
    'observed schema identifies first-group taps regardless of setting IDs',
    () {
      final a = config(ntxSettings(offset: 0));
      final b = config(ntxSettings(offset: 700));
      expect(a, b);
      final ports = a.ports(profile);
      expect(ports, hasLength(8));
      expect(Port.fromJson(ports.first.toJson()), ports.first);
      expect(ports.first.isBus, isTrue);
      expect(ports.first.isPhysicalOutput, isFalse);
      expect(ports.map((p) => p.busValue), [21, 22, 23, 24, 25, 26, 27, 28]);
      expect(ports.map((p) => p.hardwareIndex), [1, 2, 3, 4, 5, 6, 7, 8]);
      expect(
        ports.every((p) => p.effectiveRole == PortRole.expanderOutputBus),
        isTrue,
      );
      expect(profile.outputBuses, [13, 14, 15, 16, 17, 18, 19, 20]);
      expect(a.toJson(profile)['scope'], 'first_channel_group');
    },
  );
  test('one NTX row shows only enabled channels across all groups', () {
    final routing = config(
      ntxSettings(
        mask: BigInt.one | (BigInt.from(0x81) << 16) | (BigInt.one << 63),
      ),
    );
    final ports = routing.ports(profile);
    expect(ports.map((p) => p.name), ['1', '17', '24', '64']);
    expect(ports.map((p) => p.id), [
      'ntx8cv_out_1',
      'ntx8cv_out_17',
      'ntx8cv_out_24',
      'ntx8cv_out_64',
    ]);
    expect(ports.map((p) => p.busValue), [21, 37, 44, 20]);
    expect(ports.map((p) => p.nodeId).toSet(), {Ntx8cvRouting.nodeId});
    expect(ports.every((p) => p.isActive), isTrue);
    expect(routing.protectedBuses(profile), {21, 37, 44, 20});
  });

  test('only CV channels 17–24 enabled maps jacks 1–8 to Aux 17–24', () {
    final routing = config(ntxSettings(mask: BigInt.from(0xff) << 16));
    final ports = routing.ports(profile);
    expect(ports.map((p) => p.name), [
      '17',
      '18',
      '19',
      '20',
      '21',
      '22',
      '23',
      '24',
    ]);
    expect(ports.map((port) => port.hardwareIndex), [1, 2, 3, 4, 5, 6, 7, 8]);
    const buses = [37, 38, 39, 40, 41, 42, 43, 44];
    expect(ports.map((port) => port.busValue), buses);
    expect(ports.every((port) => port.isActive), isTrue);
    expect(ports.first.description, 'NTX-8CV 17: Aux 17, enabled');
    expect(ports.last.description, 'NTX-8CV 24: Aux 24, enabled');
    expect(routing.protectedBuses(profile), buses.toSet());
  });

  test(
    'all 64 CV channels retain jack position and wrap from Aux 44 to Input 1',
    () {
      final buses = [
        ...profile.auxBuses,
        ...profile.inputBuses,
        ...profile.outputBuses,
      ];
      final named = profile.withBusNames(List.filled(64, 'Shared'));
      for (var i = 0; i < buses.length; i++) {
        final routing = Ntx8cvRouting.fromSettings(
          ntxSettings(mask: BigInt.one << i),
          named,
        )!;
        final port = routing.ports(named).where((p) => p.isActive).single;
        expect(port.busValue, buses[i], reason: 'channel ${i + 1}');
        expect(port.hardwareIndex, i % 8 + 1);
        expect(
          port.description,
          contains('Shared, ${profile.defaultLabelForBus(buses[i])}'),
        );
        expect(routing.protectedBuses(named), {buses[i]});
      }
    },
  );
  test('custom bus names keep NTX-8CV taps identifiable', () {
    final named = profile.withBusNames([
      ...profile.inputBuses.map((bus) => 'Input $bus'),
      for (var i = 1; i <= 8; i++) 'Output $i',
      'Kick',
    ]);
    final routing = Ntx8cvRouting.fromSettings(ntxSettings(), named);

    expect(routing, isNotNull, reason: 'names do not change the bus layout');
    expect(
      routing!.ports(named).first.description,
      startsWith('NTX-8CV 1: Kick, Aux 1'),
    );
    expect(routing.ports(named)[1].description, startsWith('NTX-8CV 2: Aux 2'));
    final outputs = routing.toJson(named)['outputs'] as List;
    expect((outputs.first as Map)['bus_name'], 'Kick, Aux 1');
    expect((outputs.first as Map)['bus'], 21);
  });

  test('sparse mask retains fixed holes and never packs enabled bits', () {
    final a = config(ntxSettings(mask: BigInt.from(0x85)));
    expect(
      a.ports(profile).where((p) => p.isActive).map((p) => p.hardwareIndex),
      [1, 3, 8],
    );
    expect(a.protectedBuses(profile), {21, 23, 28});
    final high = config(ntxSettings(mask: BigInt.one << 63));
    expect(high.ports(profile).single.name, '64');
    final last = high.ports(profile).where((p) => p.isActive).single;
    expect(last.hardwareIndex, 8);
    expect(last.busValue, 20);
    expect(last.description, 'NTX-8CV 64: Output 8, enabled');
    final all = config(ntxSettings(mask: (BigInt.one << 64) - BigInt.one));
    final ports = all.ports(profile);
    expect(ports, hasLength(64));
    expect(ports.map((p) => p.id).toSet(), hasLength(64));
    expect(ports.map((p) => p.busValue).toSet(), {
      for (var i = 1; i <= 64; i++) i,
    });
    expect(ports.every((p) => p.isActive), isTrue);
  });
  test(
    'each enabled CV channel protects its own bus across group boundaries',
    () {
      final routing = config(
        ntxSettings(
          mask:
              BigInt.one |
              (BigInt.from(0x85) << 16) |
              (BigInt.from(0x18) << 40) |
              (BigInt.one << 63),
        ),
      );
      expect(routing.ports(profile).map((p) => p.name), [
        '1',
        '17',
        '19',
        '24',
        '44',
        '45',
        '64',
      ]);
      expect(routing.protectedBuses(profile), {21, 37, 39, 44, 64, 1, 20});
      final empty = config(ntxSettings(mask: BigInt.zero));
      expect(empty.ports(profile), isEmpty);
      expect(empty.protectedBuses(profile), isEmpty);
    },
  );
  test('audio transmit channels do not use the CV enable mask or claim local enable', () {
    for (final mode in [1, 2]) {
      final a = config(ntxSettings(mode: mode, mask: BigInt.zero));
      final highMask = config(
        ntxSettings(mode: mode, mask: BigInt.from(0xff) << 16),
      );
      expect(highMask.ports(profile), a.ports(profile));
      final count = mode == 1 ? 8 : 16;
      expect(a.ports(profile), hasLength(count));
      expect(a.ports(profile).every((p) => p.isActive), isTrue);
      expect(
        a.ports(profile).first.description,
        contains('local audio enable unknown'),
      );
      expect(a.protectedBuses(profile), {
        for (var i = 0; i < count; i++) 21 + i,
      });
    }
  });
  test('drafts are not observed routing; uncertainty retains geometry but no active edges', () {
    final initial = config(ntxSettings());
    expect(config(ntxSettings(draftMode: 2)), initial);
    for (final state in [
      ntxSettings(busy: true),
      ntxSettings(uncertain: true),
      ntxSettings(needsRefresh: true),
    ]) {
      final a = config(state);
      expect(a.available, isFalse);
      expect(
        a.ports(profile).map((p) => p.id),
        initial.ports(profile).map((p) => p.id),
      );
      expect(a.ports(profile).any((p) => p.isActive), isFalse);
      expect(a.protectedBuses(profile), hasLength(8));
    }
  });
  test(
    'direct routing does not project channels onto incompatible bus layouts',
    () {
      final routing = Ntx8cvRouting(
        mode: Ntx8cvRoutingMode.cv,
        channelEnables: (BigInt.one << 8) | (BigInt.one << 63),
      );
      for (final profile in [
        DeviceIoProfile.distingLegacy,
        DeviceIoProfile.tryCreate(
          inputBusCount: 8,
          outputBusCount: 12,
          auxBusCount: 44,
        )!,
      ]) {
        expect(routing.ports(profile), isEmpty);
        expect(routing.protectedBuses(profile), isEmpty);
        expect(
          const Ntx8cvRouting.unresolved().protectedBuses(profile),
          isEmpty,
        );
      }
    },
  );
  test(
    'unsupported, stale, malformed and unknown schema do not fabricate outputs',
    () {
      for (final invalid in [
        ntxSettings(mode: 8),
        ntxSettings(mask: -BigInt.one),
        ntxSettings(mask: BigInt.one << 64),
      ]) {
        final unresolved = config(invalid);
        expect(unresolved.available, isFalse);
        expect(unresolved.ports(profile), isEmpty);
        expect(unresolved.protectedBuses(profile), hasLength(8));
      }
      expect(
        Ntx8cvRouting.fromSettings(ModuleSettingsState(), profile),
        isNull,
      );
      expect(
        Ntx8cvRouting.fromSettings(
          ntxSettings(unavailable: 'Disconnected'),
          profile,
        ),
        isNull,
      );
      expect(
        Ntx8cvRouting.fromSettings(
          ntxSettings(),
          DeviceIoProfile.distingLegacy,
        ),
        isNull,
      );
      expect(
        Ntx8cvRouting.fromSettings(
          ntxSettings(modes: ['CV', 'Audio', 'Other']),
          profile,
        ),
        isNull,
      );
    },
  );
  test('tap edges supplement ordinary AUX readers and retain actual slot identities', () {
    final source = AlgorithmRouting.fromSlot(
      cvSlot(3, outputs: [21, 23]),
      algorithmUuid: 'source',
      deviceIoProfile: profile,
    );
    final reader = AlgorithmRouting.fromSlot(
      cvSlot(5, inputs: [21]),
      algorithmUuid: 'reader',
      deviceIoProfile: profile,
    );
    final ordinary = ConnectionDiscoveryService.discoverConnections([
      source,
      reader,
    ], deviceIoProfile: profile);
    final edges = ntx8cvConnections(
      ports: config(ntxSettings(mask: BigInt.one)).ports(profile),
      algorithms: [(id: 'source', index: 3, outputs: source.outputPorts)],
    );
    expect(
      ordinary.any((c) => c.destinationPortId.startsWith('reader')),
      isTrue,
    );
    expect(edges, hasLength(1));
    expect(edges.single.algorithmIndex, 3);
    expect(edges.single.destinationPortId, 'ntx8cv_out_1');
    expect(edges.single.busNumber, 21);
    expect(
      ConnectionValidator.isValidConnection(
        source.outputPorts.first,
        config(ntxSettings()).ports(profile).first,
      ),
      isFalse,
    );
  });
}
