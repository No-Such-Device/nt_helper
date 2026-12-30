import 'dart:async';
import 'dart:ui' show SemanticsAction, Tristate;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nt_helper/cubit/disting_cubit.dart';
import 'package:nt_helper/db/daos/plugin_installations_dao.dart';
import 'package:nt_helper/db/database.dart';
import 'package:nt_helper/models/gallery_models.dart';
import 'package:nt_helper/services/gallery_service.dart';
import 'package:nt_helper/services/settings_service.dart';
import 'package:nt_helper/ui/plugin_gallery_screen.dart';

class _Disting extends Mock implements DistingCubit {}

class _Database extends Mock implements AppDatabase {}

class _Settings extends Mock implements SettingsService {}

class _GalleryService extends GalleryService {
  _GalleryService() : super(settingsService: _Settings());

  Completer<Gallery>? refresh;
  final installs = <String>[];
  final failures = <String>{};
  var finishInstall = Completer<void>();
  final gallery = Gallery(
    version: '1',
    lastUpdated: DateTime(2026),
    metadata: const GalleryMetadata(
      name: 'Gallery',
      description: '',
      maintainer: GalleryMaintainer(name: 'Fixture'),
    ),
    authors: const {'Fixture': PluginAuthor(name: 'North Star Audio Workshop')},
    categories: const [PluginCategory(id: 'fx', name: 'Time-based effects')],
    plugins: [
      for (final name in ['Echo', 'Delay', 'Reverb', 'Chorus', 'Phaser'])
        GalleryPlugin(
          id: name,
          name: name,
          description: 'Effect',
          type: GalleryPluginType.lua,
          author: 'Fixture',
          category: 'fx',
          tags: name == 'Echo' ? const ['delay'] : const [],
          repository: const PluginRepository(
            owner: 'fixture',
            name: 'plugin',
            url: 'https://example.invalid',
          ),
          releases: const PluginReleases(latest: '2.0'),
          installation: const PluginInstallation(targetPath: '/programs/lua'),
        ),
    ],
  );

  @override
  Future<void> prepareCache() async {}

  @override
  Future<Gallery> fetchGallery({bool forceRefresh = false}) async {
    if (forceRefresh && refresh != null) return refresh!.future;
    return gallery;
  }

  @override
  Future<SampleInstallationResult?> installPlugin(
    GalleryPlugin plugin, {
    required distingInstallPlugin,
    distingInstallSample,
    distingInstallPreset,
    selectPresetFolder,
    onProgress,
    cachedArchiveBytes,
    selectedPlugins,
    onCleanupOutcome,
    onPresetInstallComplete,
  }) async {
    installs.add(plugin.id);
    if (failures.contains(plugin.id)) throw Exception('Download failed');
    onProgress?.call(PluginInstallPhase.downloading, 0.5);
    await finishInstall.future;
    return null;
  }

  @override
  Future<Map<String, PluginUpdateInfo>> compareWithInstalledVersions(
    Gallery gallery, {
    Set<String>? devicePluginGuids,
    Map<String, String>? devicePluginPaths,
  }) async => {
    for (final name in ['Echo', 'Delay', 'Reverb', 'Chorus'])
      name: PluginUpdateInfo(
        pluginId: name,
        pluginName: name,
        installedVersion: name == 'Chorus' ? '2.0' : '1.0',
        availableVersion: '2.0',
        updateAvailable: name != 'Chorus',
      ),
  };
}

