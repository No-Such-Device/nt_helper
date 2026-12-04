import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_midi_command/flutter_midi_command.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nt_helper/domain/disting_message_scheduler.dart';
import 'package:nt_helper/domain/disting_nt_sysex.dart';
import 'package:nt_helper/domain/request_key.dart';
import 'package:nt_helper/domain/sysex/sysex_parser.dart';
import 'package:nt_helper/domain/sysex/sysex_utils.dart';

import '../test_helpers/mock_midi_command.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => registerFallbackValue(Uint8List(0)));

  for (final index in [0, 1, 128, 511]) {
    test('both matchers require actual echoed 0x31 library index $index', () {
      DistingNTParsedMessage reply(List<int> payload) => DistingNTParsedMessage(
        sysExId: 0,
        messageType: DistingNTRespMessageType.respAlgorithmInfo,
        payload: Uint8List.fromList(payload),
        rawBytes: Uint8List(0),
      );
      final key = RequestKey(
        sysExId: 0,
        messageType: DistingNTRespMessageType.respAlgorithmInfo,
        libraryIndex: index,
      );
      final right = reply([
        ...encode16(index),
        ...'newx'.codeUnits,
        0,
        ...'New'.codeUnits,
        0,
      ]);
      final wrong = reply([
        ...encode16(index + 1),
        ...'oldx'.codeUnits,
        0,
        ...'Old'.codeUnits,
        0,
      ]);
      expect(RequestKey.fromDistingNTParsedMessage(right).libraryIndex, index);
      expect(key.matches(right), isTrue);
      expect(key.matchesStrict(right), isTrue);
      expect(key.matches(wrong), isFalse);
      expect(key.matchesStrict(wrong), isFalse);
      expect(key.matches(reply([0, 0])), isFalse);
      expect(key.matchesStrict(reply([0, 0])), isFalse);
    });
  }
  test(
    'scheduler ignores late wrong-index packet and returns correct wire reply',
    () async {
      final midi = MockMidiCommand();
      final input = StreamController<MidiPacket>.broadcast();
      final device = MidiDevice('fake', 'fake', MidiDeviceType.serial, true);
      when(() => midi.onMidiPacketReceived).thenAnswer((_) => input.stream);
      when(() => midi.sendData(any(), deviceId: any(named: 'deviceId')))
          .thenAnswer((_) {
            for (final index in [0, 1]) {
              input.add(
                MidiPacket(
                  Uint8List.fromList([
                    0xF0,
                    0,
                    0x21,
                    0x27,
                    0x6D,
                    0,
                    0x31,
                    ...encode16(index),
                    ...'newx'.codeUnits,
                    0,
                    ...'New'.codeUnits,
                    0,
                    0xF7,
                  ]),
                  0,
                  device,
                ),
              );
            }
          });
      final scheduler = DistingMessageScheduler(
        midiCommand: midi,
        inputDevice: device,
        outputDevice: device,
        sysExId: 0,
        messageInterval: Duration.zero,
        defaultMaxRetries: 1,
      );
      try {
        final result = await scheduler.sendRequest<AlgorithmInfo>(
          Uint8List.fromList([
            0xF0,
            0,
            0x21,
            0x27,
            0x6D,
            0,
            0x31,
            0,
            0,
            1,
            0xF7,
          ]),
          RequestKey(
            sysExId: 0,
            messageType: DistingNTRespMessageType.respAlgorithmInfo,
            libraryIndex: 1,
          ),
        );
        expect(result!.algorithmIndex, 1);
        expect(result.guid, 'newx');
      } finally {
        scheduler.dispose();
        await input.close();
      }
    },
  );
}
