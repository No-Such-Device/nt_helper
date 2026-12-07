import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_midi_command/flutter_midi_command.dart';
import 'package:flutter_midi_command_platform_interface/method_channel_midi_command.dart';
import 'package:flutter_midi_command_platform_interface/src/pigeon/midi_api.g.dart'
    as pigeon;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nt_helper/cubit/disting_cubit.dart';
import 'package:nt_helper/cubit/preset_browser_cubit.dart';
import 'package:nt_helper/domain/disting_midi_manager.dart';
import 'package:nt_helper/services/settings_service.dart';
import 'package:nt_helper/ui/widgets/preset_browser_dialog.dart';
import 'package:nt_helper/ui/widgets/preset_package_dialog.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _pigeonReceiveChannel =
    'dev.flutter.pigeon.flutter_midi_command_platform_interface.MidiFlutterApi.onDataReceived';
const _file = '/Presets/QA/synthetic.json';
const _sizeGate = 38421;

class _Midi extends Mock implements MidiCommand {}

class _Disting extends Mock implements DistingCubit {}

class _SavePicker extends FilePickerPlatform {
  Uint8List? zip;

  @override
  Future<Uri?> saveFile({
    required String fileName,
    required Uint8List bytes,
    required String mimeType,
    String? dialogTitle,
    String? initialDirectory,
    Function(FilePickerStatus)? onFileSaving,
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    expect(fileName, 'synthetic_package.zip');
    expect(mimeType, 'application/zip');
    zip = bytes;
    return null;
  }
}

enum _Reply {
  complete,
  slow,
  silent,
  missingEnd,
  interrupted,
  earlyEnd,
  wrongLength,
  extraNibble,
  badNibble,
  rejected,
  invalidStatus,
  independent,
  pause,
  dribble,
}

Uint8List _syntheticPreset(int size) {
  final definition =
      jsonDecode(File('docs/algorithms/ssbm.json').readAsStringSync()) as Map;
  final json = utf8.encode(
    jsonEncode({
      'name': 'Synthetic café',
      'slots': [
        {
          'guid': definition['guid'],
          'parameters': [
            for (final p in definition['parameters']) p['default'],
          ],
          'specs': [],
        },
      ],
    }),
  );
  return (Uint8List(size)..fillRange(0, size, 0x20))..setAll(0, json);
}

List<int> _entry(String name, {int size = 0, bool directory = false}) => [
  directory ? 0x10 : 0,
  ...List.filled(6, 0),
  for (var i = 9; i >= 0; i--) (BigInt.from(size) >> (7 * i)).toInt() & 0x7f,
  ...ascii.encode(name),
  0,
];

Uint8List _frame(int type, List<int> payload) =>
    Uint8List.fromList([0xf0, 0, 0x21, 0x27, 0x6d, 0, type, ...payload, 0xf7]);

Uint8List _fileFrame(Iterable<int> bytes) => _frame(0x7a, [
  0,
  2,
  for (final byte in bytes) ...[byte >> 4, byte & 15],
]);

typedef _Packet = ({int offset, Uint8List data, ByteData? encoded});

class _Transport {
  _Transport(this.input);

  final File input;
  final executable = Platform.environment['NT_SD_NATIVE_PARSER'];
  final usesPigeon = Platform.environment['NT_SD_NATIVE_PIGEON'] == '1';

