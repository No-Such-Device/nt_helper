import 'dart:convert';
import 'dart:io';

import 'package:analyzer/dart/analysis/analysis_context_collection.dart';
import 'package:analyzer/dart/analysis/results.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../tool/verify_dart_policies.dart';

const _material = "import 'package:material_ui/material_ui.dart' as m;";
const _notice =
    "import 'package:nt_helper/ui/widgets/exceptional_notice.dart';";
const _async = "import 'dart:async' as a;";
const _fake = "import 'package:fake_async/fake_async.dart' as f;";
const _widget = "import 'package:flutter_test/flutter_test.dart' as w;";

void main() {
  late Directory fixtures;
  late AnalysisContextCollection collection;
  late String dart;
  final sources = <String, String>{
    'flutter_direct': "import 'package:flutter/material.dart' as m; void renamed() { m.SnackBar(content: m.Text('Great!')); }",
    'direct':
        "$_material void renamed() { m.SnackBar(content: m.Text('Great!')); }",
    'alias':
        "$_material typedef Notice = m.SnackBar; void renamed() { Notice(content: m.Text('Great!')); }",
    'constructor_tearoff': '$_material final make = m.SnackBar.new;',
    'method_tearoff':
        '$_material void renamed(m.ScaffoldMessengerState s) { final show = s.showSnackBar; }',
    'dynamic_message':
        '$_material void renamed(m.ScaffoldMessengerState s, String message) { s.showSnackBar(m.SnackBar(content: m.Text(message))); }',
    'shadow': 'class SnackBar {} void renamed() { SnackBar(); }',
    'typed_error':
        "$_material $_notice void renamed(m.ScaffoldMessengerState s) { showExceptionalNotice(s, ExceptionalNotice.error('Downloaded data is corrupt')); }",
    'typed_warning':
        "$_material $_notice void renamed(m.ScaffoldMessengerState s) { showExceptionalNotice(s, ExceptionalNotice.warning('Cannot verify file')); }",
    'typed_invalid':
        "$_material $_notice void renamed(m.ScaffoldMessengerState s) { showExceptionalNotice(s, ExceptionalNotice.invalidAction('Select a file')); }",
    'typed_success':
        "$_notice final notice = ExceptionalNotice.success('Great!');",
    'typed_progress':
        "$_notice final notice = ExceptionalNotice.progress('Working');",
    'typed_toast': "$_notice final notice = ExceptionalNotice.toast('Great!');",
    'untyped':
        "$_material $_notice void renamed(m.ScaffoldMessengerState s) { showExceptionalNotice(s, 'Great!'); }",
    'delay':
        '$_async Future<void> wait() async { await a.Future<void>.delayed(const Duration(milliseconds: 1)); }',
    'delay_parenthesized':
        '$_async Future<void> wait() async { await (a.Future<void>.delayed(const Duration(milliseconds: 1))); }',
    'delay_tearoff': '$_async final wait = a.Future<void>.delayed;',
    'zero':
        '$_async Future<void> wait() async { await a.Future<void>.delayed(Duration.zero); await a.Future<void>.delayed(const Duration(microseconds: 0)); }',
    'zero_alias':
        '$_async const zero = Duration.zero; Future<void> wait() async { await a.Future<void>.delayed(zero); }',
    'zero_prefixed':
        "import 'dart:core' as c; $_async c.Future<void> wait() async { await a.Future<void>.delayed(c.Duration.zero); }",
    'zero_static_copy':
        '$_async class Times { static const zero = Duration.zero; } const copy = Times.zero; Future<void> wait() async { const local = copy; await a.Future<void>.delayed((local)); }',
    'zero_constructor_copy':
        '$_async const zero = Duration(microseconds: 0); const copy = zero; Future<void> wait() async { await a.Future<void>.delayed(copy); }',
    'zero_run_async':
        "$_async $_widget const zero = Duration.zero; void main() { w.testWidgets('test', (tester) async { await tester.runAsync(() async { await a.Future<void>.delayed((zero)); }); }); }",
    'zero_fake':
        '$_async $_fake const zero = Duration.zero; void main() { f.fakeAsync((time) { () async { await a.Future<void>.delayed(zero); }(); }); }',
    'alias_fake_run_async':
        "$_async $_fake $_widget const delay = Duration(milliseconds: 1); void main() { w.testWidgets('test', (tester) async { f.fakeAsync((time) { tester.runAsync(() async { await a.Future<void>.delayed(delay); }); }); }); }",
    'positive_alias':
        '$_async const delay = Duration(microseconds: 1); Future<void> wait() async { await a.Future<void>.delayed(delay); }',
    'positive_prefixed':
        "import 'dart:core' as c; $_async const delay = c.Duration(milliseconds: 1); c.Future<void> wait() async { await a.Future<void>.delayed(delay); }",
    'unknown_duration':
        '$_async Future<void> wait(Duration delay) async { await a.Future<void>.delayed(delay); }',
    'mutable_zero':
        '$_async var delay = Duration.zero; Future<void> wait() async { await a.Future<void>.delayed(delay); }',
    'fake':
        '$_async $_fake void main() { f.fakeAsync((time) { var done = false; () async { await a.Future<void>.delayed(const Duration(seconds: 1)); done = true; }(); time.elapse(const Duration(seconds: 1)); assert(done); }); }',
    'widget':
        "$_async $_widget void main() { w.testWidgets('test', (tester) async { final pending = () async { await a.Future<void>.delayed(const Duration(seconds: 1)); }(); await tester.pump(const Duration(seconds: 1)); await pending; }); }",
    'run_async':
        "$_async $_widget void main() { w.testWidgets('test', (tester) async { await tester.runAsync(() async { await a.Future<void>.delayed(const Duration(seconds: 1)); }); }); }",
    'blocking':
        "import 'dart:io' as io; void main() { io.sleep(Duration.zero); }",
    'blocking_tearoff': "import 'dart:io' as io; final wait = io.sleep;",
    'blocking_fake':
        "import 'dart:io' as io; $_fake void main() { f.fakeAsync((time) { io.sleep(Duration.zero); }); }",
    'shadow_sleep':
        'void sleep(Duration d) {} void main() { sleep(Duration.zero); }',
    'toast': "import 'package:fluttertoast/fluttertoast.dart';",
  };

  setUpAll(() async {
    fixtures = Directory.systemTemp.createTempSync('nt-helper-policy-');
    final original = File('.dart_tool/package_config.json').absolute.uri;
    final config = jsonDecode(
      File.fromUri(original).readAsStringSync(),
    ) as Map<String, dynamic>;
    for (final package in config['packages'] as List) {
      package['rootUri'] = original
          .resolve(package['rootUri'] as String)
          .toString();
    }
    final configFile = File('${fixtures.path}/.dart_tool/package_config.json');
    configFile.parent.createSync(recursive: true);
    configFile.writeAsStringSync(jsonEncode(config));
    for (final entry in sources.entries) {
      File('${fixtures.path}/${entry.key}.dart').writeAsStringSync(entry.value);
    }
    final flutter = (config['packages'] as List).singleWhere(
      (package) => package['name'] == 'flutter',
    );
    final sdk = Directory.fromUri(Uri.parse(flutter['rootUri'] as String))
        .parent
        .parent
        .path;
    dart = '$sdk/bin/cache/dart-sdk/bin/dart';
    collection = AnalysisContextCollection(
      includedPaths: [fixtures.path],
      sdkPath: '$sdk/bin/cache/dart-sdk',
    );
  });

  tearDownAll(() async {
    await collection.dispose();
    fixtures.deleteSync(recursive: true);
  });

  Future<ResolvedUnitResult> resolve(String fixture) async {
    final path = '${fixtures.path}/$fixture.dart';
    final result = await collection
        .contextFor(path)
        .currentSession
        .getResolvedUnit(path);
    expect(result, isA<ResolvedUnitResult>());
    return result as ResolvedUnitResult;
  }

  Future<PolicyReferences> inspect(
    String fixture, {
    bool isTest = false,
  }) async {
    final result = await resolve(fixture);
    expect(
      result.diagnostics.where(
        (error) => error.diagnosticCode.severity.name == 'ERROR',
      ),
      isEmpty,
    );
    final visitor = PolicyReferences('fixture.dart', isTest: isTest);
    result.unit.accept(visitor);
    return visitor;
  }

  for (final fixture in [
    'flutter_direct',
    'direct',
    'alias',
    'constructor_tearoff',
    'method_tearoff',
    'dynamic_message',
  ]) {
    test('blocks a new untyped producer/reference: $fixture', () async {
      final visitor = await inspect(fixture);
      expect(compareFeedback(visitor.feedback, {}), isNotEmpty);
    });
  }

  for (final fixture in [
    'shadow',
    'typed_error',
    'typed_warning',
    'typed_invalid',
  ]) {
    test(
      'accepts legitimate feedback without classifying message prefixes: $fixture',
      () async {
        final visitor = await inspect(fixture);
        expect(compareFeedback(visitor.feedback, {}), isEmpty);
        expect(visitor.violations, isEmpty);
      },
    );
  }

  for (final fixture in [
    'typed_success',
    'typed_progress',
    'typed_toast',
    'untyped',
  ]) {
    test(
      'analyzer rejects unsupported notification intent: $fixture',
      () async {
        final result = await resolve(fixture);
        expect(
          result.diagnostics.where(
            (error) => error.diagnosticCode.severity.name == 'ERROR',
          ),
          isNotEmpty,
        );
      },
    );
  }

  for (final fixture in [
    'positive_alias',
    'positive_prefixed',
    'unknown_duration',
    'mutable_zero',
    'alias_fake_run_async',
    'delay',
    'delay_parenthesized',
    'delay_tearoff',
    'run_async',
    'blocking',
    'blocking_tearoff',
    'blocking_fake',
  ]) {
    test('rejects real waits: $fixture', () async {
      final visitor = await inspect(fixture, isTest: true);
      expect(visitor.violations, isNotEmpty);
    });
  }

  for (final fixture in [
    'zero',
    'zero_alias',
    'zero_prefixed',
    'zero_static_copy',
    'zero_constructor_copy',
    'zero_run_async',
    'zero_fake',
    'fake',
    'widget',
    'shadow_sleep',
  ]) {
    test('accepts fake time or unrelated symbols: $fixture', () async {
      final visitor = await inspect(fixture, isTest: true);
      expect(visitor.violations, isEmpty);
    });
  }

  for (final valid in [true, false]) {
    test(
      'actual CLI ${valid ? 'accepts zero constants' : 'rejects real waits'}',
      () async {
        final root = Directory('${fixtures.path}/cli-$valid')..createSync();
        Directory('${root.path}/lib').createSync();
        Directory('${root.path}/test/policies').createSync(recursive: true);
        File('${root.path}/test/policies/legacy_feedback_references.json')
            .writeAsStringSync('{}');
        final names = valid
            ? [
                'zero_alias',
                'zero_prefixed',
                'zero_static_copy',
                'zero_constructor_copy',
                'zero_run_async',
                'zero_fake',
              ]
            : [
                'positive_alias',
                'positive_prefixed',
                'unknown_duration',
                'alias_fake_run_async',
                'blocking_fake',
              ];
        for (final name in names) {
          File('${root.path}/test/${name}_test.dart')
              .writeAsStringSync(sources[name]!);
        }
        final command = File('tool/verify_dart_policies.dart').absolute.path;
        final run = await Process.run(dart, [
          command,
        ], workingDirectory: root.path);
        expect(run.exitCode, valid ? 0 : 1, reason: '${run.stderr}');
        if (!valid) {
          for (final name in names) {
            expect(run.stderr, contains('test/${name}_test.dart:'));
          }
        }
      },
    );
  }

  test('does not silently expand the legacy producer inventory', () {
    expect(compareFeedback({'a': 2}, {'a': 1}), hasLength(1));
    expect(compareFeedback({'a': 1, 'b': 1}, {'a': 1}), hasLength(1));
    expect(compareFeedback({'a': 1}, {'a': 1}), isEmpty);
    expect(compareFeedback({}, {'a': 1}), isEmpty);
  });

  test(
    'rejects a known replacement toast package without installing it',
    () async {
      final result = await resolve('toast');
      final visitor = PolicyReferences('fixture.dart', isTest: false);
      result.unit.accept(visitor);
      expect(visitor.violations.single, contains('toast notification import'));
    },
  );
}
