import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_midi_command/flutter_midi_command.dart';
import 'package:flutter_midi_command_platform_interface/midi_port.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nt_helper/cubit/disting_cubit.dart';
import 'package:nt_helper/db/daos/metadata_dao.dart';
import 'package:nt_helper/db/database.dart';
import 'package:nt_helper/domain/disting_nt_sysex.dart';
import 'package:nt_helper/domain/sysex/module_settings_codec.dart';
import 'package:nt_helper/domain/sysex/sysex_utils.dart';
import 'package:nt_helper/models/packed_mapping_data.dart';
import 'package:nt_helper/services/settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../test_helpers/module_settings_fixtures.dart';

class _MockAppDatabase extends Mock implements AppDatabase {}

class _MockMetadataDao extends Mock implements MetadataDao {}

MidiDevice _makeEndpoint(String id, String name, MidiPortType type) {
  final device = MidiDevice(id, name, MidiDeviceType.serial, false);
  if (type == MidiPortType.IN) {
    device.inputPorts.add(MidiPort(0, MidiPortType.IN));
  } else {
    device.outputPorts.add(MidiPort(0, MidiPortType.OUT));
  }
  return device;
}

class _FakeSysExMidiCommand extends Fake implements MidiCommand {
  _FakeSysExMidiCommand({
    this.stringReply,
    this.stringReplyDelay = Duration.zero,
  });

  final String? Function(int algoIdx, int paramNum)? stringReply;
  final Duration stringReplyDelay;
  final List<String> traffic = [];
  final Map<int, Map<int, int>> deviceValues = {};
  final Set<String> _openDeviceIds = {};
  final List<MidiDevice> availableDevices = [];
  final StreamController<MidiSetupChange> _setupController =
      StreamController<MidiSetupChange>.broadcast();
  final StreamController<MidiPacket> _packetController =
      StreamController<MidiPacket>.broadcast();
  MidiDevice? _activeInputDevice;

  @override
  Future<List<MidiDevice>?> get devices async =>
      List<MidiDevice>.of(availableDevices);

  @override
  Stream<MidiSetupChange>? get onMidiSetupChanged => _setupController.stream;

  @override
  Stream<MidiPacket>? get onMidiPacketReceived => _packetController.stream;

  @override
  Future<void> connectToDevice(
    MidiDevice device, {
    Duration? awaitConnectionTimeout = const Duration(seconds: 30),
  }) async {
    _openDeviceIds.add(device.id);
    if (device.inputPorts.isNotEmpty) {
      _activeInputDevice = device;
    }
    device.connected = true;
  }

  @override
  void disconnectDevice(MidiDevice device) {
    _openDeviceIds.remove(device.id);
    device.connected = false;
  }

