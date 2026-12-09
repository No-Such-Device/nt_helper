import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_midi_command/flutter_midi_command.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nt_helper/cubit/disting_cubit.dart';
import 'package:nt_helper/db/daos/metadata_dao.dart';
import 'package:nt_helper/db/database.dart';
import 'package:nt_helper/services/algorithm_json_exporter.dart';
import 'package:nt_helper/services/algorithm_metadata_service.dart';
import 'package:nt_helper/services/metadata_import_service.dart';
import 'package:nt_helper/services/offline_algorithm_shape_resolver.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MockMidiCommand extends Mock implements MidiCommand {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase database;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    database = AppDatabase.forTesting(
      NativeDatabase.memory(
        setup: (db) {
          db.execute('PRAGMA foreign_keys = ON');
        },
      ),
    );
    AlgorithmMetadataService().resetForTesting();
  });

  tearDown(() async {
    AlgorithmMetadataService().resetForTesting();
    await database.close();
  });

  test('upgrades stale DB missing Envelope Follower while preserving presets, '
      'community plugins, unit IDs, and algorithm_info_cache', () async {
    // Seed a legacy database with a different unit ID (1 vs bundled 976),
    // an outdated factory algorithm with a stale extra parameter and no
    // grammar, a community plugin, a saved preset, and a live device cache.
    final dbUnitId = await database
        .into(database.units)
        .insert(UnitsCompanion.insert(unitString: 'dB'));
    expect(dbUnitId, 1);

    await database.metadataDao.upsertAlgorithms([
      const AlgorithmEntry(
        guid: 'clck',
        name: 'Old Clock Name',
        numSpecifications: 0,
      ),
      const AlgorithmEntry(
        guid: 'MyPl',
        name: 'My Community Plugin',
        numSpecifications: 0,
        pluginFilePath: 'my_plugin.o',
      ),
    ]);
    await database.metadataDao.upsertParameters([
      ParameterEntry(
        algorithmGuid: 'clck',
        parameterNumber: 999,
        name: 'Stale Orphan Parameter',
        minValue: 0,
        maxValue: 1,
        defaultValue: 0,
        unitId: dbUnitId,
        powerOfTen: 0,
        rawUnitIndex: 1,
        ioFlags: null,
      ),
      ParameterEntry(
        algorithmGuid: 'MyPl',
        parameterNumber: 0,
        name: 'Plugin Gain',
        minValue: -40,
        maxValue: 12,
        defaultValue: 0,
        unitId: dbUnitId,
        powerOfTen: 0,
        rawUnitIndex: 1,
        ioFlags: 0,
      ),
    ]);

    final presetId = await database
        .into(database.presets)
        .insert(PresetsCompanion.insert(name: 'My Saved Preset'));
    await database
        .into(database.presetSlots)
        .insert(
          PresetSlotsCompanion.insert(
            presetId: presetId,
            slotIndex: 0,
            algorithmGuid: 'clck',
          ),
        );

    await database
        .into(database.metadataCache)
        .insert(
          MetadataCacheCompanion.insert(
            cacheKey: 'algorithm_info_cache',
            cacheValue: '{"preserved":true}',
          ),
        );

    // Confirm Envelope Follower is missing before upgrade.
    expect(await database.metadataDao.getAlgorithmByGuid('enfo'), isNull);

    final bundleJson = await File('assets/metadata/full_metadata.json')
        .readAsString();
    final upgraded = await MetadataImportService(database)
        .upgradeFromJson(bundleJson);
    expect(upgraded, isTrue);

    // Envelope Follower and all bundled factory algorithms are now present.
    final enfo = await database.metadataDao.getAlgorithmByGuid('enfo');
    expect(enfo, isNotNull);
    expect(enfo!.name, 'Envelope Follower');
    expect(
      await database.metadataDao.getAlgorithmRepeatGrammar('enfo'),
      isNotNull,
    );

    // Stale parameter on existing factory algorithm was removed cleanly.
    final clckDetails = await database.metadataDao.getFullAlgorithmDetails(
      'clck',
    );
    expect(clckDetails, isNotNull);
    expect(clckDetails!.algorithm.name, 'Clock');
    expect(
      clckDetails.parameters.any((p) => p.parameter.parameterNumber == 999),
      isFalse,
    );

    // Community plugin and its parameter + unit FK are completely preserved.
    final plugin = await database.metadataDao.getAlgorithmByGuid('MyPl');
    expect(plugin, isNotNull);
    expect(plugin!.pluginFilePath, 'my_plugin.o');
    final pluginDetails = await database.metadataDao.getFullAlgorithmDetails(
      'MyPl',
    );
    expect(pluginDetails!.parameters, hasLength(1));
    expect(pluginDetails.parameters.first.parameter.unitId, dbUnitId);
    expect(pluginDetails.parameters.first.unitString, 'dB');

    // Upgraded factory parameters resolved their unitId to the existing unit.
    final enfoDetails = await database.metadataDao.getFullAlgorithmDetails(
      'enfo',
    );
    expect(enfoDetails!.parameters.first.unitString, 'dB');
    expect(enfoDetails.parameters.first.parameter.unitId, dbUnitId);

    // Saved user preset and slot are intact.
    final presets = await database.presetsDao.getAllPresets();
    expect(presets.map((p) => p.name), ['My Saved Preset']);

    // Live device algorithm_info_cache was not clobbered by the bundle.
    final cacheEntry = await (database.select(
      database.metadataCache,
    )..where((t) => t.cacheKey.equals('algorithm_info_cache'))).getSingle();
    expect(cacheEntry.cacheValue, '{"preserved":true}');

    // Bundled signature was recorded.
    expect(
      await database.metadataDao.getBundledMetadataSignature(),
      MetadataImportService.computeBundleSignature(bundleJson),
    );
  }, tags: ['regression']);

  test('AlgorithmMetadataService.initialize upgrades stale DB and exposes '
      'Envelope Follower in offline mode with repeat grammar', () async {
    // Simulate an older installation whose DB only has Clock and no enfo.
    await database.metadataDao.upsertAlgorithms([
      const AlgorithmEntry(guid: 'clck', name: 'Clock', numSpecifications: 0),
    ]);

    await AlgorithmMetadataService().initialize(database);

    final midiCommand = _MockMidiCommand();
    when(() => midiCommand.onMidiSetupChanged).thenReturn(null);
    final cubit = DistingCubit(database, midiCommand: midiCommand);
    addTearDown(cubit.close);

    await cubit.goOffline();

    final state = cubit.state as DistingStateSynchronized;
    expect(state.offline, isTrue);
    final enfo = state.algorithms.where((a) => a.guid == 'enfo').toList();
    expect(enfo, hasLength(1));
    expect(enfo.single.name, 'Envelope Follower');
    expect(enfo.single.specifications, hasLength(1));
    expect(enfo.single.specifications.single.name, 'Channels');

    // Verify offline shape resolution for 1 and 3 channels via grammar.
    final resolver = OfflineAlgorithmShapeResolver(database.metadataDao);
    final oneChannel = await resolver.resolve('enfo', [
      1,
    ], requireExactSpecifications: true);
    final threeChannels = await resolver.resolve('enfo', [
      3,
    ], requireExactSpecifications: true);
    expect(oneChannel.usedGrammar, isTrue);
    expect(threeChannels.usedGrammar, isTrue);
    expect(
      threeChannels.snapshot.parameters.any((p) => p.name == '3:Attack'),
      isTrue,
    );
  }, tags: ['regression']);

  test(
    'skips re-importing bundled metadata when signature already matches',
    () async {
      await AlgorithmMetadataService().initialize(database);
      expect(await database.metadataDao.getAlgorithmByGuid('enfo'), isNotNull);

      // Mutate a factory algorithm name to verify a second initialize with the
      // same signature does not re-import and overwrite the table.
      await database.metadataDao.upsertAlgorithms([
        const AlgorithmEntry(
          guid: 'enfo',
          name: 'Sentinel Name',
          numSpecifications: 1,
        ),
      ]);

      AlgorithmMetadataService().resetForTesting();
      await AlgorithmMetadataService().initialize(database);

      final enfo = await database.metadataDao.getAlgorithmByGuid('enfo');
      expect(enfo!.name, 'Sentinel Name');
    },
  );

  test('preserves newer live-synced factory metadata while backfilling missing '
      'or parameterless algorithms', () async {
    await database.metadataDao.upsertAlgorithms([
      const AlgorithmEntry(
        guid: 'clck',
        name: 'Clock v1.21 Live',
        numSpecifications: 0,
      ),
      const AlgorithmEntry(
        guid: 'attn',
        name: 'Attenuverter Empty',
        numSpecifications: 0,
      ),
    ]);
    await database.metadataDao.upsertParameters([
      const ParameterEntry(
        algorithmGuid: 'clck',
        parameterNumber: 0,
        name: 'Live Synced Param',
        minValue: 0,
        maxValue: 10,
        defaultValue: 5,
        unitId: null,
        powerOfTen: 0,
        rawUnitIndex: 0,
        ioFlags: 0,
      ),
    ]);
    await database.metadataDao.saveOrderedUnitStrings(['', 'LiveUnit']);
    await database.metadataDao.saveLastDeviceSyncTimestamp(
      DateTime.utc(2027, 1, 1),
    );

    final bundleJson = jsonEncode(
      _syntheticBundle(
        exportDate: '2026-11-30T15:42:49.000000',
        algorithms: [
          {'guid': 'clck', 'name': 'Clock Bundled', 'numSpecifications': 0},
          {
            'guid': 'attn',
            'name': 'Attenuverter Bundled',
            'numSpecifications': 0,
          },
          {'guid': 'enfo', 'name': 'Envelope Follower', 'numSpecifications': 0},
        ],
      ),
    );

    final upgraded = await MetadataImportService(database)
        .upgradeFromJson(bundleJson);
    expect(upgraded, isTrue);

    // Existing algorithm synced after bundle exportDate is preserved.
    final clck = await database.metadataDao.getFullAlgorithmDetails('clck');
    expect(clck!.algorithm.name, 'Clock v1.21 Live');
    expect(clck.parameters.single.parameter.name, 'Live Synced Param');

    // Existing ordered unit strings from live sync are preserved.
    expect(await database.metadataDao.getOrderedUnitStrings(), [
      '',
      'LiveUnit',
    ]);

    // Missing algorithm (enfo) and parameterless algorithm (attn) are backfilled.
    final enfo = await database.metadataDao.getFullAlgorithmDetails('enfo');
    expect(enfo, isNotNull);
    expect(enfo!.algorithm.name, 'Envelope Follower');
    expect(enfo.parameters, hasLength(1));

    final attn = await database.metadataDao.getFullAlgorithmDetails('attn');
    expect(attn!.algorithm.name, 'Attenuverter Bundled');
    expect(attn.parameters, hasLength(1));
  });

  test('upgrades factory algorithms when bundle exportDate is newer than last '
      'live device sync', () async {
    await database.metadataDao.upsertAlgorithms([
      const AlgorithmEntry(
        guid: 'clck',
        name: 'Clock Old Sync',
        numSpecifications: 0,
      ),
    ]);
    await database.metadataDao.upsertParameters([
      const ParameterEntry(
        algorithmGuid: 'clck',
        parameterNumber: 0,
        name: 'Old Param',
        minValue: 0,
        maxValue: 1,
        defaultValue: 0,
        unitId: null,
        powerOfTen: 0,
        rawUnitIndex: 0,
        ioFlags: null,
      ),
    ]);
    await database.metadataDao.saveLastDeviceSyncTimestamp(
      DateTime.utc(2025, 9, 1),
    );

    final bundleJson = jsonEncode(
      _syntheticBundle(
        exportDate: '2026-11-30T15:42:49.000000',
        algorithms: [
          {
            'guid': 'clck',
            'name': 'Clock Newer Bundle',
            'numSpecifications': 0,
          },
          {'guid': 'enfo', 'name': 'Envelope Follower', 'numSpecifications': 0},
        ],
      ),
    );

    final upgraded = await MetadataImportService(database)
        .upgradeFromJson(bundleJson);
    expect(upgraded, isTrue);

    final clck = await database.metadataDao.getFullAlgorithmDetails('clck');
    expect(clck!.algorithm.name, 'Clock Newer Bundle');
    expect(clck.parameters.single.parameter.name, 'Bundled Param');
    expect(await database.metadataDao.getAlgorithmByGuid('enfo'), isNotNull);
  });

  test(
    'clearAllMetadata clears local tracking keys and exporter omits them',
    () async {
      await database.metadataDao.upsertAlgorithms([
        const AlgorithmEntry(
          guid: 'enfo',
          name: 'Envelope Follower',
          numSpecifications: 0,
        ),
      ]);
      await database.metadataDao.upsertParameters([
        const ParameterEntry(
          algorithmGuid: 'enfo',
          parameterNumber: 0,
          name: 'Bypass',
          minValue: 0,
          maxValue: 1,
          defaultValue: 0,
          unitId: null,
          powerOfTen: 0,
          rawUnitIndex: 0,
          ioFlags: 0,
        ),
      ]);
      await database.metadataDao.saveBundledMetadataSignature('sig-123');
      await database.metadataDao.saveLastDeviceSyncTimestamp(
        DateTime.utc(2026, 12, 1),
      );
      await database.metadataDao.saveOrderedUnitStrings(['', 'dB']);

      final exportedBytes = await AlgorithmJsonExporter(database)
          .buildFullMetadataBytes();
      final exported =
          jsonDecode(utf8.decode(exportedBytes)) as Map<String, dynamic>;
      final exportedCacheKeys =
          ((exported['tables'] as Map)['metadataCache'] as List)
              .map((entry) => (entry as Map)['cacheKey'] as String)
              .toSet();
      expect(exportedCacheKeys, contains('unit_strings_ordered_list'));
      expect(
        exportedCacheKeys.intersection(MetadataDao.localTrackingCacheKeys),
        isEmpty,
      );

      await database.metadataDao.clearAllMetadata();
      expect(await database.metadataDao.getBundledMetadataSignature(), isNull);
      expect(await database.metadataDao.getLastDeviceSyncTimestamp(), isNull);
    },
  );

  test(
    'malformed v3 grammar in upgradeFromJson leaves existing DB untouched',
    () async {
      await database.metadataDao.upsertAlgorithms([
        const AlgorithmEntry(
          guid: 'clck',
          name: 'Existing Clock',
          numSpecifications: 0,
        ),
      ]);

      final malformed = _syntheticBundle(
        exportDate: '2026-11-30T15:42:49.000000',
        algorithms: [
          {'guid': 'clck', 'name': 'Updated Clock', 'numSpecifications': 0},
          {'guid': 'enfo', 'name': 'Envelope Follower', 'numSpecifications': 0},
        ],
        grammars: [
          {
            'algorithmGuid': 'enfo',
            'grammarVersion': 99,
            'grammar': [99, [], []],
          },
        ],
      );

      final upgraded = await MetadataImportService(database)
          .upgradeFromJson(jsonEncode(malformed));
      expect(upgraded, isFalse);

      expect(
        (await database.metadataDao.getAlgorithmByGuid('clck'))!.name,
        'Existing Clock',
      );
      expect(await database.metadataDao.getAlgorithmByGuid('enfo'), isNull);
      expect(await database.metadataDao.getBundledMetadataSignature(), isNull);
    },
  );
}

