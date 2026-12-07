import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nt_helper/cubit/disting_cubit.dart';
import 'package:nt_helper/db/daos/metadata_dao.dart';
import 'package:nt_helper/db/database.dart';
import 'package:nt_helper/domain/i_disting_midi_manager.dart';
import 'package:nt_helper/models/firmware_version.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../test_helpers/mock_midi_command.dart';

class _Database extends Mock implements AppDatabase {}

class _Metadata extends Mock implements MetadataDao {}

class _LiveManager extends Mock
    implements IDistingMidiManager, UsbMassStorageSwitch {}

class _PlainManager extends Mock implements IDistingMidiManager {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  DistingCubit start(IDistingMidiManager manager) {
    final database = _Database();
    when(() => database.metadataDao).thenReturn(_Metadata());
    final cubit = DistingCubit(database, midiCommand: MockMidiCommand());
    addTearDown(cubit.close);
    cubit.emit(
      DistingState.synchronized(
        disting: manager,
        distingVersion: 'v1.21.0beta',
        firmwareVersion: FirmwareVersion('v1.21.0beta'),
        presetName: 'Drums',
        algorithms: const [],
        slots: const [],
        unitStrings: const [],
      ),
    );
    return cubit;
  }

  test('asks the live manager once and returns that connection', () async {
    final manager = _LiveManager();
    when(() => manager.requestUsbMassStorage()).thenAnswer((_) async {});
    final cubit = start(manager);

    expect(await cubit.enterUsbMassStorageMode(), same(manager));

    verify(() => manager.requestUsbMassStorage()).called(1);
    verifyNoMoreInteractions(manager);
    expect(cubit.state, isA<DistingStateSynchronized>());
  });

  test('passes on a refusal from the manager', () async {
    final manager = _LiveManager();
    when(() => manager.requestUsbMassStorage()).thenThrow(
      const UsbMassStorageRefused(
        UsbMassStorageRefusalReason.sdCardBusy,
        'The SD card is in use.',
      ),
    );
    final cubit = start(manager);

    await expectLater(
      cubit.enterUsbMassStorageMode(),
      throwsA(isA<UsbMassStorageRefused>()),
    );
  });

  test('a manager without the capability is refused', () async {
    final manager = _PlainManager();
    final cubit = start(manager);

    await expectLater(
      cubit.enterUsbMassStorageMode(),
      throwsA(isA<UsbMassStorageRefused>()),
    );
    verifyZeroInteractions(manager);
  });
}
