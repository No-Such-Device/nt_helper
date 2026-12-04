import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nt_helper/cubit/disting_cubit.dart';
import 'package:nt_helper/db/database.dart';
import 'package:nt_helper/db/daos/metadata_dao.dart';
import 'package:nt_helper/domain/disting_nt_sysex.dart';
import 'package:nt_helper/domain/i_disting_midi_manager.dart';
import 'package:nt_helper/models/firmware_version.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../test_helpers/mock_midi_command.dart';
import '../test_helpers/grouped_audio_routing_fixture.dart';

class _Database extends Mock implements AppDatabase {}

class _Metadata extends Mock implements MetadataDao {}

class _Manager extends Mock implements IDistingMidiManager {}

AlgorithmInfo _info(String guid, {int index = 0}) => AlgorithmInfo(
  algorithmIndex: index,
  guid: guid,
  name: guid,
  specifications: const [],
);
DistingStateSynchronized _state(
  IDistingMidiManager manager, {
  List<AlgorithmInfo>? algorithms,
  String version = '1.13.0',
  bool offline = false,
  bool demo = false,
}) => DistingStateSynchronized(
  disting: manager,
  distingVersion: version,
  firmwareVersion: FirmwareVersion(version),
  presetName: 'Untouched',
  algorithms: algorithms ?? [_info('oldx')],
  slots: const [],
  unitStrings: const [],
  offline: offline,
  demo: demo,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Metadata metadata;
  late _Manager manager;
  late DistingCubit cubit;
  setUpAll(() => registerFallbackValue(<AlgorithmInfo>[]));
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    final database = _Database();
    metadata = _Metadata();
    manager = _Manager();
    when(() => database.metadataDao).thenReturn(metadata);
    when(() => manager.requestRescanPlugins()).thenAnswer((_) async {});
    when(() => manager.requestNumberOfAlgorithms()).thenAnswer((_) async => 1);
    when(() => manager.requestAlgorithmInfo(0))
        .thenAnswer((_) async => _info('newx'));
    cubit = DistingCubit(
      database,
      midiCommand: MockMidiCommand(),
      pacingDelay: (_) async {},
    );
    cubit.emit(_state(manager));
  });
  tearDown(() async => await cubit.close());

  for (final catalogPhase in ['pending', 'complete', 'error']) {
    test(
      'full preset refresh survives catalog $catalogPhase transitions',
      () async {
        cubit.emit(_state(manager, version: '1.12.0'));
        final count = Completer<int?>();
        final units = Completer<List<String>?>();
        final unitsStarted = Completer<void>();
        when(() => manager.requestNumberOfAlgorithms())
            .thenAnswer((_) => count.future);
        when(() => manager.requestNumAlgorithmsInPreset())
            .thenAnswer((_) async => 0);
        when(() => manager.requestVersionString())
            .thenAnswer((_) async => '1.12.0');
        when(() => manager.requestPresetName()).thenAnswer((_) async => 'New');
        when(() => manager.requestUnitStrings()).thenAnswer((_) {
          unitsStarted.complete();
          return units.future;
        });
        final committed = Completer<DistingStateSynchronized>();
        final subscription = cubit.stream.listen((state) {
          if (state is DistingStateSynchronized &&
              state.presetName == 'New' &&
              !committed.isCompleted) {
            committed.complete(state);
          }
        });
        addTearDown(subscription.cancel);
        final refreshing = cubit.refresh(fullRefresh: true);
        await unitsStarted.future;
        final reading = cubit.refreshAlgorithms();
        expect(
          (cubit.state as DistingStateSynchronized).algorithmLibraryLoading,
          isTrue,
        );
        if (catalogPhase == 'complete') {
          count.complete(1);
          await reading;
        } else if (catalogPhase == 'error') {
          final failed = expectLater(reading, throwsStateError);
          count.complete(null);
          await failed;
          when(() => manager.requestNumberOfAlgorithms())
              .thenAnswer((_) async => 1);
        }
        final beforeCommit = cubit.state as DistingStateSynchronized;
        units.complete(['unit']);
        await refreshing;
        expect((cubit.state as DistingStateSynchronized).presetName, 'New');
        final state = await committed.future;
        expect(state.presetName, 'New');
        expect(state.unitStrings, ['unit']);
        expect(state.distingVersion, '1.12.0');
        expect(state.algorithms, beforeCommit.algorithms);
        expect(
          state.algorithmLibraryLoading,
          beforeCommit.algorithmLibraryLoading,
        );
        expect(state.algorithmLibraryError, beforeCommit.algorithmLibraryError);
        if (catalogPhase == 'pending') {
          expect(state.algorithms.single.guid, 'oldx');
          expect(state.algorithmLibraryLoading, isTrue);
          count.complete(1);
          await reading;
        } else if (catalogPhase == 'complete') {
          expect(state.algorithms.single.guid, 'newx');
          expect(state.algorithmLibraryLoading, isFalse);
        } else {
          expect(state.algorithms.single.guid, 'oldx');
          expect(state.algorithmLibraryError, contains('Could not refresh'));
        }
        if (cubit.isAlgorithmLibraryLoading) await cubit.refreshAlgorithms();
      },
    );
  }
  for (final replacement in [
    'preset',
    'slot',
    'dirty',
    'manager',
    'connected',
    'same manager reconnect',
    'offline',
    'demo',
  ]) {
    test(
      'full preset refresh is still fenced by $replacement replacement',
      () async {
        final starting = _state(manager, version: '1.12.0');
        cubit.emit(starting);
        final units = Completer<List<String>?>();
        final unitsStarted = Completer<void>();
        when(() => manager.requestNumAlgorithmsInPreset())
            .thenAnswer((_) async => 0);
        when(() => manager.requestVersionString())
            .thenAnswer((_) async => '1.12.0');
        when(() => manager.requestPresetName())
            .thenAnswer((_) async => 'Stale');
        when(() => manager.requestUnitStrings()).thenAnswer((_) {
          unitsStarted.complete();
          return units.future;
        });
        final refreshing = cubit.refresh(fullRefresh: true);
        await unitsStarted.future;
        final DistingState next = switch (replacement) {
          'preset' => starting.copyWith(presetName: 'Replacement'),
          'dirty' => starting.copyWith(isDirty: true),
          'slot' => starting.copyWith(slots: [groupedAudioSlot()]),
          'manager' => _state(_Manager()),
          'connected' => DistingState.connected(disting: manager),
          'offline' => starting.copyWith(offline: true),
          'same manager reconnect' => starting.copyWith(),
          _ => starting.copyWith(demo: true),
        };
        if (replacement == 'same manager reconnect') {
          cubit.emit(DistingState.connected(disting: manager));
        }
        cubit.emit(next);
        units.complete([]);
        await refreshing;
        expect(cubit.state, same(next));
        verifyNever(() => manager.requestNumberOfAlgorithms());
      },
    );
  }

  for (final guid in ['newx', 'NEWX']) {
    test(
      'equal-length $guid publishes atomically bypassing count/TTL cache',
      () async {
        when(
          () => metadata.getAlgorithmInfoCache(
            2,
            cacheFreshnessDays: any(named: 'cacheFreshnessDays'),
          ),
        ).thenAnswer((_) async => [_info('oldx'), _info('OLDY', index: 1)]);
        when(() => manager.requestNumberOfAlgorithms())
            .thenAnswer((_) async => 2);
        when(() => manager.requestAlgorithmInfo(0))
            .thenAnswer((_) async => _info(guid));
        when(() => manager.requestAlgorithmInfo(1))
            .thenAnswer((_) async => _info('fact', index: 1));
        cubit.emit(
          _state(manager, algorithms: [_info('oldx'), _info('OLDY', index: 1)]),
        );
        final seen = <List<String>>[];
        final sub = cubit.stream.listen((s) {
          if (s is DistingStateSynchronized) {
            seen.add(s.algorithms.map((a) => a.guid).toList());
          }
        });
        await cubit.refreshAlgorithms();
        expect(
          (cubit.state as DistingStateSynchronized).algorithms.map(
            (a) => a.guid,
          ),
          [guid, 'fact'],
        );
        expect(seen.every((a) => a.length == 2), isTrue);
        expect(
          (cubit.state as DistingStateSynchronized).presetName,
          'Untouched',
        );
        verify(() => manager.requestRescanPlugins()).called(1);
        verify(() => manager.requestAlgorithmInfo(0)).called(2);
        verifyNever(
          () => metadata.getAlgorithmInfoCache(
            any(),
            cacheFreshnessDays: any(named: 'cacheFreshnessDays'),
          ),
        );
        verifyNever(() => metadata.saveAlgorithmInfoCache(any(), any()));
        verifyNever(() => metadata.invalidateAlgorithmInfoCache());
        await sub.cancel();
      },
    );
  }
  test('single-flight awaits rescan and full settled catalog', () async {
    final rescan = Completer<void>();
    final count = Completer<int?>();
    final info = Completer<AlgorithmInfo?>();
    final counted = Completer<void>();
    final queried = Completer<void>();
    when(() => manager.requestRescanPlugins()).thenAnswer((_) => rescan.future);
    when(() => manager.requestNumberOfAlgorithms()).thenAnswer((_) {
      if (!counted.isCompleted) counted.complete();
      return count.future;
    });
    when(() => manager.requestAlgorithmInfo(0)).thenAnswer((_) {
      if (!queried.isCompleted) queried.complete();
      return info.future;
    });
    var complete = false;
    final first = cubit.refreshAlgorithms().then((_) => complete = true);
    final second = cubit.rescanPlugins();
    expect(cubit.isAlgorithmLibraryLoading, isTrue);
    verifyNever(() => manager.requestNumberOfAlgorithms());
    rescan.complete();
    await counted.future;
    expect(complete, isFalse);
    count.complete(1);
    await queried.future;
    expect(complete, isFalse);
    expect(
      (cubit.state as DistingStateSynchronized).algorithms.single.guid,
      'oldx',
    );
    info.complete(_info('newx'));
    await Future.wait([first, second]);
    expect(complete, isTrue);
    expect(cubit.isAlgorithmLibraryLoading, isFalse);
    verify(() => manager.requestRescanPlugins()).called(1);
  });
  test('manual refresh queued behind startup fresh read still rescans exactly once', () async {
    cubit.emit(_state(manager, algorithms: []));
    final gate = Completer<int?>();
    final reading = Completer<void>();
    var scanned = false;
    when(() => manager.requestPresetName())
        .thenAnswer((_) async => 'Untouched');
    when(() => manager.requestNumAlgorithmsInPreset())
        .thenAnswer((_) async => 0);
    when(() => manager.requestNumberOfAlgorithms()).thenAnswer((_) {
      if (!reading.isCompleted) reading.complete();
      return gate.future;
    });
    when(() => manager.requestRescanPlugins()).thenAnswer((_) async {
      scanned = true;
    });
    when(() => manager.requestAlgorithmInfo(0))
        .thenAnswer((_) async => _info(scanned ? 'newx' : 'oldx'));
    await cubit.refresh();
    await reading.future;
    final first = cubit.refreshAlgorithms();
    final second = cubit.refreshAlgorithms();
    verifyNever(() => manager.requestRescanPlugins());
    gate.complete(1);
    await Future.wait([first, second]);
    verify(() => manager.requestRescanPlugins()).called(1);
    expect(
      (cubit.state as DistingStateSynchronized).algorithms.single.guid,
      'newx',
    );
  });

  test(
    'ACK plus changing same-count data awaits matching fresh snapshots',
    () async {
      var reads = 0;
      when(() => manager.requestAlgorithmInfo(0))
          .thenAnswer((_) async => _info(reads++ == 0 ? 'oldx' : 'newx'));
      await cubit.refreshAlgorithms();
      expect(
        (cubit.state as DistingStateSynchronized).algorithms.single.guid,
        'newx',
      );
      expect(reads, 3);
      verify(() => manager.requestRescanPlugins()).called(1);
    },
  );
  for (final failure in [
    'null count',
    'partial',
    'wrong index',
    'exception',
    'end count',
    'unstable',
    'rescan',
  ]) {
    test('$failure preserves good list and reports error', () async {
      switch (failure) {
        case 'null count':
          when(() => manager.requestNumberOfAlgorithms())
              .thenAnswer((_) async => null);
        case 'partial':
          when(() => manager.requestNumberOfAlgorithms())
              .thenAnswer((_) async => 2);
          when(() => manager.requestAlgorithmInfo(1))
              .thenAnswer((_) async => null);
        case 'wrong index':
          when(() => manager.requestAlgorithmInfo(0))
              .thenAnswer((_) async => _info('newx', index: 1));
        case 'exception':
          when(() => manager.requestAlgorithmInfo(0))
              .thenThrow(StateError('read failed'));
        case 'end count':
          var reads = 0;
          when(() => manager.requestNumberOfAlgorithms())
              .thenAnswer((_) async => reads++ == 0 ? 1 : null);
        case 'unstable':
          var reads = 0;
          when(() => manager.requestAlgorithmInfo(0))
              .thenAnswer((_) async => _info('new${reads++}'));
        case 'rescan':
          when(() => manager.requestRescanPlugins())
              .thenThrow(StateError('scan failed'));
      }
      await expectLater(cubit.refreshAlgorithms(), throwsA(anything));
      final state = cubit.state as DistingStateSynchronized;
      expect(state.algorithms.single.guid, 'oldx');
      expect(state.algorithmLibraryLoading, isFalse);
      expect(state.algorithmLibraryError, contains('Could not refresh'));
      expect(cubit.isAlgorithmLibraryLoading, isFalse);
      verify(() => manager.requestRescanPlugins()).called(1);
      if (failure == 'rescan') {
        verifyNever(() => manager.requestNumberOfAlgorithms());
      }
    });
  }
  test('valid zero is a complete catalog', () async {
    when(() => manager.requestNumberOfAlgorithms()).thenAnswer((_) async => 0);
    await cubit.refreshAlgorithms();
    expect((cubit.state as DistingStateSynchronized).algorithms, isEmpty);
    expect(
      (cubit.state as DistingStateSynchronized).algorithmLibraryError,
      isNull,
    );
    verifyNever(() => manager.requestAlgorithmInfo(any()));
  });
  test('old manager cannot publish or release newer session lock', () async {
    final oldCount = Completer<int?>();
    final counted = Completer<void>();
    when(() => manager.requestNumberOfAlgorithms()).thenAnswer((_) {
      if (!counted.isCompleted) counted.complete();
      return oldCount.future;
    });
    final oldResult = expectLater(cubit.refreshAlgorithms(), throwsStateError);
    await counted.future;
    final other = _Manager();
    final newCount = Completer<int?>();
    when(() => other.requestRescanPlugins()).thenAnswer((_) async {});
    when(() => other.requestNumberOfAlgorithms())
        .thenAnswer((_) => newCount.future);
    when(() => other.requestAlgorithmInfo(0))
        .thenAnswer((_) async => _info('devb'));
    cubit.emit(_state(other, algorithms: [_info('keep')]));
    final newResult = cubit.refreshAlgorithms();
    await oldResult;
    oldCount.complete(1);
    expect(cubit.isAlgorithmLibraryLoading, isTrue);
    expect(
      (cubit.state as DistingStateSynchronized).algorithms.single.guid,
      'keep',
    );
    newCount.complete(1);
    await newResult;
    expect(
      (cubit.state as DistingStateSynchronized).algorithms.single.guid,
      'devb',
    );
    verifyNever(() => manager.requestAlgorithmInfo(any()));
    verifyNever(() => metadata.saveAlgorithmInfoCache(any(), any()));
  });
  test(
    'disconnect cancels bounded wait even if same manager reconnects',
    () async {
      final read = Completer<int?>();
      final started = Completer<void>();
      when(() => manager.requestNumberOfAlgorithms()).thenAnswer((_) {
        started.complete();
        return read.future;
      });
      final result = expectLater(cubit.refreshAlgorithms(), throwsStateError);
      await started.future;
      cubit.emit(const DistingState.initial());
      cubit.emit(_state(manager, algorithms: [_info('keep')]));
      await result;
      expect(cubit.isAlgorithmLibraryLoading, isFalse);
      read.complete(1);
      expect(
        (cubit.state as DistingStateSynchronized).algorithms.single.guid,
        'keep',
      );
      verifyNever(() => manager.requestAlgorithmInfo(any()));
    },
  );
  test('timeout is finite and retains previous list', () {
    fakeAsync((async) {
      when(() => manager.requestNumberOfAlgorithms())
          .thenAnswer((_) => Completer<int?>().future);
      Object? error;
      cubit.refreshAlgorithms().catchError((Object e) {
        error = e;
      });
      async.elapse(const Duration(minutes: 11));
      expect(error, isA<TimeoutException>());
      expect(cubit.isAlgorithmLibraryLoading, isFalse);
      expect(
        (cubit.state as DistingStateSynchronized).algorithms.single.guid,
        'oldx',
      );
    });
  });
  for (final version in [
    '1.12.9',
    'unknown 1.13',
    '',
    '1.13',
    '1.13beta1',
    'v1.13.0-beta.2',
    '1.20\n2026-11-01',
  ]) {
    test('firmware "$version" gates scan and always fresh-fetches', () async {
      cubit.emit(_state(manager, version: version));
      await cubit.refreshAlgorithms();
      if (FirmwareVersion(version).hasPluginRescan) {
        verify(() => manager.requestRescanPlugins()).called(1);
      } else {
        verifyNever(() => manager.requestRescanPlugins());
        verify(() => manager.requestAlgorithmInfo(0)).called(1);
      }
      expect(
        (cubit.state as DistingStateSynchronized).algorithms.single.guid,
        'newx',
      );
    });
  }
  for (final demo in [true, false]) {
    test('${demo ? 'demo' : 'offline'} sends no hardware requests', () async {
      cubit.emit(_state(manager, demo: demo, offline: !demo));
      await expectLater(cubit.refreshAlgorithms(), throwsStateError);
      verifyNever(() => manager.requestRescanPlugins());
      verifyNever(() => manager.requestNumberOfAlgorithms());
      expect(
        (cubit.state as DistingStateSynchronized).algorithms.single.guid,
        'oldx',
      );
    });
  }
}
