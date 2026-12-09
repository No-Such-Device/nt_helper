import 'dart:convert';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart' show rootBundle, AssetManifest;
import 'package:nt_helper/models/algorithm_metadata.dart';
import 'package:nt_helper/models/algorithm_feature.dart';
import 'package:nt_helper/models/algorithm_parameter.dart';
import 'package:nt_helper/db/database.dart';
import 'package:nt_helper/services/algorithm_text_search_index.dart';
import 'package:nt_helper/services/metadata_import_service.dart';
import 'package:nt_helper/services/metadata_upgrade_service.dart';

class AlgorithmMetadataService {
  // Singleton pattern
  static final AlgorithmMetadataService _instance =
      AlgorithmMetadataService._internal();
  factory AlgorithmMetadataService() => _instance;
  AlgorithmMetadataService._internal();

  final Map<String, AlgorithmMetadata> _algorithms = {};
  final Map<String, AlgorithmFeature> _features = {};
  AlgorithmTextSearchIndex? _searchIndex;
  bool _isInitialized = false;

  // --- Initialization ---

  Future<void> initialize(AppDatabase database) async {
    if (_isInitialized) return;

    // Import bundled metadata on fresh installs or refresh factory metadata
    // when a newer bundled asset ships with an app update.
    await _syncBundledMetadata(database);

    // Upgrade existing databases with I/O flags from bundled metadata if needed
    await _upgradeIoFlagsIfNeeded(database);

    await _loadFeatures();
    await _loadAlgorithms();

    await _mergeSyncedAlgorithms(database);

    _buildSearchIndex();

    _isInitialized = true;
  }

  @visibleForTesting
  void resetForTesting() {
    _algorithms.clear();
    _features.clear();
    _searchIndex = null;
    _isInitialized = false;
  }

  /// Imports bundled metadata when the database is empty or upgrades factory
  /// metadata when a newer bundled asset is shipped with an app update.
  Future<void> _syncBundledMetadata(AppDatabase database) async {
    try {
      const bundledMetadataPath = 'assets/metadata/full_metadata.json';

      // Check if the asset exists using AssetManifest API (Flutter 3.x)
      try {
        final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
        final allAssets = manifest.listAssets();

        if (!allAssets.contains(bundledMetadataPath)) {
          return;
        }

        final jsonString = await rootBundle.loadString(bundledMetadataPath);
        final signature = MetadataImportService.computeBundleSignature(
          jsonString,
        );
        final hasMetadata = await database.metadataDao.hasCachedAlgorithms();
        final storedSignature = await database.metadataDao
            .getBundledMetadataSignature();
        if (hasMetadata && storedSignature == signature) {
          return;
        }

        final importService = MetadataImportService(database);
        await importService.upgradeFromJson(
          jsonString,
          bundleSignature: signature,
        );
      } catch (e) {
        // Asset doesn't exist, which is normal if metadata hasn't been exported yet
      }
    } catch (e) {
      // Continue initialization even if import fails
    }
  }

  /// Upgrades existing databases with I/O flags from bundled metadata if needed.
  ///
  /// This runs after the initial import check to handle existing installations
  /// that were upgraded from older versions without I/O flag support.
  /// Only runs if all parameters have null ioFlags (indicating upgrade needed).
  Future<void> _upgradeIoFlagsIfNeeded(AppDatabase database) async {
    try {
      final upgradeService = MetadataUpgradeService();
      final updateCount = await upgradeService.performUpgradeIfNeeded(database);

      if (updateCount > 0) {
        // Upgrade was performed
      }
    } catch (e) {
      // Log error but don't fail initialization
      // App should continue to function even if upgrade fails
    }
  }

  Future<void> _loadAlgorithms() async {
    try {
      // Use AssetManifest API (Flutter 3.x uses binary format, not JSON)
      final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
      final allAssets = manifest.listAssets();

      final algorithmFiles = allAssets
          .where(
            (path) =>
                path.startsWith('docs/algorithms/') && path.endsWith('.json'),
          )
          .toList();

      for (final path in algorithmFiles) {
        try {
          final jsonString = await rootBundle.loadString(path);
          final Map<String, dynamic> jsonMap = json.decode(jsonString);
          final algorithm = AlgorithmMetadata.fromJson(jsonMap);
          _algorithms[algorithm.guid] = algorithm;
        } catch (e) {
          // Intentionally empty - skip malformed files
        }
      }
    } catch (e) {
      // Asset bundle not available (e.g., in tests) - continue without loading
    }
  }

