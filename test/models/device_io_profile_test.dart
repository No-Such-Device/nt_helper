import 'package:flutter_test/flutter_test.dart';
import 'package:nt_helper/models/device_io_profile.dart';
import 'package:nt_helper/models/firmware_version.dart';
import 'package:nt_helper/models/slot_count_info.dart';

void main() {
  group('DeviceIoProfile', () {
    test('builds contiguous ranges for a reported topology', () {
      final profile = DeviceIoProfile.tryCreate(
        inputBusCount: 4,
        outputBusCount: 3,
        auxBusCount: 5,
      )!;

      expect(profile.inputBuses, [1, 2, 3, 4]);
      expect(profile.outputBuses, [5, 6, 7]);
      expect(profile.auxBuses, [8, 9, 10, 11, 12]);
      expect(profile.contextualEs5Buses, [13, 14]);
      expect(profile.labelForBus(6), 'Output 2');
      expect(profile.busForLocalNumber(DeviceBusGroup.aux, 3), 10);
    });

    test('accepts zero-count groups', () {
      final profile = DeviceIoProfile.tryCreate(
        inputBusCount: 0,
        outputBusCount: 2,
        auxBusCount: 0,
      )!;

      expect(profile.inputBuses, isEmpty);
      expect(profile.outputBuses, [1, 2]);
      expect(profile.auxBuses, isEmpty);
    });

    test('caps general buses at 64 and keeps ES-5 contextual', () {
      final profile = DeviceIoProfile.tryCreate(
        inputBusCount: 12,
        outputBusCount: 8,
        auxBusCount: 44,
      )!;

      expect(DeviceIoProfile.maximumBusNumber, 64);
      expect(profile.maxBus, 64);
      expect(profile.contextualEs5Buses, [65, 66]);
      expect(
        DeviceIoProfile.tryCreate(
          inputBusCount: 12,
          outputBusCount: 8,
          auxBusCount: 45,
        ),
        isNull,
      );
    });

    test('rejects negative, oversized, and overflowing counts', () {
      expect(
        DeviceIoProfile.tryCreate(
          inputBusCount: -1,
          outputBusCount: 2,
          auxBusCount: 3,
        ),
        isNull,
      );
      expect(
        DeviceIoProfile.tryCreate(
          inputBusCount: 128,
          outputBusCount: 0,
          auxBusCount: 0,
        ),
        isNull,
      );
      expect(
        DeviceIoProfile.tryCreate(
          inputBusCount: 64,
          outputBusCount: 64,
          auxBusCount: 0,
        ),
        isNull,
      );
    });

    test('uses complete reported topology', () {
      final profile = DeviceIoProfile.resolve(
        slotCountInfo: const SlotCountInfo(
          slotCount: 8,
          inputBusCount: 4,
          outputBusCount: 3,
          auxBusCount: 5,
        ),
        firmwareVersion: FirmwareVersion('1.15'),
      );

      expect(
        profile,
        DeviceIoProfile.tryCreate(
          inputBusCount: 4,
          outputBusCount: 3,
          auxBusCount: 5,
        ),
      );
    });

    test('falls back completely for missing, partial, or invalid topology', () {
      expect(
        DeviceIoProfile.resolve(
          slotCountInfo: const SlotCountInfo(slotCount: 8),
          firmwareVersion: FirmwareVersion('1.14'),
        ),
        DeviceIoProfile.distingLegacy,
      );
      expect(
        DeviceIoProfile.resolve(
          slotCountInfo: const SlotCountInfo(
            slotCount: 8,
            inputBusCount: 4,
            outputBusCount: 3,
          ),
          firmwareVersion: FirmwareVersion('1.15'),
        ),
        DeviceIoProfile.distingExtended,
      );
      expect(
        DeviceIoProfile.resolve(
          slotCountInfo: const SlotCountInfo(
            slotCount: 8,
            inputBusCount: 127,
            outputBusCount: 1,
            auxBusCount: 0,
          ),
          firmwareVersion: FirmwareVersion('1.14'),
        ),
        DeviceIoProfile.distingLegacy,
      );
      expect(
        DeviceIoProfile.resolve(
          slotCountInfo: const SlotCountInfo(
            slotCount: 8,
            inputBusCount: -1,
            outputBusCount: 3,
            auxBusCount: 5,
          ),
          firmwareVersion: FirmwareVersion('1.15'),
        ),
        DeviceIoProfile.distingExtended,
      );
    });
  });

  group('DeviceIoProfile bus names', () {
    final defaults = [
      for (var i = 1; i <= 12; i++) 'Input $i',
      for (var i = 1; i <= 8; i++) 'Output $i',
      for (var i = 1; i <= 44; i++) 'Aux $i',
    ];

    test('shows a custom name and keeps the default label', () {
      final profile = DeviceIoProfile.distingExtended.withBusNames(
        List.of(defaults)..[20] = 'Kick',
      );

      expect(profile.labelForBus(21), 'Kick');
      expect(profile.defaultLabelForBus(21), 'Aux 1');
      expect(profile.customBusName(21), 'Kick');
      expect(profile.qualifiedLabelForBus(21), 'Kick, Aux 1');
      expect(profile.customBusNames, {21: 'Kick'});
      expect(profile.hasCustomBusNames, isTrue);
    });

    test('a bus without a custom name shows its default label', () {
      final profile = DeviceIoProfile.distingExtended.withBusNames(
        List.of(defaults)..[20] = 'Kick',
      );

      expect(profile.labelForBus(3), 'Input 3');
      expect(profile.customBusName(3), isNull);
      expect(profile.qualifiedLabelForBus(3), 'Input 3');
      expect(profile.labelForBus(13), 'Output 1');
    });

    test('blank names, default names and missing names are not custom', () {
      final profile = DeviceIoProfile.distingExtended.withBusNames([
        'Input 1',
        '   ',
        '',
        ' Kick',
      ]);

      expect(profile.customBusNames, {4: ' Kick'});
      expect(profile.labelForBus(2), 'Input 2');
      expect(profile.labelForBus(64), 'Aux 44');
      expect(
        DeviceIoProfile.distingExtended
            .withBusNames(defaults)
            .hasCustomBusNames,
        isFalse,
      );
    });

    test('out-of-range buses have no label of either kind', () {
      final profile = DeviceIoProfile.distingLegacy.withBusNames([
        ...List.filled(28, 'X'),
        'Beyond',
      ]);

      for (final bus in [0, -1, 29, 65]) {
        expect(profile.labelForBus(bus), isNull, reason: '$bus');
        expect(profile.defaultLabelForBus(bus), isNull, reason: '$bus');
        expect(profile.qualifiedLabelForBus(bus), isNull, reason: '$bus');
        expect(profile.customBusName(bus), isNull, reason: '$bus');
      }
      expect(profile.customBusNames.keys, everyElement(lessThanOrEqualTo(28)));
    });

    test('a non-standard topology names buses by its own groups', () {
      final profile = DeviceIoProfile.tryCreate(
        inputBusCount: 2,
        outputBusCount: 1,
        auxBusCount: 3,
      )!.withBusNames(['Input 1', 'Mic', 'Output 1', 'Aux 1', 'Aux 2', 'Bass']);

      expect(profile.labelForBus(2), 'Mic');
      expect(profile.qualifiedLabelForBus(2), 'Mic, Input 2');
      expect(profile.labelForBus(3), 'Output 1');
      expect(profile.qualifiedLabelForBus(6), 'Bass, Aux 3');
      expect(profile.labelForBus(7), isNull);
    });

    test('names take part in equality but not in the bus layout', () {
      final named = DeviceIoProfile.distingExtended.withBusNames(['Kick']);

      expect(named, isNot(DeviceIoProfile.distingExtended));
      expect(named.hasSameBusLayout(DeviceIoProfile.distingExtended), isTrue);
      expect(named, DeviceIoProfile.distingExtended.withBusNames(['Kick']));
      expect(
        named.hashCode,
        DeviceIoProfile.distingExtended.withBusNames(['Kick']).hashCode,
      );
      expect(named.withBusNames(null), DeviceIoProfile.distingExtended);
      expect(named.hasSameBusLayout(DeviceIoProfile.distingLegacy), isFalse);
    });

    test('a label finds its bus; a default label always means its own', () {
      final names = List.of(defaults)
        ..[20] = 'Input 2'
        ..[21] = 'Kick'
        ..[22] = 'Snare'
        ..[23] = 'Snare';
      final profile = DeviceIoProfile.distingExtended.withBusNames(names);

      expect(profile.busForLabel('Input 2'), 2);
      expect(profile.busForLabel('aux 1'), 21);
      expect(profile.busForLabel('Input 2, Aux 1'), 21);
      expect(profile.busForLabel('kick'), 22);
      expect(profile.busForLabel(' Kick, Aux 2 '), 22);
      expect(profile.busForLabel('Snare'), isNull);
      expect(profile.busForLabel('Snare, Aux 4'), 24);
      expect(profile.busForLabel('Hat'), isNull);
      expect(profile.busForLabel(''), isNull);
    });

    test('exact text wins before trimmed, case-insensitive text', () {
      final names = List.of(defaults)
        ..[20] = ' Kick'
        ..[21] = 'Kick'
        ..[22] = 'Hat';
      final profile = DeviceIoProfile.distingExtended.withBusNames(names);

      expect(profile.busForLabel(' Kick'), 21);
      expect(profile.busForLabel('Kick'), 22);
      expect(profile.busForLabel(' Kick, Aux 1'), 21);
      expect(profile.busForLabel('Kick, Aux 2'), 22);
      expect(profile.busForLabel('kick'), isNull);
      expect(profile.busForLabel(' hat '), 23);
      expect(profile.busForLabel(' hat, aux 3 '), 23);
    });

    test('every qualified label finds its own bus', () {
      final names = List.of(defaults)
        ..[0] = '  Lead'
        ..[12] = 'Mains  L'
        ..[13] = 'mains  l'
        ..[20] = ' Kick'
        ..[21] = 'Kick'
        ..[22] = 'Kick, Aux 2'
        ..[23] = 'Aux 1, Aux 3'
        ..[24] = 'Snare'
        ..[25] = 'Snare'
        ..[26] = 'Input 1'
        ..[27] = 'None 1'
        ..[28] = 'ES-5';
      final profile = DeviceIoProfile.distingExtended.withBusNames(names);

      for (final bus in profile.buses) {
        final label = profile.qualifiedLabelForBus(bus)!;
        expect(profile.busForLabel(label), bus, reason: '"$label"');
      }
    });
  });
}
