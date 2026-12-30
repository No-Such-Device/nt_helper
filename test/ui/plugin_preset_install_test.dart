import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nt_helper/cubit/disting_cubit.dart';
import 'package:nt_helper/db/daos/plugin_installations_dao.dart';
import 'package:nt_helper/db/database.dart';
import 'package:nt_helper/models/gallery_models.dart';
import 'package:nt_helper/models/plugin_cleanup_outcome.dart';
import 'package:nt_helper/services/gallery_service.dart';
import 'package:nt_helper/services/settings_service.dart';
import 'package:nt_helper/ui/plugin_gallery_screen.dart';
import 'package:nt_helper/ui/widgets/preset_folder_picker_dialog.dart';

class _MockDistingCubit extends Mock implements DistingCubit {}

class _MockDatabase extends Mock implements AppDatabase {}

class _MockSettingsService extends Mock implements SettingsService {}

List<int> _zip(Map<String, List<int>> files) {
  final archive = Archive();
  for (final entry in files.entries) {
    archive.addFile(ArchiveFile.bytes(entry.key, entry.value));
  }
  return ZipEncoder().encode(archive);
}

class _FixtureGalleryService extends GalleryService {
  _FixtureGalleryService({required this.archiveByPluginId})
    : super(
        settingsService: _MockSettingsService(),
        fileInstallRetryBaseDelay: Duration.zero,
      );

  final Map<String, List<int>> archiveByPluginId;

  late final gallery = Gallery(
    version: '1',
    lastUpdated: DateTime(2026),
    metadata: const GalleryMetadata(
      name: 'Gallery',
      description: '',
      maintainer: GalleryMaintainer(name: 'Fixture'),
    ),
    authors: const {'Fixture': PluginAuthor(name: 'Fixture Author')},
    categories: const [PluginCategory(id: 'fx', name: 'Effects')],
    plugins: [
      for (final id in archiveByPluginId.keys)
        GalleryPlugin(
          id: id,
          name: id,
          description: 'Test plugin $id',
          type: GalleryPluginType.lua,
          author: 'Fixture',
          category: 'fx',
          repository: const PluginRepository(
            owner: 'fixture',
            name: 'plugin',
            url: 'https://example.invalid',
          ),
          releases: const PluginReleases(latest: '1.0.0'),
          installation: const PluginInstallation(targetPath: 'programs/lua'),
        ),
    ],
  );

  @override
  Future<void> prepareCache() async {}

  @override
  Future<Gallery> fetchGallery({bool forceRefresh = false}) async => gallery;

  @override
  Future<Map<String, PluginUpdateInfo>> compareWithInstalledVersions(
    Gallery gallery, {
    Set<String>? devicePluginGuids,
    Map<String, String>? devicePluginPaths,
  }) async => const {};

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
  }) {
    return super.installPlugin(
      plugin,
      distingInstallPlugin: distingInstallPlugin,
      distingInstallSample: distingInstallSample,
      distingInstallPreset: distingInstallPreset,
      selectPresetFolder: selectPresetFolder,
      onProgress: onProgress,
      cachedArchiveBytes: cachedArchiveBytes ?? archiveByPluginId[plugin.id],
      selectedPlugins: selectedPlugins,
      onCleanupOutcome: onCleanupOutcome,
      onPresetInstallComplete: onPresetInstallComplete,
    );
  }
}

Future<({_MockDistingCubit disting, _FixtureGalleryService service})>
_pumpGallery(
  WidgetTester tester, {
  required Map<String, List<int>> archives,
  LocalPluginFilePicker? pickLocalPluginFile,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(1100, 900);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);

  final disting = _MockDistingCubit();
  final service = _FixtureGalleryService(archiveByPluginId: archives);

  when(() => disting.state).thenReturn(const DistingState.initial());
  when(() => disting.stream).thenAnswer((_) => const Stream.empty());
  when(
    () => disting.installPlugin(
      any(),
      any(),
      onProgress: any(named: 'onProgress'),
      galleryPluginId: any(named: 'galleryPluginId'),
      galleryPluginVersion: any(named: 'galleryPluginVersion'),
    ),
  ).thenAnswer((_) async => const PluginCleanupSkipped());
  when(
    () => disting.installSampleFile(
      any(),
      any(),
      onProgress: any(named: 'onProgress'),
    ),
  ).thenAnswer((_) async => true);

  await tester.pumpWidget(
    MaterialApp(
      home: PluginGalleryScreen(
        distingCubit: disting,
        database: _MockDatabase(),
        galleryService: service,
        pickLocalPluginFile: pickLocalPluginFile,
      ),
    ),
  );
  await tester.pumpAndSettle();
  return (disting: disting, service: service);
}

