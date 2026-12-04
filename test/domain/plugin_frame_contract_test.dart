import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_midi_command/flutter_midi_command.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nt_helper/domain/disting_message_scheduler.dart';

class _Midi extends Mock implements MidiCommand {}

void main() {
  late DistingMessageScheduler scheduler;
  late StreamController<MidiPacket> incoming;
  late MidiDevice device;
  late _Midi midi;

  setUpAll(() => registerFallbackValue(Uint8List(0)));
  setUp(() {
    midi = _Midi();
    incoming = StreamController<MidiPacket>.broadcast();
    device = MidiDevice('test-device', 'Test', MidiDeviceType.serial, true);
    when(() => midi.onMidiPacketReceived).thenAnswer((_) => incoming.stream);
    when(() => midi.sendData(any(), deviceId: any(named: 'deviceId')))
        .thenAnswer((_) {});
    scheduler = DistingMessageScheduler(
      midiCommand: midi,
      inputDevice: device,
      outputDevice: device,
      sysExId: 0,
      messageInterval: Duration.zero,
    );
  });
  tearDown(() async {
    scheduler.dispose();
    await incoming.close();
  });

  for (final (label, packet) in [
    ('empty', <int>[]),
    ('short', [0xf0]),
    ('bad start', [0, 0xf7]),
    ('bad end', [0xf0, 0]),
    ('1025 bytes', [0xf0, ...List.filled(1023, 0), 0xf7]),
  ]) {
    test('rejects $label plug-in frame before send', () async {
      await expectLater(
        scheduler.sendPluginRequest(Uint8List.fromList(packet), (_) => true),
        throwsArgumentError,
      );
      verifyNever(() => midi.sendData(any(), deviceId: any(named: 'deviceId')));
    });
  }

  test('accepts the 1024-byte plug-in frame boundary', () async {
    final packet = Uint8List.fromList([0xf0, ...List.filled(1022, 0), 0xf7]);
    final reply = Uint8List.fromList([0xf0, 0x7d, 65, 0xf7]);
    final sent = Completer<void>();
    when(() => midi.sendData(any(), deviceId: any(named: 'deviceId')))
        .thenAnswer((call) {
          expect(call.positionalArguments.single, packet);
          sent.complete();
        });
    final response = scheduler.sendPluginRequest(
      packet,
      (data) =>
          data.length == reply.length &&
          List.generate(
            data.length,
            (i) => data[i] == reply[i],
          ).every((b) => b),
    );
    await sent.future;
    incoming.add(MidiPacket(reply, 0, device));
    expect(await response, reply);
  });
}
