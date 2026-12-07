import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nt_helper/cubit/disting_cubit.dart';
import 'package:nt_helper/db/daos/metadata_dao.dart';
import 'package:nt_helper/db/database.dart';
import 'package:nt_helper/domain/disting_nt_sysex.dart';
import 'package:nt_helper/domain/i_disting_midi_manager.dart';
import 'package:nt_helper/models/device_io_profile.dart';
import 'package:nt_helper/models/firmware_version.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../test_helpers/mock_midi_command.dart';

class _Database extends Mock implements AppDatabase {}

class _Metadata extends Mock implements MetadataDao {}

class _Manager extends Mock implements IDistingMidiManager, BusNamesReader {}

class _Cubit extends DistingCubit {
  _Cubit(super.database)
    : super(midiCommand: MockMidiCommand(), pacingDelay: (_) async {});

  @override
  Future<List<Slot>> fetchSlots(
    int count,
    IDistingMidiManager manager, {
    bool Function(int completed, int total)? onSlotProgress,
    bool requireComplete = false,
    PresetSlotRead? sync,
  }) async => const [];

  @override
  Future<void> checkForFirmwareUpdate() async {}
}

List<String> _deviceNames(Map<int, String> custom) => [
  for (final bus in DeviceIoProfile.distingExtended.buses)
    custom[bus] ?? DeviceIoProfile.distingExtended.labelForBus(bus)!,
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => registerFallbackValue(<AlgorithmInfo>[]));
  setUp(() => SharedPreferences.setMockInitialValues({}));

  late _Manager manager;
  late _Cubit cubit;

  void start(String firmware) {
    final database = _Database();
    final metadata = _Metadata();
    manager = _Manager();
    when(() => database.metadataDao).thenReturn(metadata);
    when(() => metadata.hasCachedAlgorithms()).thenAnswer((_) async => false);
    when(
      () => metadata.getAlgorithmInfoCache(
        any(),
        cacheFreshnessDays: any(named: 'cacheFreshnessDays'),
      ),
    ).thenAnswer((_) async => null);
    when(() => metadata.saveAlgorithmInfoCache(any(), any()))
        .thenAnswer((_) async {});
    when(() => manager.requestNumberOfAlgorithms()).thenAnswer((_) async => 0);
    when(() => manager.requestNumAlgorithmsInPreset())
        .thenAnswer((_) async => 0);
    when(() => manager.requestVersionString())
        .thenAnswer((_) async => firmware);
    when(() => manager.requestPresetName()).thenAnswer((_) async => 'Drums');
    when(() => manager.requestUnitStrings()).thenAnswer((_) async => []);
    when(() => manager.requestPerfPageItem(any()))
        .thenAnswer((_) async => null);
    when(() => manager.requestNewPreset()).thenAnswer((_) async {});
    cubit = _Cubit(database);
    addTearDown(cubit.close);
    cubit.emit(
      DistingState.synchronized(
        disting: manager,
        distingVersion: firmware,
        firmwareVersion: FirmwareVersion(firmware),
        presetName: 'Drums',
        algorithms: const [],
        slots: const [],
        unitStrings: const [],
      ),
    );
  }

  DistingStateSynchronized synced() {
    final state = cubit.state;
    expect(state, isA<DistingStateSynchronized>());
    return state as DistingStateSynchronized;
  }

  test('a 1.21 sync loads the preset bus names', () async {
    start('v1.21.0beta');
    when(() => manager.requestBusNames())
        .thenAnswer((_) async => _deviceNames({21: 'Kick'}));

    await cubit.refresh(fullRefresh: true);

    expect(synced().loading, isFalse);
    expect(synced().deviceIoProfile.customBusNames, {21: 'Kick'});
    expect(synced().deviceIoProfile.labelForBus(21), 'Kick');
    verify(() => manager.requestBusNames()).called(1);
  });

  test('a sync without names, as on 1.20, keeps default labels', () async {
    start('1.20.0');
    when(() => manager.requestBusNames()).thenAnswer((_) async => null);

    await cubit.refresh(fullRefresh: true);

    expect(synced().loading, isFalse);
    expect(synced().deviceIoProfile, DeviceIoProfile.distingExtended);
  });

  test('a failed bus names read leaves the sync successful', () async {
    start('v1.21.0beta');
    when(() => manager.requestBusNames())
        .thenAnswer((_) async => throw StateError('no reply'));

    await cubit.refresh(fullRefresh: true);

    expect(synced().loading, isFalse);
    expect(synced().presetName, 'Drums');
    expect(synced().deviceIoProfile.hasCustomBusNames, isFalse);
  });

  test('a new preset replaces the previous preset\'s names', () async {
    start('v1.21.0beta');
    when(() => manager.requestBusNames())
        .thenAnswer((_) async => _deviceNames({21: 'Kick'}));
    await cubit.refresh(fullRefresh: true);
    expect(synced().deviceIoProfile.customBusNames, {21: 'Kick'});

    when(() => manager.requestBusNames())
        .thenAnswer((_) async => _deviceNames({22: 'Bass'}));
    await cubit.newPreset();

    expect(synced().loading, isFalse);
    expect(synced().deviceIoProfile.customBusNames, {22: 'Bass'});
    verify(() => manager.requestNewPreset()).called(1);
  });

  test('a refresh that gets no answer keeps the names it had', () async {
    start('v1.21.0beta');
    when(() => manager.requestBusNames())
        .thenAnswer((_) async => _deviceNames({21: 'Kick'}));
    await cubit.refresh(fullRefresh: true);

    // As on a manager that cannot learn its firmware version.
    when(() => manager.requestBusNames()).thenAnswer((_) async => null);
    await cubit.refresh();
    expect(synced().loading, isFalse);
    expect(synced().deviceIoProfile.customBusNames, {21: 'Kick'});

    when(() => manager.requestBusNames())
        .thenAnswer((_) async => throw StateError('no reply'));
    await cubit.refresh();
    expect(synced().loading, isFalse);
    expect(synced().deviceIoProfile.customBusNames, {21: 'Kick'});
  });

  test('a refresh that reads names without customs clears them', () async {
    start('v1.21.0beta');
    when(() => manager.requestBusNames())
        .thenAnswer((_) async => _deviceNames({21: 'Kick'}));
    await cubit.refresh(fullRefresh: true);

    when(() => manager.requestBusNames())
        .thenAnswer((_) async => _deviceNames({}));
    await cubit.refresh();

    expect(synced().deviceIoProfile.hasCustomBusNames, isFalse);
  });
}
