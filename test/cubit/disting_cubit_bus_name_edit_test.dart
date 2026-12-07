import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nt_helper/cubit/disting_cubit.dart';
import 'package:nt_helper/db/daos/metadata_dao.dart';
import 'package:nt_helper/db/database.dart';
import 'package:nt_helper/domain/disting_nt_sysex.dart';
import 'package:nt_helper/domain/i_disting_midi_manager.dart';
import 'package:nt_helper/models/bus_name_edit.dart';
import 'package:nt_helper/models/device_io_profile.dart';
import 'package:nt_helper/models/firmware_version.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../test_helpers/mock_midi_command.dart';

class _Database extends Mock implements AppDatabase {}

class _Metadata extends Mock implements MetadataDao {}

class _Manager extends Mock
    implements IDistingMidiManager, BusNamesReader, BusNamesWriter {}

class _Cubit extends DistingCubit {
  _Cubit(super.database)
    : super(midiCommand: MockMidiCommand(), pacingDelay: (_) async {});

  /// What a refresh reads: the replacement preset has no algorithms.
  @override
  Future<List<Slot>> fetchSlots(
    int count,
    IDistingMidiManager manager, {
    bool Function(int completed, int total)? onSlotProgress,
    bool requireComplete = false,
    PresetSlotRead? sync,
  }) async => const [];
}

const _extended = DeviceIoProfile.distingExtended;

ParameterInfo _enumParameter(int number, {int ioFlags = 0}) => ParameterInfo(
  algorithmIndex: 0,
  parameterNumber: number,
  min: 0,
  max: 64,
  defaultValue: 0,
  unit: 1,
  name: 'P$number',
  powerOfTen: 0,
  ioFlags: ioFlags,
);

List<String> _deviceNames(Map<int, String> custom) => [
  for (final bus in _extended.buses)
    custom[bus] ?? _extended.defaultLabelForBus(bus)!,
];