  @override
  void sendData(Uint8List data, {String? deviceId, int? timestamp}) {
    final input = _activeInputDevice;
    if (input == null || !_openDeviceIds.contains(input.id)) return;
    if (data.length < 8 || data[0] != 0xF0 || data[4] != 0x6D) return;

    final sysExId = data[5];
    final command = data[6];

    if (command == 0x63 || command == 0x64 || command == 0x65) {
      final settingId = data.length >= 11 ? decode16(data, 7) : 0;
      final payload = switch (command) {
        0x63 => settingsGroupsPayload(),
        0x64 => settingInfoPayload(settingId),
        0x65 => settingValuePayload(settingId, 0),
        _ => const <int>[],
      };
      _packetController.add(
        MidiPacket(
          ModuleSettingsCodec.packet(sysExId, command, payload),
          0,
          input,
        ),
      );
      return;
    }

    if (command == DistingNTRequestMessageType.sdCardOperation.value) {
      final opCode = data[7];
      _reply(
        input,
        sysExId,
        DistingNTRespMessageType.respDirectoryListing.value,
        [0, opCode],
      );
      return;
    }

    if (command == DistingNTRequestMessageType.setParameterValue.value) {
      final algoIdx = data[7];
      final paramNum = decode16(data, 8);
      final value = decode16(data, 11);
      deviceValues.putIfAbsent(algoIdx, () => {})[paramNum] = value;
      traffic.add('set:$algoIdx/$paramNum');
      return;
    }

    if (command ==
        DistingNTRequestMessageType.requestAllParameterValues.value) {
      final algoIdx = data[7];
      traffic.add('readAll:$algoIdx');
      final slotMap = deviceValues[algoIdx] ?? const <int, int>{};
      final paramCount = slotMap.isEmpty
          ? 2
          : (slotMap.keys.reduce((a, b) => a > b ? a : b) + 1);
      final payload = <int>[algoIdx & 0x7F];
      for (var p = 0; p < paramCount; p++) {
        payload.addAll(encode16(slotMap[p] ?? 0));
      }
      _reply(
        input,
        sysExId,
        DistingNTRespMessageType.respAllParameterValues.value,
        payload,
      );
      return;
    }

    if (command ==
        DistingNTRequestMessageType.requestParameterValueString.value) {
      final algoIdx = data[7];
      final paramNum = decode16(data, 8);
      traffic.add('str:$algoIdx/$paramNum');
      final reply = stringReply?.call(algoIdx, paramNum);
      if (reply != null) {
        void sendStringReply() {
          if (_packetController.isClosed) return;
          _reply(
            input,
            sysExId,
            DistingNTRespMessageType.respParameterValueString.value,
            [algoIdx & 0x7F, ...encode16(paramNum), ...ascii.encode(reply), 0],
          );
        }

        if (stringReplyDelay > Duration.zero) {
          Timer(stringReplyDelay, sendStringReply);
        } else {
          sendStringReply();
        }
      }
      return;
    }

    if (command == DistingNTRequestMessageType.requestNumAlgorithms.value) {
      _reply(input, sysExId, DistingNTRespMessageType.respNumAlgorithms.value, [
        0x00,
        0x00,
        0x00,
      ]);
    } else if (command ==
        DistingNTRequestMessageType.requestNumAlgorithmsInPreset.value) {
      _reply(
        input,
        sysExId,
        DistingNTRespMessageType.respNumAlgorithmsInPreset.value,
        [0x00, 12, 8, 8],
      );
    } else if (command ==
        DistingNTRequestMessageType.requestVersionString.value) {
      _reply(input, sysExId, DistingNTRespMessageType.respMessage.value, [
        ...ascii.encode('1.19.0'),
        0,
      ]);
    } else if (command == DistingNTRequestMessageType.requestPresetName.value) {
      _reply(input, sysExId, DistingNTRespMessageType.respPresetName.value, [
        ...ascii.encode('P'),
        0,
      ]);
    } else if (command ==
        DistingNTRequestMessageType.requestUnitStrings.value) {
      _reply(input, sysExId, DistingNTRespMessageType.respUnitStrings.value, [
        0x00,
      ]);
    } else if (command ==
        DistingNTRequestMessageType.requestPerfPageItem.value) {
      final itemIndex = data.length > 7 ? data[7] : 0;
      _reply(input, sysExId, DistingNTRespMessageType.respPerfPageItem.value, [
        1,
        itemIndex,
        0,
      ]);
    }
  }

  @override
  void teardown() {}

  @override
  void dispose() {}

  void _reply(MidiDevice input, int sysExId, int respType, List<int> payload) {
    _packetController.add(
      MidiPacket(
        Uint8List.fromList([
          0xF0,
          0x00,
          0x21,
          0x27,
          0x6D,
          sysExId,
          respType,
          ...payload,
          0xF7,
        ]),
        0,
        input,
      ),
    );
  }

  Future<void> closeControllers() async {
    await _setupController.close();
    await _packetController.close();
  }
}