  List<_Packet> relay(Uint8List raw, List<int> sizes) {
    final nativeParser = executable;
    if (nativeParser == null) {
      var start = 0;
      var index = 0;
      final packets = <_Packet>[];
      while (start < raw.length) {
        final end = min(start + sizes[index++ % sizes.length], raw.length);
        packets.add((
          offset: end,
          encoded: null,
          data: Uint8List.sublistView(raw, start, end),
        ));
        start = end;
      }
      return packets;
    }
    input.writeAsBytesSync(raw);
    final result = Process.runSync(nativeParser, [
      input.path,
      sizes.join(','),
    ], stdoutEncoding: null);
    expectSync(result.exitCode, 0, reason: '${result.stderr}');
    final bytes = result.stdout as Uint8List;
    final data = ByteData.sublistView(bytes);
    final packets = <_Packet>[];
    for (var i = 0; i < bytes.length;) {
      final offset = data.getUint32(i);
      final length = data.getUint32(i + 4);
      i += 8;
      final payload = Uint8List.sublistView(bytes, i, i + length);
      final encoded = usesPigeon ? ByteData.sublistView(payload) : null;
      final args = encoded == null
          ? null
          : pigeon.MidiFlutterApi.pigeonChannelCodec.decodeMessage(encoded)
                as List<Object?>;
      final nativePacket = args?.single as pigeon.MidiPacket?;
      if (nativePacket != null) {
        expectSync(nativePacket.device?.id, 'synthetic');
      }
      packets.add((
        offset: offset,
        data: nativePacket?.data ?? payload,
        encoded: encoded,
      ));
      i += length;
    }
    return packets;
  }
}

class _Read {
  _Read(this.wireBytes);

  final int wireBytes;
  int deliveredWireBytes = 0;
  int chunks = 0;
  int largestChunk = 0;
  int? decodedBytes;
  var _frameBytes = 0;

  void delivered(Uint8List data) {
    chunks++;
    deliveredWireBytes += data.length;
    largestChunk = max(largestChunk, data.length);
    for (final byte in data) {
      if (byte >= 0xf8) continue;
      if (byte == 0xf0) _frameBytes = 0;
      _frameBytes++;
      if (byte == 0xf7) decodedBytes ??= max(0, (_frameBytes - 10) ~/ 2);
    }
  }
}

class _Export {
  _Export(
    this.tester,
    this.transport,
    this.source,
    this.listedBytes,
    this.replies, {
    required this.splits,
  });

  final WidgetTester tester;
  final _Transport transport;
  final Uint8List source;
  int listedBytes;
  final List<_Reply> replies;
  final List<int> splits;
  final picker = _SavePicker();
  final reads = <_Read>[];
  final operations = <int>[];
  final timers = <Timer>[];
  final incoming = StreamController<MidiPacket>.broadcast();
  final device = MidiDevice(
    'synthetic',
    'synthetic',
    MidiDeviceType.serial,
    true,
  );
  final midi = _Midi();
  late DistingMidiManager manager;
  final disting = _Disting();
  bool listPreset = true;
  MethodChannelMidiCommand? pigeonReceiver;
  void Function()? deliverRemainder;

  Future<void> openBrowser() async {
    await tap(find.text('Open File Browser'));
    for (final path in ['/Presets', '/Presets/QA', _file]) {
      await tap(
        find.byWidgetPredicate(
          (widget) => widget is KeyedSubtree && widget.key == ValueKey(path),
        ),
      );
    }
    operations.clear();
  }

  Future<void> setUp() async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1400, 950);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final previous = FilePickerPlatform.instance;
    FilePickerPlatform.instance = picker;
    addTearDown(() => FilePickerPlatform.instance = previous);

