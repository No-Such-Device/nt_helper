import 'dart:io';

import 'package:nt_helper/algorithm_controller/sd_card_companion.dart';

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:nt_helper/services/settings_service.dart';

import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:nt_helper/ui/patch_map/patch_map_editor_cubit.dart';
import 'package:nt_helper/domain/patch_map/patch_map.dart';
import 'package:nt_helper/ui/theme/app_theme.dart';
import 'package:nt_helper/ui/patch_map/patch_map_editor.dart';

import '../../support/patch_map_device.dart';

Future<void> settleCompanion(WidgetTester tester) async {
  // All editors in this file use in-process Lua. Advance the edit debounce and
  // one watch tick in simulated time; no worker scheduling or real-time polling.
  await tester.pump(const Duration(seconds: 1));
  await tester.pumpAndSettle(const Duration(milliseconds: 500));
  final consumer = tester
      .widget<BlocConsumer<PatchMapEditorCubit, PatchMapEditorState>>(
        find.byType(BlocConsumer<PatchMapEditorCubit, PatchMapEditorState>),
      );
  final cubit = consumer.bloc!;
  bool settled(PatchMapEditorState state) =>
      !state.busy &&
      !state.pending &&
      (state.document != null || state.error != null);
  expect(
    settled(cubit.state) && !cubit.isSynchronizing,
    isTrue,
    reason: 'Companion did not settle',
  );
  expect(cubit.state.error, isNull);
}

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await SettingsService().init();
  });
  testWidgets(
    'Lua column order and labels render directly and resized widths survive reopening',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 820));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final device = PatchMapDevice();
      var source = File('test/fixtures/patch_map/patch_helper.lua')
          .readAsStringSync();
      Widget editor(String key) => MaterialApp(
        home: Scaffold(
          body: PatchMapEditor(
            evaluationRunner: evaluateCompanionDocument,
            key: ValueKey(key),
            transport: device,
            slotIndex: 0,
            watchInterval: null,
            download: (_) async => Uint8List.fromList(utf8.encode(source)),
          ),
        ),
      );
      await tester.pumpWidget(editor('first'));
      await settleCompanion(tester);
      final semantics = tester.ensureSemantics();
      await tester.pump();
      final column = find.byKey(const ValueKey('column-sockets-destination'));
      final handle = find.byKey(const ValueKey('resize-sockets-destination'));
      final before = tester.getSize(column).width;
      expect(
        find.bySemanticsLabel('Resize Destination column'),
        findsOneWidget,
      );
      semantics.dispose();
      await tester.drag(handle, const Offset(90, 0));
      await tester.pumpAndSettle(const Duration(milliseconds: 350));
      var resized = tester.getSize(column).width;
      expect(resized, closeTo(before + 90, 1));
      Focus.of(tester.element(handle)).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle(const Duration(milliseconds: 350));
      resized += 12;
      expect(tester.getSize(column).width, closeTo(resized, 1));
      expect(SettingsService().companionColumnWidths.values, contains(resized));
      final destination = find
          .descendant(
            of: find.byType(PatchMapRow).first,
            matching: find.byType(TextField),
          )
          .first;
      expect(tester.getSize(destination).width, closeTo(resized - 8, 1));
      source = source.replaceAll(
        "label = 'Destination', width = 288",
        "label = 'Where', width = 500",
      );
      final columns = RegExp(
        r'^      columns = \{\n(.*?)\n      \},',
        dotAll: true,
        multiLine: true,
      ).firstMatch(source)!;
      final rows = columns.group(1)!.split('\n');
      final ordered = [rows[0], rows[4], rows[1], rows[2], rows[3]].join('\n');
      source = source.replaceRange(
        columns.start,
        columns.end,
        '      columns = {\n$ordered\n      },',
      );
      await tester.pumpWidget(editor('reopened'));
      await settleCompanion(tester);
      expect(
        find.text('Where'),
        findsOneWidget,
        reason: tester
            .widgetList<Text>(find.byType(Text))
            .map((text) => text.data)
            .join(' | '),
      );
      expect(tester.getSize(column).width, resized);
      expect(
        tester.getRect(find.byKey(const ValueKey('column-sockets-group'))).left,
        lessThan(tester.getRect(column).left),
      );
      source = source.replaceAll(
        "label = 'Where', width = 500, min_width = 140",
        "label = 'Where', width = 288, min_width = 140, max_width = 300",
      );
      await tester.pumpWidget(editor('bounded'));
      await settleCompanion(tester);
      expect(tester.getSize(column).width, 300);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
    tags: ['regression'],
  );

  testWidgets(
    'AUX picker, editing, deletion and compact selection preserve the physical table',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 820));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final captureAux = Platform.environment['CAPTURE_PATCH_AUX'] == '1';
      if (captureAux) {
        final font = File('/System/Library/Fonts/SFNS.ttf');
        if (font.existsSync()) {
          final loader = FontLoader('Evidence');
          loader.addFont(
            Future.value(ByteData.sublistView(font.readAsBytesSync())),
          );
          await tester.runAsync(loader.load);
          await tester.pump();
        }
        final iconFont = File(
          '/Users/nealsanche/fvm/default/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
        );
        if (iconFont.existsSync()) {
          final loader = FontLoader('MaterialIcons');
          loader.addFont(
            Future.value(ByteData.sublistView(iconFont.readAsBytesSync())),
          );
          await tester.runAsync(loader.load);
          await tester.pump();
        }
      }
      final device = PatchMapDevice();
      final expanderCount = captureAux ? 8 : 1;
      for (var i = 0; i < expanderCount; i++) {
        device.map = device.map.addExpander(i % 4);
      }
      final boundary = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          theme:
              AppTheme.build(
                seedColor: AppTheme.defaultSeedColor,
                brightness: Brightness.dark,
              ).copyWith(
                textTheme: captureAux
                    ? ThemeData.dark().textTheme.apply(fontFamily: 'Evidence')
                    : null,
              ),
          home: Scaffold(
            body: RepaintBoundary(
              key: boundary,
              child: PatchMapEditor(
                evaluationRunner: evaluateCompanionDocument,
                transport: device,
                slotIndex: 0,
                watchInterval: null,
                download: (_) async =>
                    File('test/fixtures/patch_map/patch_helper.lua')
                        .readAsBytesSync(),
              ),
            ),
          ),
        ),
      );
      await settleCompanion(tester);
      final header = tester.getRect(find.text('Socket'));
      final add = find.byKey(const ValueKey('add-aux'));
      Future<void> addBus(int bus) async {
        await tester.ensureVisible(add);
        await tester.pumpAndSettle(const Duration(milliseconds: 350));
        await tester.tap(add);
        await tester.pumpAndSettle(const Duration(milliseconds: 350));
        final choice = find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('AUX $bus'),
        );
        await tester.ensureVisible(choice);
        await tester.pumpAndSettle(const Duration(milliseconds: 350));
        await tester.tap(choice);
        await settleCompanion(tester);
      }

      await addBus(44);
      expect(device.map.aux.single.bus, 44);
      expect(tester.getRect(find.text('Socket')), header);
      expect(
        find.descendant(
          of: find.byType(CompanionRecordRow),
          matching: find.byType(DropdownButton<int>),
        ),
        findsNothing,
      );
      final description = find.byKey(const ValueKey('aux-description-44'));
      await tester.ensureVisible(description);
      await tester.pumpAndSettle(const Duration(milliseconds: 350));
      await tester.enterText(description, 'Stereo effect return L');
      await settleCompanion(tester);
      await tester.enterText(
        find.byKey(const ValueKey('aux-group-44')),
        'Effects',
      );
      await settleCompanion(tester);
      expect(device.map.aux.single.description, 'Stereo effect return L');
      expect(device.map.aux.single.group, 'Effects');
      await tester.ensureVisible(
        find.byWidgetPredicate(
          (widget) => widget is Tooltip && widget.message == 'Remove AUX 44',
        ),
      );
      await tester.pumpAndSettle(const Duration(milliseconds: 350));
      final semantics = tester.ensureSemantics();
      await tester.pump();
      expect(find.bySemanticsLabel(RegExp('Remove AUX 44')), findsOneWidget);
      semantics.dispose();
      await tester.tap(
        find.byWidgetPredicate(
          (widget) => widget is Tooltip && widget.message == 'Remove AUX 44',
        ),
      );
      await tester.pumpAndSettle(const Duration(milliseconds: 350));
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle(const Duration(milliseconds: 350));
      expect(device.map.aux.single.description, 'Stereo effect return L');
      await tester.tap(
        find.byWidgetPredicate(
          (widget) => widget is Tooltip && widget.message == 'Remove AUX 44',
        ),
      );
      await tester.pumpAndSettle(const Duration(milliseconds: 350));
      await tester.tap(find.widgetWithText(TextButton, 'Remove'));
      await settleCompanion(tester);
      expect(device.map.aux, isEmpty);
      await addBus(44);
      expect(device.map.aux.single.description, isEmpty);
      await addBus(3);
      expect(device.map.aux.map((row) => row.bus), [3, 44]);
      await tester.ensureVisible(add);
      await tester.tap(add);
      await tester.pumpAndSettle(const Duration(milliseconds: 350));
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('AUX 44'),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('AUX 3'),
        ),
        findsNothing,
      );
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle(const Duration(milliseconds: 350));
      await tester.enterText(description, 'Stereo effect return L');
      await settleCompanion(tester);
      await tester.ensureVisible(find.text('Out 8'));
      await tester.pumpAndSettle(const Duration(milliseconds: 350));
      if (Platform.environment['CAPTURE_PATCH_AUX'] == '1') {
        await tester.runAsync(() async {
          final image =
              await (boundary.currentContext!.findRenderObject()!
                      as RenderRepaintBoundary)
                  .toImage();
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          File('docs/evidence/patch-helper/aux-desktop.png')
              .writeAsBytesSync(bytes!.buffer.asUint8List());
          image.dispose();
        });
      }
      await tester.binding.setSurfaceSize(const Size(430, 820));
      await tester.pumpAndSettle(const Duration(milliseconds: 350));
      await tester.tap(find.widgetWithText(TextButton, 'Sockets'));
      await tester.pumpAndSettle(const Duration(milliseconds: 350));
      final dot = find.byKey(const ValueKey('aux-dot-44'));
      await tester.ensureVisible(dot);
      await tester.pumpAndSettle(const Duration(milliseconds: 350));
      await tester.tap(dot);
      await tester.pumpAndSettle(const Duration(milliseconds: 350));
      expect(
        tester
            .widgetList<CompanionRecordRow>(find.byType(CompanionRecordRow))
            .singleWhere((row) => row.selected)
            .record['bus'],
        44,
      );
      expect(
        tester.getRect(find.text('AUX 44').first).left,
        greaterThanOrEqualTo(0),
      );
      await tester.tap(find.widgetWithText(TextButton, 'Sockets'));
      await tester.pumpAndSettle(const Duration(milliseconds: 350));
      expect(tester.takeException(), isNull);
      if (Platform.environment['CAPTURE_PATCH_AUX'] == '1') {
        await tester.runAsync(() async {
          final image =
              await (boundary.currentContext!.findRenderObject()!
                      as RenderRepaintBoundary)
                  .toImage();
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          File('docs/evidence/patch-helper/aux-compact.png')
              .writeAsBytesSync(bytes!.buffer.asUint8List());
          image.dispose();
        });
      }
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'slot name follows renames without moving or reloading the editor',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(430, 820));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final device = PatchMapDevice();
      var downloads = 0;
      Future<Uint8List?> download(String _) async {
        downloads++;
        return File('test/fixtures/patch_map/patch_helper.lua')
            .readAsBytesSync();
      }

      Widget editor(String name) => MaterialApp(
        home: Scaffold(
          body: PatchMapEditor(
            evaluationRunner: evaluateCompanionDocument,
            transport: device,
            slotIndex: 0,
            download: download,
            slotName: name,
            watchInterval: null,
          ),
        ),
      );
      await tester.pumpWidget(editor('Patch Helper'));
      await settleCompanion(tester);
      final title = find.byKey(const ValueKey('patch-map-slot-name'));
      final header = tester.getRect(find.text('Socket'));
      final indicator = tester.getRect(
        find.byKey(const ValueKey('patch-map-sync-indicator')),
      );
      final calls = downloads;
      final name = List.filled(32, 'W').join();
      await tester.pumpWidget(editor(name));
      await tester.pumpAndSettle(const Duration(milliseconds: 350));
      expect(find.text(name), findsOneWidget);
      expect(tester.widget<Text>(title).maxLines, 1);
      expect(tester.widget<Text>(title).overflow, TextOverflow.ellipsis);
      expect(tester.getRect(title).left, greaterThanOrEqualTo(indicator.right));
      expect(tester.getRect(find.text('Socket')), header);
      expect(
        tester.getRect(find.byKey(const ValueKey('patch-map-sync-indicator'))),
        indicator,
      );
      expect(downloads, calls);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(editor(''));
      await tester.pump();
      expect(find.text('Patch Helper'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
    tags: ['regression'],
  );

  testWidgets(
    'overlong text is rejected without shifting or desynchronizing rows',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 820));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final device = PatchMapDevice();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PatchMapEditor(
              evaluationRunner: evaluateCompanionDocument,
              transport: device,
              slotIndex: 0,
              download: (_) async =>
                  File('test/fixtures/patch_map/patch_helper.lua')
                      .readAsBytesSync(),
            ),
          ),
        ),
      );
      await settleCompanion(tester);
      final field = find
          .descendant(
            of: find.byType(PatchMapRow).first,
            matching: find.byType(TextField),
          )
          .first;
      final before = tester.getRect(field);
      await tester.enterText(field, 'D' * 32);
      await settleCompanion(tester);
      expect(device.map.connections.first.destination, 'D' * 32);
      await tester.enterText(field, 'X' * 33);
      await tester.pump();
      expect(tester.widget<TextField>(field).controller!.text, 'D' * 32);
      expect(device.map.connections.first.destination, 'D' * 32);
      expect(tester.getRect(field), before);
      expect(
        find.text('Destination must be at most 32 characters'),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox());
    },
    tags: ['regression'],
  );
  testWidgets(
    'Lua action dialog adds each model, cancels without writes and keeps layout stable',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 820));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final captureEditor = Platform.environment['CAPTURE_PATCH_EDITOR'] == '1';
      if (captureEditor) {
        final font = File('/System/Library/Fonts/SFNS.ttf');
        if (font.existsSync()) {
          final loader = FontLoader('Evidence');
          loader.addFont(
            Future.value(ByteData.sublistView(font.readAsBytesSync())),
          );
          await tester.runAsync(loader.load);
          await tester.pump();
        }
        final iconFont = File(
          '/Users/nealsanche/fvm/default/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
        );
        if (iconFont.existsSync()) {
          final loader = FontLoader('MaterialIcons');
          loader.addFont(
            Future.value(ByteData.sublistView(iconFont.readAsBytesSync())),
          );
          await tester.runAsync(loader.load);
          await tester.pump();
        }
      }
      final device = PatchMapDevice();
      final boundary = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) =>
              RepaintBoundary(key: boundary, child: child!),
          theme:
              AppTheme.build(
                seedColor: AppTheme.defaultSeedColor,
                brightness: Brightness.dark,
              ).copyWith(
                textTheme: captureEditor
                    ? ThemeData.dark().textTheme.apply(fontFamily: 'Evidence')
                    : null,
              ),
          home: Scaffold(
            body: PatchMapEditor(
              evaluationRunner: evaluateCompanionDocument,
              transport: device,
              slotIndex: 0,
              download: (_) async =>
                  File('test/fixtures/patch_map/patch_helper.lua')
                      .readAsBytesSync(),
            ),
          ),
        ),
      );
      await settleCompanion(tester);
      final semantics = tester.ensureSemantics();
      await tester.pump();
      expect(find.bySemanticsLabel('Add expander'), findsOneWidget);
      final action = find.byWidgetPredicate(
        (widget) => widget is Tooltip && widget.message == 'Add expander',
      );
      final header = tester.getRect(find.text('Socket'));
      expect(tester.getRect(action).right, greaterThan(1200));
      expect(
        tester
            .getRect(
              find.byWidgetPredicate(
                (widget) => widget is Tooltip && widget.message == 'Up to date',
              ),
            )
            .left,
        lessThan(60),
      );
      for (final model in PatchMap.expanderTypes) {
        expect(find.text(model), findsNothing);
      }
      await tester.tap(action);
      await tester.pumpAndSettle(const Duration(milliseconds: 350));
      expect(tester.getRect(find.text('Socket')), header);
      expect(
        tester.getSemantics(find.text('Add expander')).flagsCollection.isHeader,
        isTrue,
      );
      semantics.dispose();
      for (final model in PatchMap.expanderTypes) {
        expect(find.widgetWithText(TextButton, model), findsOneWidget);
      }
      if (Platform.environment['CAPTURE_PATCH_EDITOR'] == '1') {
        await tester.runAsync(() async {
          final image =
              await (boundary.currentContext!.findRenderObject()!
                      as RenderRepaintBoundary)
                  .toImage();
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          File('docs/evidence/patch-helper/expander-dialog.png')
              .writeAsBytesSync(bytes!.buffer.asUint8List());
          image.dispose();
        });
      }
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle(const Duration(milliseconds: 350));
      expect(find.byType(AlertDialog), findsNothing);
      expect(device.map.expanders, isEmpty);
      await tester.tap(action);
      await tester.pumpAndSettle(const Duration(milliseconds: 350));
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle(const Duration(milliseconds: 350));
      expect(device.map.expanders, isEmpty);
      for (var model = 0; model < PatchMap.expanderTypes.length; model++) {
        await tester.tap(action);
        await tester.pumpAndSettle(const Duration(milliseconds: 350));
        await tester.tap(
          find.widgetWithText(TextButton, PatchMap.expanderTypes[model]),
        );
        await settleCompanion(tester);
        expect(device.map.expanders.length, model + 1);
        expect(device.map.expanders.last.type, model);
        expect(find.byType(AlertDialog), findsNothing);
        expect(tester.getRect(find.text('Socket')), header);
      }
      while (device.map.expanders.length < PatchMap.maxNewExpanders) {
        device.map = device.map.addExpander(0);
      }
      device.revision++;
      await tester.pump(const Duration(seconds: 1));
      await settleCompanion(tester);
      expect(
        tester
            .widget<IconButton>(
              find.ancestor(of: action, matching: find.byType(IconButton)),
            )
            .onPressed,
        isNull,
      );
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'unnamed socket dots follow automatic edits and NT colour changes',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 820));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final device = PatchMapDevice();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PatchMapEditor(
              evaluationRunner: evaluateCompanionDocument,
              transport: device,
              slotIndex: 0,
              download: (_) async =>
                  File('test/fixtures/patch_map/patch_helper.lua')
                      .readAsBytesSync(),
            ),
          ),
        ),
      );
      await settleCompanion(tester);
      final header = tester.getRect(find.text('Socket'));
      Color? dotColour() =>
          (tester
                      .widget<Container>(
                        find.byKey(const ValueKey('socket-colour-0')),
                      )
                      .decoration
                  as BoxDecoration)
              .color;
      expect(dotColour(), isNull);
      final selector = find.descendant(
        of: find.byType(PatchMapRow).first,
        matching: find.byType(DropdownButton<int>),
      );
      tester.widget<DropdownButton<int>>(selector).onChanged!(8);
      await tester.pump();
      await tester.pump();
      expect(dotColour(), patchCableColours[8]);
      expect(tester.getRect(find.text('Socket')), header);
      // Protect automatic colour-only writes on unnamed sockets, including
      // the debounce boundary; named destination edits do not cover this path.
      await tester.pump(const Duration(milliseconds: 299));
      expect(device.map.connections[0].colour, 0);
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pumpAndSettle(const Duration(milliseconds: 350));
      expect(device.map.connections[0].colour, 8);
      expect(device.map.connections[0].destination, isEmpty);
      device.changeProperty(1, 4);
      await settleCompanion(tester);
      expect(dotColour(), patchCableColours[4]);
      expect(tester.getRect(find.text('Socket')), header);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'SD Lua table, minimap selection, pending edits and narrow layout',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 820));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final captureEditor = Platform.environment['CAPTURE_PATCH_EDITOR'] == '1';
      if (captureEditor) {
        final font = File('/System/Library/Fonts/SFNS.ttf');
        if (font.existsSync()) {
          final loader = FontLoader('Evidence');
          loader.addFont(
            Future.value(ByteData.sublistView(font.readAsBytesSync())),
          );
          await tester.runAsync(loader.load);
          await tester.pump();
        }
      }
      final device = PatchMapDevice();
      device.map = device.map
          .addExpander(0)
          .addExpander(1)
          .withConnection(
            PatchConnection(socket: 0, destination: 'Plaits out', colour: 4),
          );
      device.map = device.map
          .withConnection(
            PatchConnection(
              socket: 12,
              destination: 'Mimeophon L',
              colour: 8,
              tag: 1,
              group: 'Effects',
            ),
          )
          .withConnection(
            PatchConnection(
              socket: 20,
              destination: 'Plaits V/oct',
              colour: 9,
              tag: 2,
              group: 'Voice',
            ),
          )
          .withConnection(
            PatchConnection(
              socket: 28,
              destination: 'Plaits trig',
              colour: 6,
              tag: 3,
              group: 'Voice',
            ),
          );
      if (captureEditor) {
        final iconFont = File(
          '/Users/nealsanche/fvm/default/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
        );
        if (iconFont.existsSync()) {
          final loader = FontLoader('MaterialIcons');
          loader.addFont(
            Future.value(ByteData.sublistView(iconFont.readAsBytesSync())),
          );
          await tester.runAsync(loader.load);
          await tester.pump();
        }
      }
      final boundary = GlobalKey();
      final rootBoundary = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) =>
              RepaintBoundary(key: rootBoundary, child: child!),
          theme:
              AppTheme.build(
                seedColor: AppTheme.defaultSeedColor,
                brightness: Brightness.dark,
              ).copyWith(
                textTheme: captureEditor
                    ? ThemeData.dark().textTheme.apply(fontFamily: 'Evidence')
                    : null,
              ),
          home: Scaffold(
            body: RepaintBoundary(
              key: boundary,
              child: ColoredBox(
                color: AppTheme.build(
                  seedColor: AppTheme.defaultSeedColor,
                  brightness: Brightness.dark,
                ).colorScheme.surface,
                child: PatchMapEditor(
                  evaluationRunner: evaluateCompanionDocument,
                  transport: device,
                  watchInterval: const Duration(seconds: 1),
                  slotIndex: 0,
                  download: (_) async =>
                      File('test/fixtures/patch_map/patch_helper.lua')
                          .readAsBytesSync(),
                ),
              ),
            ),
          ),
        ),
      );
      expect(find.text('Load SD companion'), findsNothing);
      await settleCompanion(tester);
      expect(find.text('Sockets'), findsOneWidget);
      expect(find.text('Patch title'), findsNothing);
      expect(find.text('Reload companion & map'), findsNothing);
      expect(find.textContaining('Save the preset'), findsNothing);
      expect(
        find.byWidgetPredicate(
          (widget) => widget is Tooltip && widget.message == 'Up to date',
        ),
        findsOneWidget,
      );
      final semantics = tester.ensureSemantics();
      await tester.pump();
      expect(find.bySemanticsLabel('Up to date'), findsOneWidget);

      device.changeProperty(0, 36);
      await tester.pump(const Duration(seconds: 1));
      await settleCompanion(tester);
      await tester.pumpAndSettle(const Duration(milliseconds: 350));
      final selected = tester
          .widgetList<PatchMapRow>(find.byType(PatchMapRow))
          .singleWhere((row) => row.selected);
      expect(selected.row.socket, 35);
      expect(tester.getRect(find.text('E2 Out 8').first).bottom, lessThan(820));
      expect(find.bySemanticsLabel('E2 Out 8, Unused, None'), findsOneWidget);
      semantics.dispose();
      if (Platform.environment['CAPTURE_PATCH_EDITOR'] == '1') {
        await tester.runAsync(() async {
          final image =
              await (boundary.currentContext!.findRenderObject()!
                      as RenderRepaintBoundary)
                  .toImage();
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          final file = File('docs/evidence/patch-helper/editor-desktop.png');
          file.parent.createSync(recursive: true);
          file.writeAsBytesSync(bytes!.buffer.asUint8List());
          image.dispose();
        });
      }
      await tester.tap(find.byKey(const ValueKey('socket-dot-0')));
      await tester.pumpAndSettle(const Duration(milliseconds: 350));
      final stableHeader = tester.getRect(find.text('Socket'));
      final destination = find.widgetWithText(TextField, 'Plaits out');
      await tester.tap(destination);
      final modifier = defaultTargetPlatform == TargetPlatform.macOS
          ? LogicalKeyboardKey.metaLeft
          : LogicalKeyboardKey.controlLeft;
      await tester.sendKeyDownEvent(modifier);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
      await tester.sendKeyUpEvent(modifier);
      final destinationField = tester.widget<TextField>(destination);
      expect(
        destinationField.controller!.selection,
        TextSelection(baseOffset: 0, extentOffset: 'Plaits out'.length),
      );
      await tester.enterText(destination, 'Rings odd');
      await tester.pump();
      expect(
        find.byWidgetPredicate(
          (widget) => widget is Tooltip && widget.message == 'Syncing',
        ),
        findsOneWidget,
      );
      expect(tester.getRect(find.text('Socket')), stableHeader);
      expect(device.map.connections.first.destination, 'Plaits out');
      await settleCompanion(tester);
      expect(device.map.connections.first.destination, 'Rings odd');
      expect(
        find.byWidgetPredicate(
          (widget) => widget is Tooltip && widget.message == 'Syncing',
        ),
        findsNothing,
      );
      final nextRow = find.byType(PatchMapRow).at(1);
      final stableRow = tester.getRect(nextRow);
      await tester.enterText(find.byKey(const ValueKey('tag-0')), '13');
      await tester.pumpAndSettle(const Duration(milliseconds: 350));
      expect(
        find.text('Tag must be an integer from 1 to 12, or blank.'),
        findsOneWidget,
      );
      expect(tester.getRect(nextRow), stableRow);
      expect(device.map.connections.first.tag, 0);
      await tester.enterText(find.byKey(const ValueKey('tag-0')), '7');
      await settleCompanion(tester);
      expect(device.map.connections.first.tag, 7);
      await tester.enterText(find.byKey(const ValueKey('tag-0')), '');
      await settleCompanion(tester);
      expect(device.map.connections.first.tag, 0);

      // Pausing the app stops periodic reads; resuming receives later changes.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      final pausedFrames = device.frames.length;
      await tester.pump(const Duration(seconds: 3));
      expect(device.frames.length, pausedFrames);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);

      await tester.binding.setSurfaceSize(const Size(1280, 420));
      await tester.pumpAndSettle(const Duration(milliseconds: 350));
      await tester.drag(
        find.byKey(const ValueKey('desktop-minimap-scroll')),
        const Offset(0, -300),
      );
      await tester.pumpAndSettle(const Duration(milliseconds: 350));
      await tester.tap(find.byKey(const ValueKey('socket-dot-35')));
      await tester.pumpAndSettle(const Duration(milliseconds: 350));
      expect(tester.takeException(), isNull);
      expect(
        tester.getRect(find.byKey(const ValueKey('socket-dot-35'))).bottom,
        lessThan(420),
      );

      await tester.binding.setSurfaceSize(const Size(707, 853));
      await tester.pumpAndSettle(const Duration(milliseconds: 350));
      await tester.tap(find.text('Sockets'));
      await tester.pumpAndSettle(const Duration(milliseconds: 350));
      expect(tester.takeException(), isNull);
      expect(
        tester.getSize(find.byKey(const ValueKey('socket-dot-0'))),
        const Size(48, 48),
      );
      if (Platform.environment['CAPTURE_PATCH_EDITOR'] == '1') {
        await tester.runAsync(() async {
          final image =
              await (boundary.currentContext!.findRenderObject()!
                      as RenderRepaintBoundary)
                  .toImage();
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          File('docs/evidence/patch-helper/editor-compact.png')
              .writeAsBytesSync(bytes!.buffer.asUint8List());
          image.dispose();
        });
      }
      await tester.tap(find.byKey(const ValueKey('socket-dot-0')));
      await tester.pumpAndSettle(const Duration(milliseconds: 350));
      await tester.enterText(
        find.widgetWithText(TextField, 'Rings odd'),
        'Updated destination',
      );
      await tester.pump();
      final compactHeader = tester.getRect(find.text('Socket'));
      device.changeProperty(2, 5);
      await tester.pump(const Duration(seconds: 1));
      await settleCompanion(tester);
      expect(
        find.widgetWithText(TextField, 'Updated destination'),
        findsOneWidget,
      );
      expect(
        device.map.connections[0].destination,
        'Updated destination',
        reason: tester
            .widgetList<Tooltip>(find.byType(Tooltip))
            .map((t) => t.message)
            .join('; '),
      );
      expect(find.text('Apply row'), findsNothing);
      expect(find.text('Discard edits'), findsNothing);
      expect(device.map.connections[35].tag, 5);
      expect(tester.getRect(find.text('Socket')), compactHeader);
      await settleCompanion(tester);
      await tester.binding.setSurfaceSize(const Size(1280, 820));
      await tester.pumpAndSettle(const Duration(milliseconds: 350));
      final rename = find.byWidgetPredicate(
        (widget) =>
            widget is Tooltip &&
            widget.message == 'Rename Expander 1 · NTX-8CV',
      );
      await tester.ensureVisible(rename);
      await tester.tap(rename);
      await tester.pumpAndSettle(const Duration(milliseconds: 350));
      await tester.enterText(
        find.widgetWithText(TextField, 'Expander 1'),
        'Draft expander',
      );
      device.changeProperty(2, 6);
      await tester.pump(const Duration(seconds: 1));
      await settleCompanion(tester);
      expect(find.widgetWithText(TextField, 'Draft expander'), findsOneWidget);
      expect(device.map.expanders.first.name, 'Draft expander');
      expect(find.text('Apply'), findsNothing);
      await tester.tap(find.widgetWithText(TextButton, 'Close'));
      await tester.pumpAndSettle(const Duration(milliseconds: 350));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      final closedFrames = device.frames.length;
      await tester.pump(const Duration(seconds: 3));
      expect(device.frames.length, closedFrames);
    },
  );
}
