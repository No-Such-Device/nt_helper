import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_midi_command/flutter_midi_command.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nt_helper/domain/sysex/responses/screenshot_response.dart';
import 'package:nt_helper/services/settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../test_helpers/memory_wire_harness.dart';

const int _sysExId = memoryWireSysExId;
const int _versionRequest = 0x22;
const int _screenshotRequest = 0x01;
const int _frameSize = ScreenshotResponse.width * ScreenshotResponse.height;

const List<int> _plainRequest = [
  0xF0,
  0x00,
  0x21,
  0x27,
  0x6D,
  _sysExId,
  0x01,
  0xF7,
];

const List<int> _rleRequest = [
  0xF0,
  0x00,
  0x21,
  0x27,
  0x6D,
  _sysExId,
  0x01,
  0x01,
  0xF7,
];

void _inject(MemoryWireHarness harness, int command, List<int> payload) {
  harness.incoming.add(
    MidiPacket(
      Uint8List.fromList([
        0xF0,
        0x00,
        0x21,
        0x27,
        0x6D,
        _sysExId,
        command,
        ...payload,
        0xF7,
      ]),
      0,
      harness.device,
    ),
  );
}

Future<void> _learnVersion(MemoryWireHarness harness, String version) async {
  final requested = harness.packetsForCommand(_versionRequest).length;
  final future = harness.manager.requestVersionString();
  await harness.waitForCommandRequests(_versionRequest, requested + 1);
  _inject(harness, 0x32, [
    ...ascii.encode(version),
    0x00,
    ...ascii.encode('Dec  5 2026 15:50:43'),
    0x00,
  ]);
  expect(await future, '$version\nDec  5 2026 15:50:43');
}

Future<List<int>> _screenshotRequestFor(MemoryWireHarness harness) async {
  final requested = harness.packetsForCommand(_screenshotRequest).length;
  final future = harness.manager.encodeTakeScreenshot();
  await harness.waitForCommandRequests(_screenshotRequest, requested + 1);
  _inject(harness, 0x33, [0, ...Uint8List(_frameSize)]);
  expect(await future, isNotEmpty);
  return harness.packetsForCommand(_screenshotRequest).last;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    registerFallbackValue(Uint8List(0));
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'request_timeout_ms': 30000,
      'inter_message_delay_ms': 0,
    });
    await SettingsService().init();
  });

  test('asks firmware 1.21 beta for a run-length-encoded frame', () async {
    final harness = MemoryWireHarness();
    addTearDown(harness.close);

    await _learnVersion(harness, 'v1.21.0beta');

    expect(await _screenshotRequestFor(harness), _rleRequest);
  });

  test('sends the plain request to firmware before 1.21', () async {
    final harness = MemoryWireHarness();
    addTearDown(harness.close);

    await _learnVersion(harness, 'v1.20.0');

    expect(await _screenshotRequestFor(harness), _plainRequest);
  });

  test('an unknown version sends the plain request without probing', () async {
    final harness = MemoryWireHarness();
    addTearDown(harness.close);

    expect(await _screenshotRequestFor(harness), _plainRequest);
    expect(harness.packetsForCommand(_versionRequest), isEmpty);
  });

  test('a later version reply replaces the cached version', () async {
    final harness = MemoryWireHarness();
    addTearDown(harness.close);

    await _learnVersion(harness, 'v1.20.0');
    expect(await _screenshotRequestFor(harness), _plainRequest);

    await _learnVersion(harness, 'v1.21.0beta');
    expect(await _screenshotRequestFor(harness), _rleRequest);
    expect(harness.packetsForCommand(_versionRequest), hasLength(2));
  });

  test('an RLE reply resolves to the same PNG as its plain frame', () async {
    final harness = MemoryWireHarness();
    addTearDown(harness.close);
    await _learnVersion(harness, 'v1.21.0beta');

    final plain = Uint8List(_frameSize + 1);
    final runs = <int>[];
    var written = 0;
    for (var i = 0; written < _frameSize; i++) {
      final value = (i * 5) & 0x0F;
      final length = [1, 7, 8, 135, 40][i % 5].clamp(1, _frameSize - written);
      plain.fillRange(1 + written, 1 + written + length, value);
      runs.addAll(
        length < 8 ? [((length - 1) << 4) | value] : [0x70 | value, length - 8],
      );
      written += length;
    }

    final future = harness.manager.encodeTakeScreenshot();
    await harness.waitForCommandRequests(_screenshotRequest, 1);
    expect(harness.packetsForCommand(_screenshotRequest).single, _rleRequest);
    _inject(harness, 0x33, [1, ...runs]);

    expect(await future, ScreenshotResponse(plain).parse());
  });
}
