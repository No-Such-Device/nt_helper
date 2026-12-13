import 'package:nt_helper/db/database.dart';
import 'package:nt_helper/domain/disting_nt_sysex.dart';
import 'package:nt_helper/domain/offline_disting_midi_manager.dart';

/// A fresh, unsaved patch using the local factory catalog and offline editor.
class DemoDistingMidiManager extends OfflineDistingMidiManager {
  DemoDistingMidiManager._(super.database, this._catalog);

  final List<AlgorithmInfo> _catalog;

  static Future<DemoDistingMidiManager?> tryCreate(AppDatabase database) async {
    final dao = database.metadataDao;
    final entries = await dao.getAllAlgorithmsWithParameters();
    if (entries.isEmpty) return null;
    final specs = await dao.getAllSpecifications();
    final catalog = <AlgorithmInfo>[];
    for (final entry in entries) {
      if (entry.pluginFilePath != null) continue;
      final specifications =
          specs.where((s) => s.algorithmGuid == entry.guid).toList()
            ..sort((a, b) => a.specIndex.compareTo(b.specIndex));
      if (specifications.length != entry.numSpecifications) continue;
      catalog.add(
        AlgorithmInfo(
          algorithmIndex: catalog.length,
          guid: entry.guid,
          name: entry.name,
          specifications: [
            for (final spec in specifications)
              Specification(
                name: spec.name,
                type: spec.type,
                min: spec.minValue,
                max: spec.maxValue,
                defaultValue: spec.defaultValue,
              ),
          ],
        ),
      );
    }

    final byGuid = {for (final algorithm in catalog) algorithm.guid: algorithm};
    if (!_patch.keys.every(byGuid.containsKey)) return null;
    final demo = DemoDistingMidiManager._(database, catalog);
    await demo.requestSetPresetName('Berlin School Pluck');
    try {
      for (final (index, slot) in _patch.entries.indexed) {
        final info = byGuid[slot.key]!;
        if (!await demo._addVoiceSlot(index, info, slot.value)) return null;
      }
    } on StateError {
      // A partial metadata sync can leave a factory shape unavailable.
      return null;
    } on ArgumentError {
      return null;
    }
    return demo;
  }

  static const _patch = {
    'clkd': {'1:Input': 1, '1:Output': 21},
    'spsq': {
      'Clock input': 21,
      'Pitch output': 22,
      'Gate output': 23,
      'End': 8,
      '1:Pitch': 48,
      '2:Pitch': 55,
      '3:Pitch': 60,
      '4:Pitch': 63,
      '5:Pitch': 67,
      '6:Pitch': 63,
      '7:Pitch': 60,
      '8:Pitch': 55,
    },
    'vcot': {'Pitch input': 22, 'Output': 24},
    'env2': {'1:Trigger input': 23, '1:Output': 25, 'Attack time': 4},
    'vcam': {'Input': 25, '1:Input': 24, '1:Output': 26},
    'dels': {
      'Left input': 26,
      'Right input': 26,
      'Left output': 13,
      'Right output': 14,
      'Mix': 25,
      'Time': 250,
      'Feedback': 35,
    },
  };

  Future<bool> _addVoiceSlot(
    int index,
    AlgorithmInfo info,
    Map<String, int> settings,
  ) async {
    await requestAddAlgorithm(info, [
      for (final s in info.specifications) s.defaultValue,
    ]);
    final count = (await requestNumberOfParameters(index))?.numParameters;
    if (count == null) return false;
    final pending = Map.of(settings);
    for (var number = 0; number < count && pending.isNotEmpty; number++) {
      final parameter = await requestParameterInfo(index, number);
      if (parameter == null) continue;
      final value = pending.remove(parameter.name);
      if (value == null) continue;
      if (value < parameter.min || value > parameter.max) return false;
      await setParameterValue(index, number, value);
    }
    return pending.isEmpty;
  }

  @override
  Future<int> requestNumberOfAlgorithms() async => _catalog.length;

  @override
  Future<AlgorithmInfo?> requestAlgorithmInfo(int algorithmIndex) async =>
      _catalog.elementAtOrNull(algorithmIndex);

  @override
  Future<String> requestVersionString() async => 'Demo v1.20';

  // Demo never creates or updates a user preset in the offline library.
  @override
  Future<void> requestSavePreset({int option = 0}) async {}
}
