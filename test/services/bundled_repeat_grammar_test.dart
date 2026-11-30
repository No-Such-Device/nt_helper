import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nt_helper/db/database.dart';
import 'package:nt_helper/models/algorithm_repeat_grammar.dart';
import 'package:nt_helper/services/metadata_import_service.dart';
import 'package:nt_helper/services/offline_algorithm_shape_resolver.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase database;
  late Map<String, dynamic> bundle;
  late List<Map<String, dynamic>> grammarRows;
  late OfflineAlgorithmShapeResolver resolver;

  setUpAll(() async {
    final source = await File('assets/metadata/full_metadata.json')
        .readAsString();
    bundle = jsonDecode(source) as Map<String, dynamic>;
    grammarRows = ((bundle['tables'] as Map)['algorithmRepeatGrammars'] as List)
        .cast<Map<String, dynamic>>();
    database = AppDatabase.forTesting(NativeDatabase.memory());
    expect(
      await MetadataImportService(database).importFromJson(source),
      isTrue,
    );
    resolver = OfflineAlgorithmShapeResolver(database.metadataDao);
  });

  tearDownAll(() async {
    await database.close();
  });

  test('bundle is version 3 and contains the named repeat grammars', () {
    expect(bundle['exportType'], 'full_metadata');
    expect(bundle['exportVersion'], 3);
    expect(
      grammarRows.map((row) => row['algorithmGuid']),
      containsAll(['quan', 'mix1']),
    );
  });

  test('quad Spinner and Orbiter ranges track the channel count', () async {
    final four = await resolver.resolve('quad', [4]);
    final one = await resolver.resolve('quad', [1]);

    expect(four.usedGrammar, isTrue);
    expect(one.usedGrammar, isTrue);
    final spinners = four.snapshot.parameters
        .where((parameter) => parameter.name.endsWith(':Spinner'))
        .toList();
    expect(spinners.map((parameter) => parameter.max), [4, 4, 4, 4]);
    expect(spinners.map((parameter) => parameter.defaultValue), [1, 2, 3, 4]);
    final orbiter = one.snapshot.parameters.singleWhere(
      (parameter) => parameter.name == '1:Orbiter',
    );
    expect(orbiter.max, 1);
    expect(orbiter.defaultValue, 1);
  });

  test('logi Input X enumerates every channel', () async {
    final three = await resolver.resolve('logi', [3]);

    expect(three.usedGrammar, isTrue);
    final inputs = three.snapshot.parameters
        .where((parameter) => parameter.name.endsWith(':Input X'))
        .toList();
    expect(inputs, hasLength(3));
    for (final input in inputs) {
      expect(input.max, 67);
      expect(input.enumStrings.length, 68);
      expect(input.enumStrings.sublist(65), [
        'Channel 1',
        'Channel 2',
        'Channel 3',
      ]);
    }
    final enables = three.snapshot.parameters
        .where((parameter) => parameter.name.endsWith(':Enable'))
        .map((parameter) => parameter.defaultValue);
    expect(enables, [1, 0, 0]);
  });

  test('spfz and tpfz freeze targets track the voice count', () async {
    final spfz = await resolver.resolve('spfz', [4, 128, 11]);
    final tpfz = await resolver.resolve('tpfz', [8, 4]);

    expect(spfz.usedGrammar, isTrue);
    expect(tpfz.usedGrammar, isTrue);
    final freeze = spfz.snapshot.parameters.singleWhere(
      (parameter) => parameter.name == 'Freeze target',
    );
    expect(freeze.max, 4);
    expect(freeze.defaultValue, 2);
    final autoVoices = tpfz.snapshot.parameters.singleWhere(
      (parameter) => parameter.name == 'Auto voices',
    );
    expect(autoVoices.max, 8);
    expect(autoVoices.defaultValue, 8);
  });

  test('lisp Stereo toggles the right channel memberships', () async {
    final mono = await resolver.resolve('lisp', [0]);
    final stereo = await resolver.resolve('lisp', [1]);

    expect(mono.usedGrammar, isTrue);
    expect(stereo.usedGrammar, isTrue);
    expect(
      mono.snapshot.parameters,
      hasLength(stereo.snapshot.parameters.length),
    );
    expect(
      stereo.snapshot.pageMemberships.length -
          mono.snapshot.pageMemberships.length,
      2,
    );
  });

  test('quan expands Channels 1, 4, and 12', () async {
    final one = await resolver.resolve('quan', [1]);
    final four = await resolver.resolve('quan', [4]);
    final twelve = await resolver.resolve('quan', [12]);

    expect(one.usedGrammar, isTrue);
    expect(four.usedGrammar, isTrue);
    expect(twelve.usedGrammar, isTrue);
    expect(one.snapshot.parameters.length, 158);
    expect(four.snapshot.parameters.length, 176);
    expect(twelve.snapshot.parameters.length, 224);
    expect(four.snapshot.parameters.last.name, '4:MIDI channel (out)');
    expect(
      twelve.snapshot.pages.map((page) => page.name),
      contains('Channel 12'),
    );
  });

  test('bundled grammars resolve nearby specs with valid references', () async {
    final specs = ((bundle['tables'] as Map)['specifications'] as List)
        .cast<Map<String, dynamic>>();
    for (final row in grammarRows) {
      final guid = row['algorithmGuid'] as String;
      final grammar = AlgorithmRepeatGrammar.fromCompactJson(row['grammar']);
      final requested = [...grammar.baselineSpecifications];
      for (final spec in specs.where((spec) => spec['algorithmGuid'] == guid)) {
        final index = spec['specIndex'] as int;
        final baseline = requested[index];
        if (baseline < (spec['maxValue'] as int)) {
          requested[index]++;
        } else if (baseline > (spec['minValue'] as int)) {
          requested[index]--;
        }
      }
      final reason = '$guid at $requested';
      expect(requested, isNot(grammar.baselineSpecifications), reason: reason);
      final resolved = await resolver.resolve(guid, requested);
      final snapshot = resolved.snapshot;
      expect(resolved.usedGrammar, isTrue, reason: reason);
      expect(snapshot.specificationValues, requested, reason: reason);
      final pageIndex = inInclusiveRange(0, snapshot.pages.length - 1);
      final parameterIndex = inInclusiveRange(
        0,
        snapshot.parameters.length - 1,
      );
      for (final edge in snapshot.pageMemberships) {
        expect(edge.pageIndex, pageIndex, reason: reason);
        expect(edge.parameterNumber, parameterIndex, reason: reason);
      }
      for (final edge in snapshot.outputUsage) {
        expect(edge.parameterNumber, parameterIndex, reason: reason);
        expect(edge.affectedParameterNumber, parameterIndex, reason: reason);
      }
    }
  });

  test(
    'delm has no grammar and allocation values keep flat topology',
    () async {
      final one = await resolver.resolve('delm', [1]);
      final thirty = await resolver.resolve('delm', [30]);

      expect(one.usedGrammar, isFalse);
      expect(thirty.usedGrammar, isFalse);
      expect(one.snapshot.parameters, thirty.snapshot.parameters);
      expect(one.snapshot.pages, thirty.snapshot.pages);
      expect(one.snapshot.pageMemberships, thirty.snapshot.pageMemberships);
    },
  );

  test(
    'every grammar decodes and reconstructs its canonical flat rows',
    () async {
      for (final row in grammarRows) {
        final grammar = AlgorithmRepeatGrammar.fromCompactJson(row['grammar']);
        final guid = row['algorithmGuid'] as String;
        final fallback = await resolver.resolve(guid, const []);
        expect(fallback.usedGrammar, isFalse, reason: guid);
        expect(
          grammar.expand(fallback.snapshot, grammar.baselineSpecifications),
          fallback.snapshot,
          reason: guid,
        );

        final encoded = jsonEncode(row['grammar']);
        expect(encoded, isNot(contains('snapshot')), reason: guid);
        expect(encoded, isNot(contains('profile')), reason: guid);
        expect(encoded, isNot(contains('proof')), reason: guid);
      }
    },
  );
}
