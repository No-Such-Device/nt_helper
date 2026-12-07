import 'dart:async';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_midi_command/flutter_midi_command.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nt_helper/domain/disting_message_scheduler.dart';
import 'package:nt_helper/models/sd_card_file_system.dart' show FileChunk;
import 'package:nt_helper/domain/request_key.dart';
import 'package:nt_helper/domain/sd_card_operation.dart';

class _Midi extends Mock implements MidiCommand {}

void main() {
  setUpAll(() => registerFallbackValue(Uint8List(0)));

  test('a silent download stays guarded across manager and software port recreation', () {
    fakeAsync((time) {
      final midi = _Midi();
      final device = MidiDevice('test', 'test', MidiDeviceType.serial, true);
      final incoming = StreamController<MidiPacket>.broadcast();
      final sent = <Uint8List>[];
      when(() => midi.onMidiPacketReceived).thenAnswer((_) => incoming.stream);
      when(() => midi.sendData(any(), deviceId: device.id)).thenAnswer((call) {
        sent.add(call.positionalArguments.single as Uint8List);
      });
      void receive(List<int> data) {
        incoming.add(MidiPacket(Uint8List.fromList(data), 0, device));
        time.flushMicrotasks();
      }

      final reconnect = Completer<void>();
      when(() => midi.connectToDevice(device))
          .thenAnswer((_) => reconnect.future);
      when(() => midi.disconnectDevice(device)).thenReturn(null);
      DistingMessageScheduler open() => DistingMessageScheduler(
        midiCommand: midi,
        inputDevice: device,
        outputDevice: device,
        sysExId: 0,
        messageInterval: Duration.zero,
      );
      var scheduler = open();
      Object? failure;
      FileChunk? chunk;
      void request() {
        failure = null;
        unawaited(
          scheduler
              .sendRequest<FileChunk>(
                Uint8List.fromList([
                  0xf0,
                  0,
                  0x21,
                  0x27,
                  0x6d,
                  0,
                  0x7a,
                  2,
                  0xf7,
                ]),
                RequestKey(
                  sysExId: 0,
                  sdCardOperation: SdCardOperation.fileDownload,
                ),
                timeout: const Duration(milliseconds: 100),
                downloadBytes: 2,
                replayPolicy: RequestReplayPolicy.never,
                attributionPolicy: ResponseAttributionPolicy.failWhenAmbiguous,
              )
              .then<void>(
                (value) => chunk = value,
                onError: (Object error) => failure = error,
              ),
        );
        time.flushMicrotasks();
      }

      request();
      time.elapse(const Duration(milliseconds: 100));
      expect(failure, isA<SdCardDownloadException>());
      time.elapse(const Duration(minutes: 6));
      scheduler.dispose();
      scheduler = open();
      request();
      expect(failure, isA<AmbiguousResponseAttributionException>());

      var reopened = false;
      unawaited(scheduler.forceDeviceReconnect().then((_) => reopened = true));
      time.elapse(const Duration(seconds: 1));
      expect(reopened, isFalse);
      reconnect.complete();
      time.elapse(const Duration(milliseconds: 200));
      expect(reopened, isTrue);
      verify(() => midi.disconnectDevice(device)).called(1);
      verify(() => midi.connectToDevice(device)).called(1);
      request();
      expect(failure, isA<AmbiguousResponseAttributionException>());
      expect(sent, hasLength(1));

      receive([0xf0, 0, 0x21, 0x27, 0x6d, 0, 0x7a, 0, 2, 0, 1, 0, 2]);
      time.flushMicrotasks();
      request();
      expect(failure, isA<AmbiguousResponseAttributionException>());
      expect(chunk, isNull);
      receive([0xf7]);
      time.flushMicrotasks();

      request();
      receive([0xf0, 0, 0x21, 0x27, 0x6d, 0, 0x7a, 0, 2, 0, 3, 0, 4, 0xf7]);
      time.flushMicrotasks();
      expect(chunk?.data, orderedEquals([3, 4]));
      expect(sent, hasLength(2));
      scheduler.dispose();
      unawaited(incoming.close());
      time.flushMicrotasks();
    });
  });
}