Future<_GalleryService> _showGallery(
  WidgetTester tester, {
  Size size = const Size(1000, 1200),
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  final disting = _Disting();
  final service = _GalleryService();
  when(() => disting.state).thenReturn(const DistingState.initial());
  when(() => disting.stream).thenAnswer((_) => const Stream.empty());
  await tester.pumpWidget(
    MaterialApp(
      home: PluginGalleryScreen(
        distingCubit: disting,
        database: _Database(),
        galleryService: service,
      ),
    ),
  );
  await tester.pumpAndSettle();
  return service;
}

void main() {
  testWidgets(
    'each plugin section can be collapsed and reopened independently',
    (tester) async {
      await _showGallery(tester);
      final updates = find.text('Updates Available (3)');
      final installed = find.text('Installed (1)');
      final available = find.text('Available (1)');
      expect(find.text('Echo'), findsOneWidget);
      expect(find.text('Delay'), findsOneWidget);
      expect(find.text('Reverb'), findsOneWidget);
      expect(find.text('Chorus'), findsOneWidget);
      expect(find.text('Phaser'), findsOneWidget);

      await tester.tap(installed);
      await tester.pump();
      expect(find.text('Chorus'), findsNothing);
      expect(find.text('Echo'), findsOneWidget);
      expect(find.text('Phaser'), findsOneWidget);

      await tester.tap(available);
      await tester.pump();
      await tester.tap(updates);
      await tester.pump();
      expect(find.text('Echo'), findsNothing);
      expect(find.text('Delay'), findsNothing);
      expect(find.text('Reverb'), findsNothing);
      expect(find.text('Chorus'), findsNothing);
      expect(find.text('Phaser'), findsNothing);
      expect(find.text('Update All'), findsOneWidget);
      expect(find.text('No plugins found'), findsNothing);

      for (final header in [updates, installed, available]) {
        await tester.tap(header);
        await tester.pump();
      }
      expect(find.byTooltip('Update'), findsNWidgets(3));
      expect(find.byTooltip('Reinstall'), findsOneWidget);
      expect(find.byTooltip('Install'), findsOneWidget);
    },
  );

  testWidgets(
    'Update All queues only matching updates without opening the section',
    (tester) async {
      final service = await _showGallery(tester);
      await tester.enterText(find.byType(TextField), 'delay');
      await tester.pump();
      final updates = find.text('Updates Available (2)');
      final updateAll = find.text('Update All');
      await tester.tap(updates);
      await tester.pump();
      expect(service.installs, isEmpty);
      final heading = tester.getRect(updates);
      await tester.tap(updateAll);
      await tester.pump();
      expect(service.installs, ['Echo']);
      expect(find.text('Echo'), findsNothing);
      expect(tester.getRect(updates), heading);
      expect(
        tester
            .getSemantics(find.text('Installing… 2 remaining'))
            .flagsCollection
            .isLiveRegion,
        isTrue,
      );
      expect(
        tester.getSemantics(updateAll).flagsCollection.isEnabled,
        Tristate.isFalse,
      );
      service.finishInstall.complete();
      await tester.pumpAndSettle();
      expect(service.installs, ['Echo', 'Delay']);
      expect(tester.getRect(updates), heading);
      expect(
        tester
            .getSemantics(find.text('Installation complete'))
            .flagsCollection
            .isLiveRegion,
        isTrue,
      );
      expect(
        tester.getSemantics(updates).flagsCollection.isExpanded,
        Tristate.isFalse,
      );
      await tester.pump(const Duration(seconds: 3));
      expect(find.text('Installation complete'), findsNothing);
      expect(tester.getRect(updates), heading);
      await tester.enterText(find.byType(TextField), '');
      await tester.pump();
      expect(find.text('Updates Available (3)'), findsOneWidget);
      expect(find.text('Chorus'), findsOneWidget);
      expect(find.text('Phaser'), findsOneWidget);
    },
  );

  testWidgets(
    'a failed update is counted until the whole batch finishes and a retry starts fresh',
    (tester) async {
      final service = await _showGallery(tester);
      service.failures.add('Echo');
      await tester.tap(find.text('Updates Available (3)'));
      await tester.pump();
      await tester.tap(find.text('Update All'));
      await tester.pump();
      expect(service.installs, ['Echo', 'Delay']);
      await tester.pump(const Duration(seconds: 6));
      expect(find.text('Installing… 2 remaining'), findsOneWidget);
      service.finishInstall.complete();
      await tester.pumpAndSettle();
      expect(service.installs, ['Echo', 'Delay', 'Reverb']);
      expect(find.text('1 of 3 failed'), findsOneWidget);
      expect(find.text('Installation complete'), findsNothing);

      service.failures.clear();
      service.finishInstall = Completer<void>();
      await tester.tap(find.text('Update All'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 3));
      expect(find.text('Installing… 3 remaining'), findsOneWidget);
      service.finishInstall.complete();
      await tester.pumpAndSettle();
      expect(find.text('Installation complete'), findsOneWidget);
      expect(find.text('1 of 3 failed'), findsNothing);
    },
  );

  testWidgets(
    'successful and failed installs expire even when their rows are hidden',
    (tester) async {
      final service = await _showGallery(tester);
      final available = find.text('Available (1)');
      await tester.tap(find.byTooltip('Install'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Downloading...'), findsOneWidget);
      expect(find.text('50%'), findsOneWidget);
      await tester.tap(available);
      await tester.pump();
      service.finishInstall.complete();
      await tester.pump();
      await tester.pump(const Duration(seconds: 3));
      await tester.tap(available);
      await tester.pump();
      expect(find.byTooltip('Install'), findsOneWidget);

      service.finishInstall = Completer<void>();
      await tester.tap(find.byTooltip('Install'));
      await tester.tap(available);
      await tester.pump();
      service.finishInstall.completeError(Exception('Download failed'));
      await tester.pump();
      expect(find.text('Installation failed'), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
      await tester.tap(available);
      await tester.pump();
      expect(find.byTooltip('Install'), findsOneWidget);
      expect(find.text('Failed'), findsNothing);
    },
  );

  testWidgets(
    'a narrow update header stays separate from Update All when reopened',
    (tester) async {
      await _showGallery(tester, size: const Size(390, 940));
      final header = find.text('Updates Available (3)');
      final updateAll = find.text('Update All');
      final button = tester.getRect(updateAll);
      expect(tester.getRect(header).overlaps(button), isFalse);
      await tester.tap(header);
      await tester.pump();
      expect(find.text('Echo'), findsNothing);
      expect(tester.getRect(updateAll), button);
      await tester.tap(header);
      await tester.pump();
      expect(find.text('Echo'), findsOneWidget);
      expect(find.text('North Star Audio Workshop'), findsWidgets);
      expect(find.text('Time-based effects'), findsWidgets);
      expect(tester.getRect(updateAll), button);
    },
  );

  testWidgets(
    'collapsed sections keep their identity and filtered counts through search and refresh',
    (tester) async {
      final service = await _showGallery(tester);
      final updates = find.text('Updates Available (3)');
      final search = find.byType(TextField);
      await tester.tap(updates);
      await tester.pump();
      await tester.enterText(search, 'ech');
      await tester.pump();
      expect(find.text('Updates Available (1)'), findsOneWidget);
      expect(find.text('Echo'), findsNothing);
      expect(find.text('Update All'), findsNothing);
      expect(find.text('Installed (1)'), findsNothing);
      expect(find.text('Available (1)'), findsNothing);

      await tester.enterText(search, 'phas');
      await tester.pump();
      expect(find.textContaining('Updates Available'), findsNothing);
      expect(find.text('Phaser'), findsOneWidget);
      await tester.enterText(search, '');
      await tester.pump();
      expect(updates, findsOneWidget);
      expect(find.text('Echo'), findsNothing);
      expect(find.text('Delay'), findsNothing);

      final heading = tester.getRect(updates);
      final installed = tester.getRect(find.text('Installed (1)'));
      service.refresh = Completer<Gallery>();
      await tester.tap(find.byTooltip('Refresh Gallery'));
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(tester.getRect(updates), heading);
      expect(tester.getRect(find.text('Installed (1)')), installed);
      service.refresh!.complete(service.gallery);
      await tester.pumpAndSettle();
      expect(tester.getRect(updates), heading);
      expect(tester.getRect(find.text('Installed (1)')), installed);
      expect(find.text('Echo'), findsNothing);
      expect(find.text('Chorus'), findsOneWidget);
      expect(find.text('Phaser'), findsOneWidget);
    },
  );

  testWidgets(
    'section headings expose their state and toggle from the keyboard',
    (tester) async {
      await _showGallery(tester);
      await tester.tap(find.byType(TextField));
      await tester.pump();
      const titles = [
        'Updates Available (3)',
        'Installed (1)',
        'Available (1)',
      ];
      bool focused(String title) =>
          Focus.of(tester.element(find.text(title))).hasFocus;
      Future<void> tab() async {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
      }

      for (var i = 0; i < 8 && !focused('Featured'); i++) {
        await tab();
      }
      expect(focused('Featured'), isTrue);
      for (final title in titles) {
        final header = find.text(title);
        final data = tester.getSemantics(header).getSemanticsData();
        expect(data.label, title);
        expect(data.flagsCollection.isHeader, isTrue);
        expect(data.flagsCollection.isButton, isTrue);
        expect(data.flagsCollection.isExpanded, Tristate.isTrue);
        expect(data.hasAction(SemanticsAction.tap), isTrue);
        expect(data.hasAction(SemanticsAction.collapse), isTrue);
        final heading = find.semantics.byLabel(title);
        tester.semantics.performAction(heading, SemanticsAction.collapse);
        await tester.pump();
        final collapsed = tester.getSemantics(header).getSemanticsData();
        expect(collapsed.flagsCollection.isExpanded, Tristate.isFalse);
        expect(collapsed.hasAction(SemanticsAction.expand), isTrue);
        tester.semantics.performAction(heading, SemanticsAction.expand);
        await tester.pump();
        expect(
          tester.getSemantics(header).flagsCollection.isExpanded,
          Tristate.isTrue,
        );

        await tab();
        if (title != titles.first) {
          for (var i = 0; i < 12 && !titles.any(focused); i++) {
            await tab();
          }
        }
        expect(
          tester.getSemantics(header).flagsCollection.isFocused,
          Tristate.isTrue,
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        expect(
          tester.getSemantics(header).flagsCollection.isExpanded,
          Tristate.isFalse,
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        await tester.pump();
        expect(
          tester.getSemantics(header).flagsCollection.isExpanded,
          Tristate.isTrue,
        );
      }
    },
  );
}