Map<String, dynamic> _syntheticBundle({
  required String exportDate,
  required List<Map<String, dynamic>> algorithms,
  List<Map<String, dynamic>> grammars = const [],
}) {
  return {
    'exportDate': exportDate,
    'exportVersion': 3,
    'exportType': 'full_metadata',
    'tables': {
      'units': [
        {'id': 976, 'unitString': 'dB'},
      ],
      'algorithms': [
        for (final algo in algorithms)
          {
            'guid': algo['guid'],
            'name': algo['name'],
            'numSpecifications': algo['numSpecifications'],
            'pluginFilePath': null,
          },
      ],
      'specifications': <Object?>[],
      'parameters': [
        for (final algo in algorithms)
          {
            'algorithmGuid': algo['guid'],
            'parameterNumber': 0,
            'name': 'Bundled Param',
            'minValue': 0,
            'maxValue': 1,
            'defaultValue': 0,
            'unitId': 976,
            'powerOfTen': 0,
            'rawUnitIndex': 1,
            'ioFlags': 0,
          },
      ],
      'parameterEnums': <Object?>[],
      'parameterPages': <Object?>[],
      'parameterPageItems': <Object?>[],
      'parameterOutputModeUsage': <Object?>[],
      'algorithmRepeatGrammars': grammars,
      'metadataCache': [
        {
          'cacheKey': 'unit_strings_ordered_list',
          'cacheValue': jsonEncode(['', 'dB']),
        },
      ],
    },
  };
}
