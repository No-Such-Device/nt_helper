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

const _extended = DeviceIoProfile.distingExtended;

List<String> _deviceNames(Map<int, String> custom) => [
  for (final bus in _extended.buses)
    custom[bus] ?? _extended.defaultLabelForBus(bus)!,
];

/// A bus parameter whose enum strings list "None" then every bus by name,
/// and an unrelated enum parameter.
Slot _slot(Map<int, String> custom) => Slot(
  algorithm: Algorithm(algorithmIndex: 0, guid: 'mix2', name: 'Mixer'),
  routing: RoutingInfo.filler(),
  pages: ParameterPages(algorithmIndex: 0, pages: const []),
  parameters: const [],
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
  ],
  mappings: const [],
  valueStrings: const [],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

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
    cubit = DistingCubit(database, midiCommand: MockMidiCommand());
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
}
