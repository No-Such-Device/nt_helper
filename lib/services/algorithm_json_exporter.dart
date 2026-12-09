import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:nt_helper/db/daos/metadata_dao.dart';
import 'package:nt_helper/db/database.dart';
import 'package:nt_helper/services/algorithm_guid_utils.dart';

class AlgorithmJsonExporter {
  final AppDatabase database;

  AlgorithmJsonExporter(this.database);

  /// Exports all algorithm details with parameters to a JSON file
  Future<void> exportAlgorithmDetails(String filePath) async {
    await File(filePath).writeAsBytes(await buildAlgorithmDetailsBytes());
  }

  /// Builds the algorithm-details export for APIs that write supplied bytes.
  Future<Uint8List> buildAlgorithmDetailsBytes() async {
    try {
      final dao = database.metadataDao;
      final algorithms = await dao.getAllAlgorithms();
      final List<Map<String, dynamic>> exportData = [];

      for (final algorithm in algorithms) {
        // Skip community plugins; the offline metadata bundle is factory-only.
        if (!AlgorithmGuidUtils.isFactoryGuid(algorithm.guid)) continue;

        // Get full details including parameters
        final details = await dao.getFullAlgorithmDetails(algorithm.guid);

        // Skip algorithms with no parameters
        if (details?.parameters == null || details!.parameters.isEmpty) {
          continue;
        }

        final Map<String, dynamic> algorithmData = {
          'guid': algorithm.guid,
          'name': algorithm.name,
          'numSpecifications': algorithm.numSpecifications,
          'pluginFilePath': algorithm.pluginFilePath,
          'parameters': <Map<String, dynamic>>[],
        };

        for (final paramWithUnit in details.parameters) {
          final param = paramWithUnit.parameter;
          algorithmData['parameters'].add({
            'name': param.name,
            'parameterNumber': param.parameterNumber,
            'minValue': param.minValue,
            'maxValue': param.maxValue,
            'defaultValue': param.defaultValue,
            'unit': paramWithUnit.unitString,
            'pageName': paramWithUnit.pageName,
          });
        }

        exportData.add(algorithmData);
      }

      // Sort algorithms by name for consistent output
      exportData.sort(
        (a, b) => (a['name'] as String).compareTo(b['name'] as String),
      );

      // Create the final export structure
      final Map<String, dynamic> exportJson = {
        'exportDate': DateTime.now().toIso8601String(),
        'totalAlgorithms': exportData.length,
        'algorithms': exportData,
      };

      return Uint8List.fromList(
        utf8.encode(const JsonEncoder.withIndent('  ').convert(exportJson)),
      );
    } catch (e) {
      rethrow;
    }
  }

  /// Gets a preview of the export data for display purposes
  Future<Map<String, dynamic>> getExportPreview() async {
    try {
      final dao = database.metadataDao;
      final algorithms = await dao.getAllAlgorithms();

      int totalParameters = 0;
      final List<String> sampleAlgorithms = [];

      for (int i = 0; i < algorithms.length && i < 5; i++) {
        final details = await dao.getFullAlgorithmDetails(algorithms[i].guid);
        final paramCount = details?.parameters.length ?? 0;
        totalParameters += paramCount;
        sampleAlgorithms.add('${algorithms[i].name} ($paramCount params)');
      }

      return {
        'totalAlgorithms': algorithms.length,
        'estimatedSize': '${(algorithms.length * 2.5).toStringAsFixed(1)} KB',
        'sampleAlgorithms': sampleAlgorithms,
        'hasParameters': totalParameters > 0,
      };
    } catch (e) {
      return {
        'totalAlgorithms': 0,
        'estimatedSize': '0 KB',
        'sampleAlgorithms': <String>[],
        'hasParameters': false,
      };
    }
  }

  /// DEBUG ONLY: Exports ALL metadata tables to a JSON file for bundling as an asset
  /// This enables offline mode without device sync on first launch
  Future<void> exportFullMetadata(String filePath) async {
    await File(filePath).writeAsBytes(await buildFullMetadataBytes());
  }