void main() {
  setUpAll(() {
    registerFallbackValue(Uint8List(0));
  });

  testWidgets(
    'gallery install with standard presets/ shows live summary with stable layout and no snackbars',
    (tester) async {
      final fixture = await _pumpGallery(
        tester,
        archives: {
          'Echo': _zip({
            'echo.lua': utf8.encode('-- lua'),
            'presets/Echo/a.json': utf8.encode('{}'),
            'presets/Echo/b.json': utf8.encode('{}'),
            'presets/Echo/existing.json': utf8.encode('{}'),
            'package.json': utf8.encode('{}'),
          }),
        },
      );

      final presetTargets = <String>[];
      when(
        () => fixture.disting.installPresetFile(
          any(),
          any(),
          onProgress: any(named: 'onProgress'),
        ),
      ).thenAnswer((invocation) async {
        final target = invocation.positionalArguments.first as String;
        presetTargets.add(target);
        return !target.endsWith('/existing.json');
      });

      final heading = find.text('Available (1)');
      final headingRectBefore = tester.getRect(heading);

      await tester.tap(find.byTooltip('Install'));
      await tester.pumpAndSettle();

      // No folder picker dialog for standard presets/ layout.
      expect(find.byType(PresetFolderPickerDialog), findsNothing);
      // No success snackbars.
      expect(find.byType(SnackBar), findsNothing);

      expect(presetTargets, [
        '/presets/Echo/a.json',
        '/presets/Echo/b.json',
        '/presets/Echo/existing.json',
      ]);

      final summaryText = find.text(
        'Installation complete · Installed 2 presets, skipped 1 existing',
      );
      expect(summaryText, findsOneWidget);
      expect(
        tester.getSemantics(summaryText).flagsCollection.isLiveRegion,
        isTrue,
      );
      expect(
        find.text('Installed 2 presets, skipped 1 existing'),
        findsOneWidget,
      );
      // Layout stability: heading did not move.
      expect(tester.getRect(heading), headingRectBefore);

      // Summary clears cleanly after 5s without shifting layout.
      await tester.pump(const Duration(seconds: 6));
      expect(summaryText, findsNothing);
      expect(tester.getRect(heading), headingRectBefore);
    },
  );

  testWidgets(
    'non-standard preset layout opens accessible folder picker for selection and skip',
    (tester) async {
      final fixture = await _pumpGallery(
        tester,
        archives: {
          'Synth': _zip({
            'synth.lua': utf8.encode('-- lua'),
            'factory_patches/lead.json': utf8.encode('{}'),
            'factory_patches/sub/pad.json': utf8.encode('{}'),
            'docs/config.json': utf8.encode('{}'),
          }),
        },
      );

      final presetTargets = <String>[];
      when(
        () => fixture.disting.installPresetFile(
          any(),
          any(),
          onProgress: any(named: 'onProgress'),
        ),
      ).thenAnswer((invocation) async {
        presetTargets.add(invocation.positionalArguments.first as String);
        return true;
      });

      // First install: select `factory_patches` in dialog.
      await tester.tap(find.byTooltip('Install'));
      await tester.pumpAndSettle();

      expect(find.byType(PresetFolderPickerDialog), findsOneWidget);
      expect(
        tester
            .getSemantics(find.text('Install Bundled Presets'))
            .flagsCollection
            .isHeader,
        isTrue,
      );
      expect(find.text('factory_patches'), findsOneWidget);
      expect(find.text('docs'), findsOneWidget);

      await tester.tap(find.text('factory_patches'));
      await tester.pump();
      await tester.tap(find.text('Install Presets'));
      await tester.pumpAndSettle();

      expect(presetTargets, [
        '/presets/factory_patches/lead.json',
        '/presets/factory_patches/sub/pad.json',
      ]);
      expect(
        find.text('Installation complete · Installed 2 presets'),
        findsOneWidget,
      );

      // Expire status, then test Skip Presets.
      await tester.pump(const Duration(seconds: 6));
      presetTargets.clear();

      await tester.tap(find.byTooltip('Install'));
      await tester.pumpAndSettle();
      expect(find.byType(PresetFolderPickerDialog), findsOneWidget);

      await tester.tap(find.text('Skip Presets'));
      await tester.pumpAndSettle();

      expect(presetTargets, isEmpty);
      expect(find.text('Installation complete'), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
    },
  );

  testWidgets(
    'Install from File supports local plugin .zip with presets and fallback picker',
    (tester) async {
      final standardZip = Uint8List.fromList(
        _zip({
          'MyPlugin-v1.0/programs/plug-ins/local.o': [1, 2, 3],
          'MyPlugin-v1.0/presets/LocalPlugin/init.json': utf8.encode('{}'),
          'MyPlugin-v1.0/presets/LocalPlugin/existing.json': utf8.encode('{}'),
        }),
      );
      final nonStandardZip = Uint8List.fromList(
        _zip({
          'local.lua': utf8.encode('-- lua'),
          'MyBank/demo.json': utf8.encode('{}'),
        }),
      );

      var pickCount = 0;
      final fixture = await _pumpGallery(
        tester,
        archives: {
          'Placeholder': _zip({'p.lua': utf8.encode('--')}),
        },
        pickLocalPluginFile: () async {
          pickCount++;
          if (pickCount == 1) {
            return (name: 'MyPlugin-v1.0.zip', bytes: standardZip);
          }
          return (name: 'NonStandard.zip', bytes: nonStandardZip);
        },
      );

      final installedPlugins = <String>[];
      final installedPresets = <String>[];
      when(
        () => fixture.disting.installPlugin(
          any(),
          any(),
          onProgress: any(named: 'onProgress'),
          galleryPluginId: any(named: 'galleryPluginId'),
          galleryPluginVersion: any(named: 'galleryPluginVersion'),
        ),
      ).thenAnswer((invocation) async {
        installedPlugins.add(invocation.positionalArguments.first as String);
        return const PluginCleanupSkipped();
      });
      when(
        () => fixture.disting.installPresetFile(
          any(),
          any(),
          onProgress: any(named: 'onProgress'),
        ),
      ).thenAnswer((invocation) async {
        final target = invocation.positionalArguments.first as String;
        installedPresets.add(target);
        return !target.endsWith('/existing.json');
      });

      final heading = find.text('Available (1)');
      final headingRect = tester.getRect(heading);

      // 1. Standard local zip install.
      await tester.tap(find.byTooltip('Install from File'));
      await tester.pumpAndSettle();

      expect(installedPlugins, ['programs/plug-ins/local.o']);
      expect(installedPresets, [
        '/presets/LocalPlugin/init.json',
        '/presets/LocalPlugin/existing.json',
      ]);
      expect(find.byType(SnackBar), findsNothing);
      expect(
        find.text(
          'Installed MyPlugin-v1.0.zip · Installed 1 preset, skipped 1 existing',
        ),
        findsOneWidget,
      );
      expect(tester.getRect(heading), headingRect);

      // 2. Non-standard local zip install prompts PresetFolderPickerDialog.
      installedPlugins.clear();
      installedPresets.clear();
      await tester.tap(find.byTooltip('Install from File'));
      await tester.pumpAndSettle();

      expect(find.byType(PresetFolderPickerDialog), findsOneWidget);
      await tester.tap(find.text('Install Presets'));
      await tester.pumpAndSettle();

      expect(installedPlugins, ['local.lua']);
      expect(installedPresets, ['/presets/MyBank/demo.json']);
      expect(
        find.text('Installed NonStandard.zip · Installed 1 preset'),
        findsOneWidget,
      );
      expect(tester.getRect(heading), headingRect);

      await tester.pump(const Duration(seconds: 6));
    },
  );

  testWidgets(
    'preset write failures complete plugin install and emit a warning snackbar',
    (tester) async {
      final fixture = await _pumpGallery(
        tester,
        archives: {
          'Delay': _zip({
            'delay.lua': utf8.encode('-- lua'),
            'presets/Delay/ok.json': utf8.encode('{}'),
            'presets/Delay/fail.json': utf8.encode('{}'),
          }),
        },
      );

      when(
        () => fixture.disting.installPresetFile(
          any(),
          any(),
          onProgress: any(named: 'onProgress'),
        ),
      ).thenAnswer((invocation) async {
        final target = invocation.positionalArguments.first as String;
        if (target.endsWith('/fail.json')) {
          throw StateError('SD card full');
        }
        return true;
      });

      await tester.tap(find.byTooltip('Install'));
      await tester.pumpAndSettle();

      expect(
        find.text('Installation complete · Installed 1 preset, 1 failed'),
        findsOneWidget,
      );
      expect(find.byType(SnackBar), findsOneWidget);
      expect(find.textContaining('Failed to install 1 preset'), findsOneWidget);

      await tester.pump(const Duration(seconds: 6));
    },
  );

  testWidgets(
    'local plugin install preserves list scroll position before, during, and after overlay',
    (tester) async {
      final localZip = Uint8List.fromList(
        _zip({'local.lua': utf8.encode('-- lua')}),
      );
      final fixture = await _pumpGallery(
        tester,
        archives: {
          for (var i = 0; i < 40; i++)
            'Plugin $i': _zip({'p$i.lua': utf8.encode('-- lua')}),
        },
        pickLocalPluginFile: () async =>
            (name: 'LocalPlugin.zip', bytes: localZip),
      );

      final installCompleter = Completer<PluginCleanupOutcome>();
      when(
        () => fixture.disting.installPlugin(
          any(),
          any(),
          onProgress: any(named: 'onProgress'),
          galleryPluginId: any(named: 'galleryPluginId'),
          galleryPluginVersion: any(named: 'galleryPluginVersion'),
        ),
      ).thenAnswer((_) => installCompleter.future);

      double scrollOffset() => tester
          .state<ScrollableState>(
            find.descendant(
              of: find.byType(ListView),
              matching: find.byType(Scrollable),
            ),
          )
          .position
          .pixels;

      await tester.drag(find.byType(ListView), const Offset(0, -600));
      await tester.pumpAndSettle();
      final offsetBefore = scrollOffset();
      expect(offsetBefore, greaterThan(400));

      await tester.tap(find.byTooltip('Install from File'));
      await tester.pump();

      expect(find.text('Installing "LocalPlugin.zip"...'), findsOneWidget);
      expect(scrollOffset(), offsetBefore);

      installCompleter.complete(const PluginCleanupSkipped());
      await tester.pumpAndSettle();

      expect(find.text('Installing "LocalPlugin.zip"...'), findsNothing);
      expect(find.text('Installed LocalPlugin.zip'), findsOneWidget);
      expect(scrollOffset(), offsetBefore);

      await tester.pump(const Duration(seconds: 6));
      expect(scrollOffset(), offsetBefore);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.macOS,
      TargetPlatform.android,
    }),
  );

  testWidgets(
    'local zip install preserves list scroll position across fallback preset folder picker',
    (tester) async {
      final nonStandardZip = Uint8List.fromList(
        _zip({
          'local.lua': utf8.encode('-- lua'),
          'MyBank/demo.json': utf8.encode('{}'),
        }),
      );
      final fixture = await _pumpGallery(
        tester,
        archives: {
          for (var i = 0; i < 40; i++)
            'Plugin $i': _zip({'p$i.lua': utf8.encode('-- lua')}),
        },
        pickLocalPluginFile: () async =>
            (name: 'NonStandard.zip', bytes: nonStandardZip),
      );

      final pluginCompleter = Completer<PluginCleanupOutcome>();
      final presetCompleter = Completer<bool>();
      when(
        () => fixture.disting.installPlugin(
          any(),
          any(),
          onProgress: any(named: 'onProgress'),
          galleryPluginId: any(named: 'galleryPluginId'),
          galleryPluginVersion: any(named: 'galleryPluginVersion'),
        ),
      ).thenAnswer((_) => pluginCompleter.future);
      when(
        () => fixture.disting.installPresetFile(
          any(),
          any(),
          onProgress: any(named: 'onProgress'),
        ),
      ).thenAnswer((_) => presetCompleter.future);

      double scrollOffset() => tester
          .state<ScrollableState>(
            find.descendant(
              of: find.byType(ListView),
              matching: find.byType(Scrollable),
            ),
          )
          .position
          .pixels;

      await tester.drag(find.byType(ListView), const Offset(0, -600));
      await tester.pumpAndSettle();
      final offsetBefore = scrollOffset();
      expect(offsetBefore, greaterThan(400));

      await tester.tap(find.byTooltip('Install from File'));
      await tester.pumpAndSettle();

      expect(find.byType(PresetFolderPickerDialog), findsOneWidget);
      expect(find.text('Installing "NonStandard.zip"...'), findsNothing);
      expect(scrollOffset(), offsetBefore);

      await tester.tap(find.text('Install Presets'));
      await tester.pump();

      expect(find.text('Installing "NonStandard.zip"...'), findsOneWidget);
      expect(scrollOffset(), offsetBefore);

      pluginCompleter.complete(const PluginCleanupSkipped());
      await tester.pump();

      expect(find.text('Installing "NonStandard.zip"...'), findsOneWidget);
      expect(scrollOffset(), offsetBefore);

      presetCompleter.complete(true);
      await tester.pumpAndSettle();

      expect(find.byType(PresetFolderPickerDialog), findsNothing);
      expect(find.text('Installing "NonStandard.zip"...'), findsNothing);
      expect(
        find.text('Installed NonStandard.zip · Installed 1 preset'),
        findsOneWidget,
      );
      expect(scrollOffset(), offsetBefore);

      await tester.pump(const Duration(seconds: 6));
      expect(scrollOffset(), offsetBefore);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.macOS,
      TargetPlatform.android,
    }),
  );
}