    SharedPreferences.setMockInitialValues({'inter_message_delay_ms': 0});
    final prefs = await SharedPreferences.getInstance();
    await SettingsService().init();
    if (transport.usesPigeon) {
      pigeonReceiver = MethodChannelMidiCommand();
      addTearDown(() => pigeon.MidiFlutterApi.setUp(null));
    }
    when(
      () => midi.onMidiPacketReceived,
    ).thenAnswer((_) => pigeonReceiver?.onMidiDataReceived ?? incoming.stream);
    when(
      () => midi.sendData(any(), deviceId: any(named: 'deviceId')),
    ).thenAnswer((call) => _send(call.positionalArguments.single as Uint8List));
    manager = DistingMidiManager(
      midiCommand: midi,
      inputDevice: device,
      outputDevice: device,
      sysExId: 0,
    );
    when(() => disting.state).thenReturn(DistingStateInitial());
    when(() => disting.requireDisting()).thenReturn(manager);
    final browser = PresetBrowserCubit(midiManager: manager, prefs: prefs);
    addTearDown(() async {
      for (final timer in timers) {
        timer.cancel();
      }
      await browser.close();
      manager.dispose();
      await incoming.close();
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showDialog<void>(
                context: context,
                builder: (_) => BlocProvider.value(
                  value: browser,
                  child: PresetBrowserDialog(distingCubit: disting),
                ),
              ),
              child: const Text('Open File Browser'),
            ),
          ),
        ),
      ),
    );
    await openBrowser();
  }

  void _emit(Uint8List data, {ByteData? encoded}) {
    if (pigeonReceiver == null) {
      incoming.add(MidiPacket(data, 0, device));
      return;
    }
    final codec = pigeon.MidiFlutterApi.pigeonChannelCodec;
    final message =
        encoded ??
        codec.encodeMessage([
          pigeon.MidiPacket(
            device: pigeon.MidiHostDevice(
              id: device.id,
              type: pigeon.MidiDeviceType.serial,
            ),
            data: data,
            timestamp: 0,
          ),
        ]);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    unawaited(
      messenger
          .handlePlatformMessage(_pigeonReceiveChannel, message, null)
          .then((reply) => expectSync(codec.decodeMessage(reply), isEmpty)),
    );
  }

  void _send(Uint8List packet) {
    expectSync(packet.sublist(0, 6), [0xf0, 0, 0x21, 0x27, 0x6d, 0]);
    expectSync(packet.last, 0xf7);
    if (packet[6] == 0x7e) return;
    if (packet[6] == 0x22) {
      _emit(_frame(0x32, [...ascii.encode('1.21.0'), 0]));
      return;
    }
    expectSync(packet[6], 0x7a);
    expectSync(packet.length, lessThanOrEqualTo(1024));
    expectSync(
      packet.sublist(7, packet.length - 1).fold<int>(0, (a, b) => a + b) & 127,
      0,
    );
    final op = packet[7];
    operations.add(op);
    final path = ascii.decode(packet.sublist(8, packet.length - 2));
    if (op == 1) {
      _emit(
        _frame(0x7a, [
          0,
          1,
          if (path == '/') ..._entry('Presets', directory: true),
          if (path == '/Presets') ..._entry('QA', directory: true),
          if (path == '/Presets/QA' && listPreset)
            ..._entry('synthetic.json', size: listedBytes),
        ]),
      );
      return;
    }
    expectSync(op, 2);
    expectSync(path, _file);
    expectSync(packet.length, path.length + 10);
    final reply = reads.length < replies.length
        ? replies[reads.length]
        : _Reply.complete;
    final frame = _fileFrame(source);
    final wire = switch (reply) {
      _Reply.silent => Uint8List(0),
      _Reply.missingEnd => Uint8List.sublistView(frame, 0, frame.length - 1),
      _Reply.interrupted => Uint8List.fromList([...frame.take(31), ...frame]),
      _Reply.earlyEnd => _fileFrame(source.take(12)),
      _Reply.wrongLength => _fileFrame([...source, 42]),
      _Reply.extraNibble => Uint8List.fromList([
        ...frame.take(frame.length - 1),
        3,
        0xf7,
      ]),
      _Reply.badNibble => frame..[10] = 0x10,
      _Reply.rejected => _frame(0x7a, [1, ...ascii.encode('Read denied'), 0]),
      _Reply.invalidStatus => _frame(0x7a, [3, 0]),
      _Reply.independent => Uint8List.fromList([
        ..._fileFrame(source.take(20)),
        ..._fileFrame(source.skip(20)),
      ]),
      _ => frame,
    };
    final read = _Read(wire.length);
    reads.add(read);
    void send(_Packet fragment) {
      read.delivered(fragment.data);
      _emit(fragment.data, encoded: fragment.encoded);
    }

    final packets = transport.relay(wire, splits);
    if (reply == _Reply.missingEnd) {
      deliverRemainder = () => _emit(Uint8List.fromList([0xf7]));
    }
    if (reply == _Reply.pause || reply == _Reply.dribble) {
      expectSync(packets.length, greaterThan(4));
      send(packets.first);
      if (reply == _Reply.dribble) {
        for (var i = 1; i <= 2; i++) {
          timers.add(Timer(Duration(seconds: 4 * i), () => send(packets[i])));
        }
      }
      deliverRemainder = () =>
          packets.skip(reply == _Reply.dribble ? 3 : 1).forEach(send);
      return;
    }
    if (reply == _Reply.silent) {
      deliverRemainder = () => transport.relay(frame, splits).forEach(send);
    }
    for (final packet in packets) {
      if (reply == _Reply.slow) {
        timers.add(
          Timer(
            Duration(microseconds: packet.offset * 320),
            () => send(packet),
          ),
        );
      } else {
        send(packet);
      }
    }
  }

  Future<void> tap(Finder finder) async {
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  Future<void> begin() => tester.tap(find.text('Export'));

  String? get error {
    final finder = find.byType(SnackBar);
    if (finder.evaluate().isEmpty) return null;
    return (tester.widget<SnackBar>(finder).content as Text).data;
  }

  bool get analyzed => find.text('Dependencies found: 0').evaluate().isNotEmpty;

  Future<void> until(bool Function() predicate) async {
    await tester.pump();
    for (var i = 0; !predicate() && i < 150; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(predicate(), isTrue);
  }

  Future<void> analyze() async {
    await begin();
    await until(() => analyzed || error != null);
  }

  Future<void> package() async {
    await tester.pumpAndSettle();
    await tester.tap(find.text('Create Package'));
    await until(() => picker.zip != null || error != null);
  }

  void checkZip() {
    final zip = ZipDecoder().decodeBytes(picker.zip!, verify: true);
    expect(
      zip.files
          .singleWhere((f) => f.name == 'root/presets/synthetic.json')
          .content,
      orderedEquals(source),
    );
  }

  Future<void> retry({bool cancelled = false}) async {
    final dialog = find.byType(PresetPackageDialog);
    if (dialog.evaluate().isNotEmpty) {
      await tester.pump(const Duration(milliseconds: 300));
      await tap(find.descendant(of: dialog, matching: find.text('Cancel')));
    }
    if (!cancelled) await tester.pump(const Duration(seconds: 5));
    deliverRemainder?.call();
    await tester.pump();
    final started = tester.binding.clock.now();
    await openBrowser();
    await analyze();
    expect(error, isNull);
    await package();
    checkZip();
    expect(operations, [1, 2, 1, 2]);
    if (cancelled) {
      expect(
        tester.binding.clock.now().difference(started),
        lessThan(const Duration(seconds: 5)),
      );
    }
  }
}

void main() {
  late Directory scratch;
  late _Transport transport;
  setUpAll(() {
    registerFallbackValue(Uint8List(0));
    scratch = Directory.systemTemp.createTempSync('nt-synthetic-wire-');
    transport = _Transport(File('${scratch.path}/wire.bin'));
  });
  tearDownAll(() => scratch.deleteSync(recursive: true));
  final baseline = Platform.environment['NT_SD_BASELINE'] == '1';

  for (final (size, splits) in [
    (384, [512]),
    (32763, [256]),
    (32764, [1, 2, 4, 11, 256, 1021]),
    (_sizeGate, [3, 5, 255, 512, 65000, 11076, 1]),
    (262144, [32761, 1025]),
  ]) {
    testWidgets('size matrix $size bytes', (tester) async {
      final export = _Export(tester, transport, _syntheticPreset(size), size, [
        _Reply.complete,
      ], splits: baseline ? [256] : splits);
      await export.setUp();
      await export.analyze();
      if (baseline && size > 32763) {
        expect(
          export.error,
          'Error analyzing preset: Exception: Preset file not found',
        );
        expect(export.operations, [1, 2]);
        expect(export.reads.single.decodedBytes, 32763);
        expect(export.picker.zip, isNull);
      } else {
        expect(export.error, isNull);
        await export.package();
        expect(export.error, isNull);
        export.checkZip();
        expect(export.operations, [1, 2, 1, 2]);
        expect(export.reads.map((read) => read.decodedBytes), [size, size]);
        expect(export.reads.map((read) => read.deliveredWireBytes), [
          2 * size + 10,
          2 * size + 10,
        ]);
      }
      for (final read in export.reads) {
        expect(read.wireBytes, 2 * size + 10);
        if (!baseline && transport.executable != null) {
          expect(read.largestChunk, lessThanOrEqualTo(4096));
        }
      }
      // Counts only. The test never prints fixture content.
      // ignore: avoid_print
      print(
        'SD size=$size reads=${export.reads.map((r) => '${r.decodedBytes}/${r.wireBytes} wire, ${r.chunks} callbacks').join('; ')} ZIP=${export.picker.zip?.length} error=${export.error}',
      );
    });
  }
  if (baseline) return;

  testWidgets('both reads finish at simulated DIN link rate', (tester) async {
    final export = _Export(
      tester,
      transport,
      _syntheticPreset(_sizeGate),
      _sizeGate,
      [_Reply.slow, _Reply.slow],
      splits: [256, 1023, 19],
    );
    await export.setUp();
    final clock = tester.binding.clock;
    final start = clock.now();
    await export.analyze();
    expect(export.error, isNull);
    final analysis = clock.now().difference(start);
    final packageStart = clock.now();
    await export.package();
    expect(export.error, isNull);
    expect(analysis, greaterThan(const Duration(seconds: 24)));
    expect(
      clock.now().difference(packageStart),
      greaterThan(const Duration(seconds: 24)),
    );
    export.checkZip();
    expect(export.operations, [1, 2, 1, 2]);
  });

  for (final (reply, error) in [
    (_Reply.missingEnd, 'timed out): expected 384 bytes, received 384'),
    (
      _Reply.interrupted,
      'missing terminator): expected 384 bytes, received 11',
    ),
    (_Reply.earlyEnd, 'early terminator): expected 384 bytes, received 12'),
    (_Reply.wrongLength, 'exceeded its listed size of 384 bytes'),
    (_Reply.extraNibble, 'exceeded its listed size of 384 bytes'),
    (_Reply.badNibble, 'Invalid SD download nibble encoding'),
    (_Reply.rejected, 'SD fileDownload failed: Read denied'),
    (_Reply.invalidStatus, 'Invalid SD download response status'),
    (_Reply.independent, 'early terminator): expected 384 bytes, received 20'),
    (_Reply.silent, 'timed out waiting for a reply'),
    (_Reply.dribble, 'timed out): expected 384 bytes, received'),
  ]) {
    testWidgets('${reply.name} fails with no package and recovers', (
      tester,
    ) async {
      final export = _Export(
        tester,
        transport,
        _syntheticPreset(384),
        384,
        [reply],
        splits: [25, 31, 117],
      );
      await export.setUp();
      final started = tester.binding.clock.now();
      await export.analyze();
      expect(export.error, contains(error));
      if (reply == _Reply.dribble) {
        final elapsed = tester.binding.clock.now().difference(started);
        expect(elapsed, greaterThanOrEqualTo(const Duration(seconds: 11)));
        expect(elapsed, lessThan(const Duration(seconds: 12)));
      }
      expect(export.picker.zip, isNull);
      expect(export.operations, [1, 2]);
      await export.retry();
    });
  }

  for (final listed in [false, true]) {
    testWidgets(
      '${listed ? 'oversized' : 'missing'} listing skips download and recovers',
      (tester) async {
        final export = _Export(
          tester,
          transport,
          _syntheticPreset(384),
          50 * 1024 * 1024 + 1,
          [],
          splits: [71, 9],
        );
        await export.setUp();
        export.listPreset = listed;
        await export.analyze();
        expect(
          export.error,
          contains(
            listed ? 'supported file size of 50 MiB' : 'Preset file not found',
          ),
        );
        expect(export.operations, [1]);
        expect(export.picker.zip, isNull);
        export.listPreset = true;
        export.listedBytes = export.source.length;
        await export.retry();
      },
    );
  }

  testWidgets('a clean analysis followed by a bad read cannot save a ZIP', (
    tester,
  ) async {
    final export = _Export(
      tester,
      transport,
      _syntheticPreset(_sizeGate),
      _sizeGate,
      [_Reply.complete, _Reply.earlyEnd],
      splits: [103, 832, 9, 2011],
    );
    await export.setUp();
    await export.analyze();
    expect(export.error, isNull);
    await export.package();
    expect(
      export.error,
      contains('Error creating package: Incomplete SD download'),
    );
    expect(export.operations, [1, 2, 1, 2]);
    expect(export.picker.zip, isNull);
    await export.retry();
  });

  for (final atPackaging in [false, true]) {
    testWidgets(
      'cancel during ${atPackaging ? 'packaging' : 'analysis'} and read again',
      (tester) async {
        final export = _Export(
          tester,
          transport,
          _syntheticPreset(384),
          384,
          [if (atPackaging) _Reply.complete, _Reply.pause],
          splits: [17, 23, 47],
        );
        await export.setUp();
        if (atPackaging) {
          await export.analyze();
          await tester.pumpAndSettle();
          await tester.tap(find.text('Create Package'));
        } else {
          await export.begin();
        }
        await tester.pump();
        expect(export.reads.length, atPackaging ? 2 : 1);
        expect(export.reads.last.deliveredWireBytes, 17);
        expect(export.picker.zip, isNull);
        await export.retry(cancelled: true);
        expect(export.error, isNull);
      },
    );
  }

  testWidgets('HOLD drains old download through an unrelated timeout', (
    tester,
  ) async {
    final source = _syntheticPreset(384);
    final export = _Export(
      tester,
      transport,
      source,
      source.length,
      [_Reply.silent],
      splits: [17, 23, 47],
    );
    await export.setUp();
    await export.analyze();
    expect(export.error, contains('timed out waiting for a reply'));
    expect(export.error, contains('power-cycle the disting NT'));
    expect(export.picker.zip, isNull);

    final old = transport.relay(_fileFrame(source), [17, 23, 47]);
    final nameOffset = utf8.decode(source).indexOf('Synthetic');
    source.setRange(nameOffset, nameOffset + 9, ascii.encode('Different'));
    export._emit(old.first.data, encoded: old.first.encoded);
    await tester.pump();
    final unrelated = expectLater(
      export.manager.exchangePatchMessage(_frame(0x7e, []), (_) => false),
      throwsA(isA<TimeoutException>()),
    );
    await tester.pump(const Duration(milliseconds: 200));
    await unrelated;
    for (final fragment in old.skip(1)) {
      export._emit(fragment.data, encoded: fragment.encoded);
    }
    await tester.pump();
    export.deliverRemainder = null;
    final listing = expectLater(
      export.manager.requestDirectoryListing('/Presets/QA'),
      completes,
    );
    await tester.pump();
    await listing;
    await export.retry();
  });

  for (final packaging in [false, true]) {
    testWidgets(
      'HOLD endpoint closed before header during ${packaging ? 'packaging' : 'analysis'}',
      (tester) async {
        final source = _syntheticPreset(384);
        final export = _Export(
          tester,
          transport,
          source,
          source.length,
          [if (packaging) _Reply.complete, _Reply.silent],
          splits: [17, 23, 47],
        );
        await export.setUp();
        if (packaging) {
          await export.analyze();
          expect(export.error, isNull);
          await tester.pumpAndSettle();
          await tester.tap(find.text('Create Package'));
        } else {
          await export.begin();
        }
        await export.until(() => export.reads.length == (packaging ? 2 : 1));
        export.manager.dispose();
        await export.until(() => export.error != null);
        expect(export.error, contains('MIDI disconnected during SD download'));
        expect(export.picker.zip, isNull);
        expect(export.operations, [
          1,
          2,
          if (packaging) ...[1, 2],
        ]);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        final recovered = _Export(
          tester,
          transport,
          source,
          source.length,
          [_Reply.complete],
          splits: [17, 23, 47],
        );
        await recovered.setUp();
        await recovered.analyze();
        expect(recovered.error, isNull);
        await recovered.package();
        recovered.checkZip();
        expect(recovered.operations, [1, 2, 1, 2]);
      },
    );
  }
}