/// A bus parameter whose enum strings list "None" then every bus by name,
/// an unrelated enum parameter, and a non-bus enum whose entry 22 is
/// "Triangle".
Slot _slot(Map<int, String> custom) => Slot(
  algorithm: Algorithm(algorithmIndex: 0, guid: 'mix2', name: 'Mixer'),
  routing: RoutingInfo.filler(),
  pages: ParameterPages(algorithmIndex: 0, pages: const []),
  parameters: [
    _enumParameter(0, ioFlags: 1),
    _enumParameter(1),
    _enumParameter(2),
  ],
  values: const [],
  enums: [
    ParameterEnumStrings(
      algorithmIndex: 0,
      parameterNumber: 0,
      values: ['None', ..._deviceNames(custom)],
    ),
    ParameterEnumStrings(
      algorithmIndex: 0,
      parameterNumber: 1,
      values: const ['Off', 'On'],
    ),
    ParameterEnumStrings(
      algorithmIndex: 0,
      parameterNumber: 2,
      values: [for (var i = 0; i < 22; i++) 'Shape $i', 'Triangle'],
    ),
  ],
  mappings: const [],
  valueStrings: const [],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  setUpAll(() => registerFallbackValue(<AlgorithmInfo>[]));

  late _Manager manager;
  late DistingCubit cubit;

  void start({
    Map<int, String> custom = const {},
    bool namesRead = true,
    bool offline = false,
  }) {
    final database = _Database();
    when(() => database.metadataDao).thenReturn(_Metadata());
    manager = _Manager();
    when(() => manager.setBusName(any(), any())).thenAnswer((_) async {});
    when(() => manager.requestNewPreset()).thenAnswer((_) async {});
    when(() => manager.requestNumAlgorithmsInPreset())
        .thenAnswer((_) async => 0);
    when(() => manager.requestPresetName()).thenAnswer((_) async => 'Init');
    when(() => manager.requestPerfPageItem(any()))
        .thenAnswer((_) async => null);
    cubit = _Cubit(database);
    addTearDown(cubit.close);
    cubit.emit(
      DistingState.synchronized(
        disting: manager,
        distingVersion: 'v1.21.0beta',
        firmwareVersion: FirmwareVersion('v1.21.0beta'),
        deviceIoProfile: namesRead
            ? _extended.withBusNames(_deviceNames(custom))
            : _extended,
        presetName: 'Drums',
        algorithms: const [],
        slots: [_slot(custom)],
        unitStrings: const [],
        offline: offline,
      ),
    );
  }

  DistingStateSynchronized synced() => cubit.state as DistingStateSynchronized;

  void deviceReports(Map<int, String> custom) {
    when(() => manager.requestBusNames())
        .thenAnswer((_) async => _deviceNames(custom));
  }

  test('a rename shows what the module stored, not what was typed', () async {
    start();
    deviceReports({21: 'Kick'});

    final result = await cubit.renameBus(21, 'Kick   ');

    expect(result, isA<BusNameEditApplied>());
    expect((result as BusNameEditApplied).storedLabel(21), 'Kick');
    expect(synced().deviceIoProfile.customBusNames, {21: 'Kick'});
    verifyInOrder([
      () => manager.setBusName(21, 'Kick   '),
      () => manager.requestBusNames(),
    ]);
  });

  test('a duplicate name is sent and kept as the module reports it', () async {
    start();
    deviceReports({21: 'Input 2'});

    final result = await cubit.renameBus(21, 'Input 2');

    expect(result, isA<BusNameEditApplied>());
    expect(synced().deviceIoProfile.labelForBus(21), 'Input 2');
    expect(synced().deviceIoProfile.labelForBus(2), 'Input 2');
  });

  test('a reset sends a blank name and shows the default again', () async {
    start(custom: {21: 'Kick'});
    deviceReports({});

    final result = await cubit.resetBusName(21);

    expect(result, isA<BusNameEditApplied>());
    expect(synced().deviceIoProfile.hasCustomBusNames, isFalse);
    expect(synced().deviceIoProfile.labelForBus(21), 'Aux 1');
    verify(() => manager.setBusName(21, '')).called(1);
  });

  test('reset all writes each customised bus, then reads once', () async {
    start(custom: {3: 'Kick', 21: 'Snare', 40: 'Hats'});
    deviceReports({});

    final result = await cubit.resetAllBusNames();

    expect(result, isA<BusNameEditApplied>());
    expect((result as BusNameEditApplied).buses, [3, 21, 40]);
    verifyInOrder([
      () => manager.setBusName(3, ''),
      () => manager.setBusName(21, ''),
      () => manager.setBusName(40, ''),
      () => manager.requestBusNames(),
    ]);
    verifyNoMoreInteractions(manager);
    expect(synced().deviceIoProfile.hasCustomBusNames, isFalse);
  });

  test('reset all with nothing customised sends nothing', () async {
    start();

    final result = await cubit.resetAllBusNames();

    expect(result, isA<BusNameEditApplied>());
    expect((result as BusNameEditApplied).written, isFalse);
    verifyNever(() => manager.setBusName(any(), any()));
    verifyNever(() => manager.requestBusNames());
  });

  group('when the read-back gets no answer', () {
    for (final (description, answer)
        in <(String, Future<List<String>?> Function())>[
          ('no reply', () async => null),
          ('an error', () async => throw StateError('timeout')),
        ]) {
      test('$description leaves the names and reports an error', () async {
        start(custom: {22: 'Bass'});
        when(() => manager.requestBusNames()).thenAnswer((_) => answer());
        final before = synced().deviceIoProfile;

        final result = await cubit.renameBus(21, 'Kick');

        expect(result, isA<BusNameEditFailed>());
        expect((result as BusNameEditFailed).written, isTrue);
        expect(result.message, contains('could not be confirmed'));
        expect(synced().deviceIoProfile, before);
        expect(synced().slots.single.enums[0].values[21], 'Aux 1');
        expect(synced().isDirty, isTrue);
      });
    }
  });

  test('the cached bus enum strings take the stored name', () async {
    start(custom: {22: 'Bass'});
    deviceReports({21: 'Kick'});

    await cubit.renameBus(21, 'Kick');

    final enums = synced().slots.single.enums;
    expect(enums[0].values[21], 'Kick');
    expect(enums[0].values[22], 'Aux 2');
    expect(enums[0].values[20], 'Output 8');
    expect(enums[1].values, ['Off', 'On']);
    verifyNever(() => manager.requestParameterEnumStrings(any(), any()));
  });

  test('a rename marks the preset as changed', () async {
    start();
    expect(synced().isDirty, isFalse);
    deviceReports({21: 'Kick'});

    await cubit.renameBus(21, 'Kick');

    expect(synced().isDirty, isTrue);
  });

  test('an unchanged name sends nothing and leaves the preset clean', () async {
    start(custom: {21: 'Kick'});

    final kept = await cubit.renameBus(21, 'Kick ');
    final blank = await cubit.resetBusName(1);

    expect(kept, isA<BusNameEditApplied>());
    expect((kept as BusNameEditApplied).written, isFalse);
    expect((blank as BusNameEditApplied).written, isFalse);
    expect(synced().isDirty, isFalse);
    verifyNever(() => manager.setBusName(any(), any()));
  });

  group('refuses without sending', () {
    test('when the names were never read from the module', () async {
      start(namesRead: false);

      final result = await cubit.renameBus(21, 'Kick');

      expect(result, isA<BusNameEditFailed>());
      expect('$result', contains('1.21'));
      verifyNever(() => manager.setBusName(any(), any()));
    });

    test('when offline', () async {
      start(offline: true);

      expect(await cubit.renameBus(21, 'Kick'), isA<BusNameEditFailed>());
      verifyNever(() => manager.setBusName(any(), any()));
    });

    test('a bus outside the profile and an invalid name', () async {
      start();

      expect(await cubit.renameBus(65, 'Kick'), isA<BusNameEditFailed>());
      expect(await cubit.renameBus(0, 'Kick'), isA<BusNameEditFailed>());
      expect(
        '${await cubit.renameBus(21, 'Twelve chars')}',
        contains('at most 11'),
      );
      expect(
        '${await cubit.renameBus(21, 'Kické')}',
        contains('printable ASCII'),
      );
      verifyNever(() => manager.setBusName(any(), any()));
    });

    test('and reports the manager\'s refusal without reading', () async {
      start();
      when(() => manager.setBusName(any(), any())).thenThrow(
        const BusNameRefused(
          BusNameRefusalReason.unsupported,
          'Bus names need firmware 1.21 or later.',
        ),
      );

      final result = await cubit.renameBus(21, 'Kick');

      expect('$result', 'Bus names need firmware 1.21 or later.');
      expect((result as BusNameEditFailed).written, isFalse);
      expect(synced().isDirty, isFalse);
      verifyNever(() => manager.requestBusNames());
    });
  });

  test('edits run one at a time, each read back after its write', () async {
    start();
    final reads = [
      _deviceNames({21: 'Kick'}),
      _deviceNames({21: 'Kick', 22: 'Snare'}),
    ];
    when(() => manager.requestBusNames())
        .thenAnswer((_) async => reads.removeAt(0));

    await Future.wait([
      cubit.renameBus(21, 'Kick'),
      cubit.renameBus(22, 'Snare'),
    ]);

    verifyInOrder([
      () => manager.setBusName(21, 'Kick'),
      () => manager.requestBusNames(),
      () => manager.setBusName(22, 'Snare'),
      () => manager.requestBusNames(),
    ]);
    expect(synced().deviceIoProfile.customBusNames, {21: 'Kick', 22: 'Snare'});
  });

  test('a bus enum rewrite never touches a non-bus enum', () async {
    start(custom: {22: 'Triangle'});
    deviceReports({22: 'Bass'});

    await cubit.renameBus(22, 'Bass');

    final enums = synced().slots.single.enums;
    expect(enums[0].values[22], 'Bass');
    expect(enums[2].values[22], 'Triangle');
  });

  test('typing a bus\'s own default name changes nothing', () async {
    start();

    final result = await cubit.renameBus(21, 'Aux 1 ');

    expect((result as BusNameEditApplied).written, isFalse);
    expect(synced().isDirty, isFalse);
    verifyNever(() => manager.setBusName(any(), any()));
    verifyNever(() => manager.requestBusNames());
  });

  test('a write the module ignored leaves the preset clean', () async {
    start(custom: {21: 'Kick'});
    deviceReports({21: 'Kick'});

    final result = await cubit.renameBus(21, 'Snare');

    expect(result, isA<BusNameEditApplied>());
    expect(synced().deviceIoProfile.customBusNames, {21: 'Kick'});
    expect(synced().isDirty, isFalse);
  });

  group('when the preset is replaced during an edit', () {
    late Completer<List<String>?> readBack;

    void readBackWaits({Map<int, String> newPreset = const {}}) {
      readBack = Completer<List<String>?>();
      final answers = <Future<List<String>?>>[
        readBack.future,
        Future.value(_deviceNames(newPreset)),
      ];
      when(() => manager.requestBusNames())
          .thenAnswer((_) => answers.removeAt(0));
    }

    Matcher presetChanged = isA<BusNameEditFailed>().having(
      (f) => f.message,
      'message',
      contains('preset changed'),
    );

    test('the old preset\'s read-back is not applied to the new one', () async {
      start();
      readBackWaits(newPreset: {22: 'Bass'});
      final edit = cubit.renameBus(21, 'Kick');
      await pumpEventQueue();

      await cubit.newPreset();
      readBack.complete(_deviceNames({21: 'Kick'}));

      expect(await edit, presetChanged);
      expect(synced().presetName, 'Init');
      expect(synced().deviceIoProfile.customBusNames, {22: 'Bass'});
      expect(synced().isDirty, isFalse);
    });

    test('a read-back with no reply does not dirty the new preset', () async {
      start();
      readBackWaits();
      final edit = cubit.renameBus(21, 'Kick');
      await pumpEventQueue();

      await cubit.newPreset();
      readBack.complete(null);

      expect(await edit, presetChanged);
      expect(synced().isDirty, isFalse);
    });

    test('loading a preset file overtakes the edit', () async {
      start();
      readBackWaits();
      when(() => manager.requestFileDownload(any()))
          .thenAnswer((_) async => null);
      when(() => manager.requestLoadPreset(any(), any()))
          .thenAnswer((_) => Completer<void>().future);
      final edit = cubit.renameBus(21, 'Kick');
      await pumpEventQueue();

      unawaited(cubit.loadPreset('/presets/Next.json', false));
      await pumpEventQueue();
      readBack.complete(_deviceNames({21: 'Kick'}));

      expect(await edit, presetChanged);
    });

    test('a refresh also overtakes the edit', () async {
      start();
      readBackWaits();
      final edit = cubit.renameBus(21, 'Kick');
      await pumpEventQueue();

      await cubit.refresh();
      readBack.complete(_deviceNames({21: 'Kick'}));

      expect(await edit, presetChanged);
      expect(synced().deviceIoProfile.hasCustomBusNames, isFalse);
      expect(synced().isDirty, isFalse);
    });

    test('reset all stops sending blank names', () async {
      start(custom: {1: 'Mic', 21: 'Kick', 22: 'Bass'});
      deviceReports({});
      final firstWrite = Completer<void>();
      when(() => manager.setBusName(1, ''))
          .thenAnswer((_) => firstWrite.future);
      final edit = cubit.resetAllBusNames();
      await pumpEventQueue();

      final replaced = cubit.newPreset();
      firstWrite.complete();
      await replaced;

      expect(await edit, presetChanged);
      verify(() => manager.setBusName(1, '')).called(1);
      verifyNever(() => manager.setBusName(21, any()));
      verifyNever(() => manager.setBusName(22, any()));
      expect(synced().isDirty, isFalse);
    });
  });

  test('an edit that finishes after close changes nothing', () async {
    start();
    final readBack = Completer<List<String>?>();
    when(() => manager.requestBusNames()).thenAnswer((_) => readBack.future);
    final edit = cubit.renameBus(21, 'Kick');
    await pumpEventQueue();

    await cubit.close();
    readBack.complete(_deviceNames({21: 'Kick'}));

    expect(await edit, isA<BusNameEditFailed>());
  });
}