  /// Builds the full metadata export for APIs that write supplied bytes.
  Future<Uint8List> buildFullMetadataBytes() async {
    if (!kDebugMode) {
      throw Exception('exportFullMetadata is only available in debug mode');
    }

    try {
      final dao = database.metadataDao;

      // Fetch all data from all metadata tables
      final allAlgorithms = await dao.getAllAlgorithms();
      final units = await dao.getAllUnits();
      final metadataCache = (await dao.getMetadataCacheEntries())
          .where(
            (entry) =>
                !MetadataDao.localTrackingCacheKeys.contains(entry.cacheKey),
          )
          .toList();

      // Filter to factory algorithms only (lowercase GUIDs) that have parameters
      final allParameters = await dao.getAllParameters();
      final guidsWithParams = allParameters.map((p) => p.algorithmGuid).toSet();
      final algorithms = allAlgorithms
          .where(
            (a) =>
                AlgorithmGuidUtils.isFactoryGuid(a.guid) &&
                guidsWithParams.contains(a.guid),
          )
          .toList();
      final factoryGuids = algorithms.map((a) => a.guid).toSet();

      // Filter related tables to factory algorithms only
      final specifications = (await dao.getAllSpecifications())
          .where((s) => factoryGuids.contains(s.algorithmGuid))
          .toList();
      final parameters = allParameters
          .where((p) => factoryGuids.contains(p.algorithmGuid))
          .toList();
      final parameterEnums = (await dao.getAllParameterEnums())
          .where((e) => factoryGuids.contains(e.algorithmGuid))
          .toList();
      final parameterPages = (await dao.getAllParameterPages())
          .where((p) => factoryGuids.contains(p.algorithmGuid))
          .toList();
      final parameterPageItems = (await dao.getAllParameterPageItems())
          .where((i) => factoryGuids.contains(i.algorithmGuid))
          .toList();
      final parameterOutputModeUsage =
          (await database.select(database.parameterOutputModeUsage).get())
              .where((p) => factoryGuids.contains(p.algorithmGuid))
              .toList();
      final algorithmRepeatGrammars =
          (await dao.getAllAlgorithmRepeatGrammars())
              .where((grammar) => factoryGuids.contains(grammar.algorithmGuid))
              .toList();

      // Build the complete export structure
      final Map<String, dynamic> exportJson = {
        'exportDate': DateTime.now().toIso8601String(),
        'exportVersion': 3,
        'exportType': 'full_metadata',
        'debugExport': true,
        'tables': {
          // Units must be imported first (referenced by parameters)
          'units': units
              .map((u) => {'id': u.id, 'unitString': u.unitString})
              .toList(),

          // Algorithms must be imported before anything that references them
          'algorithms': algorithms
              .map(
                (a) => {
                  'guid': a.guid,
                  'name': a.name,
                  'numSpecifications': a.numSpecifications,
                  'pluginFilePath': a.pluginFilePath,
                },
              )
              .toList(),

          // Specifications reference algorithms
          'specifications': specifications
              .map(
                (s) => {
                  'algorithmGuid': s.algorithmGuid,
                  'specIndex': s.specIndex,
                  'name': s.name,
                  'minValue': s.minValue,
                  'maxValue': s.maxValue,
                  'defaultValue': s.defaultValue,
                  'type': s.type,
                },
              )
              .toList(),

          // Parameters reference algorithms and units
          'parameters': parameters
              .map(
                (p) => {
                  'algorithmGuid': p.algorithmGuid,
                  'parameterNumber': p.parameterNumber,
                  'name': p.name,
                  'minValue': p.minValue,
                  'maxValue': p.maxValue,
                  'defaultValue': p.defaultValue,
                  'unitId': p.unitId,
                  'powerOfTen': p.powerOfTen,
                  'rawUnitIndex': p.rawUnitIndex,
                  'ioFlags':
                      p.ioFlags, // I/O flags from firmware (null or 0-15)
                },
              )
              .toList(),

          // Parameter enums reference parameters
          'parameterEnums': parameterEnums
              .map(
                (e) => {
                  'algorithmGuid': e.algorithmGuid,
                  'parameterNumber': e.parameterNumber,
                  'enumIndex': e.enumIndex,
                  'enumString': e.enumString,
                },
              )
              .toList(),

          // Parameter pages reference algorithms
          'parameterPages': parameterPages
              .map(
                (p) => {
                  'algorithmGuid': p.algorithmGuid,
                  'pageIndex': p.pageIndex,
                  'name': p.name,
                },
              )
              .toList(),

          // Parameter page items reference pages and parameters
          'parameterPageItems': parameterPageItems
              .map(
                (i) => {
                  'algorithmGuid': i.algorithmGuid,
                  'pageIndex': i.pageIndex,
                  'parameterNumber': i.parameterNumber,
                },
              )
              .toList(),

          // Parameter output mode usage tracks which outputs are affected by output mode parameters
          'parameterOutputModeUsage': parameterOutputModeUsage
              .map(
                (p) => {
                  'algorithmGuid': p.algorithmGuid,
                  'parameterNumber': p.parameterNumber,
                  'affectedOutputNumbers': p.affectedOutputNumbers,
                },
              )
              .toList(),

          'algorithmRepeatGrammars': algorithmRepeatGrammars
              .map(
                (grammar) => {
                  'algorithmGuid': grammar.algorithmGuid,
                  'grammarVersion': grammar.grammarVersion,
                  'grammar': jsonDecode(grammar.grammarJson),
                },
              )
              .toList(),

          // Metadata cache (no references)
          'metadataCache': metadataCache
              .map((c) => {'cacheKey': c.cacheKey, 'cacheValue': c.cacheValue})
              .toList(),
        },
        'summary': {
          'totalAlgorithms': algorithms.length,
          'totalSpecifications': specifications.length,
          'totalUnits': units.length,
          'totalParameters': parameters.length,
          'totalParameterEnums': parameterEnums.length,
          'totalParameterPages': parameterPages.length,
          'totalParameterPageItems': parameterPageItems.length,
          'totalParameterOutputModeUsage': parameterOutputModeUsage.length,
          'totalAlgorithmRepeatGrammars': algorithmRepeatGrammars.length,
          'totalCacheEntries': metadataCache.length,
        },
      };

      return Uint8List.fromList(
        utf8.encode(const JsonEncoder.withIndent('  ').convert(exportJson)),
      );
    } catch (e) {
      rethrow;
    }
  }

