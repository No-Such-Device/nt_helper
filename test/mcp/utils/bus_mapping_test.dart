import 'package:flutter_test/flutter_test.dart';
import 'package:nt_helper/models/device_io_profile.dart';
import 'package:nt_helper/domain/disting_nt_sysex.dart' show ParameterInfo;
import 'package:nt_helper/mcp/utils/bus_mapping.dart';

void main() {
  group('BusMapping', () {
    group('busToName', () {
      test('returns None for bus 0', () {
        expect(BusMapping.busToName(0, hasExtendedAuxBuses: false), 'None');
      });

      test('returns correct names for input buses 1-12', () {
        for (var i = 1; i <= 12; i++) {
          expect(
            BusMapping.busToName(i, hasExtendedAuxBuses: false),
            'Input $i',
          );
        }
      });

      test('returns correct names for output buses 13-20', () {
        for (var i = 1; i <= 8; i++) {
          expect(
            BusMapping.busToName(12 + i, hasExtendedAuxBuses: false),
            'Output $i',
          );
        }
      });

      test('returns correct names for aux buses 21-28 (pre-1.15)', () {
        for (var i = 1; i <= 8; i++) {
          expect(
            BusMapping.busToName(20 + i, hasExtendedAuxBuses: false),
            'Aux $i',
          );
        }
      });

      test('returns ES-5 L/R for buses 29-30 (pre-1.15)', () {
        expect(BusMapping.busToName(29, hasExtendedAuxBuses: false), 'ES-5 L');
        expect(BusMapping.busToName(30, hasExtendedAuxBuses: false), 'ES-5 R');
      });

      test('returns ES-5 L/R for buses 65-66 (extended firmware)', () {
        expect(BusMapping.busToName(65, hasExtendedAuxBuses: true), 'ES-5 L');
        expect(BusMapping.busToName(66, hasExtendedAuxBuses: true), 'ES-5 R');
      });

      test('treats 29-30 as Aux on extended firmware', () {
        expect(BusMapping.busToName(29, hasExtendedAuxBuses: true), 'Aux 9');
        expect(BusMapping.busToName(30, hasExtendedAuxBuses: true), 'Aux 10');
      });

      test('returns extended aux names on 1.15+', () {
        expect(BusMapping.busToName(44, hasExtendedAuxBuses: true), 'Aux 24');
        expect(BusMapping.busToName(64, hasExtendedAuxBuses: true), 'Aux 44');
      });

      test('returns Unknown for out-of-range', () {
        expect(
          BusMapping.busToName(-1, hasExtendedAuxBuses: false),
          'Unknown (-1)',
        );
        expect(
          BusMapping.busToName(100, hasExtendedAuxBuses: false),
          'Unknown (100)',
        );
      });
    });

    group('nameToBus', () {
      test('returns 0 for None', () {
        expect(BusMapping.nameToBus('None', hasExtendedAuxBuses: false), 0);
      });

      test('returns correct bus for Input names', () {
        expect(BusMapping.nameToBus('Input 1', hasExtendedAuxBuses: false), 1);
        expect(
          BusMapping.nameToBus('Input 12', hasExtendedAuxBuses: false),
          12,
        );
      });

      test('returns correct bus for Output names', () {
        expect(
          BusMapping.nameToBus('Output 1', hasExtendedAuxBuses: false),
          13,
        );
        expect(
          BusMapping.nameToBus('Output 8', hasExtendedAuxBuses: false),
          20,
        );
      });

      test('returns correct bus for Aux names', () {
        expect(BusMapping.nameToBus('Aux 1', hasExtendedAuxBuses: false), 21);
        expect(BusMapping.nameToBus('Aux 8', hasExtendedAuxBuses: false), 28);
      });

      test('returns correct bus for ES-5 names (pre-1.15)', () {
        expect(BusMapping.nameToBus('ES-5 L', hasExtendedAuxBuses: false), 29);
        expect(BusMapping.nameToBus('ES-5 R', hasExtendedAuxBuses: false), 30);
      });

      test('returns correct bus for ES-5 names (extended)', () {
        expect(BusMapping.nameToBus('ES-5 L', hasExtendedAuxBuses: true), 65);
        expect(BusMapping.nameToBus('ES-5 R', hasExtendedAuxBuses: true), 66);
      });

      test('is case-insensitive', () {
        expect(BusMapping.nameToBus('input 1', hasExtendedAuxBuses: false), 1);
        expect(BusMapping.nameToBus('INPUT 1', hasExtendedAuxBuses: false), 1);
        expect(BusMapping.nameToBus('none', hasExtendedAuxBuses: false), 0);
        expect(BusMapping.nameToBus('NONE', hasExtendedAuxBuses: false), 0);
        expect(BusMapping.nameToBus('es-5 l', hasExtendedAuxBuses: false), 29);
        expect(BusMapping.nameToBus('ES-5 R', hasExtendedAuxBuses: false), 30);
      });

      test('trims whitespace', () {
        expect(
          BusMapping.nameToBus('  Input 1  ', hasExtendedAuxBuses: false),
          1,
        );
        expect(BusMapping.nameToBus('  None  ', hasExtendedAuxBuses: false), 0);
      });

      test('returns null for unknown names', () {
        expect(
          BusMapping.nameToBus('Unknown', hasExtendedAuxBuses: false),
          isNull,
        );
        expect(BusMapping.nameToBus('', hasExtendedAuxBuses: false), isNull);
        expect(
          BusMapping.nameToBus('Input', hasExtendedAuxBuses: false),
          isNull,
        );
        expect(
          BusMapping.nameToBus('Bus 1', hasExtendedAuxBuses: false),
          isNull,
        );
      });

      test('returns null for out-of-range numbers', () {
        expect(
          BusMapping.nameToBus('Input 13', hasExtendedAuxBuses: false),
          isNull,
        );
        expect(
          BusMapping.nameToBus('Output 9', hasExtendedAuxBuses: false),
          isNull,
        );
        expect(
          BusMapping.nameToBus('Input 0', hasExtendedAuxBuses: false),
          isNull,
        );
      });

      test('rejects aux in ES-5 range on old firmware', () {
        // On pre-1.15, buses 29-30 are ES-5, not aux
        // Aux 9 would be bus 29 which is ES-5
        expect(
          BusMapping.nameToBus('Aux 9', hasExtendedAuxBuses: false),
          isNull,
        );
      }, tags: ['regression']);

      test('accepts extended aux on 1.15+', () {
        expect(BusMapping.nameToBus('Aux 9', hasExtendedAuxBuses: true), 29);
        expect(BusMapping.nameToBus('Aux 44', hasExtendedAuxBuses: true), 64);
      });
    });

    group('parseBus', () {
      test('parses valid int bus numbers', () {
        expect(BusMapping.parseBus(0, hasExtendedAuxBuses: false), 0);
        expect(BusMapping.parseBus(1, hasExtendedAuxBuses: false), 1);
        expect(BusMapping.parseBus(28, hasExtendedAuxBuses: false), 28);
      });

      test('returns null for invalid int bus numbers', () {
        expect(BusMapping.parseBus(-1, hasExtendedAuxBuses: false), isNull);
        expect(BusMapping.parseBus(100, hasExtendedAuxBuses: false), isNull);
      });

      test('parses numeric strings', () {
        expect(BusMapping.parseBus('0', hasExtendedAuxBuses: false), 0);
        expect(BusMapping.parseBus('1', hasExtendedAuxBuses: false), 1);
        expect(BusMapping.parseBus('28', hasExtendedAuxBuses: false), 28);
      });

      test('parses name strings', () {
        expect(BusMapping.parseBus('None', hasExtendedAuxBuses: false), 0);
        expect(BusMapping.parseBus('Input 1', hasExtendedAuxBuses: false), 1);
        expect(BusMapping.parseBus('Output 1', hasExtendedAuxBuses: false), 13);
        expect(BusMapping.parseBus('Aux 1', hasExtendedAuxBuses: false), 21);
        expect(BusMapping.parseBus('ES-5 L', hasExtendedAuxBuses: false), 29);
      });

      test('parses case-insensitively', () {
        expect(BusMapping.parseBus('none', hasExtendedAuxBuses: false), 0);
        expect(BusMapping.parseBus('input 1', hasExtendedAuxBuses: false), 1);
      });

      test('returns null for non-int non-string types', () {
        expect(BusMapping.parseBus(1.5, hasExtendedAuxBuses: false), isNull);
        expect(BusMapping.parseBus(true, hasExtendedAuxBuses: false), isNull);
        expect(BusMapping.parseBus(null, hasExtendedAuxBuses: false), isNull);
      });
    });

    group('isBusParameter', () {
      ParameterInfo makeParam({
        required int unit,
        required int min,
        required int max,
        int ioFlags = 0,
      }) {
        return ParameterInfo(
          algorithmIndex: 0,
          parameterNumber: 0,
          min: min,
          max: max,
          defaultValue: 0,
          unit: unit,
          name: 'test',
          powerOfTen: 0,
          ioFlags: ioFlags,
        );
      }

      test('returns true for bus parameters', () {
        // unit=1, min=0, max=28 (pre-1.15 aux max)
        expect(
          BusMapping.isBusParameter(
            makeParam(unit: 1, min: 0, max: 28, ioFlags: 1),
          ),
          isTrue,
        );
        // unit=1, min=0, max=30 (pre-1.15 with ES-5)
        expect(
          BusMapping.isBusParameter(
            makeParam(unit: 1, min: 0, max: 30, ioFlags: 2),
          ),
          isTrue,
        );
        // unit=1, min=1, max=66 (extended)
        expect(
          BusMapping.isBusParameter(
            makeParam(unit: 1, min: 1, max: 66, ioFlags: 2),
          ),
          isTrue,
        );
        // unit=1, min=0, max=64 (extended aux only)
        expect(
          BusMapping.isBusParameter(
            makeParam(unit: 1, min: 0, max: 64, ioFlags: 1),
          ),
          isTrue,
        );
      });

      test('uses unit, I/O flags, and a valid advertised range', () {
        // I/O flags do not make a parameter with the wrong unit a bus field.
        expect(
          BusMapping.isBusParameter(
            makeParam(unit: 0, min: 0, max: 28, ioFlags: 1),
          ),
          isFalse,
        );
        // A unit-1 parameter without I/O flags is an ordinary enum.
        expect(
          BusMapping.isBusParameter(makeParam(unit: 1, min: 0, max: 5)),
          isFalse,
        );
        // I/O flags classify even a small advertised range as a bus field.
        expect(
          BusMapping.isBusParameter(
            makeParam(unit: 1, min: 0, max: 5, ioFlags: 2),
          ),
          isTrue,
        );
        // Invalid or entirely negative advertised ranges are not bus fields.
        expect(
          BusMapping.isBusParameter(
            makeParam(unit: 1, min: 5, max: 4, ioFlags: 1),
          ),
          isFalse,
        );
        expect(
          BusMapping.isBusParameter(
            makeParam(unit: 1, min: -5, max: -1, ioFlags: 1),
          ),
          isFalse,
        );
        // A broader advertised range is still a bus parameter when I/O flags
        // identify its direction; the selectable values are intersected later.
        expect(
          BusMapping.isBusParameter(
            makeParam(unit: 1, min: 0, max: 100, ioFlags: 1),
          ),
          isTrue,
        );
      });
    });

    group('round-trip consistency', () {
      test('busToName → nameToBus round-trips for all pre-1.15 buses', () {
        // 0 (None), 1-12 (Input), 13-20 (Output), 21-28 (Aux), 29-30 (ES-5)
        for (var i = 0; i <= 30; i++) {
          final name = BusMapping.busToName(i, hasExtendedAuxBuses: false);
          if (name.startsWith('Unknown')) continue;
          final back = BusMapping.nameToBus(name, hasExtendedAuxBuses: false);
          expect(back, i, reason: 'Round-trip failed for bus $i ($name)');
        }
      });

      test('busToName → nameToBus round-trips for extended firmware', () {
        for (var i = 0; i <= 66; i++) {
          final name = BusMapping.busToName(i, hasExtendedAuxBuses: true);
          if (name.startsWith('Unknown')) continue;
          final back = BusMapping.nameToBus(name, hasExtendedAuxBuses: true);
          expect(back, i, reason: 'Round-trip failed for bus $i ($name)');
        }
      });
    });

    group('custom bus names', () {
      final profile = DeviceIoProfile.distingExtended.withBusNames([
        for (var i = 1; i <= 12; i++) 'Input $i',
        for (var i = 1; i <= 8; i++) 'Output $i',
        'Input 2',
        'Kick',
        'Snare',
        'Snare',
        'None',
      ]);

      test('busToName keeps a named bus identifiable', () {
        expect(
          BusMapping.busToName(22, deviceIoProfile: profile),
          'Kick, Aux 2',
        );
        expect(BusMapping.busToName(30, deviceIoProfile: profile), 'Aux 10');
      });

      test('nameToBus accepts the custom and the default name', () {
        expect(BusMapping.nameToBus('Kick', deviceIoProfile: profile), 22);
        expect(BusMapping.nameToBus('kick', deviceIoProfile: profile), 22);
        expect(BusMapping.nameToBus('Aux 2', deviceIoProfile: profile), 22);
        expect(
          BusMapping.nameToBus('Kick, Aux 2', deviceIoProfile: profile),
          22,
        );
      });

      test('a default name wins over another bus custom-named the same', () {
        expect(BusMapping.nameToBus('Input 2', deviceIoProfile: profile), 2);
        expect(BusMapping.parseBus('Input 2', deviceIoProfile: profile), 2);
        expect(BusMapping.nameToBus('None', deviceIoProfile: profile), 0);
        expect(
          BusMapping.nameToBus('Input 2, Aux 1', deviceIoProfile: profile),
          21,
        );
        expect(
          BusMapping.nameToBus('None, Aux 5', deviceIoProfile: profile),
          25,
        );
      });

      test('a shared custom name selects no bus', () {
        expect(BusMapping.nameToBus('Snare', deviceIoProfile: profile), isNull);
        expect(BusMapping.parseBus('Snare', deviceIoProfile: profile), isNull);
        expect(
          BusMapping.nameToBus('Snare, Aux 4', deviceIoProfile: profile),
          24,
        );
      });

      test('None, ES-5 and group words with no default meaning fall '
          'back to custom names', () {
        final named = DeviceIoProfile.distingExtended.withBusNames([
          for (var i = 1; i <= 12; i++) 'Input $i',
          for (var i = 1; i <= 8; i++) 'Output $i',
          'None 1',
          'None L',
          'ES-5',
          'ES-5 3',
          'ES-5 L',
          'Aux',
          'Input L',
        ]);
        int? bus(String name, {bool includeEs5 = true}) => BusMapping.nameToBus(
          name,
          deviceIoProfile: named,
          includeEs5: includeEs5,
        );

        expect(bus('None 1'), 21);
        expect(bus('none l'), 22);
        expect(bus('None'), 0);
        expect(bus('ES-5'), 23);
        expect(bus('ES-5 3'), 24);
        expect(bus('ES-5 L'), 65);
        expect(bus('ES-5 L', includeEs5: false), 25);
        expect(bus('Aux'), 26);
        expect(bus('Input L'), 27);
        expect(bus('Aux 99'), isNull);
      });

      test('nameToBus keeps leading and inner spaces of custom names', () {
        final named = DeviceIoProfile.distingExtended.withBusNames([
          for (var i = 1; i <= 12; i++) 'Input $i',
          for (var i = 1; i <= 8; i++) 'Output $i',
          ' Kick',
          'Kick',
          'Hi  Hat',
        ]);
        int? bus(String name) =>
            BusMapping.nameToBus(name, deviceIoProfile: named);

        expect(bus(' Kick'), 21);
        expect(bus('Kick'), 22);
        expect(bus('kick'), isNull);
        expect(bus(' Kick, Aux 1'), 21);
        expect(bus('Hi  Hat'), 23);
        expect(bus('hi  hat'), 23);
        for (var b = 0; b <= 66; b++) {
          final name = BusMapping.busToName(b, deviceIoProfile: named);
          if (name.startsWith('Unknown')) continue;
          expect(bus(name), b, reason: 'Round-trip failed for "$name"');
        }
      });

      test('busToName → nameToBus round-trips with custom names', () {
        for (var bus = 0; bus <= 66; bus++) {
          final name = BusMapping.busToName(bus, deviceIoProfile: profile);
          if (name.startsWith('Unknown')) continue;
          expect(
            BusMapping.nameToBus(name, deviceIoProfile: profile),
            bus,
            reason: 'Round-trip failed for bus $bus ($name)',
          );
        }
      });
    });
  });
}