  Future<void> _loadFeatures() async {
    try {
      // Use AssetManifest API (Flutter 3.x uses binary format, not JSON)
      final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
      final allAssets = manifest.listAssets();

      final featureFiles = allAssets
          .where(
            (path) =>
                path.startsWith('docs/features/') && path.endsWith('.json'),
          )
          .toList();

      for (final path in featureFiles) {
        try {
          final jsonString = await rootBundle.loadString(path);
          final Map<String, dynamic> jsonMap = json.decode(jsonString);
          final feature = AlgorithmFeature.fromJson(jsonMap);
          _features[feature.guid] = feature;
        } catch (e) {
          // Intentionally empty - skip malformed files
        }
      }
    } catch (e) {
      // Asset bundle not available (e.g., in tests) - continue without loading
    }
  }

  Future<void> _mergeSyncedAlgorithms(AppDatabase database) async {
    final metadataDao = database.metadataDao;
    final List<AlgorithmEntry> syncedEntries = await metadataDao
        .getAllAlgorithms();
    int mergedCount = 0;

    for (final entry in syncedEntries) {
      if (!_algorithms.containsKey(entry.guid)) {
        final newAlgo = AlgorithmMetadata(
          guid: entry.guid,
          name: entry.name,
          description: "Synced from device. Full documentation may be unavailable locally.",
          categories: ["Synced From Device"],
          features: [],
          parameters: [],
        );
        _algorithms[entry.guid] = newAlgo;
        mergedCount++;
      }
    }
    if (mergedCount > 0) {
    } else {}
  }

  void _buildSearchIndex() {
    _searchIndex = AlgorithmTextSearchIndex();
    _searchIndex!.buildIndex(_algorithms.values.toList());
  }

  AlgorithmTextSearchIndex get searchIndex {
    if (_searchIndex == null) {
      _buildSearchIndex();
    }
    return _searchIndex!;
  }

  // --- Public Access Methods ---

  List<AlgorithmMetadata> getAllAlgorithms() {
    _ensureInitialized();
    return _algorithms.values.toList();
  }

  AlgorithmMetadata? getAlgorithmByGuid(String guid) {
    _ensureInitialized();
    return _algorithms[guid];
  }

  AlgorithmFeature? getFeatureByGuid(String guid) {
    _ensureInitialized();
    return _features[guid];
  }

  List<AlgorithmMetadata> findAlgorithmsByCategory(String category) {
    _ensureInitialized();
    final lowerCategory = category.toLowerCase();
    return _algorithms.values
        .where(
          (alg) =>
              alg.categories.any((cat) => cat.toLowerCase() == lowerCategory),
        )
        .toList();
  }

  // Placeholder for more complex search - simple implementation for now
  List<AlgorithmMetadata> findAlgorithmsByQuery(String query) {
    _ensureInitialized();
    final lowerQuery = query.toLowerCase();
    return _algorithms.values
        .where(
          (alg) =>
              alg.name.toLowerCase().contains(lowerQuery) ||
              alg.description.toLowerCase().contains(lowerQuery),
        )
        .toList();
  }

  /// Returns a combined list of parameters for an algorithm, including
  /// its own parameters and those inherited from its features.
  List<AlgorithmParameter> getExpandedParameters(String algorithmGuid) {
    _ensureInitialized();
    final algorithm = getAlgorithmByGuid(algorithmGuid);
    if (algorithm == null) return [];

    // Use a Set to avoid duplicate parameters if a feature redefines one
    // (though ideally features shouldn't overlap heavily with base params)
    // We use the parameter name as the key for uniqueness.
    final Map<String, AlgorithmParameter> combinedParams = {};

    // Add base parameters first
    for (final param in algorithm.parameters) {
      combinedParams[param.name] = param;
    }

    // Add parameters from features, potentially overwriting if name collision occurs
    // (though this indicates a potential issue in feature/algorithm definition)
    for (final featureGuid in algorithm.features) {
      final feature = getFeatureByGuid(featureGuid);
      if (feature != null) {
        for (final param in feature.parameters) {
          combinedParams[param.name] = param; // Overwrite if name exists
        }
      } else {}
    }
    return combinedParams.values.toList();
  }

  // --- Private Helpers ---

  void _ensureInitialized() {
    if (!_isInitialized) {
      throw Exception(
        'AlgorithmMetadataService not initialized. Call initialize(database) first.',
      );
    }
  }
}
