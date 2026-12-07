import 'package:flutter_test/flutter_test.dart';
import 'package:nt_helper/domain/sysex/preset_data_codec.dart';
import 'package:nt_helper/domain/sysex/requests/set_bus_name.dart';

const _header = [0xF0, 0x00, 0x21, 0x27, 0x6D, 7];

void main() {
  test('encodes a name for one bus', () {
    expect(SetBusNameMessage(sysExId: 7, bus: 21, name: 'Kick').encode(), [
      ..._header,
      0x5A,
      0x01,
      0x01,
      21,
      0x4B,
      0x69,
      0x63,
      0x6B,
      0x00,
      0xF7,
    ]);
  });

  test('a blank name is sent empty, which restores the default', () {
    expect(SetBusNameMessage(sysExId: 7, bus: 1, name: '').encode(), [
      ..._header,
      0x5A,
      0x01,
      0x01,
      1,
      0x00,
      0xF7,
    ]);
  });

  test('an 11-character name is sent whole, spaces included', () {
    final bytes = SetBusNameMessage(
      sysExId: 7,
      bus: 64,
      name: ' Kick  Drum',
    ).encode();

    expect(bytes, [
      ..._header,
      0x5A,
      0x01,
      0x01,
      64,
      ...' Kick  Drum'.codeUnits,
      0x00,
      0xF7,
    ]);
    expect(bytes, hasLength(_header.length + 4 + 11 + 2));
  });

  group('refuses', () {
    test('a name longer than 11 characters instead of cutting it', () {
      expect(
        () => SetBusNameMessage(sysExId: 7, bus: 1, name: 'Kick Drum 12'),
        throwsArgumentError,
      );
      expect(
        PresetDataCodec.busNameProblem('Kick Drum 12'),
        contains('at most 11'),
      );
    });

    test('characters outside printable ASCII', () {
      for (final name in ['Kick\n', 'Kick\x7F', 'Café', 'Tab\there']) {
        expect(
          () => SetBusNameMessage(sysExId: 7, bus: 1, name: name),
          throwsArgumentError,
          reason: name,
        );
        expect(
          PresetDataCodec.busNameProblem(name),
          contains('printable ASCII'),
          reason: name,
        );
      }
    });

    test('bus numbers that do not fit the message', () {
      for (final bus in [0, -1, 128]) {
        expect(
          () => SetBusNameMessage(sysExId: 7, bus: bus, name: 'Kick'),
          throwsRangeError,
          reason: '$bus',
        );
      }
    });
  });

  test('accepts the whole printable range and the blank name', () {
    expect(PresetDataCodec.busNameProblem(''), isNull);
    expect(PresetDataCodec.busNameProblem(' ~!'), isNull);
    expect(PresetDataCodec.busNameProblem('12345678901'), isNull);
  });
}