  /// DEBUG ONLY: Gets a preview of what would be exported for full metadata
  Future<Map<String, dynamic>> getFullExportPreview() async {
    if (!kDebugMode) {
      throw Exception('getFullExportPreview is only available in debug mode');
    }

    try {
      final dao = database.metadataDao;

      // Get counts from all tables, filtered to factory algorithms with parameters
      final allAlgorithms = await dao.getAllAlgorithms();
      final units = await dao.getAllUnits();
      final metadataCache = await dao.getMetadataCacheEntries();

      final allParameters = await dao.getAllParameters();
      final guidsWithParams = allParameters.map((p) => p.algorithmGuid).toSet();
      final algorithms = allAlgorithms
          .where(
            (a) =>
                AlgorithmGuidUtils.isFactoryGuid(a.guid) &&
                guidsWithParams.contains(a.guid),
          )
          .toList();
      final factoryGuids = algorithms.map((a) => a.guid).toSet();

      final specifications = (await dao.getAllSpecifications())
          .where((s) => factoryGuids.contains(s.algorithmGuid))
          .toList();
      final parameters = allParameters
          .where((p) => factoryGuids.contains(p.algorithmGuid))
          .toList();
      final parameterEnums = (await dao.getAllParameterEnums())
          .where((e) => factoryGuids.contains(e.algorithmGuid))
          .toList();
      final parameterPages = (await dao.getAllParameterPages())
          .where((p) => factoryGuids.contains(p.algorithmGuid))
          .toList();
      final parameterPageItems = (await dao.getAllParameterPageItems())
          .where((i) => factoryGuids.contains(i.algorithmGuid))
          .toList();
      final parameterOutputModeUsage =
          (await database.select(database.parameterOutputModeUsage).get())
              .where((p) => factoryGuids.contains(p.algorithmGuid))
              .toList();

      // Estimate size (rough approximation)
      final estimatedSizeKB =
          (algorithms.length * 0.5 +
          specifications.length * 0.3 +
          units.length * 0.1 +
          parameters.length * 0.4 +
          parameterEnums.length * 0.2 +
          parameterPages.length * 0.2 +
          parameterPageItems.length * 0.1 +
          parameterOutputModeUsage.length * 0.15 +
          metadataCache.length * 0.5);

      return {
        'exportType': 'full_metadata',
        'debugOnly': true,
        'tableCounts': {
          'algorithms': algorithms.length,
          'specifications': specifications.length,
          'units': units.length,
          'parameters': parameters.length,
          'parameterEnums': parameterEnums.length,
          'parameterPages': parameterPages.length,
          'parameterPageItems': parameterPageItems.length,
          'parameterOutputModeUsage': parameterOutputModeUsage.length,
          'metadataCache': metadataCache.length,
        },
        'estimatedSizeKB': estimatedSizeKB.toStringAsFixed(1),
        'sampleAlgorithms': algorithms.take(5).map((a) => a.name).toList(),
      };
    } catch (e) {
      return {
        'error': 'Failed to get preview: $e',
        'exportType': 'full_metadata',
        'debugOnly': true,
      };
    }
  }
}
