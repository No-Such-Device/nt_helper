import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nt_helper/core/platform/platform_interaction_service.dart';
import 'package:nt_helper/cubit/disting_cubit.dart';
import 'package:nt_helper/db/daos/metadata_dao.dart';
import 'package:nt_helper/db/daos/presets_dao.dart';
import 'package:nt_helper/db/database.dart';
import 'package:nt_helper/domain/i_disting_midi_manager.dart';
import 'package:nt_helper/models/cpu_usage.dart';
import 'package:nt_helper/models/firmware_version.dart';
import 'package:nt_helper/models/memory_display_state.dart';
import 'package:nt_helper/services/mcp_server_service.dart';
import 'package:nt_helper/services/settings_service.dart';
import 'package:nt_helper/ui/synchronized_screen.dart';
import 'package:nt_helper/ui/widgets/usb_mass_storage_mode.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MockDistingCubit extends Mock implements DistingCubit {}

class _MockDistingMidiManager extends Mock implements IDistingMidiManager {}

class _MockAppDatabase extends Mock implements AppDatabase {}

class _MockMetadataDao extends Mock implements MetadataDao {}

class _MockPresetsDao extends Mock implements PresetsDao {}

class _MockPlatformInteractionService extends Mock
    implements PlatformInteractionService {}