Slot _makeSlot(
  int idx, {
  List<int> units = const [0, 0],
  String guid = 'test',
}) {
  final n = units.length;
  return Slot(
    algorithm: Algorithm(algorithmIndex: idx, guid: guid, name: 'T$idx'),
    routing: RoutingInfo.filler(),
    pages: ParameterPages(algorithmIndex: idx, pages: const []),
    parameters: [
      for (var i = 0; i < n; i++)
        ParameterInfo(
          algorithmIndex: idx,
          parameterNumber: i,
          min: 0,
          max: 100,
          defaultValue: 0,
          unit: units[i],
          name: 'p$i',
          powerOfTen: 0,
        ),
    ],
    values: [
      for (var i = 0; i < n; i++)
        ParameterValue(algorithmIndex: idx, parameterNumber: i, value: 0),
    ],
    enums: [
      for (var i = 0; i < n; i++)
        ParameterEnumStrings(
          algorithmIndex: idx,
          parameterNumber: i,
          values: const [],
        ),
    ],
    mappings: [
      for (var i = 0; i < n; i++)
        Mapping(
          algorithmIndex: idx,
          parameterNumber: i,
          packedMappingData: PackedMappingData.filler(),
        ),
    ],
    valueStrings: [
      for (var i = 0; i < n; i++)
        ParameterValueString(
          algorithmIndex: idx,
          parameterNumber: i,
          value: '',
        ),
    ],
  );
}

Future<T> _awaitWhilePumping<T>(
  WidgetTester tester,
  Future<T> future, {
  int maxPumps = 200,
  Duration step = const Duration(milliseconds: 10),
}) async {
  var done = false;
  late T result;
  Object? error;
  StackTrace? stackTrace;
  unawaited(
    future.then(
      (value) {
        result = value;
        done = true;
      },
      onError: (Object e, StackTrace st) {
        error = e;
        stackTrace = st;
        done = true;
      },
    ),
  );
  for (var i = 0; i < maxPumps && !done; i++) {
    await tester.pump(step);
  }
  if (!done) {
    fail('Future did not complete after $maxPumps pumps');
  }
  if (error != null) {
    Error.throwWithStackTrace(error!, stackTrace!);
  }
  return result;
}

Future<({DistingCubit cubit, _FakeSysExMidiCommand midi})> _connectRealCubit(
  WidgetTester tester,
  List<Slot> slots, {
  int interMessageDelayMs = 0,
  String? Function(int, int)? stringReply,
  Duration stringReplyDelay = Duration.zero,
}) async {
  SharedPreferences.setMockInitialValues({
    'inter_message_delay_ms': interMessageDelayMs,
    'request_timeout_ms': 40,
  });
  await SettingsService().init();

  final db = _MockAppDatabase();
  final dao = _MockMetadataDao();
  when(() => db.metadataDao).thenReturn(dao);
  when(() => dao.hasCachedAlgorithms()).thenAnswer((_) async => false);
  when(() => dao.getAllUnits()).thenAnswer((_) async => []);
  when(() => dao.getOrderedUnitStrings()).thenAnswer((_) async => []);
  when(() => dao.getAllAlgorithms()).thenAnswer((_) async => []);
  when(
    () => dao.getAlgorithmInfoCache(
      any(),
      cacheFreshnessDays: any(named: 'cacheFreshnessDays'),
    ),
  ).thenAnswer((_) async => null);
  when(() => dao.saveAlgorithmInfoCache(any(), any())).thenAnswer((_) async {});

  final midi = _FakeSysExMidiCommand(
    stringReply: stringReply,
    stringReplyDelay: stringReplyDelay,
  );
  final input = _makeEndpoint('nt-in', 'disting NT', MidiPortType.IN);
  final output = _makeEndpoint('nt-out', 'disting NT', MidiPortType.OUT);
  midi.availableDevices.addAll([input, output]);
  for (final slot in slots) {
    final map = midi.deviceValues.putIfAbsent(
      slot.algorithm.algorithmIndex,
      () => {},
    );
    for (final pv in slot.values) {
      map[pv.parameterNumber] = pv.value;
    }
  }

  final cubit = DistingCubit(
    db,
    midiCommand: midi,
    isWindowsOverride: false,
    isLinuxOverride: false,
  );
  await cubit.initialize();
  await _awaitWhilePumping(tester, cubit.connectToDevices(input, output, 0));
  final sync = cubit.state as DistingStateSynchronized;
  // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
  cubit.emit(sync.copyWith(slots: slots));
  midi.traffic.clear();
  return (cubit: cubit, midi: midi);
}

