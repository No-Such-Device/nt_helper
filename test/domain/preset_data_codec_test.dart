import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nt_helper/domain/disting_nt_sysex.dart';
import 'package:nt_helper/domain/request_key.dart';
import 'package:nt_helper/domain/sysex/preset_data_codec.dart';
import 'package:nt_helper/domain/sysex/requests/request_preset_data.dart';
import 'package:nt_helper/domain/sysex/response_factory.dart';
import 'package:nt_helper/domain/sysex/sysex_parser.dart';

PresetDataReply _decode(List<int> payload) =>
    PresetDataCodec.decode(Uint8List.fromList(payload));

List<int> _names(List<String> names) => [
  for (final name in names) ...[...ascii.encode(name), 0],
];

List<String> _defaultNames() => [
  for (var i = 1; i <= 12; i++) 'Input $i',
  for (var i = 1; i <= 8; i++) 'Output $i',
  for (var i = 1; i <= 44; i++) 'Aux $i',
];

DistingNTParsedMessage _reply(int sysExId, List<int> payload) =>
    decodeDistingNTSysEx(
      Uint8List.fromList([
        0xF0,
        0x00,
        0x21,
        0x27,
        0x6D,
        sysExId,
        0x59,
        ...payload,
        0xF7,
      ]),
    )!;

void main() {
  group('preset data requests', () {
    test('encode the directory and bus names requests exactly', () {
      expect(RequestPresetDataMessage.directory(sysExId: 7).encode(), [
        0xF0,
        0x00,
        0x21,
        0x27,
        0x6D,
        7,
        0x59,
        0x00,
        0xF7,
      ]);
      expect(RequestPresetDataMessage.busNames(sysExId: 7).encode(), [
        0xF0,
        0x00,
        0x21,
        0x27,
        0x6D,
        7,
        0x59,
        0x01,
        0xF7,
      ]);
    });

    test('reject a kind that is not 7-bit', () {
      expect(
        () => RequestPresetDataMessage(sysExId: 7, kind: 0x80),
        throwsRangeError,
      );
    });
  });

  group('directory replies', () {
    test('parse the reply observed on 1.21.0beta', () {
      final reply = _decode([0, 1, 1, 1, 1]);

      expect(reply, isA<PresetDataDirectory>());
      final directory = reply as PresetDataDirectory;
      expect(directory.entries, [
        const PresetDataDirectoryEntry(kind: 1, version: 1),
      ]);
      expect(directory.hasBusNames, isTrue);
    });

    test('an empty directory or another bus names version lists none', () {
      expect((_decode([0, 1, 0]) as PresetDataDirectory).hasBusNames, isFalse);
      expect(
        (_decode([0, 1, 2, 2, 1, 1, 2]) as PresetDataDirectory).hasBusNames,
        isFalse,
      );
    });

    for (final (description, payload) in [
      ('is empty', <int>[]),
      ('has no version', [0]),
      ('has an unknown version', [0, 2, 1, 1, 1]),
      ('has no count', [0, 1]),
      ('is shorter than its count', [0, 1, 2, 1, 1]),
      ('has trailing data', [0, 1, 1, 1, 1, 9]),
      ('holds a byte above 7 bits', [0, 1, 1, 1, 0x81]),
    ]) {
      test('a directory that $description is invalid', () {
        expect(_decode(payload), isA<InvalidPresetDataReply>());
      });
    }
  });

  group('bus names replies', () {
    test('parse 64 names in bus order', () {
      final names = _defaultNames()..[20] = 'PROBE';

      final reply = _decode([1, 1, 64, ..._names(names)]);

      expect(reply, isA<BusNamesReply>());
      expect((reply as BusNamesReply).names, names);
      expect(reply.names[20], 'PROBE');
    });

    test('keep leading and inner spaces and allow duplicates', () {
      final reply = _decode([
        1,
        1,
        3,
        ..._names([' Kick', 'Input 2', 'Input 2']),
      ]) as BusNamesReply;

      expect(reply.names, [' Kick', 'Input 2', 'Input 2']);
    });

    test('an empty name list is valid', () {
      expect((_decode([1, 1, 0]) as BusNamesReply).names, isEmpty);
    });

    for (final (description, payload) in [
      (
        'has an unknown version',
        [
          1,
          2,
          1,
          ..._names(['Kick']),
        ],
      ),
      ('has no count', [1, 1]),
      (
        'claims more names than it holds',
        [
          1,
          1,
          3,
          ..._names(['A', 'B']),
        ],
      ),
      ('ends inside a name', [1, 1, 1, ...ascii.encode('Kick')]),
      (
        'has data after the last name',
        [
          1,
          1,
          1,
          ..._names(['A']),
          66,
        ],
      ),
      ('holds a control character', [1, 1, 1, 0x4B, 0x09, 0]),
      ('holds a byte above 7 bits', [1, 1, 1, 0x4B, 0xE9, 0]),
    ]) {
      test('a bus names reply that $description is invalid', () {
        final reply = _decode(payload);

        expect(reply, isA<InvalidPresetDataReply>());
        expect((reply as InvalidPresetDataReply).reason, isNotEmpty);
      });
    }

    test('an unknown kind is invalid, not a crash', () {
      final reply = _decode([5, 1, 0]);

      expect(reply, isA<InvalidPresetDataReply>());
      expect((reply as InvalidPresetDataReply).kind, 5);
    });
  });

  group('correlation', () {
    test('the response factory decodes command 0x59', () {
      final response = ResponseFactory.fromMessageType(
        DistingNTRespMessageType.respPresetData,
        Uint8List.fromList([0, 1, 1, 1, 1]),
      );

      expect(response!.parse(), isA<PresetDataDirectory>());
    });

    test('a directory reply cannot satisfy a bus names request', () {
      final busNamesKey = RequestKey(
        sysExId: 7,
        messageType: DistingNTRespMessageType.respPresetData,
        presetDataKind: PresetDataKind.busNames,
      );
      final directoryKey = RequestKey(
        sysExId: 7,
        messageType: DistingNTRespMessageType.respPresetData,
        presetDataKind: PresetDataKind.directory,
      );
      final directoryReply = _reply(7, [0, 1, 1, 1, 1]);
      final busNamesReply = _reply(7, [
        1,
        1,
        1,
        ..._names(['Kick']),
      ]);

      expect(busNamesKey.matches(directoryReply), isFalse);
      expect(busNamesKey.matchesStrict(directoryReply), isFalse);
      expect(directoryKey.matches(busNamesReply), isFalse);
      expect(busNamesKey.matches(busNamesReply), isTrue);
      expect(directoryKey.matchesStrict(directoryReply), isTrue);
      expect(busNamesKey, isNot(directoryKey));
    });
  });
}