const _optionKey = ValueKey('system-usb-mass-storage');
const _enabledHint = 'Show the SD card as a drive';
const _firmwareHint = 'Requires firmware 1.21 or later';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _MockDistingCubit cubit;
  late _MockDistingMidiManager manager;
  late _MockPlatformInteractionService platformService;
  late StreamController<DistingState> stateController;
  late DistingState currentState;
  late List<String> announcements;

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'show_debug_panel': false,
      'cpu_monitor_enabled': false,
    });
    await SettingsService().init();

    cubit = _MockDistingCubit();
    manager = _MockDistingMidiManager();
    platformService = _MockPlatformInteractionService();
    stateController = StreamController<DistingState>.broadcast();
    addTearDown(stateController.close);

    final database = _MockAppDatabase();
    final metadataDao = _MockMetadataDao();
    final presetsDao = _MockPresetsDao();
    when(() => cubit.database).thenReturn(database);
    when(() => database.metadataDao).thenReturn(metadataDao);
    when(() => database.presetsDao).thenReturn(presetsDao);
    when(() => presetsDao.getTemplates()).thenAnswer((_) async => []);
    when(() => cubit.checkpoints).thenReturn([]);
    when(() => cubit.state).thenAnswer((_) => currentState);
    when(() => cubit.stream).thenAnswer((_) => stateController.stream);
    when(() => cubit.cpuUsageStream)
        .thenAnswer((_) => const Stream<CpuUsage?>.empty());
    when(() => cubit.resumeCpuMonitoring()).thenReturn(null);
    when(() => cubit.pauseCpuMonitoring()).thenReturn(null);
    when(() => cubit.displayMemoryState)
        .thenReturn(const MemoryDisplayState.unavailable());
    when(() => cubit.displayMemoryStateStream)
        .thenAnswer((_) => const Stream<MemoryDisplayState>.empty());
    when(() => cubit.refreshDisplayMemory()).thenAnswer((_) async {});
    when(() => cubit.supportsMemoryUsage).thenReturn(false);
    when(() => cubit.canRefreshAlgorithmLibrary).thenReturn(true);
    when(() => cubit.requireDisting()).thenReturn(manager);
    when(() => cubit.enterUsbMassStorageMode()).thenAnswer((_) async {});
    when(() => platformService.isMobilePlatform()).thenReturn(false);
    McpServerService.initialize(distingCubit: cubit);

    announcements = [];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockDecodedMessageHandler<Object?>(SystemChannels.accessibility, (
          message,
        ) async {
          announcements.add(message.toString());
          return null;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockDecodedMessageHandler<Object?>(
            SystemChannels.accessibility,
            null,
          ),
    );
  });

  DistingState synchronized(
    String firmware, {
    IDistingMidiManager? disting,
    bool demo = false,
  }) => DistingState.synchronized(
    disting: disting ?? manager,
    distingVersion: firmware,
    firmwareVersion: FirmwareVersion(firmware),
    presetName: 'Test',
    algorithms: const [],
    slots: const [],
    unitStrings: const [],
    demo: demo,
  );

  Future<void> pumpScreen(
    WidgetTester tester, {
    String firmware = 'v1.21.0beta',
    bool demo = false,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1200, 1000);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    currentState = synchronized(firmware, demo: demo);
    await tester.pumpWidget(
      MaterialApp(
        home: BlocProvider<DistingCubit>.value(
          value: cubit,
          child: SynchronizedScreen(
            distingVersion: firmware,
            firmwareVersion: FirmwareVersion(firmware),
            slots: const [],
            algorithms: const [],
            units: const [],
            presetName: 'Test',
            screenshot: Uint8List(0),
            loading: false,
            platformService: platformService,
          ),
        ),
      ),
    );
    await tester.pump();
  }

  Future<void> openSystem(WidgetTester tester) async {
    await tester.tap(find.bySemanticsLabel('More options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('System'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(_optionKey));
    await tester.pumpAndSettle();
  }

  Future<void> closeDialogs(WidgetTester tester) async {
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  }

  SimpleDialogOption option(WidgetTester tester) =>
      tester.widget<SimpleDialogOption>(find.byKey(_optionKey));

  Future<void> confirm(WidgetTester tester) async {
    await tester.tap(find.byKey(_optionKey));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Enter USB Mode'));
    await tester.pumpAndSettle();
  }

  testWidgets('is enabled on firmware 1.21 and sits beside Reboot', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await pumpScreen(tester);
    await openSystem(tester);

    expect(option(tester).onPressed, isNotNull);
    expect(find.text(_enabledHint), findsOneWidget);
    final labels = [
      'Remount SD Card',
      'Reboot Device',
      usbMassStorageTitle,
      'Refresh Algorithm List',
    ];
    final tops = labels.map((l) => tester.getTopLeft(find.text(l)).dy).toList();
    expect(tops, orderedEquals(tops.toList()..sort()));

    expect(
      tester.getSemantics(find.text(usbMassStorageTitle)),
      isSemantics(
        label: '$usbMassStorageTitle\n$_enabledHint',
        hasEnabledState: true,
        isEnabled: true,
        hasTapAction: true,
      ),
    );

    await closeDialogs(tester);
    semantics.dispose();
  });

  testWidgets('is shown disabled with the firmware hint on 1.20', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await pumpScreen(tester, firmware: 'v1.20.0');
    await openSystem(tester);

    expect(option(tester).onPressed, isNull);
    expect(find.text(_firmwareHint), findsOneWidget);
    expect(
      tester.getSemantics(find.text(usbMassStorageTitle)),
      isSemantics(
        label: '$usbMassStorageTitle\n$_firmwareHint',
        hasEnabledState: true,
        isEnabled: false,
        hasTapAction: false,
      ),
    );

    await tester.tap(find.byKey(_optionKey), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(find.byType(UsbMassStorageConfirmationDialog), findsNothing);
    verifyNever(() => cubit.enterUsbMassStorageMode());

    await closeDialogs(tester);
    semantics.dispose();
  });

  testWidgets('is disabled in demo mode', (tester) async {
    await pumpScreen(tester, demo: true);
    await openSystem(tester);

    expect(option(tester).onPressed, isNull);
    expect(find.text('Not available in demo mode'), findsOneWidget);

    await closeDialogs(tester);
  });

  testWidgets('enabled and disabled states keep the same System layout', (
    tester,
  ) async {
    Future<(Rect, double)> geometry(String firmware) async {
      await pumpScreen(tester, firmware: firmware);
      await openSystem(tester);
      final rect = tester.getRect(find.byKey(_optionKey));
      final refreshTop = tester.getTopLeft(find.text('Refresh Algorithm List'));
      await closeDialogs(tester);
      return (rect, refreshTop.dy);
    }

    final enabled = await geometry('v1.21.0beta');
    final disabled = await geometry('v1.20.0');
    expect(disabled, enabled);
  });

  testWidgets('confirmation explains the mode; cancelling sends nothing', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await pumpScreen(tester);
    await openSystem(tester);
    await tester.tap(find.byKey(_optionKey));
    await tester.pumpAndSettle();

    expect(find.byType(UsbMassStorageConfirmationDialog), findsOneWidget);
    expect(find.text(usbMassStorageConfirmationText), findsOneWidget);
    expect(
      usbMassStorageConfirmationText,
      allOf(
        contains('disconnect from nt_helper'),
        contains('appear on this computer as a drive'),
        contains('eject the drive'),
        contains('press both encoders on the module at the same time'),
        contains('nt_helper cannot end this mode for you'),
        contains('Unsaved preset changes may be lost'),
      ),
    );
    final title = find.descendant(
      of: find.byType(UsbMassStorageConfirmationDialog),
      matching: find.text(usbMassStorageTitle),
    );
    expect(tester.getSemantics(title).flagsCollection.isHeader, isTrue);

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.byType(UsbMassStorageConfirmationDialog), findsNothing);
    verifyNever(() => cubit.enterUsbMassStorageMode());
    expect(announcements.where((a) => a.contains('announce')), isEmpty);

    semantics.dispose();
    await closeDialogs(tester);
  });

  testWidgets('works from the keyboard and Escape cancels', (tester) async {
    await pumpScreen(tester);
    await openSystem(tester);

    bool optionFocused() =>
        FocusManager.instance.primaryFocus?.context
            ?.findAncestorWidgetOfExactType<SimpleDialogOption>()
            ?.key ==
        _optionKey;
    for (var i = 0; i < 40 && !optionFocused(); i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
    }
    expect(optionFocused(), isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.byType(UsbMassStorageConfirmationDialog), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(UsbMassStorageConfirmationDialog), findsNothing);
    verifyNever(() => cubit.enterUsbMassStorageMode());

    await closeDialogs(tester);
  });

  testWidgets(
    'confirming sends once, announces, and explains how to return until the module reconnects',
    (tester) async {
      final semantics = tester.ensureSemantics();
      await pumpScreen(tester);
      await openSystem(tester);
      await confirm(tester);

      verify(() => cubit.enterUsbMassStorageMode()).called(1);
      expect(
        announcements.where((a) => a.contains(usbMassStorageSentAnnouncement)),
        hasLength(1),
      );
      expect(find.byType(UsbMassStorageActiveDialog), findsOneWidget);
      expect(find.text(usbMassStorageActiveText), findsOneWidget);
      expect(find.byType(SnackBar), findsNothing);
      final title = find.descendant(
        of: find.byType(UsbMassStorageActiveDialog),
        matching: find.text(usbMassStorageTitle),
      );
      expect(tester.getSemantics(title).flagsCollection.isHeader, isTrue);
      final dialogRect = tester.getRect(find.byType(AlertDialog));

      // The device vanishing leaves the state untouched; later updates over
      // the same connection keep the explanation where it is.
      await tester.tapAt(const Offset(2, 2));
      await tester.pump(const Duration(seconds: 5));
      currentState = (currentState as DistingStateSynchronized).copyWith(
        presetName: 'Still away',
      );
      stateController.add(currentState);
      await tester.pumpAndSettle();
      expect(find.byType(UsbMassStorageActiveDialog), findsOneWidget);
      expect(tester.getRect(find.byType(AlertDialog)), dialogRect);
      expect(find.byType(SnackBar), findsNothing);

      // The normal reconnect replaces the manager.
      currentState = synchronized(
        'v1.21.0beta',
        disting: _MockDistingMidiManager(),
      );
      stateController.add(currentState);
      await tester.pumpAndSettle();
      expect(find.byType(UsbMassStorageActiveDialog), findsNothing);
      expect(
        announcements.where(
          (a) => a.contains(usbMassStorageReturnedAnnouncement),
        ),
        hasLength(1),
      );
      expect(find.byType(SnackBar), findsNothing);
      verifyNever(() => cubit.enterUsbMassStorageMode());

      semantics.dispose();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );

  testWidgets('Close hides the explanation without sending anything', (
    tester,
  ) async {
    await pumpScreen(tester);
    await openSystem(tester);
    await confirm(tester);

    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    expect(find.byType(UsbMassStorageActiveDialog), findsNothing);
    verify(() => cubit.enterUsbMassStorageMode()).called(1);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('a refusal is reported as an error and nothing else opens', (
    tester,
  ) async {
    when(() => cubit.enterUsbMassStorageMode()).thenThrow(
      const UsbMassStorageRefused(
        'USB mass storage mode needs firmware 1.21 or later.',
      ),
    );
    await pumpScreen(tester);
    await openSystem(tester);
    await confirm(tester);

    expect(find.byType(UsbMassStorageActiveDialog), findsNothing);
    expect(
      find.descendant(
        of: find.byType(SnackBar),
        matching: find.text(
          'USB mass storage mode needs firmware 1.21 or later.',
        ),
      ),
      findsOneWidget,
    );
    expect(
      announcements.where((a) => a.contains('needs firmware 1.21')),
      hasLength(1),
    );
    expect(
      announcements.where((a) => a.contains(usbMassStorageSentAnnouncement)),
      isEmpty,
    );

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
}