int _countTraffic(_FakeSysExMidiCommand midi, String prefix) =>
    midi.traffic.where((entry) => entry.startsWith(prefix)).length;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('DistingCubit shared parameter refresh invariants', () {
    testWidgets(
      'A: multi-slot commits within 300ms preserve single global debounce timer dispatch',
      (tester) async {
        final env = await _connectRealCubit(tester, [
          _makeSlot(0),
          _makeSlot(1),
        ]);
        addTearDown(() async {
          await env.cubit.close();
          await env.midi.closeControllers();
        });

        await env.cubit.updateParameterValue(
          algorithmIndex: 0,
          parameterNumber: 0,
          value: 5,
          userIsChangingTheValue: false,
        );
        await tester.pump(const Duration(milliseconds: 50));
        await env.cubit.updateParameterValue(
          algorithmIndex: 1,
          parameterNumber: 0,
          value: 7,
          userIsChangingTheValue: false,
        );
        await tester.pump(const Duration(seconds: 1));

        expect(_countTraffic(env.midi, 'readAll:0'), 0);
        expect(_countTraffic(env.midi, 'readAll:1'), 1);
      },
    );

    testWidgets(
      'B: non-responding string-unit parameter is not re-polled on subsequent unrelated commits',
      (tester) async {
        final env = await _connectRealCubit(tester, [
          _makeSlot(0, units: [16, 0]),
        ], stringReply: (_, _) => null);
        addTearDown(() async {
          await env.cubit.close();
          await env.midi.closeControllers();
        });

        await env.cubit.updateParameterValue(
          algorithmIndex: 0,
          parameterNumber: 0,
          value: 5,
          userIsChangingTheValue: false,
        );
        await tester.pump(const Duration(seconds: 1));
        final afterFirst = _countTraffic(env.midi, 'str:0/0');
        expect(afterFirst, 1);

        for (var k = 0; k < 3; k++) {
          await env.cubit.updateParameterValue(
            algorithmIndex: 0,
            parameterNumber: 1,
            value: 10 + k,
            userIsChangingTheValue: false,
          );
          await tester.pump(const Duration(seconds: 1));
        }

        expect(
          _countTraffic(env.midi, 'str:0/0'),
          afterFirst,
          reason: 'refresh must not re-poll non-responding string params on later commits',
        );
      },
    );

    testWidgets(
      'B2: responding string-unit commits send one string query per commit (no duplicate refresh poll)',
      (tester) async {
        final env = await _connectRealCubit(tester, [
          _makeSlot(0, units: [16, 0]),
        ], stringReply: (_, _) => 'v');
        addTearDown(() async {
          await env.cubit.close();
          await env.midi.closeControllers();
        });

        for (var k = 0; k < 3; k++) {
          await env.cubit.updateParameterValue(
            algorithmIndex: 0,
            parameterNumber: 0,
            value: 5 + k,
            userIsChangingTheValue: false,
          );
          await tester.pump(const Duration(seconds: 1));
        }

        expect(_countTraffic(env.midi, 'readAll:0'), 3);
        expect(_countTraffic(env.midi, 'str:0/0'), 3);
      },
    );

    testWidgets(
      'C: explicit scheduleParameterRefresh on a slot with no prior write is not dropped after writes on another slot',
      (tester) async {
        final env = await _connectRealCubit(tester, [
          _makeSlot(0),
          _makeSlot(1),
        ]);
        addTearDown(() async {
          await env.cubit.close();
          await env.midi.closeControllers();
        });

        await env.cubit.updateParameterValue(
          algorithmIndex: 1,
          parameterNumber: 0,
          value: 7,
          userIsChangingTheValue: false,
        );
        await tester.pump(const Duration(seconds: 1));

        final before = _countTraffic(env.midi, 'readAll:0');
        env.cubit.scheduleParameterRefresh(0);
        await tester.pump(const Duration(seconds: 1));

        expect(_countTraffic(env.midi, 'readAll:0') - before, 1);
      },
    );

    testWidgets(
      'C2: explicit scheduleParameterRefresh after preset rename with prior changing write is not dropped',
      (tester) async {
        final env = await _connectRealCubit(tester, [_makeSlot(0)]);
        addTearDown(() async {
          await env.cubit.close();
          await env.midi.closeControllers();
        });

        await env.cubit.updateParameterValue(
          algorithmIndex: 0,
          parameterNumber: 0,
          value: 7,
          userIsChangingTheValue: true,
        );
        final st = env.cubit.state as DistingStateSynchronized;
        // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
        env.cubit.emit(st.copyWith(presetName: 'P2'));

        env.cubit.scheduleParameterRefresh(0);
        await tester.pump(const Duration(seconds: 1));

        expect(_countTraffic(env.midi, 'readAll:0'), 1);
      },
    );

    testWidgets(
      'D: slot 0 refresh is not blocked behind continuous changing writes on slot 1 under synthetic 20ms queue reply latency',
      (tester) async {
        final env = await _connectRealCubit(
          tester,
          [
            _makeSlot(0),
            _makeSlot(1, units: [16, 0]),
          ],
          stringReply: (_, _) => '100 Hz',
          stringReplyDelay: const Duration(milliseconds: 20),
        );
        addTearDown(() async {
          await env.cubit.close();
          await env.midi.closeControllers();
        });

        var elapsed = 0;
        int? readAt;
        await env.cubit.updateParameterValue(
          algorithmIndex: 0,
          parameterNumber: 0,
          value: 5,
          userIsChangingTheValue: false,
        );
        for (var k = 0; k < 125; k++) {
          await env.cubit.updateParameterValue(
            algorithmIndex: 1,
            parameterNumber: 0,
            value: k % 100,
            userIsChangingTheValue: true,
          );
          await tester.pump(const Duration(milliseconds: 16));
          elapsed += 16;
          if (readAt == null && _countTraffic(env.midi, 'readAll:0') > 0) {
            readAt = elapsed;
          }
        }
        await env.cubit.updateParameterValue(
          algorithmIndex: 1,
          parameterNumber: 0,
          value: 50,
          userIsChangingTheValue: false,
        );
        await tester.pump(const Duration(seconds: 1));

        expect(
          readAt,
          isNotNull,
          reason: 'slot 0 refresh must fire during ongoing slot 1 activity',
        );
        expect(
          readAt!,
          lessThan(500),
          reason: 'slot 0 refresh must fire near 300ms debounce, not wait for slot 1 queue flush',
        );
        expect(_countTraffic(env.midi, 'readAll:0'), 1);
      },
    );

    testWidgets(
      'E: committed refresh on slot 0 still executes when followed 100ms later by a changing-only write on slot 0',
      (tester) async {
        final env = await _connectRealCubit(tester, [_makeSlot(0)]);
        addTearDown(() async {
          await env.cubit.close();
          await env.midi.closeControllers();
        });

        await env.cubit.updateParameterValue(
          algorithmIndex: 0,
          parameterNumber: 0,
          value: 5,
          userIsChangingTheValue: false,
        );
        await tester.pump(const Duration(milliseconds: 100));
        await env.cubit.updateParameterValue(
          algorithmIndex: 0,
          parameterNumber: 1,
          value: 9,
          userIsChangingTheValue: true,
        );
        await tester.pump(const Duration(seconds: 2));

        expect(_countTraffic(env.midi, 'readAll:0'), 1);
      },
    );
  });
}
