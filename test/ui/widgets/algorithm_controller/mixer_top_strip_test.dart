import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nt_helper/algorithm_controller/algorithm_controller.dart';
import 'package:nt_helper/cubit/disting_cubit.dart';
import 'package:nt_helper/domain/disting_nt_sysex.dart';
import 'package:nt_helper/domain/i_disting_midi_manager.dart';
import 'package:nt_helper/domain/sysex/requests/set_parameter_string.dart';
import 'package:nt_helper/models/algorithm_shape_snapshot.dart';
import 'package:nt_helper/models/firmware_version.dart';
import 'package:nt_helper/models/packed_mapping_data.dart';
import 'package:nt_helper/services/metadata_import_service.dart';
import 'package:nt_helper/services/offline_algorithm_shape_resolver.dart';
import 'package:nt_helper/db/database.dart';
import 'package:nt_helper/ui/parameter_editor_registry.dart';
import 'package:nt_helper/ui/theme/app_theme.dart';
import 'package:nt_helper/ui/widgets/algorithm_controller/algorithm_controller_section_controller.dart';
import 'package:nt_helper/ui/widgets/algorithm_controller/lua_algorithm_controller_view.dart';
import 'package:nt_helper/ui/widgets/algorithm_controller/mixer_top_strip_view.dart';
import 'package:nt_helper/ui/widgets/section_parameter_list_view.dart';
import 'package:nt_helper/ui/widgets/slot_detail_view.dart';
import 'package:nt_helper/ui/widgets/slot_editor_mode.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../test_helpers/mock_midi_command.dart';

class _MockDistingCubit extends Mock implements DistingCubit {}

class _MockDistingMidiManager extends Mock implements IDistingMidiManager {}

class _RealRenameTestDistingCubit extends DistingCubit {
  _RealRenameTestDistingCubit(
    super.database, {
    super.midiCommand,
    required this.fetchSlotOverride,
  });

  final Future<Slot> Function(IDistingMidiManager disting, int algorithmIndex)
  fetchSlotOverride;

  @override
  Future<Slot> fetchSlot(IDistingMidiManager disting, int algorithmIndex) =>
      fetchSlotOverride(disting, algorithmIndex);
}

class _LiveFetchRenameTestDistingCubit extends DistingCubit {
  _LiveFetchRenameTestDistingCubit(
    super.database, {
    super.midiCommand,
    required this.onValueWrite,
  });

  final void Function(int algorithmIndex, int parameterNumber, int value)
  onValueWrite;

  @override
  Future<void> updateParameterValue({
    required int algorithmIndex,
    required int parameterNumber,
    required int value,
    required bool userIsChangingTheValue,
  }) async {
    onValueWrite(algorithmIndex, parameterNumber, value);
    await super.updateParameterValue(
      algorithmIndex: algorithmIndex,
      parameterNumber: parameterNumber,
      value: value,
      userIsChangingTheValue: userIsChangingTheValue,
    );
  }
}

typedef _RecordedWrite = ({
  int algorithmIndex,
  int parameterNumber,
  int value,
  bool changing,
});

typedef _RecordedStringWrite = ({
  int algorithmIndex,
  int parameterNumber,
  String value,
});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase database;
  late OfflineAlgorithmShapeResolver resolver;
  late List<String> canonicalUnits;
  late String monoSource;
  late String stereoSource;

  late _MockDistingCubit cubit;
  late _MockDistingMidiManager distingManager;
  late StreamController<DistingState> stateStream;
  late List<_RecordedWrite> writes;
  late List<_RecordedStringWrite> stringWrites;

  setUpAll(() async {
    final metadataSource = await File('assets/metadata/full_metadata.json')
        .readAsString();
    database = AppDatabase.forTesting(NativeDatabase.memory());
    expect(
      await MetadataImportService(database).importFromJson(metadataSource),
      isTrue,
    );
    resolver = OfflineAlgorithmShapeResolver(database.metadataDao);
    canonicalUnits = (await database.metadataDao.getOrderedUnitStrings()) ?? [];
    monoSource = await File('assets/algorithm_controllers/mixer_mono.lua')
        .readAsString();
    stereoSource = await File('assets/algorithm_controllers/mixer_stereo.lua')
        .readAsString();

    if (Platform.environment['MIXER_CAPTURE_DIR']?.isNotEmpty ?? false) {
      await _loadMaterialFontsForCapture();
    }
  });

  tearDownAll(() async {
    await database.close();
  });

  setUp(() {
    rootBundle.clear();
    SharedPreferences.setMockInitialValues({});
    cubit = _MockDistingCubit();
    distingManager = _MockDistingMidiManager();
    stateStream = StreamController<DistingState>.broadcast();
    writes = <_RecordedWrite>[];
    stringWrites = <_RecordedStringWrite>[];

    when(() => cubit.isClosed).thenReturn(false);
    when(() => cubit.state).thenReturn(const DistingState.initial());
    when(() => cubit.stream).thenAnswer((_) => stateStream.stream);
    when(
      () => cubit.updateParameterValue(
        algorithmIndex: any(named: 'algorithmIndex'),
        parameterNumber: any(named: 'parameterNumber'),
        value: any(named: 'value'),
        userIsChangingTheValue: any(named: 'userIsChangingTheValue'),
      ),
    ).thenAnswer((invocation) async {
      writes.add((
        algorithmIndex: invocation.namedArguments[#algorithmIndex] as int,
        parameterNumber: invocation.namedArguments[#parameterNumber] as int,
        value: invocation.namedArguments[#value] as int,
        changing: invocation.namedArguments[#userIsChangingTheValue] as bool,
      ));
    });
    when(
      () => cubit.updateParameterString(
        algorithmIndex: any(named: 'algorithmIndex'),
        parameterNumber: any(named: 'parameterNumber'),
        value: any(named: 'value'),
      ),
    ).thenAnswer((invocation) async {
      stringWrites.add((
        algorithmIndex: invocation.namedArguments[#algorithmIndex] as int,
        parameterNumber: invocation.namedArguments[#parameterNumber] as int,
        value: invocation.namedArguments[#value] as String,
      ));
    });
  });

  tearDown(() async {
    await stateStream.close();
  });

  Future<Slot> buildMixerSlot({
    required String guid,
    required String name,
    required int channels,
    required int sends,
    int algorithmIndex = 0,
    Map<String, int> values = const {},
    Map<String, String> displayValues = const {},
    Set<String> disabledNames = const {},
    Set<String> omitNames = const {},
    Set<String> constantNames = const {},
    Map<String, Mapping> mappingsByName = const {},
  }) async {
    // Offline metadata (full_metadata.json) records historical v1.19 spec max
    // Sends=4; for 5- and 6-send slots, extend the canonical 4-send schema with
    // exact descriptor-matched Send 5/6 parameters so real Lua scripts receive
    // realistic live-hardware parameter layouts without altering bundled metadata.
    final resolvedSends = math.min(sends, 4);
    final resolved = await resolver.resolve(guid, [channels, resolvedSends]);
    final snapshot = resolved.snapshot;

    final rawParams = [for (final param in snapshot.parameters) param];
    final rawPages = [
      for (var pageIndex = 0; pageIndex < snapshot.pages.length; pageIndex++)
        (
          name: snapshot.pages[pageIndex].name,
          members: <int>[
            for (final membership in snapshot.pageMemberships)
              if (membership.pageIndex == pageIndex) membership.parameterNumber,
          ]..sort(),
        ),
    ];

    if (sends > resolvedSends && resolvedSends > 0) {
      final sendDestTemplate = snapshot.parameters.firstWhere(
        (p) => p.name == '1:Destination',
      );
      final sendPrePostTemplate = snapshot.parameters.firstWhere(
        (p) => p.name == '1:Pre/post',
      );
      final sendOutputModeTemplate = snapshot.parameters.firstWhere(
        (p) => p.name == '1:Output mode',
      );
      final sendWidthTemplate = guid == 'mix2'
          ? snapshot.parameters.firstWhere((p) => p.name == '1:Width')
          : null;
      final sendGainTemplate = snapshot.parameters.firstWhere(
        (p) => p.name == '1:1:Send gain',
      );

      ShapeParameterAtom cloneAtom(
        ShapeParameterAtom template,
        String newName,
      ) => ShapeParameterAtom(
        name: newName,
        min: template.min,
        max: template.max,
        defaultValue: template.defaultValue,
        rawUnitIndex: template.rawUnitIndex,
        powerOfTen: template.powerOfTen,
        ioFlags: template.ioFlags,
        enumStrings: template.enumStrings,
      );

      for (var s = resolvedSends + 1; s <= sends; s++) {
        final sendPageMembers = <int>[];
        sendPageMembers.add(rawParams.length);
        rawParams.add(cloneAtom(sendDestTemplate, '$s:Destination'));
        sendPageMembers.add(rawParams.length);
        rawParams.add(cloneAtom(sendPrePostTemplate, '$s:Pre/post'));
        if (sendWidthTemplate != null) {
          sendPageMembers.add(rawParams.length);
          rawParams.add(cloneAtom(sendWidthTemplate, '$s:Width'));
        }
        sendPageMembers.add(rawParams.length);
        rawParams.add(cloneAtom(sendOutputModeTemplate, '$s:Output mode'));
        rawPages.add((name: 'Send $s', members: sendPageMembers));
      }

      for (var ch = 1; ch <= channels; ch++) {
        final channelPageIdx = rawPages.indexWhere(
          (page) => page.name == 'Channel $ch',
        );
        for (var s = resolvedSends + 1; s <= sends; s++) {
          final paramNum = rawParams.length;
          rawParams.add(cloneAtom(sendGainTemplate, '$ch:$s:Send gain'));
          if (channelPageIdx >= 0) {
            rawPages[channelPageIdx].members.add(paramNum);
          }
        }
      }
    }

    final indexed = [
      for (var number = 0; number < rawParams.length; number++)
        if (!omitNames.contains(rawParams[number].name))
          (number: number, param: rawParams[number]),
    ];
    final includedNumbers = {for (final entry in indexed) entry.number};

    return Slot(
      algorithm: Algorithm(
        algorithmIndex: algorithmIndex,
        guid: guid,
        name: name,
        specifications: [channels, sends],
      ),
      routing: RoutingInfo.filler(),
      pages: ParameterPages(
        algorithmIndex: algorithmIndex,
        pages: [
          for (final page in rawPages)
            ParameterPage(
              name: page.name,
              parameters: [
                for (final member in page.members)
                  if (includedNumbers.contains(member)) member,
              ]..sort(),
            ),
        ],
      ),
      parameters: [
        for (final entry in indexed)
          ParameterInfo(
            algorithmIndex: algorithmIndex,
            parameterNumber: entry.number,
            min: entry.param.min,
            max: constantNames.contains(entry.param.name)
                ? entry.param.min
                : entry.param.max,
            defaultValue: entry.param.defaultValue,
            unit: entry.param.rawUnitIndex,
            name: entry.param.name,
            powerOfTen: entry.param.powerOfTen,
            ioFlags: entry.param.ioFlags,
          ),
      ],
      values: [
        for (final entry in indexed)
          ParameterValue(
            algorithmIndex: algorithmIndex,
            parameterNumber: entry.number,
            value: values[entry.param.name] ?? entry.param.defaultValue,
            isDisabled: disabledNames.contains(entry.param.name),
          ),
      ],
      enums: [
        for (final entry in indexed)
          ParameterEnumStrings(
            algorithmIndex: algorithmIndex,
            parameterNumber: entry.number,
            values: entry.param.enumStrings,
          ),
      ],
      mappings: [
        for (final entry in indexed)
          mappingsByName[entry.param.name] ?? Mapping.filler(),
      ],
      valueStrings: [
        for (final entry in indexed)
          ParameterValueString(
            algorithmIndex: algorithmIndex,
            parameterNumber: entry.number,
            value: displayValues[entry.param.name] ?? '',
          ),
      ],
    );
  }

  int paramNumber(Slot slot, String name) =>
      slot.parameters.singleWhere((p) => p.name == name).parameterNumber;

  Slot withParamValue(Slot slot, int number, int value) {
    return slot.copyWith(
      values: [
        for (final pv in slot.values)
          pv.parameterNumber == number
              ? ParameterValue(
                  algorithmIndex: pv.algorithmIndex,
                  parameterNumber: pv.parameterNumber,
                  value: value,
                  isDisabled: pv.isDisabled,
                )
              : pv,
      ],
    );
  }

  DistingStateSynchronized syncState(
    List<Slot> slots, {
    IDistingMidiManager? manager,
    bool loading = false,
    FirmwareVersion? firmwareVersion,
  }) {
    final fw = firmwareVersion ?? FirmwareVersion('1.19.0');
    return DistingState.synchronized(
      disting: manager ?? distingManager,
      distingVersion: '${fw.major}.${fw.minor}',
      firmwareVersion: fw,
      presetName: 'Test Mixer Preset',
      algorithms: const [],
      slots: slots,
      unitStrings: canonicalUnits,
      loading: loading,
    ) as DistingStateSynchronized;
  }

  String sourceForAsset(String path) {
    if (path.endsWith('mixer_mono.lua')) return monoSource;
    if (path.endsWith('mixer_stereo.lua')) return stereoSource;
    throw UnsupportedError('Unexpected asset path: $path');
  }

  group('Canonical mix1 & mix2 top strip direct controls (lower collapsed)', () {
    for (final variant in const [
      (
        guid: 'mix1',
        name: 'Mixer Mono',
        asset: 'assets/algorithm_controllers/mixer_mono.lua',
        isStereo: false,
      ),
      (
        guid: 'mix2',
        name: 'Mixer Stereo',
        asset: 'assets/algorithm_controllers/mixer_stereo.lua',
        isStereo: true,
      ),
    ]) {
      testWidgets(
        '${variant.guid}: edits Gain, Send 1, and separate Mute/Solo with lower sections collapsed, release/readback reconciliation, and no-write selection clicks',
        (tester) async {
          final semanticsHandle = tester.ensureSemantics();
          try {
            await tester.binding.setSurfaceSize(const Size(1280, 860));
            addTearDown(() => tester.binding.setSurfaceSize(null));

            var slot = await buildMixerSlot(
              guid: variant.guid,
              name: variant.name,
              channels: 4,
              sends: 2,
              values: {
                '1:Gain': -50,
                '2:Gain': -140,
                '3:Gain': -80,
                '4:Gain': -200,
                '1:1:Send gain': -260,
                '2:1:Send gain': -160,
                '2:2:Send gain': -340,
                if (variant.isStereo) '1:Pan': 0,
                if (variant.isStereo) '2:Pan': -28,
                if (variant.isStereo) '3:Pan': 0,
                if (variant.isStereo) '4:Pan': 41,
              },
              displayValues: const {
                '1:Name': 'Kick',
                '2:Name': 'Hat',
                '3:Name': 'Bass',
                '4:Name': 'Texture',
              },
            );

            final ch2GainParam = paramNumber(slot, '2:Gain');
            final ch2Send1Param = paramNumber(slot, '2:1:Send gain');
            final ch2MuteParam = paramNumber(slot, '2:Mute');
            final ch2SoloParam = paramNumber(slot, '2:Solo');

            var currentState = syncState([slot]);
            when(() => cubit.state).thenAnswer((_) => currentState);

            final sectionController = AlgorithmControllerSectionController(
              initiallyCollapsed: true,
            );
            addTearDown(sectionController.dispose);

            Future<void> pumpSlot(Slot nextSlot) async {
              slot = nextSlot;
              currentState = syncState([slot]);
              stateStream.add(currentState);
              await tester.pumpWidget(
                _TestShell(
                  cubit: cubit,
                  child: LuaAlgorithmControllerView(
                    definition: AlgorithmControllerRegistry.bundled.findForGuid(
                      variant.guid,
                    )!,
                    slot: slot,
                    slotIndex: 0,
                    units: canonicalUnits,
                    sectionController: sectionController,
                    sourceLoader: (path) async => sourceForAsset(path),
                  ),
                ),
              );
              await tester.pumpAndSettle();
            }

            await pumpSlot(slot);

            // Lower sections are collapsed; top strip is immediately visible.
            expect(sectionController.sectionsCollapsed, isTrue);
            expect(find.byType(MixerTopStripView), findsOneWidget);
            expect(find.text('Kick'), findsOneWidget);
            expect(find.text('Hat'), findsOneWidget);
            expect(find.text('Bass'), findsOneWidget);
            expect(find.text('Texture'), findsOneWidget);
            expect(
              find.descendant(
                of: find.byType(MixerTopStripView),
                matching: find.text('-14.0 dB'),
              ),
              findsOneWidget,
            );
            expect(
              find.descendant(
                of: find.byType(MixerTopStripView),
                matching: find.text('-16.0 dB'),
              ),
              findsOneWidget,
            );

            // Selection-only primary click (<4px) on Gain writes nothing.
            final gainFinder = find.byKey(
              const ValueKey('mixer-top-strip:channel:2:gain:control'),
            );
            final gainRect = tester.getRect(gainFinder);
            final clickGesture = await tester.startGesture(
              gainRect.center,
              kind: PointerDeviceKind.mouse,
              buttons: kPrimaryMouseButton,
            );
            await clickGesture.moveBy(const Offset(0, -1.5));
            await clickGesture.up();
            await tester.pump();
            expect(writes, isEmpty, reason: 'selection click must be no-write');

            // Drag Channel 2 Gain upward with primary mouse.
            final gainDrag = await tester.startGesture(
              Offset(gainRect.center.dx, gainRect.bottom - 20),
              kind: PointerDeviceKind.mouse,
              buttons: kPrimaryMouseButton,
            );
            await gainDrag.moveTo(
              Offset(gainRect.center.dx, gainRect.top + 18),
            );
            await tester.pump();

            expect(writes, isNotEmpty);
            expect(
              writes.every(
                (w) => w.parameterNumber == ch2GainParam && w.changing,
              ),
              isTrue,
              reason:
                  'Gain drag must only write Channel 2 Gain with changing=true',
            );
            final draggedGainValue = writes.last.value;
            expect(draggedGainValue, greaterThan(-140));
            // Immediate live readout updates during drag before readback.
            final expectedDraggedGainText = formatMixerLevelValue(
              slot: slot,
              parameterNumber: ch2GainParam,
              value: draggedGainValue,
              units: canonicalUnits,
            );
            expect(
              find.descendant(
                of: find.byKey(
                  const ValueKey('mixer-top-strip:channel:2:gain:readout'),
                ),
                matching: find.text(expectedDraggedGainText),
              ),
              findsOneWidget,
            );

            await gainDrag.up();
            await tester.pump();
            expect(writes.last.parameterNumber, ch2GainParam);
            expect(writes.last.changing, isFalse);
            final settledGainValue = writes.last.value;

            // Simulate host/device readback reconciliation.
            await pumpSlot(
              withParamValue(slot, ch2GainParam, settledGainValue),
            );
            expect(
              find.descendant(
                of: find.byKey(
                  const ValueKey('mixer-top-strip:channel:2:gain:readout'),
                ),
                matching: find.text(
                  formatMixerLevelValue(
                    slot: slot,
                    parameterNumber: ch2GainParam,
                    value: settledGainValue,
                    units: canonicalUnits,
                  ),
                ),
              ),
              findsOneWidget,
            );

            // Drag Channel 2 Send 1 rightward.
            writes.clear();
            final send1Finder = find.byKey(
              const ValueKey('mixer-top-strip:channel:2:send:1:control'),
            );
            final send1Rect = tester.getRect(send1Finder);
            final sendDrag = await tester.startGesture(
              Offset(send1Rect.left + 12, send1Rect.center.dy),
              kind: PointerDeviceKind.mouse,
              buttons: kPrimaryMouseButton,
            );
            await sendDrag.moveTo(
              Offset(send1Rect.right - 10, send1Rect.center.dy),
            );
            await tester.pump();
            expect(writes, isNotEmpty);
            expect(
              writes.every(
                (w) => w.parameterNumber == ch2Send1Param && w.changing,
              ),
              isTrue,
            );
            await sendDrag.up();
            await tester.pump();
            expect(writes.last.parameterNumber, ch2Send1Param);
            expect(writes.last.changing, isFalse);
            final settledSendValue = writes.last.value;
            await pumpSlot(
              withParamValue(slot, ch2Send1Param, settledSendValue),
            );
            expect(
              tester
                  .widget<Text>(
                    find.byKey(
                      const ValueKey(
                        'mixer-top-strip:channel:2:send:1:readout',
                      ),
                    ),
                  )
                  .data,
              formatMixerLevelValue(
                slot: slot,
                parameterNumber: ch2Send1Param,
                value: settledSendValue,
                units: canonicalUnits,
              ),
            );

            // Separate Mute and Solo toggles.
            writes.clear();
            final muteFinder = find.byKey(
              const ValueKey('mixer-top-strip:channel:2:mute'),
            );
            final soloFinder = find.byKey(
              const ValueKey('mixer-top-strip:channel:2:solo'),
            );
            expect(
              tester.getRect(muteFinder).overlaps(tester.getRect(soloFinder)),
              isFalse,
              reason: 'Mute and Solo targets must be physically separated',
            );

            await tester.tap(muteFinder);
            await tester.pump();
            expect(writes, [
              (
                algorithmIndex: 0,
                parameterNumber: ch2MuteParam,
                value: 1,
                changing: false,
              ),
            ]);
            await pumpSlot(withParamValue(slot, ch2MuteParam, 1));
            expect(
              tester.getSemantics(muteFinder).flagsCollection.isToggled,
              ui.Tristate.isTrue,
            );
            expect(
              tester.getSemantics(soloFinder).flagsCollection.isToggled,
              ui.Tristate.isFalse,
            );

            writes.clear();
            await tester.tap(soloFinder);
            await tester.pump();
            expect(writes, [
              (
                algorithmIndex: 0,
                parameterNumber: ch2SoloParam,
                value: 1,
                changing: false,
              ),
            ]);
            await pumpSlot(withParamValue(slot, ch2SoloParam, 1));
            expect(
              tester.getSemantics(muteFinder).flagsCollection.isToggled,
              ui.Tristate.isTrue,
            );
            expect(
              tester.getSemantics(soloFinder).flagsCollection.isToggled,
              ui.Tristate.isTrue,
            );

            // Toggle Mute off while Solo stays on.
            writes.clear();
            await tester.tap(muteFinder);
            await tester.pump();
            expect(writes, [
              (
                algorithmIndex: 0,
                parameterNumber: ch2MuteParam,
                value: 0,
                changing: false,
              ),
            ]);
            await pumpSlot(withParamValue(slot, ch2MuteParam, 0));
            expect(
              tester.getSemantics(muteFinder).flagsCollection.isToggled,
              ui.Tristate.isFalse,
            );
            expect(
              tester.getSemantics(soloFinder).flagsCollection.isToggled,
              ui.Tristate.isTrue,
            );
          } finally {
            semanticsHandle.dispose();
          }
        },
      );
    }

    testWidgets(
      'Stereo only: direct horizontal Pan drag shows L/Center/R feedback during drag and after release/readback without touching other controls or Width',
      (tester) async {
        final semanticsHandle = tester.ensureSemantics();
        try {
          await tester.binding.setSurfaceSize(const Size(1280, 860));
          addTearDown(() => tester.binding.setSurfaceSize(null));

          var slot = await buildMixerSlot(
            guid: 'mix2',
            name: 'Mixer Stereo',
            channels: 3,
            sends: 1,
            values: const {
              '1:Gain': -60,
              '2:Gain': -120,
              '3:Gain': -90,
              '1:Pan': 0,
              '2:Pan': 0,
              '3:Pan': 45,
              '1:Width': 1,
            },
            displayValues: const {
              '1:Name': 'Kick',
              '2:Name': 'Hat',
              '3:Name': 'Pad',
            },
          );
          final ch2PanParam = paramNumber(slot, '2:Pan');

          var currentState = syncState([slot]);
          when(() => cubit.state).thenAnswer((_) => currentState);
          final sections = AlgorithmControllerSectionController(
            initiallyCollapsed: true,
          );
          addTearDown(sections.dispose);

          Future<void> pumpSlot(Slot nextSlot) async {
            slot = nextSlot;
            currentState = syncState([slot]);
            stateStream.add(currentState);
            await tester.pumpWidget(
              _TestShell(
                cubit: cubit,
                child: LuaAlgorithmControllerView(
                  definition: AlgorithmControllerRegistry.bundled.findForGuid(
                    'mix2',
                  )!,
                  slot: slot,
                  slotIndex: 0,
                  units: canonicalUnits,
                  sectionController: sections,
                  sourceLoader: (path) async => sourceForAsset(path),
                ),
              ),
            );
            await tester.pumpAndSettle();
          }

          await pumpSlot(slot);

          final panControl = find.byKey(
            const ValueKey('mixer-top-strip:channel:2:pan:control'),
          );
          final panReadout = find.byKey(
            const ValueKey('mixer-top-strip:channel:2:pan:readout'),
          );
          expect(panControl, findsOneWidget);
          expect(tester.widget<Text>(panReadout).data, 'Center');

          final rect = tester.getRect(panControl);

          // Drag left -> verify L xx% during drag and after release/readback.
          final dragLeft = await tester.startGesture(
            rect.center,
            kind: PointerDeviceKind.mouse,
            buttons: kPrimaryMouseButton,
          );
          await dragLeft.moveTo(Offset(rect.left + 12, rect.center.dy));
          await tester.pump();

          expect(writes, isNotEmpty);
          expect(
            writes.every((w) => w.parameterNumber == ch2PanParam && w.changing),
            isTrue,
          );
          final leftValue = writes.last.value;
          expect(leftValue, lessThan(0));
          expect(tester.widget<Text>(panReadout).data, startsWith('L '));
          expect(tester.widget<Text>(panReadout).data, endsWith('%'));

          await dragLeft.up();
          await tester.pump();
          expect(writes.last.parameterNumber, ch2PanParam);
          expect(writes.last.changing, isFalse);
          await pumpSlot(withParamValue(slot, ch2PanParam, writes.last.value));
          expect(tester.widget<Text>(panReadout).data, startsWith('L '));

          // Drag right across center -> verify R xx%.
          writes.clear();
          final dragRight = await tester.startGesture(
            Offset(rect.left + 12, rect.center.dy),
            kind: PointerDeviceKind.mouse,
            buttons: kPrimaryMouseButton,
          );
          await dragRight.moveTo(Offset(rect.right - 12, rect.center.dy));
          await tester.pump();
          expect(
            writes.every((w) => w.parameterNumber == ch2PanParam && w.changing),
            isTrue,
          );
          expect(writes.last.value, greaterThan(0));
          expect(tester.widget<Text>(panReadout).data, startsWith('R '));

          await dragRight.up();
          await tester.pump();
          expect(writes.last.changing, isFalse);
          await pumpSlot(withParamValue(slot, ch2PanParam, writes.last.value));
          expect(tester.widget<Text>(panReadout).data, startsWith('R '));

          // Drag back to exact center -> verify Center.
          writes.clear();
          final dragCenter = await tester.startGesture(
            Offset(rect.right - 12, rect.center.dy),
            kind: PointerDeviceKind.mouse,
            buttons: kPrimaryMouseButton,
          );
          await dragCenter.moveTo(rect.center);
          await tester.pump();
          await dragCenter.up();
          await tester.pump();
          expect(writes.last.parameterNumber, ch2PanParam);
          expect(writes.last.value, 0);
          await pumpSlot(withParamValue(slot, ch2PanParam, 0));
          expect(tester.widget<Text>(panReadout).data, 'Center');
        } finally {
          semanticsHandle.dispose();
        }
      },
    );

    testWidgets(
      'Mono has zero Pan visual affordance, semantics, hit target, focus stop, or writes',
      (tester) async {
        final semanticsHandle = tester.ensureSemantics();
        try {
          await tester.binding.setSurfaceSize(const Size(1280, 860));
          addTearDown(() => tester.binding.setSurfaceSize(null));

          final slot = await buildMixerSlot(
            guid: 'mix1',
            name: 'Mixer Mono',
            channels: 2,
            sends: 1,
            displayValues: const {'1:Name': 'Kick', '2:Name': 'Hat'},
          );
          final currentState = syncState([slot]);
          when(() => cubit.state).thenReturn(currentState);
          final sections = AlgorithmControllerSectionController(
            initiallyCollapsed: true,
          );
          addTearDown(sections.dispose);

          await tester.pumpWidget(
            _TestShell(
              cubit: cubit,
              child: LuaAlgorithmControllerView(
                definition: AlgorithmControllerRegistry.bundled.findForGuid(
                  'mix1',
                )!,
                slot: slot,
                slotIndex: 0,
                units: canonicalUnits,
                sectionController: sections,
                sourceLoader: (path) async => sourceForAsset(path),
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(
            find.byKey(const ValueKey('mixer-top-strip:channel:1:pan:control')),
            findsNothing,
          );
          expect(
            find.byKey(const ValueKey('mixer-top-strip:channel:1:pan:readout')),
            findsNothing,
          );
          expect(
            find.descendant(
              of: find.byType(MixerTopStripView),
              matching: find.textContaining('Pan'),
            ),
            findsNothing,
          );
          expect(
            find.descendant(
              of: find.byType(MixerTopStripView),
              matching: find.text('Center'),
            ),
            findsNothing,
          );

          // Neutral Pan band exists for anchor alignment, but has zero semantics,
          // hit, focus, or write behavior.
          final panBand = find.byKey(
            const ValueKey('mixer-top-strip:channel:1:pan-band'),
          );
          expect(panBand, findsOneWidget);
          final bandRect = tester.getRect(panBand);

          final dragInNeutralBand = await tester.startGesture(
            Offset(bandRect.left + 12, bandRect.center.dy),
            kind: PointerDeviceKind.mouse,
            buttons: kPrimaryMouseButton,
          );
          await dragInNeutralBand.moveTo(
            Offset(bandRect.right - 12, bandRect.center.dy),
          );
          await dragInNeutralBand.up();
          await tester.pump();

          final wheelPointer = TestPointer(501, PointerDeviceKind.mouse);
          tester.binding.handlePointerEvent(
            wheelPointer.hover(bandRect.center),
          );
          tester.binding.handlePointerEvent(
            wheelPointer.scroll(const Offset(0, -40)),
          );
          await tester.pump();
          expect(writes, isEmpty);

          // Verify Tab focus traversal skips Pan completely (Send 1 -> Gain).
          final send1Target = find.byKey(
            const ValueKey(
              'algorithm-controller-canvas-target:mixer-ch-1-send-1',
            ),
          );
          final gainTarget = find.byKey(
            const ValueKey(
              'algorithm-controller-canvas-target:mixer-ch-1-gain',
            ),
          );
          final send1Focus = tester
              .widget<Focus>(
                find
                    .ancestor(of: send1Target, matching: find.byType(Focus))
                    .first,
              )
              .focusNode!;
          final gainFocus = tester
              .widget<Focus>(
                find
                    .ancestor(of: gainTarget, matching: find.byType(Focus))
                    .first,
              )
              .focusNode!;
          send1Focus.requestFocus();
          await tester.pump();
          expect(send1Focus.hasFocus, isTrue);

          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
          expect(gainFocus.hasFocus, isTrue);
          expect(writes, isEmpty);
        } finally {
          semanticsHandle.dispose();
        }
      },
    );
  });

  group('Bidirectional Mono <-> Stereo anchor stability & native captures', () {
    for (final viewport in const [
      (label: 'compact', size: Size(375, 760)),
      (label: 'wide', size: Size(1280, 860)),
    ]) {
      testWidgets(
        '${viewport.label} (${viewport.size.width.toInt()}x${viewport.size.height.toInt()}): shared anchors stay within <= 1 logical px across Mono->Stereo and Stereo->Mono at last, first actionable, and settled frames with zero writes',
        (tester) async {
          await tester.binding.setSurfaceSize(viewport.size);
          addTearDown(() => tester.binding.setSurfaceSize(null));

          final monoSlot = await buildMixerSlot(
            guid: 'mix1',
            name: 'Mixer Mono',
            channels: 4,
            sends: 2,
            algorithmIndex: 0,
            values: const {
              'Output gain': 0,
              '1:Gain': -50,
              '2:Gain': -140,
              '3:Gain': -80,
              '4:Gain': -200,
              '1:1:Send gain': -260,
              '1:2:Send gain': -700,
              '2:1:Send gain': -160,
              '2:2:Send gain': -340,
              '3:1:Send gain': -700,
              '3:2:Send gain': -230,
              '4:1:Send gain': -120,
              '4:2:Send gain': -180,
              '2:Mute': 1,
              '3:Solo': 1,
            },
            displayValues: const {
              '1:Name': 'Kick',
              '2:Name': 'Hat',
              '3:Name': 'Bass',
              '4:Name': 'Texture',
            },
          );
          final stereoSlot = await buildMixerSlot(
            guid: 'mix2',
            name: 'Mixer Stereo',
            channels: 4,
            sends: 2,
            algorithmIndex: 1,
            values: const {
              'Output gain': -35,
              '1:Gain': -120,
              '2:Gain': -20,
              '3:Gain': -420,
              '4:Gain': -700,
              '1:Pan': 0,
              '2:Pan': -28,
              '3:Pan': -100,
              '4:Pan': 41,
              '1:1:Send gain': -100,
              '1:2:Send gain': -500,
              '2:1:Send gain': 0,
              '2:2:Send gain': -700,
              '3:1:Send gain': -240,
              '3:2:Send gain': -120,
              '4:1:Send gain': -60,
              '4:2:Send gain': -300,
              '1:Mute': 1,
              '4:Solo': 1,
            },
            displayValues: const {
              '1:Name': 'Kick',
              '2:Name': 'Hat',
              '3:Name': 'Bass',
              '4:Name': 'Texture',
            },
          );

          final state = syncState([monoSlot, stereoSlot]);
          when(() => cubit.state).thenReturn(state);

          final sectionsMono = AlgorithmControllerSectionController(
            initiallyCollapsed: true,
          );
          final sectionsStereo = AlgorithmControllerSectionController(
            initiallyCollapsed: true,
          );
          addTearDown(() {
            sectionsMono.dispose();
            sectionsStereo.dispose();
          });

          final repaintKey = GlobalKey();
          final anchorKeys = <String>[
            'mixer-top-strip:frame',
            'mixer-top-strip:header',
            'mixer-top-strip:scrollbar-lane',
            for (var ch = 1; ch <= 4; ch++) ...[
              'mixer-top-strip:channel:$ch',
              'mixer-top-strip:channel:$ch:header',
              'mixer-top-strip:channel:$ch:send:1',
              'mixer-top-strip:channel:$ch:send:2',
              'mixer-top-strip:channel:$ch:pan-band',
              'mixer-top-strip:channel:$ch:gain:rail',
              'mixer-top-strip:channel:$ch:gain:control',
              'mixer-top-strip:channel:$ch:gain:readout',
              'mixer-top-strip:channel:$ch:mute',
              'mixer-top-strip:channel:$ch:solo',
            ],
          ];

          Map<String, Rect> captureRects() {
            final result = <String, Rect>{};
            for (final key in anchorKeys) {
              final finder = find.byKey(ValueKey(key));
              expect(finder, findsOneWidget, reason: 'Missing anchor $key');
              result[key] = tester.getRect(finder);
            }
            return result;
          }

          double compareRects(
            Map<String, Rect> a,
            Map<String, Rect> b,
            String transitionLabel,
          ) {
            var maxDelta = 0.0;
            for (final key in anchorKeys) {
              final ra = a[key]!;
              final rb = b[key]!;
              final delta = [
                (ra.left - rb.left).abs(),
                (ra.top - rb.top).abs(),
                (ra.width - rb.width).abs(),
                (ra.height - rb.height).abs(),
              ].reduce(math.max);
              if (delta > maxDelta) maxDelta = delta;
              expect(
                delta,
                lessThanOrEqualTo(1.0),
                reason:
                    '$transitionLabel anchor drift for $key: '
                    'before=$ra after=$rb (delta=$delta)',
              );
            }
            return maxDelta;
          }

          // Part A: In-place LuaAlgorithmControllerView switch (captures exact
          // last frame before switch, first actionable frame, and settled frame).
          Future<void> pumpDirect(
            Slot slot,
            int slotIndex,
            AlgorithmControllerSectionController sc,
          ) async {
            await tester.pumpWidget(
              _TestShell(
                cubit: cubit,
                repaintKey: repaintKey,
                child: LuaAlgorithmControllerView(
                  definition: AlgorithmControllerRegistry.bundled.findForGuid(
                    slot.algorithm.guid,
                  )!,
                  slot: slot,
                  slotIndex: slotIndex,
                  units: canonicalUnits,
                  sectionController: sc,
                  sourceLoader: (path) async => sourceForAsset(path),
                ),
              ),
            );
          }

          await pumpDirect(monoSlot, 0, sectionsMono);
          await tester.pumpAndSettle();
          final monoLastBefore = captureRects();

          await _maybeCaptureScreenshot(
            tester,
            repaintKey,
            'mono_${viewport.label}.png',
          );

          // Switch Mono -> Stereo and inspect first actionable frame AND settled frame.
          await pumpDirect(stereoSlot, 1, sectionsStereo);
          // Pump microtasks/frames until the very first frame where MixerTopStripView is mounted.
          var frames = 0;
          while (find.byType(MixerTopStripView).evaluate().isEmpty &&
              frames < 10) {
            await tester.pump();
            frames++;
          }
          expect(find.byType(MixerTopStripView), findsOneWidget);
          final stereoFirstActionable = captureRects();
          final monoToStereoFirstDelta = compareRects(
            monoLastBefore,
            stereoFirstActionable,
            '${viewport.label} Mono->Stereo (first actionable)',
          );

          await tester.pumpAndSettle();
          final stereoSettled = captureRects();
          final monoToStereoSettledDelta = compareRects(
            monoLastBefore,
            stereoSettled,
            '${viewport.label} Mono->Stereo (settled)',
          );

          await _maybeCaptureScreenshot(
            tester,
            repaintKey,
            'stereo_${viewport.label}.png',
          );

          // Switch Stereo -> Mono and inspect first actionable frame AND settled frame.
          final stereoLastBefore = stereoSettled;
          await pumpDirect(monoSlot, 0, sectionsMono);
          frames = 0;
          while (find.byType(MixerTopStripView).evaluate().isEmpty &&
              frames < 10) {
            await tester.pump();
            frames++;
          }
          expect(find.byType(MixerTopStripView), findsOneWidget);
          final monoFirstActionable = captureRects();
          final stereoToMonoFirstDelta = compareRects(
            stereoLastBefore,
            monoFirstActionable,
            '${viewport.label} Stereo->Mono (first actionable)',
          );

          await tester.pumpAndSettle();
          final monoSettled = captureRects();
          final stereoToMonoSettledDelta = compareRects(
            stereoLastBefore,
            monoSettled,
            '${viewport.label} Stereo->Mono (settled)',
          );

          expect(
            writes,
            isEmpty,
            reason: 'Switching Mono<->Stereo must never write',
          );

          // Part B: Instantaneous IndexedStack (SlotDetailView) tab switch.
          Future<void> pumpIndexed(int selectedIndex) async {
            await tester.pumpWidget(
              _TestShell(
                cubit: cubit,
                child: IndexedStack(
                  index: selectedIndex,
                  children: [
                    LuaAlgorithmControllerView(
                      key: const ValueKey('0-mix1'),
                      definition: AlgorithmControllerRegistry.bundled
                          .findForGuid('mix1')!,
                      slot: monoSlot,
                      slotIndex: 0,
                      units: canonicalUnits,
                      sectionController: sectionsMono,
                      sourceLoader: (path) async => sourceForAsset(path),
                    ),
                    LuaAlgorithmControllerView(
                      key: const ValueKey('1-mix2'),
                      definition: AlgorithmControllerRegistry.bundled
                          .findForGuid('mix2')!,
                      slot: stereoSlot,
                      slotIndex: 1,
                      units: canonicalUnits,
                      sectionController: sectionsStereo,
                      sourceLoader: (path) async => sourceForAsset(path),
                    ),
                  ],
                ),
              ),
            );
          }

          await pumpIndexed(0);
          await tester.pumpAndSettle();
          final indexedMonoRects = captureRects();

          await pumpIndexed(1);
          await tester.pump(); // Exact first actionable frame.
          final indexedStereoFirst = captureRects();
          final indexedMonoToStereoDelta = compareRects(
            indexedMonoRects,
            indexedStereoFirst,
            '${viewport.label} IndexedStack Mono->Stereo',
          );

          await pumpIndexed(0);
          await tester.pump(); // Exact first actionable frame back.
          final indexedMonoBack = captureRects();
          final indexedStereoToMonoDelta = compareRects(
            indexedStereoFirst,
            indexedMonoBack,
            '${viewport.label} IndexedStack Stereo->Mono',
          );

          expect(writes, isEmpty);

          _maybeRecordGeometryReceipt(
            viewportLabel: viewport.label,
            viewportSize: viewport.size,
            monoRects: monoLastBefore,
            stereoRects: stereoSettled,
            deltas: {
              'mono_to_stereo_first_actionable_max_px': monoToStereoFirstDelta,
              'mono_to_stereo_settled_max_px': monoToStereoSettledDelta,
              'stereo_to_mono_first_actionable_max_px': stereoToMonoFirstDelta,
              'stereo_to_mono_settled_max_px': stereoToMonoSettledDelta,
              'indexed_stack_mono_to_stereo_max_px': indexedMonoToStereoDelta,
              'indexed_stack_stereo_to_mono_max_px': indexedStereoToMonoDelta,
            },
          );
        },
      );
    }

    testWidgets(
      'readout value extremes (-70.0 dB vs +6.0 dB, Center vs L 100%) never shift control geometry',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1280, 860));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final slotA = await buildMixerSlot(
          guid: 'mix2',
          name: 'Mixer Stereo',
          channels: 2,
          sends: 1,
          values: const {'1:Gain': 0, '1:Pan': 0, '1:1:Send gain': 0},
        );
        final slotB = await buildMixerSlot(
          guid: 'mix2',
          name: 'Mixer Stereo',
          channels: 2,
          sends: 1,
          values: const {'1:Gain': -700, '1:Pan': -100, '1:1:Send gain': -700},
        );
        final sections = AlgorithmControllerSectionController(
          initiallyCollapsed: true,
        );
        addTearDown(sections.dispose);

        var state = syncState([slotA]);
        when(() => cubit.state).thenAnswer((_) => state);
        await tester.pumpWidget(
          _TestShell(
            cubit: cubit,
            child: LuaAlgorithmControllerView(
              definition: AlgorithmControllerRegistry.bundled.findForGuid(
                'mix2',
              )!,
              slot: slotA,
              slotIndex: 0,
              units: canonicalUnits,
              sectionController: sections,
              sourceLoader: (path) async => sourceForAsset(path),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final gainBefore = tester.getRect(
          find.byKey(const ValueKey('mixer-top-strip:channel:1:gain:control')),
        );
        final panBefore = tester.getRect(
          find.byKey(const ValueKey('mixer-top-strip:channel:1:pan:control')),
        );
        final sendBefore = tester.getRect(
          find.byKey(
            const ValueKey('mixer-top-strip:channel:1:send:1:control'),
          ),
        );
        final muteBefore = tester.getRect(
          find.byKey(const ValueKey('mixer-top-strip:channel:1:mute')),
        );

        state = syncState([slotB]);
        await tester.pumpWidget(
          _TestShell(
            cubit: cubit,
            child: LuaAlgorithmControllerView(
              definition: AlgorithmControllerRegistry.bundled.findForGuid(
                'mix2',
              )!,
              slot: slotB,
              slotIndex: 0,
              units: canonicalUnits,
              sectionController: sections,
              sourceLoader: (path) async => sourceForAsset(path),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          tester.getRect(
            find.byKey(
              const ValueKey('mixer-top-strip:channel:1:gain:control'),
            ),
          ),
          gainBefore,
        );
        expect(
          tester.getRect(
            find.byKey(const ValueKey('mixer-top-strip:channel:1:pan:control')),
          ),
          panBefore,
        );
        expect(
          tester.getRect(
            find.byKey(
              const ValueKey('mixer-top-strip:channel:1:send:1:control'),
            ),
          ),
          sendBefore,
        );
        expect(
          tester.getRect(
            find.byKey(const ValueKey('mixer-top-strip:channel:1:mute')),
          ),
          muteBefore,
        );
      },
    );
  });

  group('Descriptor eligibility, zero sends, unavailable Pan, disabled & mixed slots', () {
    testWidgets(
      'zero-send slots omit send controls cleanly and preserve Mono<->Stereo anchor alignment',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1280, 860));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final monoZero = await buildMixerSlot(
          guid: 'mix1',
          name: 'Mixer Mono',
          channels: 4,
          sends: 0,
        );
        final stereoZero = await buildMixerSlot(
          guid: 'mix2',
          name: 'Mixer Stereo',
          channels: 4,
          sends: 0,
        );
        final sections = AlgorithmControllerSectionController(
          initiallyCollapsed: true,
        );
        addTearDown(sections.dispose);

        final repaintKey = GlobalKey();
        var state = syncState([monoZero]);
        when(() => cubit.state).thenAnswer((_) => state);
        await tester.pumpWidget(
          _TestShell(
            cubit: cubit,
            repaintKey: repaintKey,
            child: LuaAlgorithmControllerView(
              definition: AlgorithmControllerRegistry.bundled.findForGuid(
                'mix1',
              )!,
              slot: monoZero,
              slotIndex: 0,
              units: canonicalUnits,
              sectionController: sections,
              sourceLoader: (path) async => sourceForAsset(path),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('mixer-top-strip:channel:1:send:1')),
          findsNothing,
        );
        expect(find.textContaining('no sends'), findsOneWidget);
        final monoGainRect = tester.getRect(
          find.byKey(const ValueKey('mixer-top-strip:channel:1:gain:rail')),
        );
        final monoMuteRect = tester.getRect(
          find.byKey(const ValueKey('mixer-top-strip:channel:1:mute')),
        );

        await _maybeCaptureScreenshot(tester, repaintKey, 'mono_zero_send.png');

        state = syncState([stereoZero]);
        await tester.pumpWidget(
          _TestShell(
            cubit: cubit,
            repaintKey: repaintKey,
            child: LuaAlgorithmControllerView(
              definition: AlgorithmControllerRegistry.bundled.findForGuid(
                'mix2',
              )!,
              slot: stereoZero,
              slotIndex: 0,
              units: canonicalUnits,
              sectionController: sections,
              sourceLoader: (path) async => sourceForAsset(path),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('mixer-top-strip:channel:1:send:1')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('mixer-top-strip:channel:1:pan:control')),
          findsOneWidget,
        );
        expect(
          tester.getRect(
            find.byKey(const ValueKey('mixer-top-strip:channel:1:gain:rail')),
          ),
          monoGainRect,
        );
        expect(
          tester.getRect(
            find.byKey(const ValueKey('mixer-top-strip:channel:1:mute')),
          ),
          monoMuteRect,
        );
      },
    );

    testWidgets(
      'Stereo without writable Pan (missing, disabled, or constant) omits Pan affordance while keeping common controls aligned and operable',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1280, 860));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final slot = await buildMixerSlot(
          guid: 'mix2',
          name: 'Mixer Stereo',
          channels: 4,
          sends: 1,
          omitNames: const {'2:Pan'},
          disabledNames: const {'3:Pan'},
          constantNames: const {'4:Pan'},
          displayValues: const {
            '1:Name': 'Writable',
            '2:Name': 'No Pan',
            '3:Name': 'Disabled Pan',
            '4:Name': 'Fixed Pan',
          },
        );
        final state = syncState([slot]);
        when(() => cubit.state).thenReturn(state);
        final sections = AlgorithmControllerSectionController(
          initiallyCollapsed: true,
        );
        addTearDown(sections.dispose);

        final repaintKey = GlobalKey();
        await tester.pumpWidget(
          _TestShell(
            cubit: cubit,
            repaintKey: repaintKey,
            child: LuaAlgorithmControllerView(
              definition: AlgorithmControllerRegistry.bundled.findForGuid(
                'mix2',
              )!,
              slot: slot,
              slotIndex: 0,
              units: canonicalUnits,
              sectionController: sections,
              sourceLoader: (path) async => sourceForAsset(path),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await _maybeCaptureScreenshot(
          tester,
          repaintKey,
          'stereo_pan_unavailable.png',
        );

        expect(
          find.byKey(const ValueKey('mixer-top-strip:channel:1:pan:control')),
          findsOneWidget,
        );
        for (final ch in [2, 3, 4]) {
          expect(
            find.byKey(ValueKey('mixer-top-strip:channel:$ch:pan:control')),
            findsNothing,
          );
          expect(
            find.byKey(ValueKey('mixer-top-strip:channel:$ch:pan:readout')),
            findsNothing,
          );
          expect(
            find.byKey(ValueKey('mixer-top-strip:channel:$ch:gain:control')),
            findsOneWidget,
          );
          expect(
            find.byKey(ValueKey('mixer-top-strip:channel:$ch:mute')),
            findsOneWidget,
          );
          expect(
            find.byKey(ValueKey('mixer-top-strip:channel:$ch:solo')),
            findsOneWidget,
          );
        }

        // All four Gain rails share identical vertical top & height.
        final ch1GainTop = tester
            .getRect(
              find.byKey(const ValueKey('mixer-top-strip:channel:1:gain:rail')),
            )
            .top;
        for (final ch in [2, 3, 4]) {
          expect(
            tester
                .getRect(
                  find.byKey(ValueKey('mixer-top-strip:channel:$ch:gain:rail')),
                )
                .top,
            closeTo(ch1GainTop, 1.0),
          );
        }

        // Common controls on channel 2 (missing Pan) still work cleanly.
        final ch2MuteParam = paramNumber(slot, '2:Mute');
        await tester.tap(
          find.byKey(const ValueKey('mixer-top-strip:channel:2:mute')),
        );
        await tester.pump();
        expect(writes, [
          (
            algorithmIndex: 0,
            parameterNumber: ch2MuteParam,
            value: 1,
            changing: false,
          ),
        ]);
      },
    );

    testWidgets(
      'disabled Gain/Send/Mute/Solo and mixed missing controls emit zero writes and render no phantom controls',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1280, 860));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final slot = await buildMixerSlot(
          guid: 'mix1',
          name: 'Mixer Mono',
          channels: 2,
          sends: 2,
          disabledNames: const {'1:Gain', '1:1:Send gain', '1:Mute', '1:Solo'},
          omitNames: const {'2:Solo', '2:2:Send gain'},
        );
        final state = syncState([slot]);
        when(() => cubit.state).thenReturn(state);
        final sections = AlgorithmControllerSectionController(
          initiallyCollapsed: true,
        );
        addTearDown(sections.dispose);

        await tester.pumpWidget(
          _TestShell(
            cubit: cubit,
            child: LuaAlgorithmControllerView(
              definition: AlgorithmControllerRegistry.bundled.findForGuid(
                'mix1',
              )!,
              slot: slot,
              slotIndex: 0,
              units: canonicalUnits,
              sectionController: sections,
              sourceLoader: (path) async => sourceForAsset(path),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Channel 2 lacks Solo & Send 2: no phantom controls rendered.
        expect(
          find.byKey(const ValueKey('mixer-top-strip:channel:2:solo')),
          findsNothing,
        );
        expect(
          find.byKey(
            const ValueKey('mixer-top-strip:channel:2:send:2:control'),
          ),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('mixer-top-strip:channel:2:mute')),
          findsOneWidget,
        );

        // Interact with all disabled controls on Channel 1 -> ZERO writes.
        final ch1GainRect = tester.getRect(
          find.byKey(const ValueKey('mixer-top-strip:channel:1:gain:control')),
        );
        final g = await tester.startGesture(
          ch1GainRect.bottomCenter - const Offset(0, 10),
          kind: PointerDeviceKind.mouse,
          buttons: kPrimaryMouseButton,
        );
        await g.moveTo(ch1GainRect.topCenter + const Offset(0, 10));
        await g.up();

        final ch1SendRect = tester.getRect(
          find.byKey(
            const ValueKey('mixer-top-strip:channel:1:send:1:control'),
          ),
        );
        final s = await tester.startGesture(
          ch1SendRect.centerLeft + const Offset(6, 0),
          kind: PointerDeviceKind.mouse,
          buttons: kPrimaryMouseButton,
        );
        await s.moveTo(ch1SendRect.centerRight - const Offset(6, 0));
        await s.up();

        await tester.tap(
          find.byKey(const ValueKey('mixer-top-strip:channel:1:mute')),
        );
        await tester.tap(
          find.byKey(const ValueKey('mixer-top-strip:channel:1:solo')),
        );
        await tester.pump();

        expect(writes, isEmpty);
      },
    );
  });

  group('Dense overflow, scroll & focus, keyboard, stale gesture fencing, and fallback', () {
    testWidgets(
      'dense 12-channel 4-send Stereo overflows horizontally without shrinking strips below 124px, scrolls to Ch 12, supports keyboard arrows, and fences Escape/slot-change/reconnect drags',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(900, 860));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final denseSlot = await buildMixerSlot(
          guid: 'mix2',
          name: 'Mixer Stereo',
          channels: 12,
          sends: 4,
          values: const {
            '1:Gain': -100,
            '1:Pan': 0,
            '1:1:Send gain': -200,
            '12:Gain': -150,
            '12:Pan': 20,
          },
        );
        final ch1GainParam = paramNumber(denseSlot, '1:Gain');
        final ch1PanParam = paramNumber(denseSlot, '1:Pan');
        final ch1Send1Param = paramNumber(denseSlot, '1:1:Send gain');
        final ch12MuteParam = paramNumber(denseSlot, '12:Mute');

        var currentState = syncState([denseSlot]);
        when(() => cubit.state).thenAnswer((_) => currentState);
        final sections = AlgorithmControllerSectionController(
          initiallyCollapsed: true,
        );
        addTearDown(sections.dispose);

        var ancestorEscapeCount = 0;
        await tester.pumpWidget(
          _TestShell(
            cubit: cubit,
            onAncestorEscape: () => ancestorEscapeCount++,
            child: LuaAlgorithmControllerView(
              definition: AlgorithmControllerRegistry.bundled.findForGuid(
                'mix2',
              )!,
              slot: denseSlot,
              slotIndex: 0,
              units: canonicalUnits,
              sectionController: sections,
              sourceLoader: (path) async => sourceForAsset(path),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Overflow horizontally without shrinking strip width below 124px.
        final ch1Rect = tester.getRect(
          find.byKey(const ValueKey('mixer-top-strip:channel:1')),
        );
        expect(ch1Rect.width, greaterThanOrEqualTo(124.0));

        final scrollView = tester.widget<SingleChildScrollView>(
          find.byKey(const ValueKey('mixer-top-strip:scroll')),
        );
        final horizontalController = scrollView.controller!;
        expect(horizontalController.position.maxScrollExtent, greaterThan(0));

        // Keyboard arrows on focused Send 1, Pan, and Gain.
        final send1Target = find.byKey(
          const ValueKey(
            'algorithm-controller-canvas-target:mixer-ch-1-send-1',
          ),
        );
        tester
            .widget<Focus>(
              find
                  .ancestor(of: send1Target, matching: find.byType(Focus))
                  .first,
            )
            .focusNode!
            .requestFocus();
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        expect(writes.last.parameterNumber, ch1Send1Param);
        expect(writes.last.value, -190);
        expect(writes.last.changing, isFalse);

        writes.clear();
        final panTarget = find.byKey(
          const ValueKey('algorithm-controller-canvas-target:mixer-ch-1-pan'),
        );
        tester
            .widget<Focus>(
              find.ancestor(of: panTarget, matching: find.byType(Focus)).first,
            )
            .focusNode!
            .requestFocus();
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        expect(writes.last.parameterNumber, ch1PanParam);
        expect(writes.last.value, 1);

        writes.clear();
        final gainTarget = find.byKey(
          const ValueKey('algorithm-controller-canvas-target:mixer-ch-1-gain'),
        );
        tester
            .widget<Focus>(
              find.ancestor(of: gainTarget, matching: find.byType(Focus)).first,
            )
            .focusNode!
            .requestFocus();
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pump();
        expect(writes.last.parameterNumber, ch1GainParam);
        expect(writes.last.value, -90);

        // Escape cancels an active drag once (settling edited axis) without
        // firing ancestor Escape shortcut.
        writes.clear();
        final ch1GainRect = tester.getRect(
          find.byKey(const ValueKey('mixer-top-strip:channel:1:gain:control')),
        );
        final escDrag = await tester.startGesture(
          ch1GainRect.center,
          kind: PointerDeviceKind.mouse,
          buttons: kPrimaryMouseButton,
        );
        await escDrag.moveTo(
          Offset(ch1GainRect.center.dx, ch1GainRect.top + 20),
        );
        await tester.pump();
        expect(writes.where((w) => w.changing), isNotEmpty);

        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pump();
        expect(ancestorEscapeCount, 0);
        expect(writes.last.changing, isFalse);
        final writesAfterEsc = writes.length;

        // Late pointer move/up after Escape must write nothing.
        await escDrag.moveTo(
          Offset(ch1GainRect.center.dx, ch1GainRect.bottom - 10),
        );
        await escDrag.up();
        await tester.pump();
        expect(writes.length, writesAfterEsc);

        // Reconnect/loading mid-drag cancels with ZERO final write and rejects
        // stale late move/up.
        writes.clear();
        final staleDrag = await tester.startGesture(
          ch1GainRect.center,
          kind: PointerDeviceKind.mouse,
          buttons: kPrimaryMouseButton,
        );
        await staleDrag.moveTo(
          Offset(ch1GainRect.center.dx, ch1GainRect.top + 25),
        );
        await tester.pump();
        final countBeforeReconnect = writes.length;
        expect(countBeforeReconnect, greaterThan(0));
        expect(writes.last.changing, isTrue);

        currentState = syncState([denseSlot], loading: true);
        stateStream.add(currentState);
        await tester.pump();

        await staleDrag.moveTo(
          Offset(ch1GainRect.center.dx, ch1GainRect.bottom - 10),
        );
        await staleDrag.up();
        await tester.pump();
        expect(
          writes.length,
          countBeforeReconnect,
          reason:
              'Reconnect/loading mid-drag must emit zero final or late writes',
        );

        // Restore live session, scroll horizontally to Channel 12, and click Mute.
        currentState = syncState([denseSlot], loading: false);
        stateStream.add(currentState);
        await tester.pump();

        horizontalController.jumpTo(
          horizontalController.position.maxScrollExtent,
        );
        await tester.pumpAndSettle();

        writes.clear();
        final ch12Mute = find.byKey(
          const ValueKey('mixer-top-strip:channel:12:mute'),
        );
        expect(ch12Mute, findsOneWidget);
        await tester.tap(ch12Mute);
        await tester.pump();
        expect(writes, [
          (
            algorithmIndex: 0,
            parameterNumber: ch12MuteParam,
            value: 1,
            changing: false,
          ),
        ]);
      },
    );

    testWidgets(
      'preserves preexisting lower controls (Output gain, Aux timing/Width, lower channel strips), CV/MIDI mappings, and Standard editor fallback with zero mode-switch writes',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1280, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final cvMapping = Mapping(
          algorithmIndex: 0,
          parameterNumber: 11,
          packedMappingData: PackedMappingData.filler(),
        );
        final stereoSlot = await buildMixerSlot(
          guid: 'mix2',
          name: 'Mixer Stereo',
          channels: 2,
          sends: 1,
          mappingsByName: {'1:Gain': cvMapping},
        );
        final state = syncState([stereoSlot]);
        when(() => cubit.state).thenReturn(state);

        final sections = AlgorithmControllerSectionController(
          initiallyCollapsed: false,
        );
        addTearDown(sections.dispose);

        var mode = SlotEditorMode.controller;

        Future<void> pumpDetail() async {
          await tester.pumpWidget(
            _TestShell(
              cubit: cubit,
              child: SlotDetailView(
                slot: stereoSlot,
                slotIndex: 0,
                units: canonicalUnits,
                firmwareVersion: FirmwareVersion('1.19.0'),
                algorithmControllerSections: sections,
                editorMode: mode,
                onEditorModeChanged: (next) => mode = next,
              ),
            ),
          );
          await tester.pumpAndSettle();
        }

        await pumpDetail();

        // Controller mode shows top strip (with Main peer fader) + compact Sends (Position & Width) + lower Channel strips.
        expect(find.byType(MixerTopStripView), findsOneWidget);
        expect(
          find.byKey(const ValueKey('mixer-top-strip:main:gain:control')),
          findsOneWidget,
        );
        expect(find.text('Main mix'), findsOneWidget);
        expect(find.text('Sends'), findsOneWidget);
        expect(find.text('Position'), findsWidgets);
        expect(find.text('Width'), findsWidgets);
        expect(
          find.descendant(
            of: find.byType(ExpansionTile),
            matching: find.text('Channel 1'),
          ),
          findsOneWidget,
        );

        // Switch to Standard fallback and back -> zero writes, Standard view works, mapping preserved.
        mode = SlotEditorMode.standard;
        await pumpDetail();
        expect(find.byType(SectionParameterListView), findsOneWidget);
        expect(find.byType(MixerTopStripView), findsNothing);
        expect(writes, isEmpty);

        mode = SlotEditorMode.controller;
        await pumpDetail();
        expect(find.byType(MixerTopStripView), findsOneWidget);
        expect(writes, isEmpty);
        expect(
          stereoSlot.mappings[paramNumber(stereoSlot, '1:Gain')],
          cvMapping,
        );
      },
    );
  });

  group('F1 Gain scale alignment, F2 text scale 2.0, F3 focus/drag proof & N2 non-contiguous sends', () {
    List<String> sharedAnchorKeys(int channels, int sends) => [
      'mixer-top-strip:frame',
      'mixer-top-strip:header',
      'mixer-top-strip:scrollbar-lane',
      for (var ch = 1; ch <= channels; ch++) ...[
        'mixer-top-strip:channel:$ch',
        'mixer-top-strip:channel:$ch:header',
        for (var s = 1; s <= sends; s++) 'mixer-top-strip:channel:$ch:send:$s',
        'mixer-top-strip:channel:$ch:pan-band',
        'mixer-top-strip:channel:$ch:gain:rail',
        'mixer-top-strip:channel:$ch:gain:control',
        'mixer-top-strip:channel:$ch:gain:readout',
        'mixer-top-strip:channel:$ch:mute',
        'mixer-top-strip:channel:$ch:solo',
      ],
    ];

    Future<({ByteData bytes, int width, int height})> grabRgba(
      WidgetTester tester,
      GlobalKey repaintKey,
    ) async {
      final boundary =
          repaintKey.currentContext!.findRenderObject()!
              as RenderRepaintBoundary;
      late ByteData data;
      late int width;
      late int height;
      await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 1.0);
        try {
          width = image.width;
          height = image.height;
          data = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
        } finally {
          image.dispose();
        }
      });
      return (bytes: data, width: width, height: height);
    }

    int countChangedPixels(
      ({ByteData bytes, int width, int height}) a,
      ({ByteData bytes, int width, int height}) b,
      Rect rect,
    ) {
      final left = rect.left.floor().clamp(0, a.width);
      final right = rect.right.ceil().clamp(0, a.width);
      final top = rect.top.floor().clamp(0, a.height);
      final bottom = rect.bottom.ceil().clamp(0, a.height);
      var changed = 0;
      for (var y = top; y < bottom; y++) {
        for (var x = left; x < right; x++) {
          final offset = (y * a.width + x) * 4;
          if (a.bytes.getUint32(offset) != b.bytes.getUint32(offset)) {
            changed++;
          }
        }
      }
      return changed;
    }

    /// Finds the vertical center Y of the painted fader thumb cap by locating
    /// the widest horizontal band of changed pixels inside [controlRect]
    /// compared to a baseline image where Gain is at a distant value.
    double? findPaintedThumbCenterY(
      ({ByteData bytes, int width, int height}) base,
      ({ByteData bytes, int width, int height}) target,
      Rect controlRect,
    ) {
      // The thumb cap is 26px wide (wider than the 6px rail track), so rows
      // belonging to the thumb cap have >= 14 changed pixels across the cap
      // width, whereas the track fill only changes <= 8 pixels per row.
      final left = controlRect.left.floor().clamp(0, base.width);
      final right = controlRect.right.ceil().clamp(0, base.width);
      final top = controlRect.top.floor().clamp(0, base.height);
      final bottom = controlRect.bottom.ceil().clamp(0, base.height);
      final capRows = <int>[];
      for (var y = top; y < bottom; y++) {
        var rowChanged = 0;
        for (var x = left; x < right; x++) {
          final offset = (y * base.width + x) * 4;
          if (base.bytes.getUint32(offset) != target.bytes.getUint32(offset)) {
            rowChanged++;
          }
        }
        if (rowChanged >= 14) {
          capRows.add(y);
        }
      }
      if (capRows.isEmpty) return null;
      // Split into contiguous clusters; when comparing against a distant
      // baseline, there are two cap clusters (target thumb & baseline thumb).
      // Return the first cluster if we pass a baseline at min (-70 dB), or
      // pick the cluster closest to the non-baseline side.
      final clusters = <List<int>>[];
      for (final row in capRows) {
        if (clusters.isEmpty || row > clusters.last.last + 2) {
          clusters.add([row]);
        } else {
          clusters.last.add(row);
        }
      }
      // The baseline is at the bottom (-70 dB) for upper values, so the topmost
      // cluster is the target thumb cap.
      final first = clusters.first;
      return (first.first + first.last) / 2.0 + 0.5;
    }

    for (final variant in const [
      (guid: 'mix1', name: 'Mixer Mono'),
      (guid: 'mix2', name: 'Mixer Stereo'),
    ]) {
      testWidgets(
        'F1 (${variant.guid}): Gain tick label centers align within <= 2 logical px of actual painted thumb positions and drag targets without overlap or clipping',
        (tester) async {
          await tester.binding.setSurfaceSize(const Size(1280, 860));
          addTearDown(() => tester.binding.setSurfaceSize(null));

          final sections = AlgorithmControllerSectionController(
            initiallyCollapsed: true,
          );
          addTearDown(sections.dispose);
          final repaintKey = GlobalKey();

          Future<Slot> pumpWithGain(int rawGain) async {
            final slot = await buildMixerSlot(
              guid: variant.guid,
              name: variant.name,
              channels: 2,
              sends: 1,
              values: {'1:Gain': rawGain, '2:Gain': -700},
              displayValues: const {'1:Name': 'Kick', '2:Name': 'Hat'},
            );
            when(() => cubit.state).thenReturn(syncState([slot]));
            await tester.pumpWidget(
              _TestShell(
                cubit: cubit,
                repaintKey: repaintKey,
                child: LuaAlgorithmControllerView(
                  definition: AlgorithmControllerRegistry.bundled.findForGuid(
                    variant.guid,
                  )!,
                  slot: slot,
                  slotIndex: 0,
                  units: canonicalUnits,
                  sectionController: sections,
                  sourceLoader: (path) async => sourceForAsset(path),
                ),
              ),
            );
            await tester.pumpAndSettle();
            return slot;
          }

          // Baseline image with Ch 1 Gain at min (-70 dB) for pixel-based thumb
          // position verification of upper values, and at max (+6 dB) for -70 dB.
          final minSlot = await pumpWithGain(-700);
          final minImage = await grabRgba(tester, repaintKey);
          final maxSlot = await pumpWithGain(60);
          final maxImage = await grabRgba(tester, repaintKey);
          expect(minSlot.algorithm.guid, variant.guid);
          expect(maxSlot.algorithm.guid, variant.guid);

          final railFinder = find.byKey(
            const ValueKey('mixer-top-strip:channel:1:gain:rail'),
          );
          final controlFinder = find.byKey(
            const ValueKey('mixer-top-strip:channel:1:gain:control'),
          );
          final railRect = tester.getRect(railFinder);
          final controlRect = tester.getRect(controlFinder);

          // Verify all canonical ticks exist, do not overlap, and stay within rail bounds.
          const canonicalTicks = [
            (label: '+6', raw: 60),
            (label: '0', raw: 0),
            (label: '−12', raw: -120),
            (label: '−28', raw: -280),
            (label: '−44', raw: -440),
            (label: '−70', raw: -700),
          ];

          final labelRects = <Rect>[];
          final paintedThumbByLabel = <String, double>{};
          final tickReceipt = <String, Object?>{};
          // Pass 1: verify tick layout and actual painted thumb center Y with
          // clean unfocused rendering.
          for (final tick in canonicalTicks) {
            final tickFinder = find.descendant(
              of: railFinder,
              matching: find.text(tick.label),
            );
            expect(
              tickFinder,
              findsOneWidget,
              reason: 'Missing gain tick ${tick.label}',
            );
            final rect = tester.getRect(tickFinder);
            expect(
              rect.top,
              greaterThanOrEqualTo(railRect.top),
              reason: 'Tick ${tick.label} clipped above rail',
            );
            expect(
              rect.bottom,
              lessThanOrEqualTo(railRect.bottom),
              reason: 'Tick ${tick.label} clipped below rail',
            );
            if (labelRects.isNotEmpty) {
              expect(
                rect.top,
                greaterThan(labelRects.last.bottom),
                reason: 'Tick ${tick.label} overlaps previous tick',
              );
            }
            labelRects.add(rect);

            // Actual painted thumb center verification (independent of helper).
            await pumpWithGain(tick.raw);
            final currentImage = await grabRgba(tester, repaintKey);
            final double? paintedThumbY;
            if (tick.raw == -700) {
              final left = controlRect.left.floor().clamp(0, maxImage.width);
              final right = controlRect.right.ceil().clamp(0, maxImage.width);
              final top = controlRect.top.floor().clamp(0, maxImage.height);
              final bottom = controlRect.bottom.ceil().clamp(
                0,
                maxImage.height,
              );
              final rows = <int>[];
              for (var y = top; y < bottom; y++) {
                var rowDiff = 0;
                for (var x = left; x < right; x++) {
                  final off = (y * maxImage.width + x) * 4;
                  if (maxImage.bytes.getUint32(off) !=
                      currentImage.bytes.getUint32(off)) {
                    rowDiff++;
                  }
                }
                if (rowDiff >= 14) rows.add(y);
              }
              final clusters = <List<int>>[];
              for (final r in rows) {
                if (clusters.isEmpty || r > clusters.last.last + 2) {
                  clusters.add([r]);
                } else {
                  clusters.last.add(r);
                }
              }
              final last = clusters.last;
              paintedThumbY = (last.first + last.last) / 2.0 + 0.5;
            } else {
              paintedThumbY = findPaintedThumbCenterY(
                minImage,
                currentImage,
                controlRect,
              );
            }

            expect(
              paintedThumbY,
              isNotNull,
              reason: 'Could not detect painted thumb cap for ${tick.label}',
            );
            final errorPx = (rect.center.dy - paintedThumbY!).abs();
            expect(
              errorPx,
              lessThanOrEqualTo(2.0),
              reason:
                  '${variant.guid} tick ${tick.label}: label center '
                  '${rect.center.dy.toStringAsFixed(2)} vs painted thumb '
                  '${paintedThumbY.toStringAsFixed(2)} (error=${errorPx.toStringAsFixed(2)} px)',
            );
            paintedThumbByLabel[tick.label] = paintedThumbY;
          }

          // Pass 2: drag round-trip proof for every tick label center Y.
          for (var i = 0; i < canonicalTicks.length; i++) {
            final tick = canonicalTicks[i];
            final rect = labelRects[i];
            final paintedThumbY = paintedThumbByLabel[tick.label]!;
            await pumpWithGain(tick.raw == -700 ? 60 : -700);
            writes.clear();
            final startY = tick.raw >= -200
                ? controlRect.bottom - 10
                : controlRect.top + 10;
            final drag = await tester.startGesture(
              Offset(controlRect.center.dx, startY),
              kind: PointerDeviceKind.mouse,
              buttons: kPrimaryMouseButton,
            );
            await drag.moveTo(Offset(controlRect.center.dx, rect.center.dy));
            await tester.pump();
            await drag.up();
            await tester.pump();
            expect(writes, isNotEmpty);
            expect(
              (writes.last.value - tick.raw).abs(),
              lessThanOrEqualTo(10),
              reason:
                  'Dragging to ${tick.label} wrote ${writes.last.value} '
                  '(expected ~${tick.raw})',
            );
            tickReceipt[tick.label] = {
              'label_center_y': double.parse(rect.center.dy.toStringAsFixed(2)),
              'painted_thumb_y': double.parse(paintedThumbY.toStringAsFixed(2)),
              'error_px': double.parse(
                (rect.center.dy - paintedThumbY).abs().toStringAsFixed(2),
              ),
              'drag_written_raw': writes.last.value,
            };
          }

          _maybeRecordAuxReceipt('F1_gain_ticks_${variant.guid}', tickReceipt);
        },
      );
    }

    testWidgets(
      'F1 custom Gain range honors descriptor bounds without overlapping or clipping ticks',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1280, 860));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final baseSlot = await buildMixerSlot(
          guid: 'mix1',
          name: 'Mixer Mono',
          channels: 1,
          sends: 0,
        );
        final gainParamNum = paramNumber(baseSlot, '1:Gain');
        // Replace 1:Gain range with asymmetric [-480, 120] (-48 dB to +12 dB).
        final customSlot = baseSlot.copyWith(
          parameters: [
            for (final p in baseSlot.parameters)
              p.parameterNumber == gainParamNum
                  ? ParameterInfo(
                      algorithmIndex: p.algorithmIndex,
                      parameterNumber: p.parameterNumber,
                      min: -480,
                      max: 120,
                      defaultValue: 0,
                      unit: p.unit,
                      name: p.name,
                      powerOfTen: -1,
                      ioFlags: 0,
                    )
                  : p,
          ],
          values: [
            for (final v in baseSlot.values)
              v.parameterNumber == gainParamNum
                  ? ParameterValue(
                      algorithmIndex: v.algorithmIndex,
                      parameterNumber: v.parameterNumber,
                      value: 0,
                    )
                  : v,
          ],
        );
        when(() => cubit.state).thenReturn(syncState([customSlot]));
        final sections = AlgorithmControllerSectionController(
          initiallyCollapsed: true,
        );
        addTearDown(sections.dispose);

        await tester.pumpWidget(
          _TestShell(
            cubit: cubit,
            child: LuaAlgorithmControllerView(
              definition: AlgorithmControllerRegistry.bundled.findForGuid(
                'mix1',
              )!,
              slot: customSlot,
              slotIndex: 0,
              units: canonicalUnits,
              sectionController: sections,
              sourceLoader: (path) async => sourceForAsset(path),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final railFinder = find.byKey(
          const ValueKey('mixer-top-strip:channel:1:gain:rail'),
        );
        final controlRect = tester.getRect(
          find.byKey(const ValueKey('mixer-top-strip:channel:1:gain:control')),
        );
        for (final (label, raw) in const [
          ('+12', 120),
          ('0', 0),
          ('−48', -480),
        ]) {
          final tickFinder = find.descendant(
            of: railFinder,
            matching: find.text(label),
          );
          expect(tickFinder, findsOneWidget);
          final labelCenterY = tester.getCenter(tickFinder).dy;
          final frac = (raw - (-480)) / (120 - (-480));
          final expectedY =
              controlRect.top +
              (0.06 + (1.0 - frac) * 0.88) * controlRect.height;
          expect((labelCenterY - expectedY).abs(), lessThanOrEqualTo(2.0));
        }
      },
    );

    for (final viewport in const [
      (label: 'w320', size: Size(320, 760)),
      (label: 'w1280', size: Size(1280, 1000)),
    ]) {
      testWidgets(
        'F2 text scale 2.0 on ${viewport.label}: zero overflow, non-overlapping ticks, full Send labels & Pan direction/value, Mono/Stereo anchor parity, long names accessible, usable controls',
        (tester) async {
          await tester.binding.setSurfaceSize(viewport.size);
          addTearDown(() => tester.binding.setSurfaceSize(null));
          final semanticsHandle = tester.ensureSemantics();
          try {
            const longCh1Name = 'Analog Polyphonic Lead Synthesizer';
            final names = const {
              '1:Name': longCh1Name,
              '2:Name': 'Hat',
              '3:Name': 'Bass',
              '4:Name': 'Texture',
            };
            final mono = await buildMixerSlot(
              guid: 'mix1',
              name: 'Mixer Mono',
              channels: 4,
              sends: 2,
              algorithmIndex: 0,
              values: const {'1:Gain': -120, '2:Gain': -420, '2:Mute': 1},
              displayValues: names,
            );
            final stereo = await buildMixerSlot(
              guid: 'mix2',
              name: 'Mixer Stereo',
              channels: 4,
              sends: 2,
              algorithmIndex: 1,
              values: const {
                '1:Gain': 0,
                '1:Pan': 0,
                '2:Pan': -28,
                '3:Solo': 1,
              },
              displayValues: names,
            );
            when(() => cubit.state).thenReturn(syncState([mono, stereo]));
            final sections = AlgorithmControllerSectionController(
              initiallyCollapsed: true,
            );
            addTearDown(sections.dispose);

            final errors = <String>[];
            final previousOnError = FlutterError.onError;
            FlutterError.onError = (details) {
              errors.add(details.exceptionAsString());
            };
            addTearDown(() => FlutterError.onError = previousOnError);

            final repaintKey = GlobalKey();
            final keys = sharedAnchorKeys(4, 2);

            Future<Map<String, Rect>> pumpAndMeasure(
              Slot slot,
              int idx,
              String captureName,
            ) async {
              await tester.pumpWidget(
                _TestShell(
                  cubit: cubit,
                  repaintKey: repaintKey,
                  textScale: 2.0,
                  child: LuaAlgorithmControllerView(
                    key: ValueKey('f2-$idx-${viewport.label}'),
                    definition: AlgorithmControllerRegistry.bundled.findForGuid(
                      slot.algorithm.guid,
                    )!,
                    slot: slot,
                    slotIndex: idx,
                    units: canonicalUnits,
                    sectionController: sections,
                    sourceLoader: (path) async => sourceForAsset(path),
                  ),
                ),
              );
              await tester.pumpAndSettle();
              expect(tester.takeException(), isNull);
              await _maybeCaptureScreenshot(tester, repaintKey, captureName);
              return {
                for (final k in keys)
                  k: tester.getRect(find.byKey(ValueKey(k))),
              };
            }

            final monoRects = await pumpAndMeasure(
              mono,
              0,
              'textscale2.0_mono_${viewport.label}.png',
            );
            final stereoRects = await pumpAndMeasure(
              stereo,
              1,
              'textscale2.0_stereo_${viewport.label}.png',
            );

            expect(
              errors,
              isEmpty,
              reason: 'Zero render overflow errors allowed at text scale 2.0',
            );

            // Mono and Stereo share identical geometry across all 43 anchors.
            var maxDelta = 0.0;
            for (final k in keys) {
              final ra = monoRects[k]!;
              final rb = stereoRects[k]!;
              final d = [
                (ra.left - rb.left).abs(),
                (ra.top - rb.top).abs(),
                (ra.width - rb.width).abs(),
                (ra.height - rb.height).abs(),
              ].reduce(math.max);
              if (d > maxDelta) maxDelta = d;
              expect(
                d,
                lessThanOrEqualTo(1.0),
                reason: 'Drift on $k: $ra vs $rb',
              );
            }

            // Accessible full channel name for long channel 1 name.
            final ch1Header = find.byKey(
              const ValueKey('mixer-top-strip:channel:1:header'),
            );
            expect(tester.getSemantics(ch1Header).label, contains(longCh1Name));
            // Channel code CH 01 stays untruncated.
            final ch1CodeParagraph = tester.renderObject<RenderParagraph>(
              find.descendant(of: ch1Header, matching: find.text('CH 01')),
            );
            expect(ch1CodeParagraph.didExceedMaxLines, isFalse);

            // Send 1 & Send 2 labels and readouts visible and untruncated.
            for (final s in [1, 2]) {
              final sendLabelFinder = find.byKey(
                ValueKey('mixer-top-strip:channel:1:send:$s:label'),
              );
              final sendReadoutFinder = find.byKey(
                ValueKey('mixer-top-strip:channel:1:send:$s:readout'),
              );
              expect(tester.getRect(sendLabelFinder).width, greaterThan(60.0));
              expect(
                tester
                    .renderObject<RenderParagraph>(sendLabelFinder)
                    .didExceedMaxLines,
                isFalse,
                reason: 'Send $s label truncated at text scale 2.0',
              );
              expect(
                tester
                    .renderObject<RenderParagraph>(sendReadoutFinder)
                    .didExceedMaxLines,
                isFalse,
                reason: 'Send $s readout truncated at text scale 2.0',
              );
            }

            // Pan direction & value (including Center and L 28%) untruncated.
            final ch1PanReadout = find.byKey(
              const ValueKey('mixer-top-strip:channel:1:pan:readout'),
            );
            expect(tester.widget<Text>(ch1PanReadout).data, 'Center');
            expect(
              tester
                  .renderObject<RenderParagraph>(ch1PanReadout)
                  .didExceedMaxLines,
              isFalse,
              reason: 'Pan Center truncated at text scale 2.0',
            );
            final ch2PanReadout = find.byKey(
              const ValueKey('mixer-top-strip:channel:2:pan:readout'),
            );
            expect(tester.widget<Text>(ch2PanReadout).data, 'L 28%');
            expect(
              tester
                  .renderObject<RenderParagraph>(ch2PanReadout)
                  .didExceedMaxLines,
              isFalse,
              reason: 'Pan L 28% truncated at text scale 2.0',
            );

            // Gain ticks non-overlapping and aligned within rail.
            final railFinder = find.byKey(
              const ValueKey('mixer-top-strip:channel:1:gain:rail'),
            );
            final railRect = tester.getRect(railFinder);
            final controlRect = tester.getRect(
              find.byKey(
                const ValueKey('mixer-top-strip:channel:1:gain:control'),
              ),
            );
            Rect? previousTick;
            for (final (label, raw) in const [
              ('+6', 60),
              ('0', 0),
              ('−12', -120),
              ('−28', -280),
              ('−44', -440),
              ('−70', -700),
            ]) {
              final tf = find.descendant(
                of: railFinder,
                matching: find.text(label),
              );
              expect(tf, findsOneWidget);
              final r = tester.getRect(tf);
              expect(r.top, greaterThanOrEqualTo(railRect.top));
              expect(r.bottom, lessThanOrEqualTo(railRect.bottom));
              if (previousTick != null) {
                expect(r.top, greaterThan(previousTick.bottom));
              }
              final frac = (raw - (-700)) / 760.0;
              final expectedY =
                  controlRect.top +
                  (0.06 + (1.0 - frac) * 0.88) * controlRect.height;
              expect((r.center.dy - expectedY).abs(), lessThanOrEqualTo(2.0));
              previousTick = r;
            }

            // Controls remain usable at text scale 2.0 (Mute tap & Gain keyboard).
            writes.clear();
            await tester.ensureVisible(
              find.byKey(const ValueKey('mixer-top-strip:channel:1:mute')),
            );
            await tester.pumpAndSettle();
            await tester.tap(
              find.byKey(const ValueKey('mixer-top-strip:channel:1:mute')),
            );
            await tester.pump();
            expect(writes, hasLength(1));
            expect(
              writes.single.parameterNumber,
              paramNumber(stereo, '1:Mute'),
            );

            _maybeRecordAuxReceipt('F2_scale2.0_${viewport.label}', {
              'errors': errors.length,
              'delta_mono_vs_stereo': maxDelta,
              'ch1_strip_width':
                  stereoRects['mixer-top-strip:channel:1']!.width,
            });
          } finally {
            semanticsHandle.dispose();
          }
        },
      );
    }

    testWidgets(
      'F2 text scale 2.0 dense (12 ch 4 sends) and zero-send slots remain overflow-free and usable',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(375, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final errors = <String>[];
        final previousOnError = FlutterError.onError;
        FlutterError.onError = (details) {
          errors.add(details.exceptionAsString());
        };
        addTearDown(() => FlutterError.onError = previousOnError);

        final sections = AlgorithmControllerSectionController(
          initiallyCollapsed: true,
        );
        addTearDown(sections.dispose);

        // Zero-send Mono & Stereo match cleanly at text scale 2.0.
        final monoZero = await buildMixerSlot(
          guid: 'mix1',
          name: 'Mixer Mono',
          channels: 4,
          sends: 0,
        );
        final stereoZero = await buildMixerSlot(
          guid: 'mix2',
          name: 'Mixer Stereo',
          channels: 4,
          sends: 0,
        );
        when(() => cubit.state).thenReturn(syncState([monoZero, stereoZero]));
        await tester.pumpWidget(
          _TestShell(
            cubit: cubit,
            textScale: 2.0,
            child: LuaAlgorithmControllerView(
              key: const ValueKey('zero-mono-2x'),
              definition: AlgorithmControllerRegistry.bundled.findForGuid(
                'mix1',
              )!,
              slot: monoZero,
              slotIndex: 0,
              units: canonicalUnits,
              sectionController: sections,
              sourceLoader: (path) async => sourceForAsset(path),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final monoGainRail = tester.getRect(
          find.byKey(const ValueKey('mixer-top-strip:channel:1:gain:rail')),
        );
        await tester.pumpWidget(
          _TestShell(
            cubit: cubit,
            textScale: 2.0,
            child: LuaAlgorithmControllerView(
              key: const ValueKey('zero-stereo-2x'),
              definition: AlgorithmControllerRegistry.bundled.findForGuid(
                'mix2',
              )!,
              slot: stereoZero,
              slotIndex: 1,
              units: canonicalUnits,
              sectionController: sections,
              sourceLoader: (path) async => sourceForAsset(path),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          tester.getRect(
            find.byKey(const ValueKey('mixer-top-strip:channel:1:gain:rail')),
          ),
          monoGainRail,
        );

        // Dense 12-ch 4-send Stereo scrolls cleanly to Ch 12 at text scale 2.0.
        final dense = await buildMixerSlot(
          guid: 'mix2',
          name: 'Mixer Stereo',
          channels: 12,
          sends: 4,
        );
        when(() => cubit.state).thenReturn(syncState([dense]));
        await tester.pumpWidget(
          _TestShell(
            cubit: cubit,
            textScale: 2.0,
            child: LuaAlgorithmControllerView(
              key: const ValueKey('dense-2x'),
              definition: AlgorithmControllerRegistry.bundled.findForGuid(
                'mix2',
              )!,
              slot: dense,
              slotIndex: 0,
              units: canonicalUnits,
              sectionController: sections,
              sourceLoader: (path) async => sourceForAsset(path),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(errors, isEmpty);

        final scrollCtrl = tester
            .widget<SingleChildScrollView>(
              find.byKey(const ValueKey('mixer-top-strip:scroll')),
            )
            .controller!;
        expect(scrollCtrl.position.maxScrollExtent, greaterThan(0));
        scrollCtrl.jumpTo(scrollCtrl.position.maxScrollExtent);
        await tester.pumpAndSettle();
        await tester.ensureVisible(
          find.byKey(const ValueKey('mixer-top-strip:channel:12:mute')),
        );
        await tester.pumpAndSettle();
        writes.clear();
        await tester.tap(
          find.byKey(const ValueKey('mixer-top-strip:channel:12:mute')),
        );
        await tester.pump();
        expect(writes, hasLength(1));
        expect(writes.single.parameterNumber, paramNumber(dense, '12:Mute'));
      },
    );

    testWidgets(
      'F3 focus, hover, drag/release/cancel pixel proof, endpoints, scrolled control, unchanged tab order, isolated Arrow writes, and no Mono/disabled Pan focus',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1280, 860));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        // Channel 1 & 2 cover range endpoints: Send1 min (-700), Send2 max (0),
        // Pan min (-100) / max (+100), Gain max (+60) / min (-700).
        // Channel 3 has disabled Pan (must NOT receive focus).
        final stereo = await buildMixerSlot(
          guid: 'mix2',
          name: 'Mixer Stereo',
          channels: 4,
          sends: 2,
          values: const {
            '1:1:Send gain': -700,
            '1:2:Send gain': 0,
            '1:Pan': -100,
            '1:Gain': 60,
            '2:Pan': 100,
            '2:Gain': -700,
            '3:Gain': -120,
            '4:Gain': -240,
          },
          disabledNames: const {'3:Pan'},
          displayValues: const {
            '1:Name': 'Kick',
            '2:Name': 'Hat',
            '3:Name': 'Bass',
            '4:Name': 'Texture',
          },
        );
        when(() => cubit.state).thenReturn(syncState([stereo]));
        final sections = AlgorithmControllerSectionController(
          initiallyCollapsed: true,
        );
        addTearDown(sections.dispose);
        final repaintKey = GlobalKey();

        await tester.pumpWidget(
          _TestShell(
            cubit: cubit,
            repaintKey: repaintKey,
            child: LuaAlgorithmControllerView(
              definition: AlgorithmControllerRegistry.bundled.findForGuid(
                'mix2',
              )!,
              slot: stereo,
              slotIndex: 0,
              units: canonicalUnits,
              sectionController: sections,
              sourceLoader: (path) async => sourceForAsset(path),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final ch1Keys = const [
          'mixer-top-strip:channel:1:name',
          'mixer-top-strip:channel:1:routing:input-left',
          'mixer-top-strip:channel:1:routing:input-right',
          'mixer-top-strip:channel:1:send:1:control',
          'mixer-top-strip:channel:1:send:2:control',
          'mixer-top-strip:channel:1:pan:control',
          'mixer-top-strip:channel:1:gain:control',
          'mixer-top-strip:channel:1:mute',
          'mixer-top-strip:channel:1:solo',
        ];
        final ch1Rects = {
          for (final k in ch1Keys) k: tester.getRect(find.byKey(ValueKey(k))),
        };
        final ch2GainRect = tester.getRect(
          find.byKey(const ValueKey('mixer-top-strip:channel:2:gain:control')),
        );
        final ch2PanRect = tester.getRect(
          find.byKey(const ValueKey('mixer-top-strip:channel:2:pan:control')),
        );

        final unfocusedImage = await grabRgba(tester, repaintKey);
        final focusReceipt = <String, Object?>{};

        // 0. Tab through leftmost Main strip stops first before reaching Ch 1.
        final mainKeys = const [
          'mixer-top-strip:main:routing:output',
          'mixer-top-strip:main:routing:output-secondary',
          'mixer-top-strip:main:gain:control',
          'mixer-top-strip:main:output-mode',
        ];
        final mainRects = {
          for (final k in mainKeys) k: tester.getRect(find.byKey(ValueKey(k))),
        };
        for (final expectedKey in mainKeys) {
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 250));
          expect(writes, isEmpty, reason: 'Focus alone must never write');
          final focusedNode = FocusManager.instance.primaryFocus;
          expect(focusedNode, isNotNull);
          expect(
            mainRects[expectedKey]!.contains(focusedNode!.rect.center),
            isTrue,
            reason:
                'Expected Main Tab stop $expectedKey, got ${focusedNode.rect}',
          );
        }

        // 1. Tab through Ch 1 (all stops) and verify rendered focus confined
        // strictly to the focused control with ZERO value writes.
        final observedTabOrder = <String>[];
        for (final expectedKey in ch1Keys) {
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 250));
          expect(writes, isEmpty, reason: 'Focus alone must never write');

          final focusedNode = FocusManager.instance.primaryFocus;
          expect(focusedNode, isNotNull);
          expect(
            ch1Rects[expectedKey]!.contains(focusedNode!.rect.center),
            isTrue,
            reason: 'Expected Tab stop $expectedKey, got ${focusedNode.rect}',
          );
          observedTabOrder.add(expectedKey);

          final focusedImage = await grabRgba(tester, repaintKey);
          final selfChanged = countChangedPixels(
            unfocusedImage,
            focusedImage,
            ch1Rects[expectedKey]!,
          );
          expect(
            selfChanged,
            greaterThan(100),
            reason:
                'Focused $expectedKey must visibly change rendered pixels '
                '(got $selfChanged)',
          );
          for (final otherKey in ch1Keys) {
            if (otherKey == expectedKey) continue;
            final otherChanged = countChangedPixels(
              unfocusedImage,
              focusedImage,
              ch1Rects[otherKey]!,
            );
            expect(
              otherChanged,
              0,
              reason:
                  'Focusing $expectedKey must not change pixels inside $otherKey '
                  '(changed=$otherChanged)',
            );
          }
          expect(
            countChangedPixels(unfocusedImage, focusedImage, ch2GainRect),
            0,
          );
          focusReceipt[expectedKey] = {'changed_pixels': selfChanged};

          if (expectedKey.endsWith('send:1:control') ||
              expectedKey.endsWith('pan:control') ||
              expectedKey.endsWith('gain:control')) {
            await _maybeCaptureScreenshot(
              tester,
              repaintKey,
              'focus_stereo_${expectedKey.split(':').skip(3).join('_')}.png',
            );
          }
        }
        expect(observedTabOrder, ch1Keys);

        // 2. Continue tabbing into Ch 2 (endpoint Pan=+100, Gain=-700) and
        // Ch 3 (disabled Pan must be skipped -> Send2 goes directly to Gain).
        final nextStops = <String>[];
        final lookupKeys = [
          for (var ch = 2; ch <= 3; ch++) ...[
            'mixer-top-strip:channel:$ch:name',
            'mixer-top-strip:channel:$ch:routing:input-left',
            'mixer-top-strip:channel:$ch:routing:input-right',
            'mixer-top-strip:channel:$ch:send:1:control',
            'mixer-top-strip:channel:$ch:send:2:control',
            if (ch != 3) 'mixer-top-strip:channel:$ch:pan:control',
            'mixer-top-strip:channel:$ch:gain:control',
            'mixer-top-strip:channel:$ch:mute',
            'mixer-top-strip:channel:$ch:solo',
          ],
        ];
        for (var i = 0; i < lookupKeys.length; i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
          final center = FocusManager.instance.primaryFocus!.rect.center;
          final matched = lookupKeys.firstWhere(
            (k) => tester.getRect(find.byKey(ValueKey(k))).contains(center),
          );
          nextStops.add(matched);
          if (matched == 'mixer-top-strip:channel:2:pan:control') {
            final img = await grabRgba(tester, repaintKey);
            final changed = countChangedPixels(unfocusedImage, img, ch2PanRect);
            expect(changed, greaterThan(100));
            focusReceipt['ch2_pan_max_endpoint'] = {'changed_pixels': changed};
          }
          if (matched == 'mixer-top-strip:channel:2:gain:control') {
            final img = await grabRgba(tester, repaintKey);
            final changed = countChangedPixels(
              unfocusedImage,
              img,
              ch2GainRect,
            );
            expect(changed, greaterThan(100));
            focusReceipt['ch2_gain_min_endpoint'] = {'changed_pixels': changed};
          }
        }
        expect(nextStops, lookupKeys);
        expect(
          nextStops.any((k) => k.contains(':3:pan:')),
          isFalse,
          reason: 'Disabled Stereo Pan must have zero focus stop',
        );
        expect(writes, isEmpty);

        // 3. Arrow key isolated writes on focused Send 1, Pan, and Gain.
        for (final (targetId, paramName, key) in [
          ('mixer-ch-1-send-1', '1:1:Send gain', LogicalKeyboardKey.arrowRight),
          ('mixer-ch-1-pan', '1:Pan', LogicalKeyboardKey.arrowRight),
          ('mixer-ch-1-gain', '1:Gain', LogicalKeyboardKey.arrowDown),
        ]) {
          writes.clear();
          final targetFinder = find.byKey(
            ValueKey('algorithm-controller-canvas-target:$targetId'),
          );
          tester
              .widget<Focus>(
                find
                    .ancestor(of: targetFinder, matching: find.byType(Focus))
                    .first,
              )
              .focusNode!
              .requestFocus();
          await tester.pump();
          await tester.sendKeyEvent(key);
          await tester.pump();
          expect(writes, hasLength(1));
          expect(writes.single.parameterNumber, paramNumber(stereo, paramName));
        }

        // Clear focus to test pure hover state on Ch 4 Gain.
        FocusManager.instance.primaryFocus?.unfocus();
        await tester.pumpAndSettle();
        final ch4GainRect = tester.getRect(
          find.byKey(const ValueKey('mixer-top-strip:channel:4:gain:control')),
        );
        final idleBeforeHover = await grabRgba(tester, repaintKey);
        final hoverGesture = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
        );
        await hoverGesture.addPointer(location: Offset.zero);
        addTearDown(hoverGesture.removePointer);
        await hoverGesture.moveTo(ch4GainRect.center);
        await tester.pump();
        final hoveredImage = await grabRgba(tester, repaintKey);
        final hoverChanged = countChangedPixels(
          idleBeforeHover,
          hoveredImage,
          ch4GainRect,
        );
        expect(
          hoverChanged,
          greaterThan(50),
          reason: 'Hover must visibly change rendered pixels',
        );
        await hoverGesture.moveTo(Offset.zero);
        await tester.pump();
        final afterHoverExit = await grabRgba(tester, repaintKey);
        expect(
          countChangedPixels(idleBeforeHover, afterHoverExit, ch4GainRect),
          0,
        );
        focusReceipt['hover_ch4_gain'] = {'changed_pixels': hoverChanged};

        // 4. Visible drag / active treatment, release cleanup, and Escape cancel cleanup.
        final dragRect = ch4GainRect;
        final drag1 = await tester.startGesture(
          dragRect.center,
          kind: PointerDeviceKind.mouse,
          buttons: kPrimaryMouseButton,
        );
        await drag1.moveTo(Offset(dragRect.center.dx, dragRect.top + 30));
        await tester.pump();
        final activeDragImage = await grabRgba(tester, repaintKey);
        await _maybeCaptureScreenshot(
          tester,
          repaintKey,
          'active_drag_stereo_gain.png',
        );
        await drag1.up();
        await tester.pump();
        final afterReleaseImage = await grabRgba(tester, repaintKey);
        final dragVsReleaseDiff = countChangedPixels(
          activeDragImage,
          afterReleaseImage,
          dragRect,
        );
        expect(
          dragVsReleaseDiff,
          greaterThan(100),
          reason: 'Active drag state must visually differ from released/focused state',
        );
        focusReceipt['drag_vs_release_ch4_gain'] = {
          'changed_pixels': dragVsReleaseDiff,
        };

        // Escape cancel clears active drag highlight immediately (before pointer up).
        final drag2 = await tester.startGesture(
          dragRect.center,
          kind: PointerDeviceKind.mouse,
          buttons: kPrimaryMouseButton,
        );
        await drag2.moveTo(Offset(dragRect.center.dx, dragRect.bottom - 30));
        await tester.pump();
        final activeBeforeEsc = await grabRgba(tester, repaintKey);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pump();
        final afterEscCancel = await grabRgba(tester, repaintKey);
        final escDiff = countChangedPixels(
          activeBeforeEsc,
          afterEscCancel,
          dragRect,
        );
        expect(
          escDiff,
          greaterThan(100),
          reason:
              'Escape cancel must visibly clear active drag state immediately',
        );
        await drag2.up();
        await tester.pump();
        focusReceipt['drag_vs_escape_cancel_ch4_gain'] = {
          'changed_pixels': escDiff,
        };

        // 5. Scrolled control in view: compact 375px dense strip scrolled to Ch 12.
        await tester.binding.setSurfaceSize(const Size(375, 760));
        final dense = await buildMixerSlot(
          guid: 'mix2',
          name: 'Mixer Stereo',
          channels: 12,
          sends: 2,
        );
        when(() => cubit.state).thenReturn(syncState([dense]));
        await tester.pumpWidget(
          _TestShell(
            cubit: cubit,
            repaintKey: repaintKey,
            child: LuaAlgorithmControllerView(
              key: const ValueKey('f3-scrolled'),
              definition: AlgorithmControllerRegistry.bundled.findForGuid(
                'mix2',
              )!,
              slot: dense,
              slotIndex: 0,
              units: canonicalUnits,
              sectionController: sections,
              sourceLoader: (path) async => sourceForAsset(path),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final scrollCtrl = tester
            .widget<SingleChildScrollView>(
              find.byKey(const ValueKey('mixer-top-strip:scroll')),
            )
            .controller!;
        scrollCtrl.jumpTo(scrollCtrl.position.maxScrollExtent);
        await tester.pumpAndSettle();

        final ch12GainRect = tester.getRect(
          find.byKey(const ValueKey('mixer-top-strip:channel:12:gain:control')),
        );
        final scrolledUnfocused = await grabRgba(tester, repaintKey);
        final ch12GainTarget = find.byKey(
          const ValueKey('algorithm-controller-canvas-target:mixer-ch-12-gain'),
        );
        tester
            .widget<Focus>(
              find
                  .ancestor(of: ch12GainTarget, matching: find.byType(Focus))
                  .first,
            )
            .focusNode!
            .requestFocus();
        await tester.pump();
        await tester.pump();
        final scrolledFocused = await grabRgba(tester, repaintKey);
        final scrolledChanged = countChangedPixels(
          scrolledUnfocused,
          scrolledFocused,
          ch12GainRect,
        );
        expect(
          scrolledChanged,
          greaterThan(100),
          reason: 'Scrolled in-view Ch 12 Gain must render visible focus cue',
        );
        focusReceipt['scrolled_ch12_gain'] = {
          'changed_pixels': scrolledChanged,
        };
        _maybeRecordAuxReceipt('F3_focus_visibility', focusReceipt);
      },
    );

    for (final viewport in const [
      (label: 'w320', size: Size(320, 760)),
      (label: 'w375', size: Size(375, 760)),
      (label: 'w1280', size: Size(1280, 860)),
    ]) {
      testWidgets(
        'Real SlotDetailView Mono <-> Stereo swap (${viewport.label}) keeps all 43 shared anchors within <= 1 logical px (scroll 0 and matched nonzero, both directions)',
        (tester) async {
          await tester.binding.setSurfaceSize(viewport.size);
          addTearDown(() => tester.binding.setSurfaceSize(null));

          final mono = await buildMixerSlot(
            guid: 'mix1',
            name: 'Mixer Mono',
            channels: 4,
            sends: 2,
            algorithmIndex: 0,
            values: const {'1:Gain': -120, '2:Gain': -420, '2:Mute': 1},
            displayValues: const {
              '1:Name': 'Kick',
              '2:Name': 'Hat',
              '3:Name': 'Bass',
              '4:Name': 'Texture',
            },
          );
          final stereo = await buildMixerSlot(
            guid: 'mix2',
            name: 'Mixer Stereo',
            channels: 4,
            sends: 2,
            algorithmIndex: 1,
            values: const {'1:Gain': 0, '2:Pan': -28, '3:Solo': 1},
            displayValues: const {
              '1:Name': 'Kick',
              '2:Name': 'Hat',
              '3:Name': 'Bass',
              '4:Name': 'Texture',
            },
          );
          final keys = sharedAnchorKeys(4, 2);
          expect(keys, hasLength(43));

          when(() => cubit.state).thenReturn(syncState([mono, stereo]));
          final sections = AlgorithmControllerSectionController(
            initiallyCollapsed: true,
          );
          addTearDown(sections.dispose);
          final repaintKey = GlobalKey();

          Future<void> pumpDetail(Slot s, int idx) => tester.pumpWidget(
            _TestShell(
              cubit: cubit,
              repaintKey: repaintKey,
              child: SlotDetailView(
                slot: s,
                slotIndex: idx,
                units: canonicalUnits,
                firmwareVersion: FirmwareVersion('1.19.0'),
                algorithmControllerSections: sections,
                editorMode: SlotEditorMode.controller,
                onEditorModeChanged: (_) {},
              ),
            ),
          );

          bool variantIs(AlgorithmControllerMixerVariant v) {
            final found = find.byType(MixerTopStripView).evaluate();
            return found.isNotEmpty &&
                (found.first.widget as MixerTopStripView).node.variant == v;
          }

          Future<int> waitFirstActionable(
            AlgorithmControllerMixerVariant v,
          ) async {
            var frames = 0;
            while (!variantIs(v) && frames < 50) {
              await tester.pump();
              frames++;
            }
            expect(variantIs(v), isTrue);
            return frames;
          }

          ScrollController scrollCtrl() => tester
              .widget<SingleChildScrollView>(
                find.byKey(const ValueKey('mixer-top-strip:scroll')),
              )
              .controller!;

          Map<String, Rect> captureAll() => {
            for (final k in keys) k: tester.getRect(find.byKey(ValueKey(k))),
          };

          double maxRectDelta(Map<String, Rect> a, Map<String, Rect> b) {
            var m = 0.0;
            for (final k in keys) {
              final ra = a[k]!;
              final rb = b[k]!;
              final d = [
                (ra.left - rb.left).abs(),
                (ra.top - rb.top).abs(),
                (ra.width - rb.width).abs(),
                (ra.height - rb.height).abs(),
              ].reduce(math.max);
              if (d > m) m = d;
            }
            return m;
          }

          final swapReceipt = <String, Object?>{};
          for (final requestedScroll in const [0.0, 90.0]) {
            await pumpDetail(mono, 0);
            await tester.pumpAndSettle();
            final maxExtentMono = scrollCtrl().position.maxScrollExtent;
            final appliedScroll = requestedScroll > 0 && maxExtentMono > 0
                ? math.min(requestedScroll, maxExtentMono)
                : 0.0;
            if (appliedScroll > 0) {
              scrollCtrl().jumpTo(appliedScroll);
              await tester.pump();
            }
            final monoBefore = captureAll();
            if (requestedScroll == 0.0) {
              await _maybeCaptureScreenshot(
                tester,
                repaintKey,
                'slotdetail_mono_${viewport.label}.png',
              );
            }

            await pumpDetail(stereo, 1);
            final framesM2S = await waitFirstActionable(
              AlgorithmControllerMixerVariant.stereo,
            );
            final stereoInitialOffsetBeforeMatch = scrollCtrl().offset;
            if (appliedScroll > 0) {
              scrollCtrl().jumpTo(appliedScroll);
              await tester.pump();
            }
            final stereoFirst = captureAll();
            await tester.pumpAndSettle();
            final stereoSettled = captureAll();
            final maxExtentStereo = scrollCtrl().position.maxScrollExtent;
            if (requestedScroll == 0.0) {
              await _maybeCaptureScreenshot(
                tester,
                repaintKey,
                'slotdetail_stereo_${viewport.label}.png',
              );
            }

            await pumpDetail(mono, 0);
            final framesS2M = await waitFirstActionable(
              AlgorithmControllerMixerVariant.mono,
            );
            final monoInitialOffsetBeforeMatch = scrollCtrl().offset;
            if (appliedScroll > 0) {
              scrollCtrl().jumpTo(appliedScroll);
              await tester.pump();
            }
            final monoFirst = captureAll();
            await tester.pumpAndSettle();
            final monoSettled = captureAll();

            final dM2SFirst = maxRectDelta(monoBefore, stereoFirst);
            final dM2SSettled = maxRectDelta(monoBefore, stereoSettled);
            final dS2MFirst = maxRectDelta(stereoSettled, monoFirst);
            final dS2MSettled = maxRectDelta(stereoSettled, monoSettled);

            expect(writes, isEmpty);
            expect(maxExtentStereo, closeTo(maxExtentMono, 0.5));
            expect(dM2SFirst, lessThanOrEqualTo(1.0));
            expect(dM2SSettled, lessThanOrEqualTo(1.0));
            expect(dS2MFirst, lessThanOrEqualTo(1.0));
            expect(dS2MSettled, lessThanOrEqualTo(1.0));

            final frame = monoBefore['mixer-top-strip:frame']!;
            final ch2GainViewport =
                monoBefore['mixer-top-strip:channel:2:gain:control']!;
            final ch2GainFrameLocal = ch2GainViewport.shift(-frame.topLeft);

            swapReceipt['scroll_${requestedScroll.toInt()}'] = {
              'applied_scroll': appliedScroll,
              'max_extent_mono': maxExtentMono,
              'max_extent_stereo': maxExtentStereo,
              'stereo_offset_at_first_frame_before_match':
                  stereoInitialOffsetBeforeMatch,
              'mono_offset_at_first_frame_before_match':
                  monoInitialOffsetBeforeMatch,
              'frames_m2s': framesM2S,
              'frames_s2m': framesS2M,
              'delta_m2s_first': dM2SFirst,
              'delta_m2s_settled': dM2SSettled,
              'delta_s2m_first': dS2MFirst,
              'delta_s2m_settled': dS2MSettled,
              'ch2_gain_viewport_l_t': [
                double.parse(ch2GainViewport.left.toStringAsFixed(2)),
                double.parse(ch2GainViewport.top.toStringAsFixed(2)),
              ],
              'ch2_gain_frame_local_l_t': [
                double.parse(ch2GainFrameLocal.left.toStringAsFixed(2)),
                double.parse(ch2GainFrameLocal.top.toStringAsFixed(2)),
              ],
            };
          }

          _maybeRecordAuxReceipt(
            'P1_slotdetail_${viewport.label}',
            swapReceipt,
          );
        },
      );
    }

    testWidgets(
      'N2 non-contiguous send numbers map strictly by exact send number and fail closed without writing wrong sends',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1280, 860));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final slot = await buildMixerSlot(
          guid: 'mix2',
          name: 'Mixer Stereo',
          channels: 4,
          sends: 3,
          displayValues: const {
            '1:Name': 'Kick',
            '2:Name': 'Hat',
            '3:Name': 'Bass',
            '4:Name': 'Pad',
          },
        );
        final p11 = paramNumber(slot, '1:1:Send gain');
        final p13 = paramNumber(slot, '1:3:Send gain');
        final p23 = paramNumber(slot, '2:3:Send gain');
        final p32 = paramNumber(slot, '3:2:Send gain');
        final p41 = paramNumber(slot, '4:1:Send gain');
        final p43 = paramNumber(slot, '4:3:Send gain');

        final node = AlgorithmControllerMixerStrip(
          semanticsLabel: 'Non-contiguous sends fixture',
          variant: AlgorithmControllerMixerVariant.stereo,
          sendLabels: const ['Send 1', 'Send 3'],
          channels: [
            // Ch 1 has both Send 1 and Send 3.
            AlgorithmControllerMixerChannel(
              channelNumber: 1,
              code: 'CH 01',
              name: 'Kick',
              gainParameterNumber: paramNumber(slot, '1:Gain'),
              panParameterNumber: paramNumber(slot, '1:Pan'),
              muteParameterNumber: paramNumber(slot, '1:Mute'),
              soloParameterNumber: paramNumber(slot, '1:Solo'),
              sends: [
                AlgorithmControllerMixerSend(
                  sendNumber: 1,
                  label: 'Send 1',
                  parameterNumber: p11,
                ),
                AlgorithmControllerMixerSend(
                  sendNumber: 3,
                  label: 'Send 3',
                  parameterNumber: p13,
                ),
              ],
            ),
            // Ch 2 omits Send 1 and provides ONLY Send 3.
            AlgorithmControllerMixerChannel(
              channelNumber: 2,
              code: 'CH 02',
              name: 'Hat',
              gainParameterNumber: paramNumber(slot, '2:Gain'),
              panParameterNumber: paramNumber(slot, '2:Pan'),
              muteParameterNumber: paramNumber(slot, '2:Mute'),
              soloParameterNumber: paramNumber(slot, '2:Solo'),
              sends: [
                AlgorithmControllerMixerSend(
                  sendNumber: 3,
                  label: 'Send 3',
                  parameterNumber: p23,
                ),
              ],
            ),
            // Ch 3 declares ONLY Send 2 (not in strip sendLabels) -> must fail closed.
            AlgorithmControllerMixerChannel(
              channelNumber: 3,
              code: 'CH 03',
              name: 'Bass',
              gainParameterNumber: paramNumber(slot, '3:Gain'),
              panParameterNumber: paramNumber(slot, '3:Pan'),
              muteParameterNumber: paramNumber(slot, '3:Mute'),
              soloParameterNumber: paramNumber(slot, '3:Solo'),
              sends: [
                AlgorithmControllerMixerSend(
                  sendNumber: 2,
                  label: 'Send 2',
                  parameterNumber: p32,
                ),
              ],
            ),
            // Ch 4 declares Send 3 and Send 1 in reversed list order.
            AlgorithmControllerMixerChannel(
              channelNumber: 4,
              code: 'CH 04',
              name: 'Pad',
              gainParameterNumber: paramNumber(slot, '4:Gain'),
              panParameterNumber: paramNumber(slot, '4:Pan'),
              muteParameterNumber: paramNumber(slot, '4:Mute'),
              soloParameterNumber: paramNumber(slot, '4:Solo'),
              sends: [
                AlgorithmControllerMixerSend(
                  sendNumber: 3,
                  label: 'Send 3',
                  parameterNumber: p43,
                ),
                AlgorithmControllerMixerSend(
                  sendNumber: 1,
                  label: 'Send 1',
                  parameterNumber: p41,
                ),
              ],
            ),
          ],
        );

        when(() => cubit.state).thenReturn(syncState([slot]));
        await tester.pumpWidget(
          _TestShell(
            cubit: cubit,
            child: MixerTopStripView(
              node: node,
              slot: slot,
              slotIndex: 0,
              units: canonicalUnits,
              documentGeneration: 1,
              onWriteParameter: (param, val, {required changing}) {
                cubit.updateParameterValue(
                  algorithmIndex: 0,
                  parameterNumber: param,
                  value: val,
                  userIsChangingTheValue: changing,
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Ch 2 lacks Send 1 (neutral spacer only) and its Send 3 aligns with Ch 1 Send 3.
        expect(
          find.byKey(
            const ValueKey('mixer-top-strip:channel:2:send:1:control'),
          ),
          findsNothing,
        );
        expect(
          find.byKey(
            const ValueKey('mixer-top-strip:channel:2:send:3:control'),
          ),
          findsOneWidget,
        );
        expect(
          tester
              .getRect(
                find.byKey(const ValueKey('mixer-top-strip:channel:2:send:3')),
              )
              .top,
          tester
              .getRect(
                find.byKey(const ValueKey('mixer-top-strip:channel:1:send:3')),
              )
              .top,
        );

        // Ch 3 has ZERO interactive send controls (Send 2 must never leak into Send 1/3).
        expect(
          find.byKey(
            const ValueKey('mixer-top-strip:channel:3:send:1:control'),
          ),
          findsNothing,
        );
        expect(
          find.byKey(
            const ValueKey('mixer-top-strip:channel:3:send:2:control'),
          ),
          findsNothing,
        );
        expect(
          find.byKey(
            const ValueKey('mixer-top-strip:channel:3:send:3:control'),
          ),
          findsNothing,
        );

        // Dragging over Ch 2's neutral Send 1 row and Ch 3's neutral send rows writes nothing.
        for (final neutralKey in const [
          'mixer-top-strip:channel:2:send:1',
          'mixer-top-strip:channel:3:send:1',
          'mixer-top-strip:channel:3:send:3',
        ]) {
          final rect = tester.getRect(find.byKey(ValueKey(neutralKey)));
          final g = await tester.startGesture(
            Offset(rect.left + 10, rect.center.dy),
            kind: PointerDeviceKind.mouse,
            buttons: kPrimaryMouseButton,
          );
          await g.moveTo(Offset(rect.right - 10, rect.center.dy));
          await g.up();
          await tester.pump();
        }
        expect(writes, isEmpty);

        // Dragging Ch 2 Send 3 writes ONLY p23.
        final ch2Send3Rect = tester.getRect(
          find.byKey(
            const ValueKey('mixer-top-strip:channel:2:send:3:control'),
          ),
        );
        final g2 = await tester.startGesture(
          Offset(ch2Send3Rect.left + 10, ch2Send3Rect.center.dy),
          kind: PointerDeviceKind.mouse,
          buttons: kPrimaryMouseButton,
        );
        await g2.moveTo(
          Offset(ch2Send3Rect.right - 10, ch2Send3Rect.center.dy),
        );
        await g2.up();
        await tester.pump();
        expect(writes, isNotEmpty);
        expect(writes.every((w) => w.parameterNumber == p23), isTrue);

        // Ch 4 reversed declarations still align Send 1 to Row 0 (writes p41)
        // and Send 3 to Row 1 (writes p43).
        expect(
          tester
              .getRect(
                find.byKey(const ValueKey('mixer-top-strip:channel:4:send:1')),
              )
              .top,
          tester
              .getRect(
                find.byKey(const ValueKey('mixer-top-strip:channel:1:send:1')),
              )
              .top,
        );
        expect(
          tester
              .getRect(
                find.byKey(const ValueKey('mixer-top-strip:channel:4:send:3')),
              )
              .top,
          tester
              .getRect(
                find.byKey(const ValueKey('mixer-top-strip:channel:1:send:3')),
              )
              .top,
        );
        writes.clear();
        final ch4Send1Rect = tester.getRect(
          find.byKey(
            const ValueKey('mixer-top-strip:channel:4:send:1:control'),
          ),
        );
        final g4 = await tester.startGesture(
          Offset(ch4Send1Rect.left + 10, ch4Send1Rect.center.dy),
          kind: PointerDeviceKind.mouse,
          buttons: kPrimaryMouseButton,
        );
        await g4.moveTo(
          Offset(ch4Send1Rect.right - 10, ch4Send1Rect.center.dy),
        );
        await g4.up();
        await tester.pump();
        expect(writes, isNotEmpty);
        expect(writes.every((w) => w.parameterNumber == p41), isTrue);
      },
    );
  });

  group('R1 late pointer lifecycle safety', () {
    MouseRegion frameMouseRegionFor(WidgetTester tester, String controlKey) {
      return tester.widget<MouseRegion>(
        find
            .ancestor(
              of: find.byKey(ValueKey(controlKey)),
              matching: find.byType(MouseRegion),
            )
            .first,
      );
    }

    for (final scenario in const [
      'pan_disabled_mid_press',
      'view_torn_down_mid_press',
      'swap_stereo_to_mono_mid_press',
      'swap_mono_to_stereo_mid_press',
    ]) {
      for (final termination in const ['up', 'cancel']) {
        testWidgets(
          'R1 $scenario followed by late pointer $termination is lifecycle-safe, makes zero stale writes, and leaves replacement/re-enabled control unpressed and usable',
          (tester) async {
            await tester.binding.setSurfaceSize(const Size(1280, 900));
            addTearDown(() => tester.binding.setSurfaceSize(null));

            final names = const {
              '1:Name': 'Kick',
              '2:Name': 'Hat',
              '3:Name': 'Bass',
              '4:Name': 'Pad',
            };
            final mono = await buildMixerSlot(
              guid: 'mix1',
              name: 'Mixer Mono',
              channels: 4,
              sends: 2,
              algorithmIndex: 0,
              values: const {'1:Gain': -120, '2:Gain': -240},
              displayValues: names,
            );
            final stereo = await buildMixerSlot(
              guid: 'mix2',
              name: 'Mixer Stereo',
              channels: 4,
              sends: 2,
              algorithmIndex: 1,
              values: const {'1:Gain': -120, '1:Pan': 0, '2:Pan': -28},
              displayValues: names,
            );

            final sections = AlgorithmControllerSectionController(
              initiallyCollapsed: true,
            );
            addTearDown(sections.dispose);

            Future<String> loader(String path) async => sourceForAsset(path);

            Widget buildLuaView(Slot slot, int slotIdx, {bool show = true}) =>
                _TestShell(
                  cubit: cubit,
                  child: show
                      ? SingleChildScrollView(
                          child: LuaAlgorithmControllerView(
                            definition: AlgorithmControllerRegistry.bundled
                                .findForGuid(slot.algorithm.guid)!,
                            slot: slot,
                            slotIndex: slotIdx,
                            units: canonicalUnits,
                            sectionController: sections,
                            sourceLoader: loader,
                          ),
                        )
                      : const SizedBox.shrink(),
                );

            Widget buildDetailView(Slot slot, int slotIdx) => _TestShell(
              cubit: cubit,
              child: SlotDetailView(
                slot: slot,
                slotIndex: slotIdx,
                units: canonicalUnits,
                firmwareVersion: FirmwareVersion('1.19.0'),
                algorithmControllerSections: sections,
                editorMode: SlotEditorMode.controller,
                onEditorModeChanged: (_) {},
              ),
            );

            Future<void> waitVariant(AlgorithmControllerMixerVariant v) async {
              for (var i = 0; i < 50; i++) {
                final found = find.byType(MixerTopStripView).evaluate();
                if (found.isNotEmpty &&
                    (found.first.widget as MixerTopStripView).node.variant ==
                        v) {
                  return;
                }
                await tester.pump();
              }
              fail('Timed out waiting for mixer variant $v');
            }

            final isSwap =
                scenario == 'swap_stereo_to_mono_mid_press' ||
                scenario == 'swap_mono_to_stereo_mid_press';
            final startMono = scenario == 'swap_mono_to_stereo_mid_press';
            final targetKey = scenario == 'pan_disabled_mid_press'
                ? 'mixer-top-strip:channel:1:pan:control'
                : 'mixer-top-strip:channel:1:gain:control';
            final targetId = scenario == 'pan_disabled_mid_press'
                ? 'mixer-ch-1-pan'
                : 'mixer-ch-1-gain';

            if (isSwap) {
              when(() => cubit.state).thenReturn(syncState([mono, stereo]));
              await tester.pumpWidget(
                buildDetailView(startMono ? mono : stereo, startMono ? 0 : 1),
              );
              await tester.pumpAndSettle();
              await waitVariant(
                startMono
                    ? AlgorithmControllerMixerVariant.mono
                    : AlgorithmControllerMixerVariant.stereo,
              );
            } else {
              final stereo0 = stereo.copyWith(
                algorithm: stereo.algorithm.copyWith(algorithmIndex: 0),
              );
              when(() => cubit.state).thenReturn(syncState([stereo0]));
              await tester.pumpWidget(buildLuaView(stereo0, 0));
              await tester.pumpAndSettle();
            }

            // Focus + hover + press the live control while in view so all
            // interactive frame states are active before removal.
            final targetFocusFinder = find.byKey(
              ValueKey('algorithm-controller-canvas-target:$targetId'),
            );
            tester
                .widget<Focus>(
                  find
                      .ancestor(
                        of: targetFocusFinder,
                        matching: find.byType(Focus),
                      )
                      .first,
                )
                .focusNode!
                .requestFocus();
            await tester.pump();

            final controlRect = tester.getRect(find.byKey(ValueKey(targetKey)));
            final mouse = await tester.createGesture(
              kind: PointerDeviceKind.mouse,
              buttons: kPrimaryMouseButton,
            );
            await mouse.addPointer(location: controlRect.center);
            await tester.pump();
            expect(
              frameMouseRegionFor(tester, targetKey).cursor,
              SystemMouseCursors.grab,
            );

            await mouse.down(controlRect.center);
            await tester.pump();
            expect(
              frameMouseRegionFor(tester, targetKey).cursor,
              SystemMouseCursors.grabbing,
              reason: 'Live control must show pressed cursor while held',
            );
            expect(writes, isEmpty);

            final flutterErrors = <String>[];
            final previousOnError = FlutterError.onError;
            FlutterError.onError = (details) {
              flutterErrors.add(details.exceptionAsString());
            };

            // Remove or swap the control while the primary mouse button is held,
            // then dispatch late pointer termination on the old recorded route.
            late Slot expectedNextSlot;
            late int expectedNextSlotIndex;
            late String expectedNextParamName;
            bool controlStillPresentAfterRemoval = false;
            int writesAfterRemoval = 0;

            try {
              if (scenario == 'pan_disabled_mid_press') {
                final stereo0 = stereo.copyWith(
                  algorithm: stereo.algorithm.copyWith(algorithmIndex: 0),
                );
                final panParam = paramNumber(stereo0, '1:Pan');
                final disabled = stereo0.copyWith(
                  values: [
                    for (final v in stereo0.values)
                      v.parameterNumber == panParam
                          ? ParameterValue(
                              algorithmIndex: 0,
                              parameterNumber: panParam,
                              value: v.value,
                              isDisabled: true,
                            )
                          : v,
                  ],
                );
                when(() => cubit.state).thenReturn(syncState([disabled]));
                await tester.pumpWidget(buildLuaView(disabled, 0));
                await tester.pump();
                controlStillPresentAfterRemoval = find
                    .byKey(ValueKey(targetKey))
                    .evaluate()
                    .isNotEmpty;
                expectedNextSlot = stereo0;
                expectedNextSlotIndex = 0;
                expectedNextParamName = '1:Pan';
              } else if (scenario == 'view_torn_down_mid_press') {
                final stereo0 = stereo.copyWith(
                  algorithm: stereo.algorithm.copyWith(algorithmIndex: 0),
                );
                await tester.pumpWidget(buildLuaView(stereo0, 0, show: false));
                await tester.pump();
                controlStillPresentAfterRemoval = find
                    .byKey(ValueKey(targetKey))
                    .evaluate()
                    .isNotEmpty;
                expectedNextSlot = stereo0;
                expectedNextSlotIndex = 0;
                expectedNextParamName = '1:Gain';
              } else if (scenario == 'swap_stereo_to_mono_mid_press') {
                await tester.pumpWidget(buildDetailView(mono, 0));
                await waitVariant(AlgorithmControllerMixerVariant.mono);
                await tester.pumpAndSettle();
                expectedNextSlot = mono;
                expectedNextSlotIndex = 0;
                expectedNextParamName = '1:Gain';
              } else {
                await tester.pumpWidget(buildDetailView(stereo, 1));
                await waitVariant(AlgorithmControllerMixerVariant.stereo);
                await tester.pumpAndSettle();
                expectedNextSlot = stereo;
                expectedNextSlotIndex = 1;
                expectedNextParamName = '1:Gain';
              }

              writesAfterRemoval = writes.length;

              // Dispatch the late pointer termination on the old recorded route.
              if (termination == 'up') {
                await mouse.up();
              } else {
                await mouse.cancel();
              }
              await tester.pump();
              await mouse.moveTo(Offset.zero);
              await tester.pump();
              await mouse.removePointer();
              await tester.pump();
            } finally {
              FlutterError.onError = previousOnError;
            }

            if (scenario == 'pan_disabled_mid_press' ||
                scenario == 'view_torn_down_mid_press') {
              expect(controlStillPresentAfterRemoval, isFalse);
            }
            // Switching / removing the control alone must never emit writes.
            expect(writesAfterRemoval, 0);
            expect(
              flutterErrors,
              isEmpty,
              reason:
                  'Late pointer $termination after $scenario must not throw FlutterError',
            );
            expect(tester.takeException(), isNull);
            expect(
              writes,
              isEmpty,
              reason:
                  'Late pointer $termination after $scenario must not emit stale or re-targeted writes',
            );

            // Re-enable Pan or remount view where removed; swapped slot is already live.
            if (scenario == 'pan_disabled_mid_press') {
              when(() => cubit.state).thenReturn(syncState([expectedNextSlot]));
              await tester.pumpWidget(buildLuaView(expectedNextSlot, 0));
              await tester.pumpAndSettle();
            } else if (scenario == 'view_torn_down_mid_press') {
              await tester.pumpWidget(
                buildLuaView(expectedNextSlot, 0, show: true),
              );
              await tester.pumpAndSettle();
            }

            expect(find.byKey(ValueKey(targetKey)), findsOneWidget);
            expect(
              frameMouseRegionFor(tester, targetKey).cursor,
              SystemMouseCursors.grab,
              reason:
                  'Replacement or re-enabled control must not be left pressed',
            );
            expect(writes, isEmpty);

            // Next user interaction on the replacement / re-enabled control works
            // cleanly and writes only its own exact parameter.
            final nextRect = tester.getRect(find.byKey(ValueKey(targetKey)));
            final nextDrag = await tester.startGesture(
              nextRect.center,
              kind: PointerDeviceKind.mouse,
              buttons: kPrimaryMouseButton,
            );
            await tester.pump();
            expect(
              frameMouseRegionFor(tester, targetKey).cursor,
              SystemMouseCursors.grabbing,
            );
            final destination = scenario == 'pan_disabled_mid_press'
                ? Offset(nextRect.right - 8, nextRect.center.dy)
                : Offset(nextRect.center.dx, nextRect.top + 24);
            await nextDrag.moveTo(destination);
            await tester.pump();
            await nextDrag.up();
            await tester.pump();

            expect(
              frameMouseRegionFor(tester, targetKey).cursor,
              SystemMouseCursors.grab,
            );
            expect(flutterErrors, isEmpty);
            expect(tester.takeException(), isNull);
            expect(writes, isNotEmpty);
            final expectedParamNumber = paramNumber(
              expectedNextSlot,
              expectedNextParamName,
            );
            expect(
              writes.every(
                (w) =>
                    w.algorithmIndex == expectedNextSlotIndex &&
                    w.parameterNumber == expectedParamNumber,
              ),
              isTrue,
              reason:
                  'Writes after $scenario must target only slot $expectedNextSlotIndex param $expectedParamNumber ($expectedNextParamName), got $writes',
            );
            expect(writes.last.changing, isFalse);
          },
        );
      }
    }

    testWidgets(
      'R1 live frame preserves hover/focus/active cues and exact-once Escape cancel settlement with clean late release',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1280, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final stereo = await buildMixerSlot(
          guid: 'mix2',
          name: 'Mixer Stereo',
          channels: 4,
          sends: 2,
          algorithmIndex: 0,
          values: const {'1:Gain': -120, '1:Pan': 0},
          displayValues: const {
            '1:Name': 'Kick',
            '2:Name': 'Hat',
            '3:Name': 'Bass',
            '4:Name': 'Pad',
          },
        );
        when(() => cubit.state).thenReturn(syncState([stereo]));

        final sections = AlgorithmControllerSectionController(
          initiallyCollapsed: true,
        );
        addTearDown(sections.dispose);

        await tester.pumpWidget(
          _TestShell(
            cubit: cubit,
            child: SingleChildScrollView(
              child: LuaAlgorithmControllerView(
                definition: AlgorithmControllerRegistry.bundled.findForGuid(
                  'mix2',
                )!,
                slot: stereo,
                slotIndex: 0,
                units: canonicalUnits,
                sectionController: sections,
                sourceLoader: (path) async => sourceForAsset(path),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        const gainKey = 'mixer-top-strip:channel:1:gain:control';
        final gainRect = tester.getRect(find.byKey(const ValueKey(gainKey)));
        final gainParam = paramNumber(stereo, '1:Gain');

        final drag = await tester.startGesture(
          gainRect.center,
          kind: PointerDeviceKind.mouse,
          buttons: kPrimaryMouseButton,
        );
        await tester.pump();
        expect(
          frameMouseRegionFor(tester, gainKey).cursor,
          SystemMouseCursors.grabbing,
        );

        await drag.moveTo(Offset(gainRect.center.dx, gainRect.top + 30));
        await tester.pump();
        expect(writes, isNotEmpty);
        final lastDragValue = writes.last.value;

        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pump();
        expect(
          frameMouseRegionFor(tester, gainKey).cursor,
          SystemMouseCursors.grab,
        );
        final settledWrites = writes.where((w) => !w.changing).toList();
        expect(settledWrites, hasLength(1));
        expect(settledWrites.single.parameterNumber, gainParam);
        expect(settledWrites.single.value, lastDragValue);

        final writeCountAfterCancel = writes.length;
        await drag.moveTo(Offset(gainRect.center.dx, gainRect.bottom - 20));
        await tester.pump();
        await drag.up();
        await tester.pump();

        expect(writes.length, writeCountAfterCancel);
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('Neal hands-on visual corrections, 6 sends, and inline dB editing', () {
    Future<({ByteData bytes, int width, int height})> grabRgba1x(
      WidgetTester tester,
      GlobalKey repaintKey,
    ) async {
      final boundary =
          repaintKey.currentContext!.findRenderObject()!
              as RenderRepaintBoundary;
      late ByteData data;
      late int width;
      late int height;
      await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 1.0);
        try {
          width = image.width;
          height = image.height;
          data = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
        } finally {
          image.dispose();
        }
      });
      return (bytes: data, width: width, height: height);
    }

    int rgbaPixel(
      ({ByteData bytes, int width, int height}) img,
      int x,
      int y,
    ) => img.bytes.getUint32((y * img.width + x) * 4);

    double pixelLuminance(int rgba) {
      final r = (rgba >> 24) & 0xFF;
      final g = (rgba >> 16) & 0xFF;
      final b = (rgba >> 8) & 0xFF;
      return 0.2126 * r + 0.7152 * g + 0.0722 * b;
    }

    int channelDelta(int a, int b) {
      final dr = ((a >> 24) & 0xFF) - ((b >> 24) & 0xFF);
      final dg = ((a >> 16) & 0xFF) - ((b >> 16) & 0xFF);
      final db = ((a >> 8) & 0xFF) - ((b >> 8) & 0xFF);
      return math.max(dr.abs(), math.max(dg.abs(), db.abs()));
    }

    Future<void> doubleClickAt(WidgetTester tester, Offset position) async {
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: position);
      try {
        await mouse.down(position);
        await mouse.up();
        await tester.pump(const Duration(milliseconds: 50));
        await mouse.down(position);
        await mouse.up();
        await tester.pump();
        await tester.pump();
      } finally {
        await mouse.removePointer();
        await tester.pump(const Duration(milliseconds: 60));
      }
    }

    testWidgets(
      'R1/R2/R3: legend deleted, scrollbar in dedicated bottom lane clear of M/S on macOS/scrolled/2x, M/S centered without underline, scrollbar drag never toggles switches',
      (tester) async {
        final semanticsHandle = tester.ensureSemantics();
        try {
          final measurements = <String, Object?>{};

          // Verify legend/footer is deleted across both variants, compact & wide,
          // 1x & 2x text scale, and even when an explicit caption is supplied.
          for (final testCase in const [
            (
              label: 'stereo_compact_375_1x_macos',
              guid: 'mix2',
              name: 'Mixer Stereo',
              asset: 'assets/algorithm_controllers/mixer_stereo.lua',
              size: Size(375, 760),
              textScale: 1.0,
              channels: 6,
            ),
            (
              label: 'mono_compact_375_1x_macos',
              guid: 'mix1',
              name: 'Mixer Mono',
              asset: 'assets/algorithm_controllers/mixer_mono.lua',
              size: Size(375, 760),
              textScale: 1.0,
              channels: 6,
            ),
            (
              label: 'stereo_compact_320_2x_macos',
              guid: 'mix2',
              name: 'Mixer Stereo',
              asset: 'assets/algorithm_controllers/mixer_stereo.lua',
              size: Size(320, 1450),
              textScale: 2.0,
              channels: 4,
            ),
            (
              label: 'stereo_wide_1280_1x_macos',
              guid: 'mix2',
              name: 'Mixer Stereo',
              asset: 'assets/algorithm_controllers/mixer_stereo.lua',
              size: Size(1280, 860),
              textScale: 1.0,
              channels: 4,
            ),
          ]) {
            await tester.binding.setSurfaceSize(testCase.size);
            final slot = await buildMixerSlot(
              guid: testCase.guid,
              name: testCase.name,
              channels: testCase.channels,
              sends: 2,
              values: {
                '1:Gain': -120,
                '2:Gain': -20,
                '3:Gain': -420,
                '4:Gain': -700,
                '1:Mute': 1,
                '2:Solo': 1,
                '3:Mute': 0,
                '3:Solo': 0,
                if (testCase.guid == 'mix2') '2:Pan': -28,
              },
              displayValues: const {
                '1:Name': 'Kick',
                '2:Name': 'Hat',
                '3:Name': 'Bass',
                '4:Name': 'Texture',
                '5:Name': 'Lead',
                '6:Name': 'Pad',
              },
            );
            when(() => cubit.state).thenReturn(syncState([slot]));
            final sections = AlgorithmControllerSectionController(
              initiallyCollapsed: true,
            );
            addTearDown(sections.dispose);
            final repaintKey = GlobalKey();
            writes.clear();

            await tester.pumpWidget(
              _TestShell(
                cubit: cubit,
                repaintKey: repaintKey,
                textScale: testCase.textScale,
                platform: TargetPlatform.macOS,
                child: LuaAlgorithmControllerView(
                  definition: AlgorithmControllerDefinition(
                    id: 'test.${testCase.guid}',
                    algorithmGuid: testCase.guid,
                    name: testCase.name,
                    assetPath: testCase.asset,
                  ),
                  slot: slot,
                  slotIndex: 0,
                  units: canonicalUnits,
                  sectionController: sections,
                  sourceLoader: (path) async => sourceForAsset(path),
                ),
              ),
            );
            await tester.pumpAndSettle();

            // R1: Visible legend/footer completely deleted.
            expect(
              find.byKey(const ValueKey('mixer-top-strip:footer')),
              findsNothing,
            );
            expect(
              find.textContaining('Configured channel levels'),
              findsNothing,
            );
            expect(find.textContaining('not live signal meters'), findsNothing);
            expect(find.textContaining('M = Mute'), findsNothing);
            expect(find.textContaining('S = Solo'), findsNothing);

            // R1: Full Mute/Solo tooltips, accessible names & toggled state intact.
            final ch1Mute = find.byKey(
              const ValueKey('mixer-top-strip:channel:1:mute'),
            );
            final ch1Solo = find.byKey(
              const ValueKey('mixer-top-strip:channel:1:solo'),
            );
            final ch2Solo = find.byKey(
              const ValueKey('mixer-top-strip:channel:2:solo'),
            );
            expect(tester.getSemantics(ch1Mute).label, 'Kick Mute');
            expect(
              tester.getSemantics(ch1Mute).flagsCollection.isToggled,
              ui.Tristate.isTrue,
            );
            expect(tester.getSemantics(ch1Solo).label, 'Kick Solo');
            expect(
              tester.getSemantics(ch1Solo).flagsCollection.isToggled,
              ui.Tristate.isFalse,
            );
            expect(tester.getSemantics(ch2Solo).label, 'Hat Solo');
            expect(
              tester.getSemantics(ch2Solo).flagsCollection.isToggled,
              ui.Tristate.isTrue,
            );
            final ch1MuteTooltip = tester.widget<Tooltip>(
              find.descendant(of: ch1Mute, matching: find.byType(Tooltip)),
            );
            expect(ch1MuteTooltip.message, 'Mute');

            // R3: Zero underline/bar subwidget inside M/S buttons.
            expect(
              find.descendant(of: ch1Mute, matching: find.byType(Column)),
              findsNothing,
            );
            expect(
              find.descendant(of: ch1Solo, matching: find.byType(Column)),
              findsNothing,
            );

            // R2: Single horizontal RawScrollbar (no duplicate desktop scrollbar).
            final mixerFinder = find.byType(MixerTopStripView);
            expect(
              find.descendant(
                of: mixerFinder,
                matching: find.byWidgetPredicate((w) => w is RawScrollbar),
              ),
              findsOneWidget,
            );
            expect(
              find.descendant(
                of: mixerFinder,
                matching: find.byType(Scrollable),
              ),
              findsOneWidget,
            );

            final laneFinder = find.byKey(
              const ValueKey('mixer-top-strip:scrollbar-lane'),
            );
            expect(laneFinder, findsOneWidget);
            final laneRect = tester.getRect(laneFinder);
            final muteRect = tester.getRect(ch1Mute);
            final soloRect = tester.getRect(ch1Solo);
            final buttonsBottom = math.max(muteRect.bottom, soloRect.bottom);
            expect(
              laneRect.top,
              greaterThan(buttonsBottom),
              reason: 'Scrollbar lane must start below M/S hit boxes',
            );

            final scrollWidget = tester.widget<SingleChildScrollView>(
              find.byKey(const ValueKey('mixer-top-strip:scroll')),
            );
            final maxExtent = scrollWidget.controller!.position.maxScrollExtent;

            // Measure actual painted scrollbar pixels vs M/S hit boxes.
            final idleImg = await grabRgba1x(tester, repaintKey);
            final laneBgRgba = rgbaPixel(
              idleImg,
              (laneRect.left + 8).round().clamp(0, idleImg.width - 1),
              (laneRect.top + 4).round().clamp(0, idleImg.height - 1),
            );

            int? findNearestPaintedScrollbarY(
              ({ByteData bytes, int width, int height}) img,
              Rect scanRect,
            ) {
              final left = (scanRect.left + 4).floor().clamp(0, img.width - 1);
              final right = (scanRect.right - 4).ceil().clamp(0, img.width);
              final top = (scanRect.top + 2).floor().clamp(0, img.height - 1);
              final bottom = (scanRect.bottom - 1).ceil().clamp(0, img.height);
              for (var y = top; y < bottom; y++) {
                var diffCount = 0;
                for (var x = left; x < right; x++) {
                  if (channelDelta(rgbaPixel(img, x, y), laneBgRgba) >= 6) {
                    diffCount++;
                  }
                }
                if (diffCount >= 16) {
                  return y;
                }
              }
              return null;
            }

            final visibleLaneRect = Rect.fromLTRB(
              math.max(laneRect.left, 0),
              laneRect.top,
              math.min(laneRect.right, testCase.size.width - 16),
              laneRect.bottom,
            );

            if (maxExtent > 0.5) {
              final idleScrollbarTopY = findNearestPaintedScrollbarY(
                idleImg,
                visibleLaneRect,
              );
              expect(
                idleScrollbarTopY,
                isNotNull,
                reason:
                    '${testCase.label}: expected visible scrollbar thumb/track when overflowing',
              );
              final idleClearance = idleScrollbarTopY! - buttonsBottom;
              expect(
                idleClearance,
                greaterThanOrEqualTo(16.0),
                reason:
                    '${testCase.label}: idle painted scrollbar top ($idleScrollbarTopY) too close to M/S bottom ($buttonsBottom)',
              );

              // Hover over the scrollbar thumb/track in macOS desktop theme.
              final hoverPoint = Offset(
                visibleLaneRect.left + 32,
                visibleLaneRect.bottom - 9,
              );
              final hoverMouse = await tester.createGesture(
                kind: PointerDeviceKind.mouse,
              );
              await hoverMouse.addPointer(location: hoverPoint);
              try {
                await hoverMouse.moveTo(hoverPoint);
                await tester.pumpAndSettle();

                final hoveredImg = await grabRgba1x(tester, repaintKey);
                final hoveredScrollbarTopY = findNearestPaintedScrollbarY(
                  hoveredImg,
                  visibleLaneRect,
                );
                expect(hoveredScrollbarTopY, isNotNull);
                final hoveredClearance = hoveredScrollbarTopY! - buttonsBottom;
                expect(
                  hoveredClearance,
                  greaterThanOrEqualTo(16.0),
                  reason:
                      '${testCase.label}: hovered painted scrollbar top ($hoveredScrollbarTopY) too close to M/S bottom ($buttonsBottom)',
                );

                await _maybeCaptureScreenshot(
                  tester,
                  repaintKey,
                  'hands_on_${testCase.label}.png',
                );

                // Drag the horizontal scrollbar thumb inside the lane -> scrolls
                // horizontally without triggering M/S toggles!
                final dragStart = Offset(
                  visibleLaneRect.left + 32,
                  visibleLaneRect.bottom - 9,
                );
                await hoverMouse.down(dragStart);
                await tester.pump();
                await hoverMouse.moveTo(dragStart + const Offset(90, 0));
                await tester.pump();
                await hoverMouse.up();
                await tester.pumpAndSettle();

                final scrolledOffset = scrollWidget.controller!.offset;
                expect(
                  scrolledOffset,
                  greaterThan(20.0),
                  reason:
                      '${testCase.label}: dragging scrollbar thumb must scroll horizontally',
                );
                expect(
                  writes,
                  isEmpty,
                  reason:
                      '${testCase.label}: scrollbar drag must never toggle M/S switches',
                );

                if (testCase.label == 'stereo_compact_375_1x_macos') {
                  await _maybeCaptureScreenshot(
                    tester,
                    repaintKey,
                    'hands_on_stereo_compact_375_scrolled_macos.png',
                  );
                }

                // Re-measure painted clearance at scrolled offset.
                final scrolledImg = await grabRgba1x(tester, repaintKey);
                final scrolledScrollbarTopY = findNearestPaintedScrollbarY(
                  scrolledImg,
                  visibleLaneRect,
                );
                expect(scrolledScrollbarTopY, isNotNull);
                final scrolledClearance =
                    scrolledScrollbarTopY! - buttonsBottom;
                expect(scrolledClearance, greaterThanOrEqualTo(16.0));

                measurements[testCase.label] = {
                  'overflowing': true,
                  'buttons_bottom_y': buttonsBottom,
                  'lane_top_y': laneRect.top,
                  'lane_bottom_y': laneRect.bottom,
                  'idle_painted_scrollbar_top_y': idleScrollbarTopY,
                  'idle_clearance_px': idleClearance,
                  'hovered_painted_scrollbar_top_y': hoveredScrollbarTopY,
                  'hovered_clearance_px': hoveredClearance,
                  'scrolled_offset_px': scrolledOffset,
                  'scrolled_clearance_px': scrolledClearance,
                };
              } finally {
                await hoverMouse.removePointer();
                await tester.pump();
              }
            } else {
              // No horizontal overflow -> zero phantom scrollbar indicator!
              final phantomY = findNearestPaintedScrollbarY(
                idleImg,
                visibleLaneRect,
              );
              expect(
                phantomY,
                isNull,
                reason:
                    '${testCase.label}: must not paint phantom scrollbar when not overflowing',
              );
              await _maybeCaptureScreenshot(
                tester,
                repaintKey,
                'hands_on_${testCase.label}.png',
              );
              measurements[testCase.label] = {
                'overflowing': false,
                'buttons_bottom_y': buttonsBottom,
                'lane_top_y': laneRect.top,
                'lane_bottom_y': laneRect.bottom,
                'phantom_indicator_y': phantomY,
              };
            }

            // R3 pixel-level verification of M/S glyph centering & absence of
            // underline ink on 1x wide capture (both active and inactive states).
            if (testCase.label == 'stereo_wide_1280_1x_macos') {
              ({
                double inkCenterY,
                double maxInkY,
                double btnCenterY,
                double btnBottomY,
                double bgLuminance,
              })
              measureButtonGlyph(Rect btnRect) {
                // Sample interior away from 2.5px border.
                final innerLeft = (btnRect.left + 5).ceil();
                final innerRight = (btnRect.right - 5).floor();
                final innerTop = (btnRect.top + 4).ceil();
                final innerBottom = (btnRect.bottom - 4).floor();
                final bgSample = rgbaPixel(idleImg, innerLeft, innerTop);
                var minY = innerBottom;
                var maxY = innerTop;
                var foundInk = false;
                for (var y = innerTop; y <= innerBottom; y++) {
                  for (var x = innerLeft; x <= innerRight; x++) {
                    if (channelDelta(rgbaPixel(idleImg, x, y), bgSample) >=
                        40) {
                      foundInk = true;
                      if (y < minY) minY = y;
                      if (y > maxY) maxY = y;
                    }
                  }
                }
                expect(
                  foundInk,
                  isTrue,
                  reason: 'Expected glyph ink inside $btnRect',
                );
                return (
                  inkCenterY: (minY + maxY) / 2.0,
                  maxInkY: maxY.toDouble(),
                  btnCenterY: btnRect.center.dy,
                  btnBottomY: btnRect.bottom,
                  bgLuminance: pixelLuminance(bgSample),
                );
              }

              final activeMute = measureButtonGlyph(tester.getRect(ch1Mute));
              final inactiveSolo = measureButtonGlyph(tester.getRect(ch1Solo));
              final inactiveMute = measureButtonGlyph(
                tester.getRect(
                  find.byKey(const ValueKey('mixer-top-strip:channel:3:mute')),
                ),
              );
              final activeSolo = measureButtonGlyph(tester.getRect(ch2Solo));

              // Centered inside hit box and consistent across active/inactive.
              expect(
                (activeMute.inkCenterY - activeMute.btnCenterY).abs(),
                lessThanOrEqualTo(1.5),
              );
              expect(
                (inactiveMute.inkCenterY - inactiveMute.btnCenterY).abs(),
                lessThanOrEqualTo(1.5),
              );
              expect(
                (activeSolo.inkCenterY - activeSolo.btnCenterY).abs(),
                lessThanOrEqualTo(1.5),
              );
              expect(
                (inactiveSolo.inkCenterY - inactiveSolo.btnCenterY).abs(),
                lessThanOrEqualTo(1.5),
              );
              expect(
                (activeMute.inkCenterY - inactiveMute.inkCenterY).abs(),
                lessThanOrEqualTo(0.5),
                reason:
                    'Active M glyph must not shift vertically vs inactive M',
              );
              expect(
                (activeSolo.inkCenterY - inactiveSolo.inkCenterY).abs(),
                lessThanOrEqualTo(0.5),
                reason:
                    'Active S glyph must not shift vertically vs inactive S',
              );
              // Clear empty band below glyph ink (no underline/bar underneath).
              expect(
                activeMute.btnBottomY - activeMute.maxInkY,
                greaterThanOrEqualTo(8.0),
              );
              expect(
                activeSolo.btnBottomY - activeSolo.maxInkY,
                greaterThanOrEqualTo(8.0),
              );
              // Strong luminance contrast (fill vs outline) independent of hue.
              expect(
                (activeMute.bgLuminance - inactiveMute.bgLuminance).abs(),
                greaterThan(60.0),
              );
              expect(
                (activeSolo.bgLuminance - inactiveSolo.bgLuminance).abs(),
                greaterThan(60.0),
              );

              measurements['ms_glyph_centering'] = {
                'active_mute_center_delta_px':
                    (activeMute.inkCenterY - activeMute.btnCenterY).abs(),
                'inactive_mute_center_delta_px':
                    (inactiveMute.inkCenterY - inactiveMute.btnCenterY).abs(),
                'active_vs_inactive_mute_shift_px':
                    (activeMute.inkCenterY - inactiveMute.inkCenterY).abs(),
                'active_solo_center_delta_px':
                    (activeSolo.inkCenterY - activeSolo.btnCenterY).abs(),
                'inactive_solo_center_delta_px':
                    (inactiveSolo.inkCenterY - inactiveSolo.btnCenterY).abs(),
                'active_vs_inactive_solo_shift_px':
                    (activeSolo.inkCenterY - inactiveSolo.inkCenterY).abs(),
                'active_mute_below_ink_px':
                    activeMute.btnBottomY - activeMute.maxInkY,
                'active_solo_below_ink_px':
                    activeSolo.btnBottomY - activeSolo.maxInkY,
                'active_mute_bg_luma': activeMute.bgLuminance,
                'inactive_mute_bg_luma': inactiveMute.bgLuminance,
                'active_solo_bg_luma': activeSolo.bgLuminance,
                'inactive_solo_bg_luma': inactiveSolo.bgLuminance,
              };
            }
          }

          // Even when MixerTopStripView receives an explicit legacy caption string,
          // no visible legend/footer text widget is rendered.
          await tester.binding.setSurfaceSize(const Size(640, 760));
          final directSlot = await buildMixerSlot(
            guid: 'mix1',
            name: 'Mixer Mono',
            channels: 2,
            sends: 1,
          );
          when(() => cubit.state).thenReturn(syncState([directSlot]));
          await tester.pumpWidget(
            _TestShell(
              cubit: cubit,
              child: MixerTopStripView(
                node: AlgorithmControllerMixerStrip(
                  semanticsLabel: 'Configured mono mixer controls',
                  variant: AlgorithmControllerMixerVariant.mono,
                  sendLabels: const ['Send 1'],
                  caption: 'Configured channel levels — not live signal meters. M = Mute · S = Solo.',
                  channels: [
                    AlgorithmControllerMixerChannel(
                      channelNumber: 1,
                      code: 'CH 01',
                      name: 'Kick',
                      gainParameterNumber: paramNumber(directSlot, '1:Gain'),
                      muteParameterNumber: paramNumber(directSlot, '1:Mute'),
                      soloParameterNumber: paramNumber(directSlot, '1:Solo'),
                      sends: [
                        AlgorithmControllerMixerSend(
                          sendNumber: 1,
                          label: 'Send 1',
                          parameterNumber: paramNumber(
                            directSlot,
                            '1:1:Send gain',
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
                slot: directSlot,
                slotIndex: 0,
                units: canonicalUnits,
                documentGeneration: 1,
                onWriteParameter: (param, val, {required changing}) {},
              ),
            ),
          );
          await tester.pump();
          expect(
            find.textContaining('Configured channel levels'),
            findsNothing,
          );
          expect(
            find.byKey(const ValueKey('mixer-top-strip:footer')),
            findsNothing,
          );

          _maybeRecordAuxReceipt('hands_on_r1_r2_r3', measurements);
          addTearDown(() => tester.binding.setSurfaceSize(null));
        } finally {
          semanticsHandle.dispose();
        }
      },
    );

    testWidgets(
      'R4: real Lua -> host coverage for 4, 5, and 6 configured sends (Mono & Stereo), dense narrow 6-send, 1x/2x text, Send 5/6 writes, no extra scrollers or phantom rows',
      (tester) async {
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final sendMeasurements = <String, Object?>{};

        // 1) Exact send counts for 4, 5, and 6 sends across Mono & Stereo with
        //    no phantom rows in lower counts.
        for (final sendCount in const [4, 5, 6]) {
          for (final variant in const [
            (
              guid: 'mix1',
              name: 'Mixer Mono',
              asset: 'assets/algorithm_controllers/mixer_mono.lua',
            ),
            (
              guid: 'mix2',
              name: 'Mixer Stereo',
              asset: 'assets/algorithm_controllers/mixer_stereo.lua',
            ),
          ]) {
            await tester.binding.setSurfaceSize(const Size(1280, 1100));
            final slot = await buildMixerSlot(
              guid: variant.guid,
              name: variant.name,
              channels: 4,
              sends: sendCount,
              values: {
                '1:Gain': -60,
                '2:Gain': -120,
                '3:Gain': -240,
                '4:Gain': -30,
                for (var s = 1; s <= sendCount; s++) ...{
                  '1:$s:Send gain': -100 * s,
                  '2:$s:Send gain': -60 * s,
                  '3:$s:Send gain': -80 * s,
                  '4:$s:Send gain': -40 * s,
                },
                if (variant.guid == 'mix2') '2:Pan': 25,
                '1:Mute': 1,
                '4:Solo': 1,
              },
              displayValues: const {
                '1:Name': 'Kick',
                '2:Name': 'Hat',
                '3:Name': 'Bass',
                '4:Name': 'Texture',
              },
            );
            when(() => cubit.state).thenReturn(syncState([slot]));
            final sections = AlgorithmControllerSectionController(
              initiallyCollapsed: true,
            );
            addTearDown(sections.dispose);
            final repaintKey = GlobalKey();
            writes.clear();

            await tester.pumpWidget(
              _TestShell(
                cubit: cubit,
                repaintKey: repaintKey,
                platform: TargetPlatform.macOS,
                child: LuaAlgorithmControllerView(
                  definition: AlgorithmControllerDefinition(
                    id: 'test.${variant.guid}.$sendCount',
                    algorithmGuid: variant.guid,
                    name: variant.name,
                    assetPath: variant.asset,
                  ),
                  slot: slot,
                  slotIndex: 0,
                  units: canonicalUnits,
                  sectionController: sections,
                  sourceLoader: (path) async => sourceForAsset(path),
                ),
              ),
            );
            await tester.pumpAndSettle();

            final mixerFinder = find.byType(MixerTopStripView);
            expect(
              find.descendant(
                of: mixerFinder,
                matching: find.byType(Scrollable),
              ),
              findsOneWidget,
              reason:
                  '${variant.guid} $sendCount sends: must keep only the single horizontal channel Scrollable',
            );
            expect(
              find.descendant(
                of: mixerFinder,
                matching: find.byWidgetPredicate((w) => w is RawScrollbar),
              ),
              findsOneWidget,
            );
            expect(find.text('4 ch · $sendCount sends'), findsOneWidget);

            // All configured sends 1..sendCount rendered cleanly with positive bounds;
            // no phantom sends above sendCount.
            final frameRect = tester.getRect(
              find.byKey(const ValueKey('mixer-top-strip:frame')),
            );
            for (var s = 1; s <= 6; s++) {
              final rowFinder = find.byKey(
                ValueKey('mixer-top-strip:channel:2:send:$s'),
              );
              final ctrlFinder = find.byKey(
                ValueKey('mixer-top-strip:channel:2:send:$s:control'),
              );
              if (s <= sendCount) {
                expect(rowFinder, findsOneWidget);
                expect(ctrlFinder, findsOneWidget);
                final ctrlRect = tester.getRect(ctrlFinder);
                expect(ctrlRect.height, greaterThanOrEqualTo(20.0));
                expect(ctrlRect.top, greaterThanOrEqualTo(frameRect.top));
                expect(ctrlRect.bottom, lessThanOrEqualTo(frameRect.bottom));
              } else {
                expect(rowFinder, findsNothing);
                expect(ctrlFinder, findsNothing);
              }
            }

            // Exercise Send 5 and Send 6 drags directly when present and verify
            // exact parameter write IDs with zero cross-writes.
            for (var s = 5; s <= sendCount; s++) {
              final expectedParam = paramNumber(slot, '2:$s:Send gain');
              final ctrlFinder = find.byKey(
                ValueKey('mixer-top-strip:channel:2:send:$s:control'),
              );
              final rect = tester.getRect(ctrlFinder);
              writes.clear();
              final mouse = await tester.createGesture(
                kind: PointerDeviceKind.mouse,
              );
              await mouse.addPointer(location: rect.center);
              try {
                await mouse.down(rect.center);
                await mouse.moveTo(
                  Offset(rect.left + rect.width * 0.78, rect.center.dy),
                );
                await tester.pump();
                await mouse.up();
                await tester.pump();
              } finally {
                await mouse.removePointer();
                await tester.pump();
              }

              expect(writes, isNotEmpty);
              expect(
                writes.every(
                  (w) =>
                      w.algorithmIndex == 0 &&
                      w.parameterNumber == expectedParam,
                ),
                isTrue,
                reason:
                    '${variant.guid} Send $s drag must write only parameter $expectedParam',
              );
              expect(writes.last.changing, isFalse);
            }

            if (sendCount == 6) {
              await _maybeCaptureScreenshot(
                tester,
                repaintKey,
                'hands_on_six_sends_${variant.guid}_wide.png',
              );
            }
          }
        }

        // 2) Matched Mono <-> Stereo 6-send anchor alignment at wide 1280.
        await tester.binding.setSurfaceSize(const Size(1280, 1100));
        final mono6 = await buildMixerSlot(
          guid: 'mix1',
          name: 'Mixer Mono',
          channels: 4,
          sends: 6,
          displayValues: const {
            '1:Name': 'Kick',
            '2:Name': 'Hat',
            '3:Name': 'Bass',
            '4:Name': 'Texture',
          },
        );
        final stereo6 = await buildMixerSlot(
          guid: 'mix2',
          name: 'Mixer Stereo',
          channels: 4,
          sends: 6,
          algorithmIndex: 1,
          displayValues: const {
            '1:Name': 'Kick',
            '2:Name': 'Hat',
            '3:Name': 'Bass',
            '4:Name': 'Texture',
          },
        );
        when(() => cubit.state).thenReturn(syncState([mono6, stereo6]));
        final secMono6 = AlgorithmControllerSectionController(
          initiallyCollapsed: true,
        );
        final secStereo6 = AlgorithmControllerSectionController(
          initiallyCollapsed: true,
        );
        addTearDown(() {
          secMono6.dispose();
          secStereo6.dispose();
        });

        final anchors6 = <String>[
          'mixer-top-strip:frame',
          'mixer-top-strip:header',
          'mixer-top-strip:scrollbar-lane',
          for (var ch = 1; ch <= 4; ch++) ...[
            'mixer-top-strip:channel:$ch',
            'mixer-top-strip:channel:$ch:header',
            for (var s = 1; s <= 6; s++) 'mixer-top-strip:channel:$ch:send:$s',
            'mixer-top-strip:channel:$ch:pan-band',
            'mixer-top-strip:channel:$ch:gain:rail',
            'mixer-top-strip:channel:$ch:gain:control',
            'mixer-top-strip:channel:$ch:gain:readout',
            'mixer-top-strip:channel:$ch:mute',
            'mixer-top-strip:channel:$ch:solo',
          ],
        ];

        Future<Map<String, Rect>> captureVariant6(
          Slot slot,
          int slotIndex,
          String asset,
          AlgorithmControllerSectionController sc,
        ) async {
          await tester.pumpWidget(
            _TestShell(
              cubit: cubit,
              child: LuaAlgorithmControllerView(
                definition: AlgorithmControllerDefinition(
                  id: 'match6.${slot.algorithm.guid}',
                  algorithmGuid: slot.algorithm.guid,
                  name: slot.algorithm.name,
                  assetPath: asset,
                ),
                slot: slot,
                slotIndex: slotIndex,
                units: canonicalUnits,
                sectionController: sc,
                sourceLoader: (path) async => sourceForAsset(path),
              ),
            ),
          );
          await tester.pumpAndSettle();
          return {
            for (final key in anchors6)
              key: tester.getRect(find.byKey(ValueKey(key))),
          };
        }

        final mono6Rects = await captureVariant6(
          mono6,
          0,
          'assets/algorithm_controllers/mixer_mono.lua',
          secMono6,
        );
        final stereo6Rects = await captureVariant6(
          stereo6,
          1,
          'assets/algorithm_controllers/mixer_stereo.lua',
          secStereo6,
        );
        var maxDrift6 = 0.0;
        for (final key in anchors6) {
          final a = mono6Rects[key]!;
          final b = stereo6Rects[key]!;
          final delta = [
            (a.left - b.left).abs(),
            (a.top - b.top).abs(),
            (a.width - b.width).abs(),
            (a.height - b.height).abs(),
          ].reduce(math.max);
          if (delta > maxDrift6) maxDrift6 = delta;
          expect(delta, lessThanOrEqualTo(1.0), reason: '6-send drift at $key');
        }
        sendMeasurements['mono_vs_stereo_6sends_max_drift_px'] = maxDrift6;

        // 3) 6-send dense narrow case (12 ch x 6 sends at 375x1100, 1x) AND
        //    6-send 2.0x text scale (320x1400 & 1280x1400): zero overflow,
        //    no extra scrollables, scrollbar clearance preserved.
        for (final denseCase in const [
          (
            label: 'dense_12ch_6sends_375_1x',
            size: Size(375, 1100),
            textScale: 1.0,
            channels: 12,
          ),
          (
            label: 'six_sends_4ch_320_2x',
            size: Size(320, 1500),
            textScale: 2.0,
            channels: 4,
          ),
          (
            label: 'six_sends_4ch_1280_2x',
            size: Size(1280, 1500),
            textScale: 2.0,
            channels: 4,
          ),
        ]) {
          await tester.binding.setSurfaceSize(denseCase.size);
          final slot = await buildMixerSlot(
            guid: 'mix2',
            name: 'Mixer Stereo',
            channels: denseCase.channels,
            sends: 6,
            values: const {
              '1:Gain': -80,
              '2:Gain': -140,
              '1:5:Send gain': -180,
              '1:6:Send gain': -320,
              '2:5:Send gain': -95,
              '2:6:Send gain': -210,
              '1:Mute': 1,
              '2:Solo': 1,
            },
            displayValues: const {
              '1:Name': 'Kick',
              '2:Name': 'Hat',
              '3:Name': 'Bass',
              '4:Name': 'Texture',
            },
          );
          when(() => cubit.state).thenReturn(syncState([slot]));
          final sections = AlgorithmControllerSectionController(
            initiallyCollapsed: true,
          );
          addTearDown(sections.dispose);
          final repaintKey = GlobalKey();

          final errors = <FlutterErrorDetails>[];
          final prevOnError = FlutterError.onError;
          FlutterError.onError = errors.add;
          try {
            await tester.pumpWidget(
              _TestShell(
                cubit: cubit,
                repaintKey: repaintKey,
                textScale: denseCase.textScale,
                platform: TargetPlatform.macOS,
                child: LuaAlgorithmControllerView(
                  definition: const AlgorithmControllerDefinition(
                    id: 'test.mix2.dense6',
                    algorithmGuid: 'mix2',
                    name: 'Mixer Stereo',
                    assetPath: 'assets/algorithm_controllers/mixer_stereo.lua',
                  ),
                  slot: slot,
                  slotIndex: 0,
                  units: canonicalUnits,
                  sectionController: sections,
                  sourceLoader: (path) async => sourceForAsset(path),
                ),
              ),
            );
            await tester.pumpAndSettle();
          } finally {
            FlutterError.onError = prevOnError;
          }

          expect(
            errors,
            isEmpty,
            reason: '${denseCase.label}: unexpected FlutterErrors: $errors',
          );
          final mixerFinder = find.byType(MixerTopStripView);
          expect(
            find.descendant(of: mixerFinder, matching: find.byType(Scrollable)),
            findsOneWidget,
          );
          expect(
            find.descendant(
              of: mixerFinder,
              matching: find.byWidgetPredicate((w) => w is RawScrollbar),
            ),
            findsOneWidget,
          );
          final hasRealFonts =
              Platform.environment['MIXER_CAPTURE_DIR']?.isNotEmpty ?? false;
          for (var s = 1; s <= 6; s++) {
            expect(
              find.byKey(ValueKey('mixer-top-strip:channel:1:send:$s:control')),
              findsOneWidget,
            );
            if (denseCase.textScale >= 1.5 || hasRealFonts) {
              final sendLabelFinder = find.byKey(
                ValueKey('mixer-top-strip:channel:1:send:$s:label'),
              );
              expect(
                tester
                    .renderObject<RenderParagraph>(sendLabelFinder)
                    .didExceedMaxLines,
                isFalse,
                reason: '${denseCase.label}: Send $s label must not truncate',
              );
            }
          }

          final laneRect = tester.getRect(
            find.byKey(const ValueKey('mixer-top-strip:scrollbar-lane')),
          );
          final ch1MuteRect = tester.getRect(
            find.byKey(const ValueKey('mixer-top-strip:channel:1:mute')),
          );
          expect(laneRect.top, greaterThan(ch1MuteRect.bottom));
          expect(
            laneRect.bottom - ch1MuteRect.bottom,
            greaterThanOrEqualTo(36.0),
          );

          await _maybeCaptureScreenshot(
            tester,
            repaintKey,
            'hands_on_${denseCase.label}.png',
          );
          sendMeasurements[denseCase.label] = {
            'channels': denseCase.channels,
            'sends': 6,
            'text_scale': denseCase.textScale,
            'frame_height': tester
                .getRect(find.byKey(const ValueKey('mixer-top-strip:frame')))
                .height,
            'lane_bottom_minus_ms_bottom': laneRect.bottom - ch1MuteRect.bottom,
          };
        }

        _maybeRecordAuxReceipt('hands_on_r4_six_sends', sendMeasurements);
      },
    );

    testWidgets(
      'R5: double-click inline dB editor on Gain and Send readouts (Mono & Stereo, Send 5/6, sparse identities, negative fractional dB, validation, Escape/blur/same-value no-write, keyboard/SR, live fencing, zero reflow)',
      (tester) async {
        final semanticsHandle = tester.ensureSemantics();
        try {
          addTearDown(() => tester.binding.setSurfaceSize(null));
          await tester.binding.setSurfaceSize(const Size(1280, 1100));

          var slot = await buildMixerSlot(
            guid: 'mix2',
            name: 'Mixer Stereo',
            channels: 4,
            sends: 6,
            values: const {
              '1:Gain': -120,
              '2:Gain': -60,
              '3:Gain': -240,
              '4:Gain': 0,
              '1:Pan': 0,
              '2:Pan': -28,
              '1:1:Send gain': -100,
              '2:1:Send gain': -160,
              '2:5:Send gain': -220,
              '2:6:Send gain': -310,
            },
            displayValues: const {
              '1:Name': 'Kick',
              '2:Name': 'Hat',
              '3:Name': 'Bass',
              '4:Name': 'Texture',
            },
            disabledNames: const {'3:Gain', '3:5:Send gain'},
            constantNames: const {'4:6:Send gain'},
          );

          final ch2GainParam = paramNumber(slot, '2:Gain');
          final ch2Send1Param = paramNumber(slot, '2:1:Send gain');
          final ch2Send5Param = paramNumber(slot, '2:5:Send gain');
          final ch2Send6Param = paramNumber(slot, '2:6:Send gain');

          var currentState = syncState([slot]);
          when(() => cubit.state).thenAnswer((_) => currentState);
          var ancestorEscapeCount = 0;

          final sections = AlgorithmControllerSectionController(
            initiallyCollapsed: true,
          );
          addTearDown(sections.dispose);
          final repaintKey = GlobalKey();

          Future<String> stableSourceLoader(String path) async =>
              sourceForAsset(path);

          Future<void> pumpCurrent({
            Slot? nextSlot,
            String asset = 'assets/algorithm_controllers/mixer_stereo.lua',
            int slotIndex = 0,
            double textScale = 1.0,
            Size? surfaceSize,
          }) async {
            if (surfaceSize != null) {
              await tester.binding.setSurfaceSize(surfaceSize);
            }
            if (nextSlot != null) {
              slot = nextSlot;
              currentState = syncState([slot]);
              stateStream.add(currentState);
            }
            await tester.pumpWidget(
              _TestShell(
                cubit: cubit,
                repaintKey: repaintKey,
                textScale: textScale,
                onAncestorEscape: () => ancestorEscapeCount++,
                child: LuaAlgorithmControllerView(
                  definition: AlgorithmControllerDefinition(
                    id: 'r5.${slot.algorithm.guid}',
                    algorithmGuid: slot.algorithm.guid,
                    name: slot.algorithm.name,
                    assetPath: asset,
                  ),
                  slot: slot,
                  slotIndex: slotIndex,
                  units: canonicalUnits,
                  sectionController: sections,
                  sourceLoader: stableSourceLoader,
                ),
              ),
            );
            await tester.pumpAndSettle();
          }

          await pumpCurrent();

          final frameFinder = find.byKey(
            const ValueKey('mixer-top-strip:frame'),
          );
          final ch2GainReadoutFinder = find.byKey(
            const ValueKey('mixer-top-strip:channel:2:gain:readout'),
          );
          final ch2GainValueFinder = find.byKey(
            const ValueKey('mixer-top-strip:channel:2:gain:value'),
          );
          final ch2Send5RowFinder = find.byKey(
            const ValueKey('mixer-top-strip:channel:2:send:5'),
          );
          final ch2Send5ReadoutFinder = find.byKey(
            const ValueKey('mixer-top-strip:channel:2:send:5:readout'),
          );
          final ch2Send6ReadoutFinder = find.byKey(
            const ValueKey('mixer-top-strip:channel:2:send:6:readout'),
          );
          final editorFinder = find.byKey(
            const ValueKey('mixer-top-strip:inline-editor'),
          );
          final errorFinder = find.byKey(
            const ValueKey('mixer-top-strip:inline-editor:error'),
          );

          final baselineFrameHeight = tester.getRect(frameFinder).height;
          final baselineGainReadoutRect = tester.getRect(ch2GainReadoutFinder);
          final baselineSend5RowRect = tester.getRect(ch2Send5RowFinder);

          // 1) Non-target controls must NEVER become editors on double-click:
          //    send name, tick mark, Pan readout, and disabled/constant readouts
          //    emit zero writes; fader/slider controls reset to declared default
          //    without opening the inline text editor.
          for (final nonTarget in [
            find.byKey(
              const ValueKey('mixer-top-strip:channel:2:send:5:label'),
            ),
            find.byKey(
              const ValueKey('mixer-top-strip:channel:2:gain:tick:-120'),
            ),
            find.byKey(const ValueKey('mixer-top-strip:channel:2:pan:readout')),
            // Disabled Gain, disabled Send 5, constant Send 6 never become editors.
            find.byKey(const ValueKey('mixer-top-strip:channel:3:gain:value')),
            find.byKey(
              const ValueKey('mixer-top-strip:channel:3:send:5:readout'),
            ),
            find.byKey(
              const ValueKey('mixer-top-strip:channel:4:send:6:readout'),
            ),
          ]) {
            expect(nonTarget, findsOneWidget);
            await doubleClickAt(tester, tester.getCenter(nonTarget));
            expect(editorFinder, findsNothing);
          }
          expect(writes, isEmpty);
          for (final resetControl in [
            find.byKey(
              const ValueKey('mixer-top-strip:channel:1:send:5:control'),
            ),
            find.byKey(
              const ValueKey('mixer-top-strip:channel:1:gain:control'),
            ),
            find.byKey(const ValueKey('mixer-top-strip:channel:1:pan:control')),
          ]) {
            expect(resetControl, findsOneWidget);
            await doubleClickAt(tester, tester.getCenter(resetControl));
            expect(editorFinder, findsNothing);
          }
          writes.clear();

          // 2) Real double-click on Channel 2 Gain numeric readout:
          //    prefilled & fully selected, opening writes nothing, 0.0 px reflow.
          await doubleClickAt(tester, tester.getCenter(ch2GainValueFinder));
          expect(editorFinder, findsOneWidget);
          expect(writes, isEmpty);
          expect(tester.getRect(frameFinder).height, baselineFrameHeight);
          expect(tester.getRect(ch2GainReadoutFinder), baselineGainReadoutRect);

          final gainField = tester.widget<TextField>(editorFinder);
          expect(gainField.controller!.text, '-6.0');
          expect(
            gainField.controller!.selection,
            const TextSelection(baseOffset: 0, extentOffset: 4),
          );

          await _maybeCaptureScreenshot(
            tester,
            repaintKey,
            'hands_on_inline_edit_gain_stereo.png',
          );

          // Same-value confirmation writes nothing and closes cleanly.
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pump();
          expect(editorFinder, findsNothing);
          expect(writes, isEmpty);

          // Reopen Gain -> test invalid text ('abc') & out-of-range ('9.5', '-70.1'):
          // clear validation error shown, no silent clamp, 0 writes, 0.0 px reflow.
          await doubleClickAt(tester, tester.getCenter(ch2GainValueFinder));
          expect(editorFinder, findsOneWidget);

          for (final badInput in const ['abc', '', '--5', '9.5', '-70.1']) {
            await tester.enterText(editorFinder, badInput);
            await tester.pump();
            expect(writes, isEmpty);
            await tester.sendKeyEvent(LogicalKeyboardKey.enter);
            await tester.pump();
            await tester.pump();
            expect(
              editorFinder,
              findsOneWidget,
              reason: 'Invalid "$badInput" must keep editor open',
            );
            expect(
              errorFinder,
              findsOneWidget,
              reason: 'Invalid "$badInput" must show clear validation message',
            );
            expect(
              writes,
              isEmpty,
              reason: 'Invalid "$badInput" must not write or silently clamp',
            );
            expect(tester.getRect(frameFinder).height, baselineFrameHeight);
            expect(
              tester.getRect(ch2GainReadoutFinder),
              baselineGainReadoutRect,
            );
          }

          // Escape cancels without writing AND never triggers parent Clear Selection.
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pump();
          expect(editorFinder, findsNothing);
          expect(errorFinder, findsNothing);
          expect(writes, isEmpty);
          expect(ancestorEscapeCount, 0);

          // Blur / tap-outside without confirmation writes nothing.
          await doubleClickAt(tester, tester.getCenter(ch2GainValueFinder));
          expect(editorFinder, findsOneWidget);
          await tester.enterText(editorFinder, '-18.5');
          await tester.pump();
          expect(writes, isEmpty);
          // Tap neutral frame header (outside TextField) to cancel without write.
          await tester.tap(
            find.byKey(const ValueKey('mixer-top-strip:header')),
          );
          await tester.pump();
          expect(editorFinder, findsNothing);
          expect(writes, isEmpty);

          // Programmatic focus blur without confirmation also writes nothing.
          await doubleClickAt(tester, tester.getCenter(ch2GainValueFinder));
          expect(editorFinder, findsOneWidget);
          await tester.enterText(editorFinder, '-19.5');
          await tester.pump();
          FocusManager.instance.primaryFocus?.unfocus();
          await tester.pump();
          await tester.pump();
          expect(editorFinder, findsNothing);
          expect(writes, isEmpty);

          // Negative fractional dB round-trip on Channel 2 Gain: '-12.5' -> raw -125.
          await doubleClickAt(tester, tester.getCenter(ch2GainValueFinder));
          expect(editorFinder, findsOneWidget);
          await tester.enterText(editorFinder, '-12.5');
          await tester.pump();
          expect(writes, isEmpty);
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pump();
          expect(editorFinder, findsNothing);
          expect(writes, [
            (
              algorithmIndex: 0,
              parameterNumber: ch2GainParam,
              value: -125,
              changing: false,
            ),
          ]);
          await pumpCurrent(nextSlot: withParamValue(slot, ch2GainParam, -125));
          expect(
            find.descendant(
              of: ch2GainValueFinder,
              matching: find.text('-12.5 dB'),
            ),
            findsOneWidget,
          );

          // 3) Real double-click on Send 5 and Send 6 numeric readouts:
          //    exact write IDs, signed positive & negative decimals, zero cross-writes,
          //    0.0 px row/strip reflow.
          writes.clear();
          await doubleClickAt(tester, tester.getCenter(ch2Send5ReadoutFinder));
          expect(editorFinder, findsOneWidget);
          expect(writes, isEmpty);
          expect(tester.getRect(frameFinder).height, baselineFrameHeight);
          expect(tester.getRect(ch2Send5RowFinder), baselineSend5RowRect);
          final send5Field = tester.widget<TextField>(editorFinder);
          expect(send5Field.controller!.text, '-22.0');
          expect(
            send5Field.controller!.selection,
            const TextSelection(baseOffset: 0, extentOffset: 5),
          );

          await _maybeCaptureScreenshot(
            tester,
            repaintKey,
            'hands_on_inline_edit_send5_stereo.png',
          );

          await tester.enterText(editorFinder, '-14.5');
          await tester.pump();
          expect(writes, isEmpty);
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pump();
          expect(editorFinder, findsNothing);
          expect(writes, [
            (
              algorithmIndex: 0,
              parameterNumber: ch2Send5Param,
              value: -145,
              changing: false,
            ),
          ]);
          await pumpCurrent(
            nextSlot: withParamValue(slot, ch2Send5Param, -145),
          );
          expect(tester.widget<Text>(ch2Send5ReadoutFinder).data, '-14.5 dB');

          // Send 6 positive signed decimal '+3.5' -> raw 35, exact Send 6 param only.
          writes.clear();
          await doubleClickAt(tester, tester.getCenter(ch2Send6ReadoutFinder));
          expect(editorFinder, findsOneWidget);
          await tester.enterText(editorFinder, '+3.5');
          await tester.pump();
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pump();
          expect(editorFinder, findsNothing);
          expect(writes, [
            (
              algorithmIndex: 0,
              parameterNumber: ch2Send6Param,
              value: 35,
              changing: false,
            ),
          ]);
          await pumpCurrent(nextSlot: withParamValue(slot, ch2Send6Param, 35));
          expect(tester.widget<Text>(ch2Send6ReadoutFinder).data, '3.5 dB');

          // 4) Keyboard edit entry (Enter on focused Send 1 control) & screen-reader
          //    accessible edit action, without stealing Arrow nudges or mouse drag!
          writes.clear();
          final send1TargetFinder = find.byKey(
            const ValueKey(
              'algorithm-controller-canvas-target:mixer-ch-2-send-1',
            ),
          );
          final send1Focus = tester
              .widget<Focus>(
                find
                    .ancestor(
                      of: send1TargetFinder,
                      matching: find.byType(Focus),
                    )
                    .first,
              )
              .focusNode!;
          send1Focus.requestFocus();
          await tester.pump();
          // ArrowRight outside editing still nudges Send 1 normally.
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
          await tester.pump();
          expect(writes, [
            (
              algorithmIndex: 0,
              parameterNumber: ch2Send1Param,
              value: -150,
              changing: false,
            ),
          ]);
          await pumpCurrent(
            nextSlot: withParamValue(slot, ch2Send1Param, -150),
          );
          writes.clear();

          // Enter and F2 on focused Send 1 open inline editor cleanly.
          send1Focus.requestFocus();
          await tester.pump();
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pump();
          await tester.pump();
          expect(editorFinder, findsOneWidget);
          expect(writes, isEmpty);
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pump();
          expect(editorFinder, findsNothing);
          expect(ancestorEscapeCount, 0);

          await tester.sendKeyEvent(LogicalKeyboardKey.f2);
          await tester.pump();
          await tester.pump();
          expect(editorFinder, findsOneWidget);
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pump();
          expect(editorFinder, findsNothing);
          expect(ancestorEscapeCount, 0);

          // Screen-reader accessible edit action on Ch 2 Gain & Ch 2 Send 5 readouts.
          final gainSemNode = tester.getSemantics(
            find.bySemanticsLabel('Edit Hat Gain value'),
          );
          expect(gainSemNode.label, 'Edit Hat Gain value');
          final send5SemFinder = find.semantics.byLabel(
            'Edit Hat Send 5 value',
          );
          expect(send5SemFinder, findsOneWidget);
          tester.semantics.tap(send5SemFinder);
          await tester.pump();
          await tester.pump();
          expect(editorFinder, findsOneWidget);
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pump();
          expect(editorFinder, findsNothing);

          // Fader mouse drag still works normally after editing.
          writes.clear();
          final gainCtrlRect = tester.getRect(
            find.byKey(
              const ValueKey('mixer-top-strip:channel:2:gain:control'),
            ),
          );
          final dragMouse = await tester.createGesture(
            kind: PointerDeviceKind.mouse,
          );
          await dragMouse.addPointer(location: gainCtrlRect.center);
          try {
            await dragMouse.down(gainCtrlRect.center);
            await dragMouse.moveTo(
              Offset(gainCtrlRect.center.dx, gainCtrlRect.top + 32),
            );
            await tester.pump();
            await dragMouse.up();
            await tester.pump();
          } finally {
            await dragMouse.removePointer();
            await tester.pump();
          }
          expect(writes, isNotEmpty);
          expect(
            writes.every((w) => w.parameterNumber == ch2GainParam),
            isTrue,
          );

          // 5) Live fencing: disable mid-edit, reconnect/loading mid-edit, and
          //    slot replacement (Stereo -> Mono) cancel editor with zero writes!
          writes.clear();
          await doubleClickAt(tester, tester.getCenter(ch2GainValueFinder));
          expect(editorFinder, findsOneWidget);
          await tester.enterText(editorFinder, '-4.5');
          await tester.pump();

          // Disable parameter mid-edit -> editor cancels immediately, 0 writes.
          final disabledGainSlot = slot.copyWith(
            values: [
              for (final pv in slot.values)
                pv.parameterNumber == ch2GainParam
                    ? ParameterValue(
                        algorithmIndex: pv.algorithmIndex,
                        parameterNumber: pv.parameterNumber,
                        value: pv.value,
                        isDisabled: true,
                      )
                    : pv,
            ],
          );
          currentState = syncState([disabledGainSlot]);
          stateStream.add(currentState);
          await tester.pump();
          await tester.pump();
          expect(editorFinder, findsNothing);
          expect(writes, isEmpty);

          // Re-enable, reopen, then reassign parameter identity mid-edit ->
          // cancels immediately with 0 writes.
          await pumpCurrent(nextSlot: slot);
          await doubleClickAt(tester, tester.getCenter(ch2GainValueFinder));
          expect(editorFinder, findsOneWidget);
          await tester.enterText(editorFinder, '-3.0');
          await tester.pump();
          final reassignedSlot = slot.copyWith(
            parameters: [
              for (final p in slot.parameters)
                p.parameterNumber == ch2GainParam
                    ? ParameterInfo(
                        algorithmIndex: p.algorithmIndex,
                        parameterNumber: p.parameterNumber,
                        min: p.min,
                        max: p.max,
                        defaultValue: p.defaultValue,
                        unit: p.unit,
                        name: '2:Reassigned',
                        powerOfTen: p.powerOfTen,
                        ioFlags: p.ioFlags,
                      )
                    : p,
            ],
          );
          currentState = syncState([reassignedSlot]);
          stateStream.add(currentState);
          await tester.pump();
          await tester.pump();
          expect(editorFinder, findsNothing);
          expect(writes, isEmpty);

          // Re-enable, reopen, then reconnect/loading -> cancels, 0 writes.
          await pumpCurrent(nextSlot: slot);
          await doubleClickAt(tester, tester.getCenter(ch2Send5ReadoutFinder));
          expect(editorFinder, findsOneWidget);
          await tester.enterText(editorFinder, '-8.0');
          await tester.pump();
          currentState = syncState([slot], loading: true);
          stateStream.add(currentState);
          await tester.pump();
          await tester.pump();
          expect(editorFinder, findsNothing);
          expect(writes, isEmpty);

          // Slot switch Stereo -> Mono mid-edit -> cancels, 0 writes; then verify
          // Mono double-click on Gain & Send 5 works cleanly too!
          await pumpCurrent(nextSlot: slot);
          await doubleClickAt(tester, tester.getCenter(ch2GainValueFinder));
          expect(editorFinder, findsOneWidget);
          await tester.enterText(editorFinder, '-5.5');
          await tester.pump();

          final mono6Slot = await buildMixerSlot(
            guid: 'mix1',
            name: 'Mixer Mono',
            channels: 4,
            sends: 6,
            values: const {'2:Gain': -90, '2:5:Send gain': -180},
            displayValues: const {
              '1:Name': 'Kick',
              '2:Name': 'Hat',
              '3:Name': 'Bass',
              '4:Name': 'Texture',
            },
          );
          final monoCh2GainParam = paramNumber(mono6Slot, '2:Gain');
          final monoCh2Send5Param = paramNumber(mono6Slot, '2:5:Send gain');
          await pumpCurrent(
            nextSlot: mono6Slot,
            asset: 'assets/algorithm_controllers/mixer_mono.lua',
          );
          expect(editorFinder, findsNothing);
          expect(writes, isEmpty);

          // Mono Gain & Send 5 double-click edit round-trip.
          await doubleClickAt(tester, tester.getCenter(ch2GainValueFinder));
          expect(editorFinder, findsOneWidget);
          await tester.enterText(editorFinder, '-16.5');
          await tester.pump();
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pump();
          expect(writes, [
            (
              algorithmIndex: 0,
              parameterNumber: monoCh2GainParam,
              value: -165,
              changing: false,
            ),
          ]);
          writes.clear();

          await doubleClickAt(tester, tester.getCenter(ch2Send5ReadoutFinder));
          expect(editorFinder, findsOneWidget);
          await tester.enterText(editorFinder, '-25.5');
          await tester.pump();
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pump();
          expect(writes, [
            (
              algorithmIndex: 0,
              parameterNumber: monoCh2Send5Param,
              value: -255,
              changing: false,
            ),
          ]);

          // 6) Compact 320px + 2.0x text scale fit with 0.0 px reflow on Gain & Send.
          await pumpCurrent(
            nextSlot: mono6Slot,
            asset: 'assets/algorithm_controllers/mixer_mono.lua',
            textScale: 2.0,
            surfaceSize: const Size(320, 1900),
          );
          final compact2xHeight = tester.getRect(frameFinder).height;
          final compactCh1GainValue = find.byKey(
            const ValueKey('mixer-top-strip:channel:1:gain:value'),
          );
          await tester.ensureVisible(compactCh1GainValue);
          await tester.pumpAndSettle();
          await doubleClickAt(tester, tester.getCenter(compactCh1GainValue));
          expect(editorFinder, findsOneWidget);
          expect(tester.getRect(frameFinder).height, compact2xHeight);
          await _maybeCaptureScreenshot(
            tester,
            repaintKey,
            'hands_on_inline_edit_gain_compact_320_2x.png',
          );
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pump();
          expect(editorFinder, findsNothing);

          // 7) Sparse channel/send identities (channels [2, 5], sends [1, 3, 6]):
          //    exact write IDs, no neighboring send, Gain, or routing writes.
          await tester.binding.setSurfaceSize(const Size(960, 1000));
          final sparseSlot = await buildMixerSlot(
            guid: 'mix2',
            name: 'Mixer Stereo',
            channels: 6,
            sends: 6,
            omitNames: const {
              // Omit channels 1, 3, 4, 6 completely; omit sends 2, 4, 5 globally;
              // omit channel 2 send 3 so channel 2 has [1, 6] and channel 5 has [1, 3, 6].
              '1:Gain', '1:Pan', '1:Mute', '1:Solo',
              '1:1:Send gain', '1:2:Send gain', '1:3:Send gain',
              '1:4:Send gain', '1:5:Send gain', '1:6:Send gain',
              '3:Gain', '3:Pan', '3:Mute', '3:Solo',
              '3:1:Send gain', '3:2:Send gain', '3:3:Send gain',
              '3:4:Send gain', '3:5:Send gain', '3:6:Send gain',
              '4:Gain', '4:Pan', '4:Mute', '4:Solo',
              '4:1:Send gain', '4:2:Send gain', '4:3:Send gain',
              '4:4:Send gain', '4:5:Send gain', '4:6:Send gain',
              '6:Gain', '6:Pan', '6:Mute', '6:Solo',
              '6:1:Send gain', '6:2:Send gain', '6:3:Send gain',
              '6:4:Send gain', '6:5:Send gain', '6:6:Send gain',
              '2:2:Send gain',
              '2:3:Send gain',
              '2:4:Send gain',
              '2:5:Send gain',
              '5:2:Send gain', '5:4:Send gain', '5:5:Send gain',
            },
            values: const {
              '2:Gain': -100,
              '5:Gain': -150,
              '2:6:Send gain': -280,
              '5:3:Send gain': -190,
              '5:6:Send gain': -240,
            },
            displayValues: const {'2:Name': 'Drum', '5:Name': 'Synth'},
          );
          final sparseCh2Send6Param = paramNumber(sparseSlot, '2:6:Send gain');
          final sparseCh5Send3Param = paramNumber(sparseSlot, '5:3:Send gain');
          final sparseCh5Send6Param = paramNumber(sparseSlot, '5:6:Send gain');
          writes.clear();
          await pumpCurrent(
            nextSlot: sparseSlot,
            asset: 'assets/algorithm_controllers/mixer_stereo.lua',
            textScale: 1.0,
          );

          // Channel 2 has Send 1 & Send 6 (Send 3 is neutral spacer with no readout).
          expect(
            find.byKey(
              const ValueKey('mixer-top-strip:channel:2:send:3:readout'),
            ),
            findsNothing,
          );
          await doubleClickAt(
            tester,
            tester.getCenter(
              find.byKey(
                const ValueKey('mixer-top-strip:channel:2:send:6:readout'),
              ),
            ),
          );
          expect(editorFinder, findsOneWidget);
          await tester.enterText(editorFinder, '-11.5');
          await tester.pump();
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pump();
          expect(writes, [
            (
              algorithmIndex: 0,
              parameterNumber: sparseCh2Send6Param,
              value: -115,
              changing: false,
            ),
          ]);
          writes.clear();

          await doubleClickAt(
            tester,
            tester.getCenter(
              find.byKey(
                const ValueKey('mixer-top-strip:channel:5:send:3:readout'),
              ),
            ),
          );
          expect(editorFinder, findsOneWidget);
          await tester.enterText(editorFinder, '-7.5');
          await tester.pump();
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pump();
          expect(writes, [
            (
              algorithmIndex: 0,
              parameterNumber: sparseCh5Send3Param,
              value: -75,
              changing: false,
            ),
          ]);
          writes.clear();

          await doubleClickAt(
            tester,
            tester.getCenter(
              find.byKey(
                const ValueKey('mixer-top-strip:channel:5:send:6:readout'),
              ),
            ),
          );
          expect(editorFinder, findsOneWidget);
          await tester.enterText(editorFinder, '-4.0');
          await tester.pump();
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pump();
          expect(writes, [
            (
              algorithmIndex: 0,
              parameterNumber: sparseCh5Send6Param,
              value: -40,
              changing: false,
            ),
          ]);
        } finally {
          semanticsHandle.dispose();
        }
      },
    );
  });

  group('Channel name double-click rename (Mono & Stereo)', () {
    Future<void> desktopDoubleClick(WidgetTester tester, Offset pos) async {
      final mouse = await tester.createGesture(
        kind: PointerDeviceKind.mouse,
        pointer: 81,
      );
      await mouse.addPointer(location: pos);
      await tester.pump();
      await mouse.down(pos);
      await tester.pump(const Duration(milliseconds: 20));
      await mouse.up();
      await tester.pump(const Duration(milliseconds: 40));
      await mouse.down(pos);
      await tester.pump(const Duration(milliseconds: 20));
      await mouse.up();
      await mouse.removePointer();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
    }

    Future<void> desktopSingleClick(WidgetTester tester, Offset pos) async {
      final mouse = await tester.createGesture(
        kind: PointerDeviceKind.mouse,
        pointer: 82,
      );
      await mouse.addPointer(location: pos);
      await tester.pump();
      await mouse.down(pos);
      await tester.pump(const Duration(milliseconds: 20));
      await mouse.up();
      await mouse.removePointer();
      await tester.pump(const Duration(milliseconds: 400));
    }

    Slot withParamString(Slot slot, int parameterNumber, String value) {
      return slot.copyWith(
        valueStrings: [
          for (final pvs in slot.valueStrings)
            pvs.parameterNumber == parameterNumber
                ? ParameterValueString(
                    algorithmIndex: pvs.algorithmIndex,
                    parameterNumber: pvs.parameterNumber,
                    value: value,
                  )
                : pvs,
        ],
      );
    }

    Map<String, Rect> captureStripGeometry(
      WidgetTester tester,
      int channelCount,
    ) {
      final keys = <String>[
        'mixer-top-strip:frame',
        'mixer-top-strip:header',
        'mixer-top-strip:scrollbar-lane',
        for (var ch = 1; ch <= channelCount; ch++) ...[
          'mixer-top-strip:channel:$ch:header',
          'mixer-top-strip:channel:$ch:name',
          'mixer-top-strip:channel:$ch:pan-band',
          'mixer-top-strip:channel:$ch:gain:rail',
          'mixer-top-strip:channel:$ch:gain:readout',
          'mixer-top-strip:channel:$ch:mute',
          'mixer-top-strip:channel:$ch:solo',
        ],
      ];
      return {
        for (final key in keys) key: tester.getRect(find.byKey(ValueKey(key))),
      };
    }

    double maxRectDrift(Map<String, Rect> a, Map<String, Rect> b) {
      var maxDelta = 0.0;
      for (final key in a.keys) {
        final ra = a[key]!;
        final rb = b[key]!;
        for (final d in [
          (ra.left - rb.left).abs(),
          (ra.top - rb.top).abs(),
          (ra.right - rb.right).abs(),
          (ra.bottom - rb.bottom).abs(),
        ]) {
          if (d > maxDelta) maxDelta = d;
        }
      }
      return maxDelta;
    }

    testWidgets(
      'Mono & Stereo: desktop double-click on channel name opens only that channel editor with real editable value, quiet hover/focus/a11y hints, exact once string write, validation, blank clear, zero reflow, and leaves CH code & Gain/Send double-click intact',
      (tester) async {
        final semanticsHandle = tester.ensureSemantics();
        try {
          await tester.binding.setSurfaceSize(const Size(1280, 900));
          addTearDown(() => tester.binding.setSurfaceSize(null));

          final receipt = <String, Object?>{};

          for (final variant in const [
            (guid: 'mix1', name: 'Mixer Mono', tag: 'mono'),
            (guid: 'mix2', name: 'Mixer Stereo', tag: 'stereo'),
          ]) {
            writes.clear();
            stringWrites.clear();
            var ancestorEscapes = 0;

            final slot = await buildMixerSlot(
              guid: variant.guid,
              name: variant.name,
              channels: 4,
              sends: 2,
              algorithmIndex: 2,
              values: const {
                '1:Gain': -60,
                '2:Gain': -120,
                '1:1:Send gain': -180,
              },
              displayValues: const {
                '1:Name': 'Kick',
                '2:Name': 'Hat',
                // Channel 3 intentionally blank -> displays fallback "Channel 3"
                '4:Name': 'Bass',
              },
            );
            final ch1NameParam = paramNumber(slot, '1:Name');
            final ch2NameParam = paramNumber(slot, '2:Name');
            final ch3NameParam = paramNumber(slot, '3:Name');
            final ch1GainParam = paramNumber(slot, '1:Gain');
            final ch1Send1Param = paramNumber(slot, '1:1:Send gain');

            when(() => cubit.state).thenReturn(
              syncState([
                await buildMixerSlot(
                  guid: 'mix1',
                  name: 'Filler 0',
                  channels: 2,
                  sends: 1,
                  algorithmIndex: 0,
                ),
                await buildMixerSlot(
                  guid: 'mix1',
                  name: 'Filler 1',
                  channels: 2,
                  sends: 1,
                  algorithmIndex: 1,
                ),
                slot,
              ]),
            );

            final sections = AlgorithmControllerSectionController(
              initiallyCollapsed: true,
            );
            addTearDown(sections.dispose);
            final repaintKey = GlobalKey();
            final trappedDigits = <LogicalKeyboardKey>[];

            await tester.pumpWidget(
              _TestShell(
                cubit: cubit,
                repaintKey: repaintKey,
                onAncestorEscape: () => ancestorEscapes++,
                child: Focus(
                  autofocus: false,
                  onKeyEvent: (node, event) {
                    if (event is KeyDownEvent &&
                        event.logicalKey.keyId >=
                            LogicalKeyboardKey.digit0.keyId &&
                        event.logicalKey.keyId <=
                            LogicalKeyboardKey.digit9.keyId) {
                      trappedDigits.add(event.logicalKey);
                      return KeyEventResult.handled;
                    }
                    return KeyEventResult.ignored;
                  },
                  child: LuaAlgorithmControllerView(
                    definition: AlgorithmControllerRegistry.bundled.findForGuid(
                      variant.guid,
                    )!,
                    slot: slot,
                    slotIndex: 2,
                    units: canonicalUnits,
                    sectionController: sections,
                    sourceLoader: (path) async => sourceForAsset(path),
                  ),
                ),
              ),
            );
            await tester.pumpAndSettle();

            final idleGeometry = captureStripGeometry(tester, 4);
            final ch1NameFinder = find.byKey(
              const ValueKey('mixer-top-strip:channel:1:name'),
            );
            final ch2NameFinder = find.byKey(
              const ValueKey('mixer-top-strip:channel:2:name'),
            );
            final ch3NameFinder = find.byKey(
              const ValueKey('mixer-top-strip:channel:3:name'),
            );
            final editorFinder = find.byKey(
              const ValueKey('mixer-top-strip:name-editor'),
            );
            final errorFinder = find.byKey(
              const ValueKey('mixer-top-strip:name-editor:error'),
            );

            // Short non-truncated channel name omits redundant hover tooltip while
            // keeping text cursor and accessible Rename action intact.
            expect(
              find.descendant(
                of: ch1NameFinder,
                matching: find.byType(Tooltip),
              ),
              findsNothing,
            );
            final ch1MouseRegions = tester.widgetList<MouseRegion>(
              find.descendant(
                of: ch1NameFinder,
                matching: find.byType(MouseRegion),
              ),
            );
            expect(
              ch1MouseRegions.any((r) => r.cursor == SystemMouseCursors.text),
              isTrue,
            );

            // Accessible semantics with channel identity & Rename action.
            final ch1Sem = tester.getSemantics(ch1NameFinder);
            expect(ch1Sem.label, 'Rename CH 01 Kick');
            expect(ch1Sem.hint, 'Double-click or activate to rename');
            expect(ch1Sem.flagsCollection.isButton, isTrue);
            expect(ch1Sem.flagsCollection.isFocused, isNot(ui.Tristate.none));
            expect(
              ch1Sem.getSemanticsData().hasAction(SemanticsAction.tap),
              isTrue,
            );

            // Hover & single click must NOT open editor or write anything.
            final hoverMouse = await tester.createGesture(
              kind: PointerDeviceKind.mouse,
              pointer: 83,
            );
            await hoverMouse.addPointer(
              location: tester.getCenter(ch1NameFinder),
            );
            await tester.pump();
            await hoverMouse.removePointer();
            await tester.pump();
            await desktopSingleClick(tester, tester.getCenter(ch1NameFinder));
            expect(editorFinder, findsNothing);
            expect(writes, isEmpty);
            expect(stringWrites, isEmpty);

            // Double-click on CH 01 code label must NOT open editor or write.
            final ch1CodeFinder = find.descendant(
              of: find.byKey(
                const ValueKey('mixer-top-strip:channel:1:header'),
              ),
              matching: find.text('CH 01'),
            );
            await desktopDoubleClick(tester, tester.getCenter(ch1CodeFinder));
            expect(editorFinder, findsNothing);
            expect(writes, isEmpty);
            expect(stringWrites, isEmpty);

            // Capture idle state (real fonts when MIXER_CAPTURE_DIR is set).
            await _maybeCaptureScreenshot(
              tester,
              repaintKey,
              'rename_${variant.tag}_idle_1280_1x.png',
            );

            // Desktop double-click on Channel 1 name opens ONLY Ch 1 editor
            // prefilled & selected with actual editable value "Kick".
            await desktopDoubleClick(tester, tester.getCenter(ch1NameFinder));
            expect(editorFinder, findsOneWidget);
            expect(
              find.descendant(of: ch1NameFinder, matching: editorFinder),
              findsOneWidget,
            );
            expect(
              find.descendant(of: ch2NameFinder, matching: editorFinder),
              findsNothing,
            );
            final tf = tester.widget<TextField>(editorFinder);
            expect(tf.controller!.text, 'Kick');
            expect(
              tf.controller!.selection,
              const TextSelection(baseOffset: 0, extentOffset: 4),
            );
            expect(writes, isEmpty);
            expect(stringWrites, isEmpty);

            // Geometry must not move during inline name editing.
            final editingGeometry = captureStripGeometry(tester, 4);
            final editDrift = maxRectDrift(idleGeometry, editingGeometry);
            expect(editDrift, 0.0, reason: '${variant.tag} edit drift');

            await _maybeCaptureScreenshot(
              tester,
              repaintKey,
              'rename_${variant.tag}_editing_1280_1x.png',
            );

            // Bare digit key inside editor must NOT bubble to ancestor trap.
            await tester.sendKeyDownEvent(LogicalKeyboardKey.digit5);
            await tester.sendKeyUpEvent(LogicalKeyboardKey.digit5);
            await tester.pump();
            expect(trappedDigits, isEmpty);

            // Invalid >31 chars -> shows validation error, stays open, 0 writes.
            await tester.enterText(
              editorFinder,
              '12345678901234567890123456789012',
            );
            await tester.pump();
            await tester.sendKeyEvent(LogicalKeyboardKey.enter);
            await tester.pump();
            await tester.pump();
            expect(editorFinder, findsOneWidget);
            expect(errorFinder, findsOneWidget);
            expect(tester.widget<Text>(errorFinder).data, 'Max 31 characters');
            expect(stringWrites, isEmpty);
            expect(writes, isEmpty);
            expect(
              maxRectDrift(idleGeometry, captureStripGeometry(tester, 4)),
              0.0,
            );

            // Invalid non-ASCII -> shows validation error, stays open, 0 writes.
            await tester.enterText(editorFinder, 'Kîck');
            await tester.pump();
            await tester.sendKeyEvent(LogicalKeyboardKey.enter);
            await tester.pump();
            await tester.pump();
            expect(editorFinder, findsOneWidget);
            expect(errorFinder, findsOneWidget);
            expect(
              tester.widget<Text>(errorFinder).data,
              'Use printable ASCII characters',
            );
            expect(stringWrites, isEmpty);

            // No-change submit -> closes without writing.
            await tester.enterText(editorFinder, 'Kick');
            await tester.pump();
            await tester.sendKeyEvent(LogicalKeyboardKey.enter);
            await tester.pump();
            expect(editorFinder, findsNothing);
            expect(stringWrites, isEmpty);
            expect(writes, isEmpty);

            // Escape cancels without writing and does NOT fire ancestor Escape.
            await desktopDoubleClick(tester, tester.getCenter(ch1NameFinder));
            expect(editorFinder, findsOneWidget);
            await tester.enterText(editorFinder, 'Cancelled');
            await tester.pump();
            await tester.sendKeyEvent(LogicalKeyboardKey.escape);
            await tester.pump();
            expect(editorFinder, findsNothing);
            expect(ancestorEscapes, 0);
            expect(stringWrites, isEmpty);

            // Tap outside cancels without writing.
            await desktopDoubleClick(tester, tester.getCenter(ch1NameFinder));
            expect(editorFinder, findsOneWidget);
            await tester.enterText(editorFinder, 'Blurred');
            await tester.pump();
            await tester.tapAt(
              tester.getCenter(
                find.byKey(const ValueKey('mixer-top-strip:header')),
              ),
            );
            await tester.pump();
            expect(editorFinder, findsNothing);
            expect(stringWrites, isEmpty);

            // Valid 31-char rename commits EXACTLY ONCE for slot 2, Ch 1.
            const maxLenName = 'Analog Polyphonic Lead Synth 01';
            expect(maxLenName.length, 31);
            await desktopDoubleClick(tester, tester.getCenter(ch1NameFinder));
            expect(editorFinder, findsOneWidget);
            await tester.enterText(editorFinder, maxLenName);
            await tester.pump();
            await tester.sendKeyEvent(LogicalKeyboardKey.enter);
            await tester.pump();
            expect(editorFinder, findsNothing);
            expect(writes, isEmpty);
            expect(stringWrites, [
              (
                algorithmIndex: 2,
                parameterNumber: ch1NameParam,
                value: maxLenName,
              ),
            ]);
            stringWrites.clear();

            // Channel 3 has blank valueString (displays fallback "Channel 3"):
            // opening editor MUST prefill "" (NOT "Channel 3"), and submitting
            // blank unchanged must NOT write.
            expect(
              find.descendant(
                of: ch3NameFinder,
                matching: find.text('Channel 3'),
              ),
              findsOneWidget,
            );
            await desktopDoubleClick(tester, tester.getCenter(ch3NameFinder));
            expect(editorFinder, findsOneWidget);
            expect(tester.widget<TextField>(editorFinder).controller!.text, '');
            await tester.sendKeyEvent(LogicalKeyboardKey.enter);
            await tester.pump();
            expect(editorFinder, findsNothing);
            expect(stringWrites, isEmpty);

            // Entering a new name on blank Channel 3 writes once for ch3NameParam.
            await desktopDoubleClick(tester, tester.getCenter(ch3NameFinder));
            await tester.enterText(editorFinder, 'Pad 3');
            await tester.pump();
            await tester.sendKeyEvent(LogicalKeyboardKey.enter);
            await tester.pump();
            expect(stringWrites, [
              (
                algorithmIndex: 2,
                parameterNumber: ch3NameParam,
                value: 'Pad 3',
              ),
            ]);
            stringWrites.clear();

            // Clearing Channel 2 ("Hat" -> "") writes "" once to revert to default.
            await desktopDoubleClick(tester, tester.getCenter(ch2NameFinder));
            expect(
              tester.widget<TextField>(editorFinder).controller!.text,
              'Hat',
            );
            await tester.enterText(editorFinder, '');
            await tester.pump();
            await tester.sendKeyEvent(LogicalKeyboardKey.enter);
            await tester.pump();
            expect(stringWrites, [
              (algorithmIndex: 2, parameterNumber: ch2NameParam, value: ''),
            ]);
            stringWrites.clear();

            // Keyboard focus + Enter opens the exact same editor.
            final ch1Focus = tester
                .widget<Focus>(
                  find
                      .descendant(
                        of: ch1NameFinder,
                        matching: find.byType(Focus),
                      )
                      .first,
                )
                .focusNode!;
            ch1Focus.requestFocus();
            await tester.pump();
            expect(ch1Focus.hasFocus, isTrue);
            expect(
              maxRectDrift(idleGeometry, captureStripGeometry(tester, 4)),
              0.0,
            );
            await tester.sendKeyEvent(LogicalKeyboardKey.enter);
            await tester.pump();
            expect(editorFinder, findsOneWidget);
            expect(stringWrites, isEmpty);
            await tester.sendKeyEvent(LogicalKeyboardKey.escape);
            await tester.pump();
            expect(editorFinder, findsNothing);

            // Assistive Semantics tap action opens the exact same editor.
            final renameSemFinder = find.semantics.byLabel('Rename CH 01 Kick');
            expect(renameSemFinder, findsOneWidget);
            tester.semantics.tap(renameSemFinder);
            await tester.pump();
            await tester.pump();
            expect(editorFinder, findsOneWidget);
            expect(stringWrites, isEmpty);
            await tester.sendKeyEvent(LogicalKeyboardKey.escape);
            await tester.pump();

            // Gain & Send double-click inline dB editors remain completely intact.
            await desktopDoubleClick(
              tester,
              tester.getCenter(
                find.byKey(
                  const ValueKey('mixer-top-strip:channel:1:gain:value'),
                ),
              ),
            );
            final dbEditor = find.byKey(
              const ValueKey('mixer-top-strip:inline-editor'),
            );
            expect(dbEditor, findsOneWidget);
            expect(editorFinder, findsNothing);
            await tester.enterText(dbEditor, '-3.0');
            await tester.pump();
            await tester.sendKeyEvent(LogicalKeyboardKey.enter);
            await tester.pump();
            expect(writes, [
              (
                algorithmIndex: 2,
                parameterNumber: ch1GainParam,
                value: -30,
                changing: false,
              ),
            ]);
            writes.clear();

            await desktopDoubleClick(
              tester,
              tester.getCenter(
                find.byKey(
                  const ValueKey('mixer-top-strip:channel:1:send:1:readout'),
                ),
              ),
            );
            expect(dbEditor, findsOneWidget);
            await tester.enterText(dbEditor, '-9.5');
            await tester.pump();
            await tester.sendKeyEvent(LogicalKeyboardKey.enter);
            await tester.pump();
            expect(writes, [
              (
                algorithmIndex: 2,
                parameterNumber: ch1Send1Param,
                value: -95,
                changing: false,
              ),
            ]);
            writes.clear();

            // Rebuild with 31-char renamed Channel 1 and prove 0.0 px drift.
            final renamedSlot = withParamString(slot, ch1NameParam, maxLenName);
            when(() => cubit.state).thenReturn(
              syncState([
                await buildMixerSlot(
                  guid: 'mix1',
                  name: 'Filler 0',
                  channels: 2,
                  sends: 1,
                  algorithmIndex: 0,
                ),
                await buildMixerSlot(
                  guid: 'mix1',
                  name: 'Filler 1',
                  channels: 2,
                  sends: 1,
                  algorithmIndex: 1,
                ),
                renamedSlot,
              ]),
            );
            await tester.pumpWidget(
              _TestShell(
                cubit: cubit,
                repaintKey: repaintKey,
                child: LuaAlgorithmControllerView(
                  definition: AlgorithmControllerRegistry.bundled.findForGuid(
                    variant.guid,
                  )!,
                  slot: renamedSlot,
                  slotIndex: 2,
                  units: canonicalUnits,
                  sectionController: sections,
                  sourceLoader: (path) async => sourceForAsset(path),
                ),
              ),
            );
            await tester.pumpAndSettle();
            final renamedGeometry = captureStripGeometry(tester, 4);
            final renamedDrift = maxRectDrift(idleGeometry, renamedGeometry);
            expect(renamedDrift, 0.0);
            expect(
              tester.getSemantics(ch1NameFinder).label,
              'Rename CH 01 $maxLenName',
            );
            await _maybeCaptureScreenshot(
              tester,
              repaintKey,
              'rename_${variant.tag}_long_name_1280_1x.png',
            );

            receipt[variant.tag] = {
              'edit_drift_px': editDrift,
              'renamed_31char_drift_px': renamedDrift,
            };
          }

          _maybeRecordAuxReceipt('channel_name_rename_wide_1x', receipt);
        } finally {
          semanticsHandle.dispose();
        }
      },
    );

    testWidgets(
      'Real DistingCubit + mock IDistingMidiManager: honest non-optimistic save, exact SetParameterStringMessage wire path, readback updates top strip + lower section, blank clear reverts to default, failure restores draft with feedback',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1280, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        ParameterEditorRegistry.setFirmwareVersion(FirmwareVersion('1.19.0'));

        final mockMidi = _MockDistingMidiManager();
        var currentCh1Name = 'Kick';
        final initialSlot = await buildMixerSlot(
          guid: 'mix2',
          name: 'Mixer Stereo',
          channels: 2,
          sends: 2,
          algorithmIndex: 0,
          displayValues: const {'1:Name': 'Kick', '2:Name': 'Hat'},
        );
        final ch1NameParam = paramNumber(initialSlot, '1:Name');
        final realCubit = _RealRenameTestDistingCubit(
          database,
          midiCommand: MockMidiCommand(),
          fetchSlotOverride: (_, _) async =>
              withParamString(initialSlot, ch1NameParam, currentCh1Name),
        );
        addTearDown(realCubit.close);

        final setStringCalls = <({int alg, int param, String value})>[];
        Completer<void>? inFlightGate;
        var shouldFailNext = false;

        when(() => mockMidi.setParameterString(any(), any(), any()))
            .thenAnswer((invocation) async {
              final alg = invocation.positionalArguments[0] as int;
              final param = invocation.positionalArguments[1] as int;
              final val = invocation.positionalArguments[2] as String;
              setStringCalls.add((alg: alg, param: param, value: val));
              final gate = inFlightGate;
              if (gate != null) {
                await gate.future;
              }
              if (shouldFailNext) {
                throw Exception('MIDI timeout');
              }
              currentCh1Name = val;
            });
        when(() => mockMidi.requestParameterValueString(0, ch1NameParam))
            .thenAnswer(
              (_) async => ParameterValueString(
                algorithmIndex: 0,
                parameterNumber: ch1NameParam,
                value: currentCh1Name,
              ),
            );
        when(() => mockMidi.setParameterValue(any(), any(), any()))
            .thenAnswer((_) async {});

        realCubit.emit(
          DistingState.synchronized(
            disting: mockMidi,
            distingVersion: '1.19',
            firmwareVersion: FirmwareVersion('1.19.0'),
            presetName: 'Live Mixer',
            algorithms: const [],
            slots: [initialSlot],
            unitStrings: canonicalUnits,
          ),
        );

        final sections = AlgorithmControllerSectionController(
          initiallyCollapsed: false,
        );
        addTearDown(sections.dispose);

        await tester.pumpWidget(
          BlocProvider<DistingCubit>.value(
            value: realCubit,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: AppTheme.build(
                seedColor: AppTheme.defaultSeedColor,
                brightness: Brightness.dark,
              ),
              home: Scaffold(
                body: BlocBuilder<DistingCubit, DistingState>(
                  builder: (context, state) {
                    if (state is! DistingStateSynchronized) {
                      return const SizedBox.shrink();
                    }
                    return LuaAlgorithmControllerView(
                      definition: AlgorithmControllerRegistry.bundled
                          .findForGuid('mix2')!,
                      slot: state.slots.first,
                      slotIndex: 0,
                      units: state.unitStrings,
                      sectionController: sections,
                      sourceLoader: (path) async => sourceForAsset(path),
                    );
                  },
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final ch1NameFinder = find.byKey(
          const ValueKey('mixer-top-strip:channel:1:name'),
        );
        final editorFinder = find.byKey(
          const ValueKey('mixer-top-strip:name-editor'),
        );
        final errorFinder = find.byKey(
          const ValueKey('mixer-top-strip:name-editor:error'),
        );

        expect(find.text('Channel 1 · Kick'), findsOneWidget);

        // Hold setParameterString in flight so we can verify honest non-optimistic UI.
        inFlightGate = Completer<void>();
        await desktopDoubleClick(tester, tester.getCenter(ch1NameFinder));
        expect(editorFinder, findsOneWidget);
        await tester.enterText(editorFinder, 'Snare');
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();

        expect(setStringCalls, [(alg: 0, param: ch1NameParam, value: 'Snare')]);
        // While in flight: UI does NOT optimistically claim "Snare" is confirmed.
        expect(
          find.descendant(of: ch1NameFinder, matching: find.text('Kick')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: ch1NameFinder, matching: find.text('Snare')),
          findsNothing,
        );
        // Duplicate double-click while in flight does not open or send a second write.
        await desktopDoubleClick(tester, tester.getCenter(ch1NameFinder));
        expect(editorFinder, findsNothing);
        expect(setStringCalls, hasLength(1));

        // Verify wire encoding via SetParameterStringMessage stays valid 7-bit SysEx.
        final encodedPacket = SetParameterStringMessage(
          sysExId: 0,
          algorithmIndex: 0,
          parameterNumber: ch1NameParam,
          value: 'Snare',
        ).encode();
        expect(encodedPacket.length, lessThanOrEqualTo(1024));
        expect(
          encodedPacket[6],
          DistingNTRequestMessageType.setParameterString.value,
        );
        expect(encodedPacket[encodedPacket.length - 2], 0x00);

        // Complete device write + readback.
        inFlightGate.complete();
        inFlightGate = null;
        await tester.pumpAndSettle();

        // Both top channel strip and lower Channel 1 section reflect readback "Snare".
        expect(
          find.descendant(of: ch1NameFinder, matching: find.text('Snare')),
          findsOneWidget,
        );
        expect(find.text('Channel 1 · Snare'), findsOneWidget);
        verifyNever(() => mockMidi.setParameterValue(any(), any(), any()));

        // Clear back to blank ("") -> reverts both top strip and lower section to "Channel 1".
        setStringCalls.clear();
        await desktopDoubleClick(tester, tester.getCenter(ch1NameFinder));
        expect(
          tester.widget<TextField>(editorFinder).controller!.text,
          'Snare',
        );
        await tester.enterText(editorFinder, '');
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();

        expect(setStringCalls, [(alg: 0, param: ch1NameParam, value: '')]);
        expect(
          find.descendant(of: ch1NameFinder, matching: find.text('Channel 1')),
          findsOneWidget,
        );
        expect(find.text('Channel 1'), findsWidgets);

        // Simulated transport failure restores draft and displays meaningful error.
        setStringCalls.clear();
        shouldFailNext = true;
        await desktopDoubleClick(tester, tester.getCenter(ch1NameFinder));
        expect(tester.widget<TextField>(editorFinder).controller!.text, '');
        await tester.enterText(editorFinder, 'Clap');
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();

        expect(setStringCalls, [(alg: 0, param: ch1NameParam, value: 'Clap')]);
        expect(editorFinder, findsOneWidget);
        expect(tester.widget<TextField>(editorFinder).controller!.text, 'Clap');
        expect(errorFinder, findsOneWidget);
        expect(
          tester.widget<Text>(errorFinder).data,
          'Could not save channel name',
        );
        expect(find.text('Channel 1 · Clap'), findsNothing);
      },
    );

    testWidgets(
      'Read-only / missing / disabled / non-text / old-firmware / disconnected bindings are non-editable with 0 writes; legacy 1.12 unit 17 remains editable',
      (tester) async {
        final semanticsHandle = tester.ensureSemantics();
        try {
          await tester.binding.setSurfaceSize(const Size(1280, 900));
          addTearDown(() => tester.binding.setSurfaceSize(null));

          final editorFinder = find.byKey(
            const ValueKey('mixer-top-strip:name-editor'),
          );

          // 1. Channel 1 missing Name, Channel 2 disabled Name, Channel 3 non-text unit.
          final baseSlot = await buildMixerSlot(
            guid: 'mix2',
            name: 'Mixer Stereo',
            channels: 3,
            sends: 1,
            omitNames: const {'1:Name'},
            disabledNames: const {'2:Name'},
            displayValues: const {'2:Name': 'Locked', '3:Name': 'WrongUnit'},
          );
          final ch3NameParam = paramNumber(baseSlot, '3:Name');
          final mixedSlot = baseSlot.copyWith(
            parameters: [
              for (final p in baseSlot.parameters)
                p.parameterNumber == ch3NameParam
                    ? ParameterInfo(
                        algorithmIndex: p.algorithmIndex,
                        parameterNumber: p.parameterNumber,
                        min: p.min,
                        max: p.max,
                        defaultValue: p.defaultValue,
                        unit: 0, // Not a text-input unit!
                        name: p.name,
                        powerOfTen: p.powerOfTen,
                        ioFlags: p.ioFlags,
                      )
                    : p,
            ],
          );

          when(() => cubit.state).thenReturn(syncState([mixedSlot]));
          final sections = AlgorithmControllerSectionController(
            initiallyCollapsed: true,
          );
          addTearDown(sections.dispose);

          await tester.pumpWidget(
            _TestShell(
              cubit: cubit,
              child: LuaAlgorithmControllerView(
                definition: AlgorithmControllerRegistry.bundled.findForGuid(
                  'mix2',
                )!,
                slot: mixedSlot,
                slotIndex: 0,
                units: canonicalUnits,
                sectionController: sections,
                sourceLoader: (path) async => sourceForAsset(path),
              ),
            ),
          );
          await tester.pumpAndSettle();

          for (final ch in const [1, 2, 3]) {
            final nameFinder = find.byKey(
              ValueKey('mixer-top-strip:channel:$ch:name'),
            );
            for (final tooltip in tester.widgetList<Tooltip>(
              find.descendant(of: nameFinder, matching: find.byType(Tooltip)),
            )) {
              expect(
                tooltip.message,
                isNot(contains('Double-click to rename')),
              );
            }
            expect(
              find.descendant(of: nameFinder, matching: find.byType(Focus)),
              findsNothing,
            );
            await desktopDoubleClick(tester, tester.getCenter(nameFinder));
            expect(editorFinder, findsNothing);
          }
          expect(stringWrites, isEmpty);

          // 2. Firmware < 1.10 (no setParameterString support) -> read-only.
          final normalSlot = await buildMixerSlot(
            guid: 'mix1',
            name: 'Mixer Mono',
            channels: 2,
            sends: 1,
            displayValues: const {'1:Name': 'Kick', '2:Name': 'Hat'},
          );
          when(() => cubit.state).thenReturn(
            syncState([normalSlot], firmwareVersion: FirmwareVersion('1.9.0')),
          );
          await tester.pumpWidget(
            _TestShell(
              cubit: cubit,
              child: LuaAlgorithmControllerView(
                definition: AlgorithmControllerRegistry.bundled.findForGuid(
                  'mix1',
                )!,
                slot: normalSlot,
                slotIndex: 0,
                units: canonicalUnits,
                sectionController: sections,
                sourceLoader: (path) async => sourceForAsset(path),
              ),
            ),
          );
          await tester.pumpAndSettle();

          final ch1Name = find.byKey(
            const ValueKey('mixer-top-strip:channel:1:name'),
          );
          await desktopDoubleClick(tester, tester.getCenter(ch1Name));
          expect(editorFinder, findsNothing);
          expect(stringWrites, isEmpty);

          // 3. Disconnected state -> read-only.
          when(() => cubit.state).thenReturn(
            const DistingState.selectDevice(
              inputDevices: [],
              outputDevices: [],
              canWorkOffline: true,
            ),
          );
          await tester.pumpWidget(
            _TestShell(
              cubit: cubit,
              child: LuaAlgorithmControllerView(
                definition: AlgorithmControllerRegistry.bundled.findForGuid(
                  'mix1',
                )!,
                slot: normalSlot,
                slotIndex: 0,
                units: canonicalUnits,
                sectionController: sections,
                sourceLoader: (path) async => sourceForAsset(path),
              ),
            ),
          );
          await tester.pumpAndSettle();
          await desktopDoubleClick(tester, tester.getCenter(ch1Name));
          expect(editorFinder, findsNothing);
          expect(stringWrites, isEmpty);

          // 4. Legacy firmware 1.12 with legacyTextInput (unit 17) IS editable.
          final ch1Param = paramNumber(normalSlot, '1:Name');
          final legacySlot = normalSlot.copyWith(
            parameters: [
              for (final p in normalSlot.parameters)
                p.parameterNumber == ch1Param
                    ? ParameterInfo(
                        algorithmIndex: p.algorithmIndex,
                        parameterNumber: p.parameterNumber,
                        min: p.min,
                        max: p.max,
                        defaultValue: p.defaultValue,
                        unit: ParameterUnits.legacyTextInput,
                        name: p.name,
                        powerOfTen: p.powerOfTen,
                        ioFlags: p.ioFlags,
                      )
                    : p,
            ],
          );
          when(() => cubit.state).thenReturn(
            syncState([legacySlot], firmwareVersion: FirmwareVersion('1.12.0')),
          );
          await tester.pumpWidget(
            _TestShell(
              cubit: cubit,
              child: LuaAlgorithmControllerView(
                definition: AlgorithmControllerRegistry.bundled.findForGuid(
                  'mix1',
                )!,
                slot: legacySlot,
                slotIndex: 0,
                units: canonicalUnits,
                sectionController: sections,
                sourceLoader: (path) async => sourceForAsset(path),
              ),
            ),
          );
          await tester.pumpAndSettle();
          await desktopDoubleClick(tester, tester.getCenter(ch1Name));
          expect(editorFinder, findsOneWidget);
          await tester.enterText(editorFinder, 'LegacyKick');
          await tester.pump();
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pump();
          expect(stringWrites, [
            (algorithmIndex: 0, parameterNumber: ch1Param, value: 'LegacyKick'),
          ]);
        } finally {
          semanticsHandle.dispose();
        }
      },
    );

    testWidgets(
      'Stale fencing: mid-edit slot switch, channel removal, disconnect, and late async completion/error after slot swap or disposal never write to wrong target or throw post-dispose',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1280, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final slotA = await buildMixerSlot(
          guid: 'mix2',
          name: 'Mixer A',
          channels: 4,
          sends: 2,
          displayValues: const {
            '1:Name': 'Kick',
            '2:Name': 'Hat',
            '3:Name': 'Bass',
            '4:Name': 'Lead',
          },
        );
        final slotB = await buildMixerSlot(
          guid: 'mix2',
          name: 'Mixer B',
          channels: 2,
          sends: 1,
          displayValues: const {'1:Name': 'Other1', '2:Name': 'Other2'},
        );
        final ch4NameParam = paramNumber(slotA, '4:Name');

        final sections = AlgorithmControllerSectionController(
          initiallyCollapsed: true,
        );
        addTearDown(sections.dispose);

        final editorFinder = find.byKey(
          const ValueKey('mixer-top-strip:name-editor'),
        );
        final ch4NameFinder = find.byKey(
          const ValueKey('mixer-top-strip:channel:4:name'),
        );

        // 1. Mid-edit disconnect closes editor; pressing Enter writes nothing.
        when(() => cubit.state).thenReturn(syncState([slotA]));
        await tester.pumpWidget(
          _TestShell(
            cubit: cubit,
            child: LuaAlgorithmControllerView(
              definition: AlgorithmControllerRegistry.bundled.findForGuid(
                'mix2',
              )!,
              slot: slotA,
              slotIndex: 0,
              units: canonicalUnits,
              sectionController: sections,
              sourceLoader: (path) async => sourceForAsset(path),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await desktopDoubleClick(tester, tester.getCenter(ch4NameFinder));
        expect(editorFinder, findsOneWidget);
        await tester.enterText(editorFinder, 'ShouldNotWrite');
        await tester.pump();

        const disconnectedState = DistingState.selectDevice(
          inputDevices: [],
          outputDevices: [],
          canWorkOffline: true,
        );
        when(() => cubit.state).thenReturn(disconnectedState);
        stateStream.add(disconnectedState);
        await tester.pump();
        await tester.pump();
        expect(editorFinder, findsNothing);
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        expect(stringWrites, isEmpty);

        // 2. Mid-edit slot replacement / channel removal closes editor cleanly.
        when(() => cubit.state).thenReturn(syncState([slotA]));
        await tester.pumpWidget(
          _TestShell(
            cubit: cubit,
            child: LuaAlgorithmControllerView(
              definition: AlgorithmControllerRegistry.bundled.findForGuid(
                'mix2',
              )!,
              slot: slotA,
              slotIndex: 0,
              units: canonicalUnits,
              sectionController: sections,
              sourceLoader: (path) async => sourceForAsset(path),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await desktopDoubleClick(tester, tester.getCenter(ch4NameFinder));
        expect(editorFinder, findsOneWidget);
        await tester.enterText(editorFinder, 'StaleCh4');
        await tester.pump();

        when(() => cubit.state).thenReturn(syncState([slotB]));
        stateStream.add(syncState([slotB]));
        await tester.pumpWidget(
          _TestShell(
            cubit: cubit,
            child: LuaAlgorithmControllerView(
              definition: AlgorithmControllerRegistry.bundled.findForGuid(
                'mix2',
              )!,
              slot: slotB,
              slotIndex: 0,
              units: canonicalUnits,
              sectionController: sections,
              sourceLoader: (path) async => sourceForAsset(path),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(editorFinder, findsNothing);
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        expect(stringWrites, isEmpty);

        // 3. In-flight write failing AFTER slot swap must NOT open error editor
        // on the replacement slot or mutate its state.
        final slowErrorCompleter = Completer<void>();
        when(
          () => cubit.updateParameterString(
            algorithmIndex: 0,
            parameterNumber: ch4NameParam,
            value: 'LateError',
          ),
        ).thenAnswer((_) => slowErrorCompleter.future);

        when(() => cubit.state).thenReturn(syncState([slotA]));
        await tester.pumpWidget(
          _TestShell(
            cubit: cubit,
            child: LuaAlgorithmControllerView(
              definition: AlgorithmControllerRegistry.bundled.findForGuid(
                'mix2',
              )!,
              slot: slotA,
              slotIndex: 0,
              units: canonicalUnits,
              sectionController: sections,
              sourceLoader: (path) async => sourceForAsset(path),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await desktopDoubleClick(tester, tester.getCenter(ch4NameFinder));
        await tester.enterText(editorFinder, 'LateError');
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();

        // Swap to slotB while write is still in flight.
        when(() => cubit.state).thenReturn(syncState([slotB]));
        stateStream.add(syncState([slotB]));
        await tester.pumpWidget(
          _TestShell(
            cubit: cubit,
            child: LuaAlgorithmControllerView(
              definition: AlgorithmControllerRegistry.bundled.findForGuid(
                'mix2',
              )!,
              slot: slotB,
              slotIndex: 0,
              units: canonicalUnits,
              sectionController: sections,
              sourceLoader: (path) async => sourceForAsset(path),
            ),
          ),
        );
        await tester.pumpAndSettle();

        slowErrorCompleter.completeError(Exception('late failure'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(editorFinder, findsNothing);

        // 4. In-flight write completing AFTER widget disposal must NOT throw.
        final postDisposeCompleter = Completer<void>();
        final ch1ParamB = paramNumber(slotB, '1:Name');
        when(
          () => cubit.updateParameterString(
            algorithmIndex: 0,
            parameterNumber: ch1ParamB,
            value: 'AfterDispose',
          ),
        ).thenAnswer((_) => postDisposeCompleter.future);

        await desktopDoubleClick(
          tester,
          tester.getCenter(
            find.byKey(const ValueKey('mixer-top-strip:channel:1:name')),
          ),
        );
        await tester.enterText(editorFinder, 'AfterDispose');
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();

        // Dispose entire view tree while write is still pending.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        postDisposeCompleter.complete();
        await tester.pump();
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Compact 375px & 2x text scale: zero overflow, zero geometry drift on focus/edit/long-name, and horizontal scroll + M/S unaffected',
      (tester) async {
        final compactReceipt = <String, Object?>{};
        for (final cfg in const [
          (label: 'compact_375_1x', size: Size(375, 760), scale: 1.0),
          (label: 'compact_375_2x', size: Size(375, 1360), scale: 2.0),
        ]) {
          await tester.binding.setSurfaceSize(cfg.size);
          addTearDown(() => tester.binding.setSurfaceSize(null));

          final slot = await buildMixerSlot(
            guid: 'mix2',
            name: 'Mixer Stereo',
            channels: 6,
            sends: 2,
            displayValues: const {
              '1:Name': 'Kick',
              '2:Name': 'Hat',
              '3:Name': 'Bass',
              '4:Name': 'Lead',
              '5:Name': 'Pad',
              '6:Name': 'Perc',
            },
          );
          when(() => cubit.state).thenReturn(syncState([slot]));
          final sections = AlgorithmControllerSectionController(
            initiallyCollapsed: true,
          );
          addTearDown(sections.dispose);
          final repaintKey = GlobalKey();

          await tester.pumpWidget(
            _TestShell(
              cubit: cubit,
              repaintKey: repaintKey,
              textScale: cfg.scale,
              child: LuaAlgorithmControllerView(
                definition: AlgorithmControllerRegistry.bundled.findForGuid(
                  'mix2',
                )!,
                slot: slot,
                slotIndex: 0,
                units: canonicalUnits,
                sectionController: sections,
                sourceLoader: (path) async => sourceForAsset(path),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);

          final ch1NameFinder = find.byKey(
            const ValueKey('mixer-top-strip:channel:1:name'),
          );
          await tester.ensureVisible(ch1NameFinder);
          await tester.pumpAndSettle();
          final idleGeom = captureStripGeometry(tester, 6);
          await desktopDoubleClick(tester, tester.getCenter(ch1NameFinder));
          expect(
            find.byKey(const ValueKey('mixer-top-strip:name-editor')),
            findsOneWidget,
          );
          final editGeom = captureStripGeometry(tester, 6);
          final drift = maxRectDrift(idleGeom, editGeom);
          expect(drift, 0.0, reason: '${cfg.label} edit drift');
          expect(tester.takeException(), isNull);

          if (cfg.scale == 1.0) {
            await _maybeCaptureScreenshot(
              tester,
              repaintKey,
              'rename_stereo_editing_375_1x.png',
            );
          }

          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pump();
          expect(
            find.byKey(const ValueKey('mixer-top-strip:name-editor')),
            findsNothing,
          );

          // Horizontal scrolling still works cleanly.
          final scrollFinder = find.byKey(
            const ValueKey('mixer-top-strip:scroll'),
          );
          final scrollCtrl = tester
              .widget<SingleChildScrollView>(scrollFinder)
              .controller!;
          expect(scrollCtrl.position.maxScrollExtent, greaterThan(0));
          scrollCtrl.jumpTo(120);
          await tester.pump();
          expect(scrollCtrl.offset, closeTo(120, 0.5));

          compactReceipt[cfg.label] = {
            'edit_drift_px': drift,
            'max_scroll_extent': scrollCtrl.position.maxScrollExtent,
          };
        }
        _maybeRecordAuxReceipt('channel_name_rename_compact', compactReceipt);
      },
    );

    testWidgets(
      'Live-shaped firmware rename refresh (Mono & Stereo): real DistingCubit.updateParameterString + real fetchSlot preserves page-bound identity across already-renamed start, shared Grov prefix, Gain/Send/M/S/Pan edits, second rename, and clear-to-default',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1280, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final announcements = <String>[];
        tester.binding.defaultBinaryMessenger
            .setMockDecodedMessageHandler<dynamic>(
              SystemChannels.accessibility,
              (message) async {
                if (message is Map && message['type'] == 'announce') {
                  final data = message['data'];
                  if (data is Map && data['message'] is String) {
                    announcements.add(data['message'] as String);
                  }
                }
                return null;
              },
            );
        addTearDown(() {
          tester.binding.defaultBinaryMessenger
              .setMockDecodedMessageHandler<dynamic>(
                SystemChannels.accessibility,
                null,
              );
        });

        ParameterEditorRegistry.setFirmwareVersion(FirmwareVersion('1.19.0'));

        for (final variant in const [
          (guid: 'mix1', name: 'Mixer Mono', stereo: false),
          (guid: 'mix2', name: 'Mixer Stereo', stereo: true),
        ]) {
          announcements.clear();
          final baseSlot = await buildMixerSlot(
            guid: variant.guid,
            name: variant.name,
            channels: 3,
            sends: 2,
            algorithmIndex: 0,
            values: {
              '1:Gain': -60,
              '2:Gain': -120,
              '3:Gain': -180,
              '1:1:Send gain': -100,
              '2:1:Send gain': -200,
              if (variant.stereo) '1:Pan': 20,
              if (variant.stereo) '2:Pan': -30,
            },
          );

          final ch1NameParam = paramNumber(baseSlot, '1:Name');
          final ch1GainParam = paramNumber(baseSlot, '1:Gain');
          final ch1MuteParam = paramNumber(baseSlot, '1:Mute');
          final ch1SoloParam = paramNumber(baseSlot, '1:Solo');
          final ch1Send1Param = paramNumber(baseSlot, '1:1:Send gain');
          final ch1PanParam = variant.stereo
              ? paramNumber(baseSlot, '1:Pan')
              : null;
          final ch2NameParam = paramNumber(baseSlot, '2:Name');
          final ch2GainParam = paramNumber(baseSlot, '2:Gain');

          // Mutable firmware-side model: mirrors real Disting NT behavior where
          // renaming Channel N updates every parameter name in Channel N's page
          // to `<prefix>:<role>` (lowercase roles like `Grov:gain` / `Grov:name`)
          // while keeping `Channel N` page name and all parameter numbers stable.
          final channelNames = <int, String>{1: 'Grover', 2: 'Groove', 3: ''};
          final paramValues = <int, int>{
            for (final v in baseSlot.values) v.parameterNumber: v.value,
          };

          final channelPageMembers = <int, Set<int>>{};
          for (final page in baseSlot.pages.pages) {
            final m = RegExp(r'^Channel (\d+)$').firstMatch(page.name);
            if (m != null) {
              channelPageMembers[int.parse(m.group(1)!)] = page.parameters
                  .toSet();
            }
          }

          String firmwareParamName(ParameterInfo baseInfo) {
            for (final entry in channelPageMembers.entries) {
              if (!entry.value.contains(baseInfo.parameterNumber)) continue;
              final customName = channelNames[entry.key] ?? '';
              if (customName.isEmpty) return baseInfo.name;
              final prefix = customName.length > 4
                  ? customName.substring(0, 4)
                  : customName;
              final colonIdx = baseInfo.name.indexOf(':');
              final rest = colonIdx >= 0
                  ? baseInfo.name.substring(colonIdx + 1)
                  : '';
              // Match Neal's hardware observation (`Grov:gain`, `Grov:name`).
              final loweredRest = rest.contains(':')
                  ? rest
                  : rest.toLowerCase();
              return '$prefix:$loweredRest';
            }
            return baseInfo.name;
          }

          ParameterInfo currentInfo(int pNum) {
            final base = baseSlot.parameters.singleWhere(
              (p) => p.parameterNumber == pNum,
            );
            return ParameterInfo(
              algorithmIndex: 0,
              parameterNumber: pNum,
              min: base.min,
              max: base.max,
              defaultValue: base.defaultValue,
              unit: base.unit,
              name: firmwareParamName(base),
              powerOfTen: base.powerOfTen,
              ioFlags: base.ioFlags,
            );
          }

          String currentValueString(int pNum) {
            if (pNum == ch1NameParam) return channelNames[1]!;
            if (pNum == ch2NameParam) return channelNames[2]!;
            if (pNum == paramNumber(baseSlot, '3:Name')) {
              return channelNames[3]!;
            }
            return '';
          }

          Slot snapshotFromFirmware() {
            return Slot(
              algorithm: Algorithm(
                algorithmIndex: 0,
                guid: variant.guid,
                name: variant.name,
                specifications: const [3, 2],
              ),
              routing: RoutingInfo.filler(),
              pages: baseSlot.pages,
              parameters: [
                for (var i = 0; i < baseSlot.parameters.length; i++)
                  currentInfo(i),
              ],
              values: [
                for (var i = 0; i < baseSlot.parameters.length; i++)
                  ParameterValue(
                    algorithmIndex: 0,
                    parameterNumber: i,
                    value: paramValues[i] ?? 0,
                  ),
              ],
              enums: baseSlot.enums,
              mappings: baseSlot.mappings,
              valueStrings: [
                for (var i = 0; i < baseSlot.parameters.length; i++)
                  ParameterValueString(
                    algorithmIndex: 0,
                    parameterNumber: i,
                    value: currentValueString(i),
                  ),
              ],
            );
          }

          final mockMidi = _MockDistingMidiManager();
          final setStringCalls = <({int alg, int param, String value})>[];
          final setValueCalls = <({int alg, int param, int value})>[];

          when(() => mockMidi.requestNumberOfParameters(0)).thenAnswer(
            (_) async => NumParameters(
              algorithmIndex: 0,
              numParameters: baseSlot.parameters.length,
            ),
          );
          when(() => mockMidi.requestAlgorithmGuid(0)).thenAnswer(
            (_) async => Algorithm(
              algorithmIndex: 0,
              guid: variant.guid,
              name: variant.name,
            ),
          );
          when(() => mockMidi.requestParameterPages(0))
              .thenAnswer((_) async => baseSlot.pages);
          when(() => mockMidi.requestAllParameterValues(0)).thenAnswer(
            (_) async => AllParameterValues(
              algorithmIndex: 0,
              values: [
                for (var i = 0; i < baseSlot.parameters.length; i++)
                  ParameterValue(
                    algorithmIndex: 0,
                    parameterNumber: i,
                    value: paramValues[i] ?? 0,
                  ),
              ],
            ),
          );
          when(() => mockMidi.requestParameterInfo(0, any())).thenAnswer(
            (inv) async => currentInfo(inv.positionalArguments[1] as int),
          );
          when(() => mockMidi.requestParameterEnumStrings(0, any()))
              .thenAnswer((inv) async {
                final p = inv.positionalArguments[1] as int;
                return baseSlot.enums[p];
              });
          when(() => mockMidi.requestMappings(0, any())).thenAnswer(
            (inv) async => Mapping(
              algorithmIndex: 0,
              parameterNumber: inv.positionalArguments[1] as int,
              packedMappingData: PackedMappingData.filler(),
            ),
          );
          when(() => mockMidi.requestParameterValueString(0, any()))
              .thenAnswer((inv) async {
                final p = inv.positionalArguments[1] as int;
                return ParameterValueString(
                  algorithmIndex: 0,
                  parameterNumber: p,
                  value: currentValueString(p),
                );
              });
          when(() => mockMidi.requestOutputModeUsage(0, any()))
              .thenAnswer((_) async => null);
          when(() => mockMidi.setParameterString(0, any(), any()))
              .thenAnswer((inv) async {
                final p = inv.positionalArguments[1] as int;
                final val = inv.positionalArguments[2] as String;
                setStringCalls.add((alg: 0, param: p, value: val));
                if (p == ch1NameParam) channelNames[1] = val;
                if (p == ch2NameParam) channelNames[2] = val;
              });
          when(() => mockMidi.setParameterValue(0, any(), any()))
              .thenAnswer((inv) async {
                final p = inv.positionalArguments[1] as int;
                final val = inv.positionalArguments[2] as int;
                setValueCalls.add((alg: 0, param: p, value: val));
                paramValues[p] = val;
              });

          final realCubit = _LiveFetchRenameTestDistingCubit(
            database,
            midiCommand: MockMidiCommand(),
            onValueWrite: (alg, param, val) {
              setValueCalls.add((alg: alg, param: param, value: val));
              paramValues[param] = val;
            },
          );
          addTearDown(realCubit.close);

          realCubit.emit(
            DistingState.synchronized(
              disting: mockMidi,
              distingVersion: '1.19',
              firmwareVersion: FirmwareVersion('1.19.0'),
              presetName: 'Live Renamed Mixer',
              algorithms: const [],
              slots: [snapshotFromFirmware()],
              unitStrings: canonicalUnits,
            ),
          );

          final sections = AlgorithmControllerSectionController(
            initiallyCollapsed: false,
          );
          addTearDown(sections.dispose);
          Future<String> stableSourceLoader(String path) async =>
              sourceForAsset(path);

          await tester.pumpWidget(
            BlocProvider<DistingCubit>.value(
              value: realCubit,
              child: MaterialApp(
                debugShowCheckedModeBanner: false,
                theme: AppTheme.build(
                  seedColor: AppTheme.defaultSeedColor,
                  brightness: Brightness.dark,
                ),
                home: Scaffold(
                  body: BlocBuilder<DistingCubit, DistingState>(
                    builder: (context, state) {
                      if (state is! DistingStateSynchronized) {
                        return const SizedBox.shrink();
                      }
                      return LuaAlgorithmControllerView(
                        definition: AlgorithmControllerRegistry.bundled
                            .findForGuid(variant.guid)!,
                        slot: state.slots.first,
                        slotIndex: 0,
                        units: state.unitStrings,
                        sectionController: sections,
                        sourceLoader: stableSourceLoader,
                      );
                    },
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          final ch1NameFinder = find.byKey(
            const ValueKey('mixer-top-strip:channel:1:name'),
          );
          final ch2NameFinder = find.byKey(
            const ValueKey('mixer-top-strip:channel:2:name'),
          );
          final ch3NameFinder = find.byKey(
            const ValueKey('mixer-top-strip:channel:3:name'),
          );
          final editorFinder = find.byKey(
            const ValueKey('mixer-top-strip:name-editor'),
          );

          // 1. Starts already renamed (Ch 1 Grover, Ch 2 Groove both `Grov:`, Ch 3 default).
          expect(ch1NameFinder, findsOneWidget);
          expect(ch2NameFinder, findsOneWidget);
          expect(ch3NameFinder, findsOneWidget);
          expect(
            find.descendant(of: ch1NameFinder, matching: find.text('Grover')),
            findsOneWidget,
          );
          expect(
            find.descendant(of: ch2NameFinder, matching: find.text('Groove')),
            findsOneWidget,
          );
          expect(
            find.descendant(
              of: ch3NameFinder,
              matching: find.text('Channel 3'),
            ),
            findsOneWidget,
          );
          expect(find.text('Channel 1 · Grover'), findsOneWidget);
          expect(find.text('Channel 2 · Groove'), findsOneWidget);
          expect(
            tester.getRect(ch1NameFinder).left,
            lessThan(tester.getRect(ch2NameFinder).left),
          );
          expect(
            tester.getRect(ch2NameFinder).left,
            lessThan(tester.getRect(ch3NameFinder).left),
          );

          final initialGeometry = captureStripGeometry(tester, 3);

          // 2. Editing Mute, Solo, Gain, Send 1 (and Pan on Stereo) on renamed Ch 1
          // hits ONLY Ch 1's wire IDs and NEVER Ch 2 (which shares `Grov:` prefix).
          await tester.tap(
            find.byKey(const ValueKey('mixer-top-strip:channel:1:mute')),
          );
          await tester.pump();
          await tester.tap(
            find.byKey(const ValueKey('mixer-top-strip:channel:1:solo')),
          );
          await tester.pump();
          await desktopDoubleClick(
            tester,
            tester.getCenter(
              find.byKey(
                const ValueKey('mixer-top-strip:channel:1:gain:readout'),
              ),
            ),
          );
          final numericEditor = find.byKey(
            const ValueKey('mixer-top-strip:inline-editor'),
          );
          expect(numericEditor, findsOneWidget);
          await tester.enterText(numericEditor, '-3.0');
          await tester.pump();
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pump();

          await desktopDoubleClick(
            tester,
            tester.getCenter(
              find.byKey(
                const ValueKey('mixer-top-strip:channel:1:send:1:readout'),
              ),
            ),
          );
          expect(numericEditor, findsOneWidget);
          await tester.enterText(numericEditor, '-15.0');
          await tester.pump();
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pump();

          if (variant.stereo) {
            final panFinder = find.byKey(
              const ValueKey('mixer-top-strip:channel:1:pan:control'),
            );
            final panCenter = tester.getCenter(panFinder);
            final panMouse = await tester.createGesture(
              kind: PointerDeviceKind.mouse,
              pointer: 91,
            );
            await panMouse.addPointer(location: panCenter);
            await tester.pump();
            await panMouse.down(panCenter);
            await tester.pump();
            await panMouse.moveTo(panCenter + const Offset(24, 0));
            await tester.pump();
            await panMouse.up();
            await panMouse.removePointer();
            await tester.pump();
          }

          await tester.pump(const Duration(milliseconds: 250));
          final writtenParams = setValueCalls.map((c) => c.param).toSet();
          expect(writtenParams, contains(ch1MuteParam));
          expect(writtenParams, contains(ch1SoloParam));
          expect(writtenParams, contains(ch1GainParam));
          expect(writtenParams, contains(ch1Send1Param));
          if (variant.stereo) {
            expect(writtenParams, contains(ch1PanParam));
          }
          expect(writtenParams, isNot(contains(ch2GainParam)));
          expect(
            writtenParams.every((p) => channelPageMembers[1]!.contains(p)),
            isTrue,
            reason: '${variant.guid}: all edits must stay within Channel 1',
          );

          // 3. Non-save gestures on renamed Ch 1 ("Grover"): Escape, unchanged Enter,
          // and invalid >31 chars produce ZERO writes; transport failure restores draft.
          setStringCalls.clear();
          await desktopDoubleClick(tester, tester.getCenter(ch1NameFinder));
          expect(editorFinder, findsOneWidget);
          // Prefills full valueString "Grover", NEVER truncated prefix "Grov".
          expect(
            tester.widget<TextField>(editorFinder).controller!.text,
            'Grover',
          );
          await tester.enterText(editorFinder, 'CancelledName');
          await tester.pump();
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pump();
          expect(editorFinder, findsNothing);
          expect(setStringCalls, isEmpty);

          await desktopDoubleClick(tester, tester.getCenter(ch1NameFinder));
          expect(editorFinder, findsOneWidget);
          await tester.sendKeyEvent(LogicalKeyboardKey.enter); // unchanged
          await tester.pump();
          expect(editorFinder, findsNothing);
          expect(setStringCalls, isEmpty);

          await desktopDoubleClick(tester, tester.getCenter(ch1NameFinder));
          await tester.enterText(
            editorFinder,
            '12345678901234567890123456789012',
          );
          await tester.pump();
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pump();
          expect(editorFinder, findsOneWidget);
          expect(setStringCalls, isEmpty);
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pump();

          // 4. Second rename on Channel 1 ("Grover" -> "Lead 1") through REAL
          // DistingCubit.updateParameterString + REAL fetchSlot refresh!
          setStringCalls.clear();
          setValueCalls.clear();
          announcements.clear();
          await desktopDoubleClick(tester, tester.getCenter(ch1NameFinder));
          expect(editorFinder, findsOneWidget);
          expect(
            tester.widget<TextField>(editorFinder).controller!.text,
            'Grover',
          );
          await tester.enterText(editorFinder, 'Lead 1');
          await tester.pump();
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pumpAndSettle();

          expect(setStringCalls, [
            (alg: 0, param: ch1NameParam, value: 'Lead 1'),
          ]);
          // Post-refresh slot now has `Lead:gain` and `Lead:name` from firmware!
          final stateAfterSecondRename =
              realCubit.state as DistingStateSynchronized;
          expect(
            stateAfterSecondRename.slots.first.parameters[ch1GainParam].name,
            'Lead:gain',
          );
          expect(
            stateAfterSecondRename.slots.first.parameters[ch1NameParam].name,
            'Lead:name',
          );
          expect(
            find.descendant(of: ch1NameFinder, matching: find.text('Lead 1')),
            findsOneWidget,
          );
          expect(
            find.descendant(of: ch2NameFinder, matching: find.text('Groove')),
            findsOneWidget,
          );
          expect(find.text('Channel 1 · Lead 1'), findsOneWidget);
          expect(announcements, contains('CH 01 renamed to Lead 1'));
          expect(
            maxRectDrift(initialGeometry, captureStripGeometry(tester, 3)),
            0.0,
          );

          // Gain edit AFTER second rename STILL writes exact ch1GainParam.
          await desktopDoubleClick(
            tester,
            tester.getCenter(
              find.byKey(
                const ValueKey('mixer-top-strip:channel:1:gain:readout'),
              ),
            ),
          );
          expect(numericEditor, findsOneWidget);
          await tester.enterText(numericEditor, '-9.0');
          await tester.pump();
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pump(const Duration(milliseconds: 250));
          expect(setValueCalls.map((c) => c.param), contains(ch1GainParam));
          expect(
            setValueCalls.map((c) => c.param),
            isNot(contains(ch2GainParam)),
          );

          // 4. Clear-to-default ("") reverts firmware names to `1:*` and UI to "Channel 1".
          setStringCalls.clear();
          announcements.clear();
          await desktopDoubleClick(tester, tester.getCenter(ch1NameFinder));
          expect(
            tester.widget<TextField>(editorFinder).controller!.text,
            'Lead 1',
          );
          await tester.enterText(editorFinder, '');
          await tester.pump();
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pumpAndSettle();

          expect(setStringCalls, [(alg: 0, param: ch1NameParam, value: '')]);
          final stateAfterClear = realCubit.state as DistingStateSynchronized;
          expect(
            stateAfterClear.slots.first.parameters[ch1GainParam].name,
            '1:Gain',
          );
          expect(
            find.descendant(
              of: ch1NameFinder,
              matching: find.text('Channel 1'),
            ),
            findsOneWidget,
          );
          expect(announcements, contains('CH 01 renamed to Channel 1'));

          // Opening editor after clear prefills "".
          await desktopDoubleClick(tester, tester.getCenter(ch1NameFinder));
          expect(tester.widget<TextField>(editorFinder).controller!.text, '');
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pump();
          expect(editorFinder, findsNothing);
          await tester.pump(const Duration(seconds: 2));
        }
      },
    );

    testWidgets(
      'Numeric channel order 1, 2, 10 with out-of-order pages and duplicate display names renders 2 before 10 and isolates writes',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1280, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final baseSlot = await buildMixerSlot(
          guid: 'mix2',
          name: 'Mixer Stereo',
          channels: 10,
          sends: 1,
          algorithmIndex: 0,
        );

        // Keep only Channel 10, Channel 2, Channel 1 (deliberately out of order!)
        // and rename BOTH Channel 1 and Channel 10 to identical "Grover" (`Grov:`).
        final ch1Page = baseSlot.pages.pages.singleWhere(
          (p) => p.name == 'Channel 1',
        );
        final ch2Page = baseSlot.pages.pages.singleWhere(
          (p) => p.name == 'Channel 2',
        );
        final ch10Page = baseSlot.pages.pages.singleWhere(
          (p) => p.name == 'Channel 10',
        );
        final commonPage = baseSlot.pages.pages.singleWhere(
          (p) => p.name == 'Common',
        );
        final algoPage = baseSlot.pages.pages.singleWhere(
          (p) => p.name == 'Algorithm',
        );

        final ch1Members = ch1Page.parameters.toSet();
        final ch10Members = ch10Page.parameters.toSet();
        final ch1MuteParam = paramNumber(baseSlot, '1:Mute');
        final ch10MuteParam = paramNumber(baseSlot, '10:Mute');
        final ch1NameParam = paramNumber(baseSlot, '1:Name');
        final ch10NameParam = paramNumber(baseSlot, '10:Name');

        final renamedSlot = baseSlot.copyWith(
          pages: ParameterPages(
            algorithmIndex: 0,
            pages: [algoPage, ch10Page, commonPage, ch2Page, ch1Page],
          ),
          parameters: [
            for (final p in baseSlot.parameters)
              if (ch1Members.contains(p.parameterNumber) ||
                  ch10Members.contains(p.parameterNumber))
                ParameterInfo(
                  algorithmIndex: p.algorithmIndex,
                  parameterNumber: p.parameterNumber,
                  min: p.min,
                  max: p.max,
                  defaultValue: p.defaultValue,
                  unit: p.unit,
                  name: () {
                    final idx = p.name.indexOf(':');
                    final rest = idx >= 0 ? p.name.substring(idx + 1) : p.name;
                    return 'Grov:${rest.contains(':') ? rest : rest.toLowerCase()}';
                  }(),
                  powerOfTen: p.powerOfTen,
                  ioFlags: p.ioFlags,
                )
              else
                p,
          ],
          valueStrings: [
            for (final vs in baseSlot.valueStrings)
              if (vs.parameterNumber == ch1NameParam ||
                  vs.parameterNumber == ch10NameParam)
                ParameterValueString(
                  algorithmIndex: vs.algorithmIndex,
                  parameterNumber: vs.parameterNumber,
                  value: 'Grover',
                )
              else
                vs,
          ],
        );

        when(() => cubit.state).thenReturn(syncState([renamedSlot]));
        final sections = AlgorithmControllerSectionController(
          initiallyCollapsed: true,
        );
        addTearDown(sections.dispose);
        Future<String> stableSourceLoader(String path) async =>
            sourceForAsset(path);

        await tester.pumpWidget(
          _TestShell(
            cubit: cubit,
            child: LuaAlgorithmControllerView(
              definition: AlgorithmControllerRegistry.bundled.findForGuid(
                'mix2',
              )!,
              slot: renamedSlot,
              slotIndex: 0,
              units: canonicalUnits,
              sectionController: sections,
              sourceLoader: stableSourceLoader,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final ch1Finder = find.byKey(
          const ValueKey('mixer-top-strip:channel:1:name'),
        );
        final ch2Finder = find.byKey(
          const ValueKey('mixer-top-strip:channel:2:name'),
        );
        final ch10Finder = find.byKey(
          const ValueKey('mixer-top-strip:channel:10:name'),
        );
        expect(ch1Finder, findsOneWidget);
        expect(ch2Finder, findsOneWidget);
        expect(ch10Finder, findsOneWidget);

        // Numeric order: 1 < 2 < 10 (never lexicographic 1 < 10 < 2).
        expect(
          tester.getRect(ch1Finder).left,
          lessThan(tester.getRect(ch2Finder).left),
        );
        expect(
          tester.getRect(ch2Finder).left,
          lessThan(tester.getRect(ch10Finder).left),
        );
        expect(
          find.descendant(of: ch1Finder, matching: find.text('Grover')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: ch10Finder, matching: find.text('Grover')),
          findsOneWidget,
        );

        // Tapping Mute on Channel 10 writes ONLY ch10MuteParam, never ch1MuteParam.
        writes.clear();
        await tester.tap(
          find.byKey(const ValueKey('mixer-top-strip:channel:10:mute')),
        );
        await tester.pump();
        expect(writes.map((w) => w.parameterNumber), [ch10MuteParam]);
        expect(
          writes.map((w) => w.parameterNumber),
          isNot(contains(ch1MuteParam)),
        );
      },
    );

    testWidgets(
      'Inline channel-name editor keeps exact vertical baseline alignment with resting label across desktop VisualDensity.compact, text scales, viewports, ascenders/descenders, overflow, empty hint, error, and hit-test boundaries',
      (tester) async {
        final previousPlatform = debugDefaultTargetPlatformOverride;
        addTearDown(() {
          debugDefaultTargetPlatformOverride = previousPlatform;
          return tester.binding.setSurfaceSize(null);
        });

        final cases =
            <
              ({
                String tag,
                TargetPlatform platform,
                String guid,
                Size viewport,
                double textScale,
                String sample,
              })
            >[
              (
                tag: 'macos_mono_wide_1x_Kick',
                platform: TargetPlatform.macOS,
                guid: 'mix1',
                viewport: const Size(1280, 900),
                textScale: 1.0,
                sample: 'Kick',
              ),
              (
                tag: 'macos_stereo_wide_1x_Bygpq',
                platform: TargetPlatform.macOS,
                guid: 'mix2',
                viewport: const Size(1280, 900),
                textScale: 1.0,
                sample: 'Bygpq',
              ),
              (
                tag: 'macos_mono_compact_1x_Kick',
                platform: TargetPlatform.macOS,
                guid: 'mix1',
                viewport: const Size(375, 760),
                textScale: 1.0,
                sample: 'Kick',
              ),
              (
                tag: 'macos_mono_wide_1.5x_Bygpq',
                platform: TargetPlatform.macOS,
                guid: 'mix1',
                viewport: const Size(1280, 900),
                textScale: 1.5,
                sample: 'Bygpq',
              ),
              (
                tag: 'macos_mono_wide_2x_Bygpq',
                platform: TargetPlatform.macOS,
                guid: 'mix1',
                viewport: const Size(1280, 900),
                textScale: 2.0,
                sample: 'Bygpq',
              ),
              (
                tag: 'macos_stereo_compact_2x_Kick',
                platform: TargetPlatform.macOS,
                guid: 'mix2',
                viewport: const Size(375, 760),
                textScale: 2.0,
                sample: 'Kick',
              ),
              (
                tag: 'macos_mono_wide_1x_Long31',
                platform: TargetPlatform.macOS,
                guid: 'mix1',
                viewport: const Size(1280, 900),
                textScale: 1.0,
                sample: 'Analog Polyphonic Lead Synth 01',
              ),
              (
                tag: 'macos_mono_compact_2x_EmptyHint',
                platform: TargetPlatform.macOS,
                guid: 'mix1',
                viewport: const Size(375, 760),
                textScale: 2.0,
                sample: '',
              ),
              (
                tag: 'linux_mono_wide_1x_Bygpq',
                platform: TargetPlatform.linux,
                guid: 'mix1',
                viewport: const Size(1280, 900),
                textScale: 1.0,
                sample: 'Bygpq',
              ),
              (
                tag: 'linux_mono_wide_2x_Bygpq',
                platform: TargetPlatform.linux,
                guid: 'mix1',
                viewport: const Size(1280, 900),
                textScale: 2.0,
                sample: 'Bygpq',
              ),
            ];

        final receipt = <String, Object?>{};

        for (final c in cases) {
          debugDefaultTargetPlatformOverride = c.platform;
          await tester.binding.setSurfaceSize(c.viewport);
          writes.clear();
          stringWrites.clear();

          final slot = await buildMixerSlot(
            guid: c.guid,
            name: c.guid == 'mix1' ? 'Mixer Mono' : 'Mixer Stereo',
            channels: 4,
            sends: 2,
            algorithmIndex: 0,
            displayValues: {
              '1:Name': c.sample,
              '2:Name': 'Hat',
              '3:Name': 'Bass',
              '4:Name': 'Lead',
            },
          );
          when(() => cubit.state).thenReturn(syncState([slot]));

          final sections = AlgorithmControllerSectionController(
            initiallyCollapsed: true,
          );
          addTearDown(sections.dispose);
          final repaintKey = GlobalKey();

          await tester.pumpWidget(
            _TestShell(
              cubit: cubit,
              repaintKey: repaintKey,
              textScale: c.textScale,
              child: LuaAlgorithmControllerView(
                definition: AlgorithmControllerRegistry.bundled.findForGuid(
                  c.guid,
                )!,
                slot: slot,
                slotIndex: 0,
                units: canonicalUnits,
                sectionController: sections,
                sourceLoader: (path) async => sourceForAsset(path),
              ),
            ),
          );
          await tester.pumpAndSettle();

          final nameFinder = find.byKey(
            const ValueKey('mixer-top-strip:channel:1:name'),
          );
          final scrollView = tester.widget<SingleChildScrollView>(
            find.byKey(const ValueKey('mixer-top-strip:scroll')),
          );
          final scrollViewport = tester.getRect(
            find.byKey(const ValueKey('mixer-top-strip:scroll')),
          );
          final initialNameRect = tester.getRect(nameFinder);
          if (initialNameRect.right > scrollViewport.right - 24.0) {
            final desired =
                initialNameRect.center.dx - scrollViewport.center.dx;
            scrollView.controller!.jumpTo(
              desired.clamp(
                0.0,
                scrollView.controller!.position.maxScrollExtent,
              ),
            );
            await tester.pumpAndSettle();
          }
          final idleGeometry = captureStripGeometry(tester, 4);
          final nameSlotRect = tester.getRect(nameFinder);

          // Measure resting RenderParagraph alphabetic baseline.
          final restingParagraph = tester.renderObject(
            find.descendant(of: nameFinder, matching: find.byType(RichText)),
          ) as RenderParagraph;
          final restingTop = restingParagraph.localToGlobal(Offset.zero).dy;
          final restingBaseline =
              restingTop +
              restingParagraph.computeDistanceToActualBaseline(
                TextBaseline.alphabetic,
              );

          // Double-click to open inline channel-name editor.
          await desktopDoubleClick(tester, tester.getCenter(nameFinder));
          await tester.pumpAndSettle();

          final editorFinder = find.byKey(
            const ValueKey('mixer-top-strip:name-editor'),
          );
          expect(editorFinder, findsOneWidget, reason: c.tag);
          expect(
            maxRectDrift(idleGeometry, captureStripGeometry(tester, 4)),
            0.0,
            reason: '${c.tag} strip geometry must not drift on edit',
          );

          final editableFinder = find.descendant(
            of: editorFinder,
            matching: find.byType(EditableText),
          );
          final editableWidget = tester.widget<EditableText>(editableFinder);
          final renderEditable = tester
              .state<EditableTextState>(editableFinder)
              .renderEditable;

          final selectedTop = renderEditable.localToGlobal(Offset.zero).dy;
          final selectedBaseline =
              selectedTop +
              renderEditable.computeDistanceToActualBaseline(
                TextBaseline.alphabetic,
              );
          final selectedDelta = (selectedBaseline - restingBaseline).abs();
          expect(
            selectedDelta,
            lessThanOrEqualTo(1.0),
            reason:
                '${c.tag} selected baseline delta=${selectedDelta.toStringAsFixed(3)} '
                '(rest=$restingBaseline edit=$selectedBaseline)',
          );

          // Collapse selection to end so caret and unselected text are verified.
          editableWidget.controller.selection = TextSelection.collapsed(
            offset: c.sample.length,
          );
          await tester.pumpAndSettle();

          final unselectedTop = renderEditable.localToGlobal(Offset.zero).dy;
          final unselectedBaseline =
              unselectedTop +
              renderEditable.computeDistanceToActualBaseline(
                TextBaseline.alphabetic,
              );
          final unselectedDelta = (unselectedBaseline - restingBaseline).abs();
          expect(
            unselectedDelta,
            lessThanOrEqualTo(1.0),
            reason:
                '${c.tag} unselected baseline delta=${unselectedDelta.toStringAsFixed(3)}',
          );

          final caretLocal = renderEditable.getLocalRectForCaret(
            TextPosition(offset: c.sample.length),
          );
          final caretTop = unselectedTop + caretLocal.top;
          final caretBottom = unselectedTop + caretLocal.bottom;
          expect(
            caretTop,
            greaterThanOrEqualTo(nameSlotRect.top - 0.5),
            reason:
                '${c.tag} caret top $caretTop above slot ${nameSlotRect.top}',
          );
          expect(
            caretBottom,
            lessThanOrEqualTo(nameSlotRect.bottom + 0.5),
            reason:
                '${c.tag} caret bottom $caretBottom below slot ${nameSlotRect.bottom}',
          );

          // Tapping inside the editor's decorated border must keep editing open;
          // tapping outside must cancel cleanly with zero writes.
          await tester.tapAt(
            Offset(nameSlotRect.center.dx, nameSlotRect.top + 2.0),
          );
          await tester.pump();
          expect(
            editorFinder,
            findsOneWidget,
            reason: '${c.tag} tap inside border should keep editor open',
          );

          if (c.tag == 'macos_mono_wide_1x_Kick') {
            await tester.enterText(
              editorFinder,
              '12345678901234567890123456789012',
            );
            await tester.pump();
            await tester.sendKeyEvent(LogicalKeyboardKey.enter);
            await tester.pump();
            await tester.pump();
            expect(
              find.byKey(const ValueKey('mixer-top-strip:name-editor:error')),
              findsOneWidget,
            );
            expect(
              maxRectDrift(idleGeometry, captureStripGeometry(tester, 4)),
              0.0,
              reason: '${c.tag} validation error must not move strip geometry',
            );
          }

          await tester.tapAt(
            tester.getCenter(
              find.byKey(const ValueKey('mixer-top-strip:header')),
            ),
          );
          await tester.pump();
          expect(editorFinder, findsNothing, reason: '${c.tag} tap outside');
          expect(writes, isEmpty);
          expect(stringWrites, isEmpty);

          receipt[c.tag] = {
            'restingBaseline': double.parse(restingBaseline.toStringAsFixed(3)),
            'selectedBaseline': double.parse(
              selectedBaseline.toStringAsFixed(3),
            ),
            'unselectedBaseline': double.parse(
              unselectedBaseline.toStringAsFixed(3),
            ),
            'baselineDeltaPx': double.parse(unselectedDelta.toStringAsFixed(3)),
            'caretTop': double.parse(caretTop.toStringAsFixed(2)),
            'caretBottom': double.parse(caretBottom.toStringAsFixed(2)),
            'slotTop': double.parse(nameSlotRect.top.toStringAsFixed(2)),
            'slotBottom': double.parse(nameSlotRect.bottom.toStringAsFixed(2)),
          };
        }

        _maybeRecordAuxReceipt('channel_name_editor_baseline', receipt);
      },
    );

    testWidgets(
      'Inline Gain and Send dB editors keep exact vertical baseline alignment with resting readouts across desktop VisualDensity.compact, 1x/2x DPR, Mono & Stereo, text scales, viewports, signed decimals, final Send 6, border tap grouping, validation, and duplicate renamed strips',
      (tester) async {
        final previousPlatform = debugDefaultTargetPlatformOverride;
        addTearDown(() {
          debugDefaultTargetPlatformOverride = previousPlatform;
          tester.view.resetDevicePixelRatio();
          tester.view.resetPhysicalSize();
          return tester.binding.setSurfaceSize(null);
        });

        final cases =
            <
              ({
                String tag,
                TargetPlatform platform,
                double dpr,
                String guid,
                int sends,
                Size viewport,
                double textScale,
                int? sendNumber,
                int initialRaw,
                String typedSample,
                int expectedRaw,
                bool checkError,
              })
            >[
              (
                tag: 'macos_2x_mono_wide_1x_gain_neg_dec',
                platform: TargetPlatform.macOS,
                dpr: 2.0,
                guid: 'mix1',
                sends: 2,
                viewport: const Size(1280, 900),
                textScale: 1.0,
                sendNumber: null,
                initialRaw: -125,
                typedSample: '+3.5',
                expectedRaw: 35,
                checkError: true,
              ),
              (
                tag: 'macos_1x_mono_wide_1x_gain_pos_dec',
                platform: TargetPlatform.macOS,
                dpr: 1.0,
                guid: 'mix1',
                sends: 2,
                viewport: const Size(1280, 900),
                textScale: 1.0,
                sendNumber: null,
                initialRaw: 35,
                typedSample: '-12.5',
                expectedRaw: -125,
                checkError: false,
              ),
              (
                tag: 'macos_2x_stereo_wide_1x_gain_neg_dec',
                platform: TargetPlatform.macOS,
                dpr: 2.0,
                guid: 'mix2',
                sends: 2,
                viewport: const Size(1280, 900),
                textScale: 1.0,
                sendNumber: null,
                initialRaw: -65,
                typedSample: '+2.5',
                expectedRaw: 25,
                checkError: false,
              ),
              (
                tag: 'macos_2x_mono_compact_1x_gain',
                platform: TargetPlatform.macOS,
                dpr: 2.0,
                guid: 'mix1',
                sends: 2,
                viewport: const Size(375, 900),
                textScale: 1.0,
                sendNumber: null,
                initialRaw: -125,
                typedSample: '0.0',
                expectedRaw: 0,
                checkError: false,
              ),
              (
                tag: 'macos_2x_mono_wide_1.5x_gain',
                platform: TargetPlatform.macOS,
                dpr: 2.0,
                guid: 'mix1',
                sends: 2,
                viewport: const Size(1280, 1200),
                textScale: 1.5,
                sendNumber: null,
                initialRaw: -125,
                typedSample: '+3.5',
                expectedRaw: 35,
                checkError: false,
              ),
              (
                tag: 'macos_2x_stereo_compact_2x_gain',
                platform: TargetPlatform.macOS,
                dpr: 2.0,
                guid: 'mix2',
                sends: 2,
                viewport: const Size(375, 1400),
                textScale: 2.0,
                sendNumber: null,
                initialRaw: -125,
                typedSample: '+3.5',
                expectedRaw: 35,
                checkError: false,
              ),
              (
                tag: 'macos_2x_mono_wide_1x_send1_neg_dec',
                platform: TargetPlatform.macOS,
                dpr: 2.0,
                guid: 'mix1',
                sends: 2,
                viewport: const Size(1280, 900),
                textScale: 1.0,
                sendNumber: 1,
                initialRaw: -125,
                typedSample: '+3.5',
                expectedRaw: 35,
                checkError: true,
              ),
              (
                tag: 'macos_1x_stereo_wide_1x_send1_pos_dec',
                platform: TargetPlatform.macOS,
                dpr: 1.0,
                guid: 'mix2',
                sends: 2,
                viewport: const Size(1280, 900),
                textScale: 1.0,
                sendNumber: 1,
                initialRaw: 35,
                typedSample: '-9.5',
                expectedRaw: -95,
                checkError: false,
              ),
              (
                tag: 'macos_2x_mono_compact_1x_send1',
                platform: TargetPlatform.macOS,
                dpr: 2.0,
                guid: 'mix1',
                sends: 2,
                viewport: const Size(375, 900),
                textScale: 1.0,
                sendNumber: 1,
                initialRaw: -125,
                typedSample: '+1.5',
                expectedRaw: 15,
                checkError: false,
              ),
              (
                tag: 'macos_2x_mono_wide_1.5x_send1',
                platform: TargetPlatform.macOS,
                dpr: 2.0,
                guid: 'mix1',
                sends: 2,
                viewport: const Size(1280, 1200),
                textScale: 1.5,
                sendNumber: 1,
                initialRaw: -125,
                typedSample: '+3.5',
                expectedRaw: 35,
                checkError: false,
              ),
              (
                tag: 'macos_2x_stereo_compact_2x_send1',
                platform: TargetPlatform.macOS,
                dpr: 2.0,
                guid: 'mix2',
                sends: 2,
                viewport: const Size(375, 1400),
                textScale: 2.0,
                sendNumber: 1,
                initialRaw: -125,
                typedSample: '+3.5',
                expectedRaw: 35,
                checkError: false,
              ),
              (
                tag: 'macos_2x_mono_wide_1x_send6',
                platform: TargetPlatform.macOS,
                dpr: 2.0,
                guid: 'mix1',
                sends: 6,
                viewport: const Size(1280, 1200),
                textScale: 1.0,
                sendNumber: 6,
                initialRaw: -185,
                typedSample: '+4.5',
                expectedRaw: 45,
                checkError: false,
              ),
              (
                tag: 'macos_2x_stereo_wide_1x_send6',
                platform: TargetPlatform.macOS,
                dpr: 2.0,
                guid: 'mix2',
                sends: 6,
                viewport: const Size(1280, 1200),
                textScale: 1.0,
                sendNumber: 6,
                initialRaw: 25,
                typedSample: '-14.5',
                expectedRaw: -145,
                checkError: false,
              ),
              (
                tag: 'macos_2x_stereo_compact_2x_send6',
                platform: TargetPlatform.macOS,
                dpr: 2.0,
                guid: 'mix2',
                sends: 6,
                viewport: const Size(375, 1900),
                textScale: 2.0,
                sendNumber: 6,
                initialRaw: -125,
                typedSample: '+3.5',
                expectedRaw: 35,
                checkError: false,
              ),
              (
                tag: 'linux_1x_mono_wide_1x_gain',
                platform: TargetPlatform.linux,
                dpr: 1.0,
                guid: 'mix1',
                sends: 2,
                viewport: const Size(1280, 900),
                textScale: 1.0,
                sendNumber: null,
                initialRaw: -125,
                typedSample: '+3.5',
                expectedRaw: 35,
                checkError: false,
              ),
              (
                tag: 'linux_1x_mono_wide_1x_send1',
                platform: TargetPlatform.linux,
                dpr: 1.0,
                guid: 'mix1',
                sends: 2,
                viewport: const Size(1280, 900),
                textScale: 1.0,
                sendNumber: 1,
                initialRaw: -125,
                typedSample: '+3.5',
                expectedRaw: 35,
                checkError: false,
              ),
            ];

        final receipt = <String, Object?>{};

        for (final c in cases) {
          debugDefaultTargetPlatformOverride = c.platform;
          tester.view.devicePixelRatio = c.dpr;
          tester.view.physicalSize = Size(
            c.viewport.width * c.dpr,
            c.viewport.height * c.dpr,
          );
          writes.clear();
          stringWrites.clear();

          final paramKeyName = c.sendNumber == null
              ? '1:Gain'
              : '1:${c.sendNumber}:Send gain';
          final slot = await buildMixerSlot(
            guid: c.guid,
            name: c.guid == 'mix1' ? 'Mixer Mono' : 'Mixer Stereo',
            channels: 4,
            sends: c.sends,
            algorithmIndex: 0,
            values: {paramKeyName: c.initialRaw},
            // Include duplicate renamed channel aliases to verify page-bound
            // Gain and Send editing remains intact on renamed strips.
            displayValues: const {
              '1:Name': 'Kick',
              '2:Name': 'Kick',
              '3:Name': 'Bass',
              '4:Name': 'Lead',
            },
          );
          final targetParamNumber = slot.parameters
              .firstWhere((p) => p.name == paramKeyName)
              .parameterNumber;
          when(() => cubit.state).thenReturn(syncState([slot]));

          final sections = AlgorithmControllerSectionController(
            initiallyCollapsed: true,
          );
          addTearDown(sections.dispose);
          final repaintKey = GlobalKey();

          await tester.pumpWidget(
            _TestShell(
              cubit: cubit,
              repaintKey: repaintKey,
              textScale: c.textScale,
              child: LuaAlgorithmControllerView(
                definition: AlgorithmControllerRegistry.bundled.findForGuid(
                  c.guid,
                )!,
                slot: slot,
                slotIndex: 0,
                units: canonicalUnits,
                sectionController: sections,
                sourceLoader: (path) async => sourceForAsset(path),
              ),
            ),
          );
          await tester.pumpAndSettle();

          final idleGeometry = {
            ...captureStripGeometry(tester, 4),
            for (var s = 1; s <= c.sends; s++) ...{
              'send:$s': tester.getRect(
                find.byKey(ValueKey('mixer-top-strip:channel:1:send:$s')),
              ),
              'send:$s:control': tester.getRect(
                find.byKey(
                  ValueKey('mixer-top-strip:channel:1:send:$s:control'),
                ),
              ),
            },
          };

          final targetFinder = find.byKey(
            ValueKey(
              c.sendNumber == null
                  ? 'mixer-top-strip:channel:1:gain:value'
                  : 'mixer-top-strip:channel:1:send:${c.sendNumber}:readout',
            ),
          );
          expect(targetFinder, findsOneWidget, reason: c.tag);

          final scrollView = tester.widget<SingleChildScrollView>(
            find.byKey(const ValueKey('mixer-top-strip:scroll')),
          );
          final scrollViewport = tester.getRect(
            find.byKey(const ValueKey('mixer-top-strip:scroll')),
          );
          final initialTargetRect = tester.getRect(targetFinder);
          if (initialTargetRect.right > scrollViewport.right) {
            scrollView.controller!.jumpTo(
              (initialTargetRect.left - scrollViewport.left).clamp(
                0.0,
                scrollView.controller!.position.maxScrollExtent,
              ),
            );
            await tester.pumpAndSettle();
          }

          final restingSlotFinder = c.sendNumber == null
              ? targetFinder
              : find
                    .ancestor(of: targetFinder, matching: find.byType(SizedBox))
                    .first;
          final slotRect = tester.getRect(restingSlotFinder);

          final richTextFinder = find.descendant(
            of: targetFinder,
            matching: find.byType(RichText),
          );
          final restingParagraph = tester.renderObject(
            richTextFinder.evaluate().isNotEmpty
                ? richTextFinder.first
                : targetFinder,
          ) as RenderParagraph;
          final restingTop = restingParagraph.localToGlobal(Offset.zero).dy;
          final restingBaseline =
              restingTop +
              restingParagraph.computeDistanceToActualBaseline(
                TextBaseline.alphabetic,
              );

          // Double-click to open inline dB editor (must produce zero writes).
          final restingGeometry = {
            ...captureStripGeometry(tester, 4),
            for (var s = 1; s <= c.sends; s++) ...{
              'send:$s': tester.getRect(
                find.byKey(ValueKey('mixer-top-strip:channel:1:send:$s')),
              ),
              'send:$s:control': tester.getRect(
                find.byKey(
                  ValueKey('mixer-top-strip:channel:1:send:$s:control'),
                ),
              ),
            },
          };
          await desktopDoubleClick(tester, tester.getCenter(targetFinder));
          await tester.pumpAndSettle();

          final editorFinder = find.byKey(
            const ValueKey('mixer-top-strip:inline-editor'),
          );
          expect(editorFinder, findsOneWidget, reason: c.tag);
          expect(writes, isEmpty, reason: '${c.tag} open must not write');

          final editGeometry = {
            ...captureStripGeometry(tester, 4),
            for (var s = 1; s <= c.sends; s++) ...{
              'send:$s': tester.getRect(
                find.byKey(ValueKey('mixer-top-strip:channel:1:send:$s')),
              ),
              'send:$s:control': tester.getRect(
                find.byKey(
                  ValueKey('mixer-top-strip:channel:1:send:$s:control'),
                ),
              ),
            },
          };
          expect(
            maxRectDrift(restingGeometry, editGeometry),
            0.0,
            reason: '${c.tag} strip geometry must not drift on edit',
          );
          final editSlotRect = tester.getRect(targetFinder);
          expect(
            (editSlotRect.top - slotRect.top).abs(),
            0.0,
            reason: '${c.tag} slot top must not move',
          );
          expect(
            (editSlotRect.bottom - slotRect.bottom).abs(),
            0.0,
            reason: '${c.tag} slot bottom must not move',
          );

          final editableFinder = find.descendant(
            of: editorFinder,
            matching: find.byType(EditableText),
          );
          final editableWidget = tester.widget<EditableText>(editableFinder);
          final renderEditable = tester
              .state<EditableTextState>(editableFinder)
              .renderEditable;

          final selectedTop = renderEditable.localToGlobal(Offset.zero).dy;
          final selectedBaseline =
              selectedTop +
              renderEditable.computeDistanceToActualBaseline(
                TextBaseline.alphabetic,
              );
          final selectedDelta = (selectedBaseline - restingBaseline).abs();
          expect(
            selectedDelta,
            lessThanOrEqualTo(1.0),
            reason:
                '${c.tag} selected baseline delta=${selectedDelta.toStringAsFixed(3)} '
                '(rest=$restingBaseline edit=$selectedBaseline)',
          );

          final initialText = editableWidget.controller.text;
          final selectionBoxes = renderEditable.getBoxesForSelection(
            TextSelection(baseOffset: 0, extentOffset: initialText.length),
          );
          expect(selectionBoxes, isNotEmpty, reason: c.tag);
          final selTop =
              selectedTop + selectionBoxes.map((b) => b.top).reduce(math.min);
          final selBottom =
              selectedTop +
              selectionBoxes.map((b) => b.bottom).reduce(math.max);
          expect(
            selTop,
            greaterThanOrEqualTo(editSlotRect.top - 0.5),
            reason: '${c.tag} selection top $selTop above slot',
          );
          expect(
            selBottom,
            lessThanOrEqualTo(editSlotRect.bottom + 0.5),
            reason: '${c.tag} selection bottom $selBottom below slot',
          );

          // Collapse selection to end and check caret + unselected baseline.
          editableWidget.controller.selection = TextSelection.collapsed(
            offset: initialText.length,
          );
          await tester.pumpAndSettle();

          final unselectedTop = renderEditable.localToGlobal(Offset.zero).dy;
          final unselectedBaseline =
              unselectedTop +
              renderEditable.computeDistanceToActualBaseline(
                TextBaseline.alphabetic,
              );
          final unselectedDelta = (unselectedBaseline - restingBaseline).abs();
          expect(
            unselectedDelta,
            lessThanOrEqualTo(1.0),
            reason:
                '${c.tag} unselected baseline delta=${unselectedDelta.toStringAsFixed(3)}',
          );

          final caretLocal = renderEditable.getLocalRectForCaret(
            TextPosition(offset: initialText.length),
          );
          final caretTop = unselectedTop + caretLocal.top;
          final caretBottom = unselectedTop + caretLocal.bottom;
          expect(
            caretTop,
            greaterThanOrEqualTo(editSlotRect.top - 0.5),
            reason:
                '${c.tag} caret top $caretTop above slot ${editSlotRect.top}',
          );
          expect(
            caretBottom,
            lessThanOrEqualTo(editSlotRect.bottom + 0.5),
            reason:
                '${c.tag} caret bottom $caretBottom below slot ${editSlotRect.bottom}',
          );

          // Tapping inside the editor's decorated border must keep editing open.
          await tester.tapAt(
            Offset(editSlotRect.center.dx, editSlotRect.top + 1.5),
          );
          await tester.pump();
          expect(
            editorFinder,
            findsOneWidget,
            reason: '${c.tag} tap inside border must keep editor open',
          );

          // Unchanged submit must close with zero writes.
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pumpAndSettle();
          expect(
            editorFinder,
            findsNothing,
            reason: '${c.tag} unchanged enter',
          );
          expect(writes, isEmpty, reason: '${c.tag} unchanged must not write');

          // Re-open, verify validation error keeps zero drift, then Escape.
          await desktopDoubleClick(tester, tester.getCenter(targetFinder));
          await tester.pumpAndSettle();
          if (c.checkError) {
            await tester.enterText(editorFinder, '999.9');
            await tester.pump();
            await tester.sendKeyEvent(LogicalKeyboardKey.enter);
            await tester.pump();
            await tester.pump();
            expect(
              find.byKey(const ValueKey('mixer-top-strip:inline-editor:error')),
              findsOneWidget,
              reason: '${c.tag} out-of-range error overlay must show',
            );
            expect(
              maxRectDrift(idleGeometry, {
                ...captureStripGeometry(tester, 4),
                for (var s = 1; s <= c.sends; s++) ...{
                  'send:$s': tester.getRect(
                    find.byKey(ValueKey('mixer-top-strip:channel:1:send:$s')),
                  ),
                  'send:$s:control': tester.getRect(
                    find.byKey(
                      ValueKey('mixer-top-strip:channel:1:send:$s:control'),
                    ),
                  ),
                },
              }),
              0.0,
              reason: '${c.tag} validation error must not move strip geometry',
            );
            expect(writes, isEmpty);
          }

          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pumpAndSettle();
          expect(editorFinder, findsNothing, reason: '${c.tag} escape cancels');
          expect(writes, isEmpty);

          // Re-open, type valid signed decimal, verify baseline and exact one write.
          await desktopDoubleClick(tester, tester.getCenter(targetFinder));
          await tester.pumpAndSettle();
          await tester.enterText(editorFinder, c.typedSample);
          await tester.pumpAndSettle();

          final typedEditable = tester
              .state<EditableTextState>(
                find.descendant(
                  of: editorFinder,
                  matching: find.byType(EditableText),
                ),
              )
              .renderEditable;
          final typedBaseline =
              typedEditable.localToGlobal(Offset.zero).dy +
              typedEditable.computeDistanceToActualBaseline(
                TextBaseline.alphabetic,
              );
          expect(
            (typedBaseline - restingBaseline).abs(),
            lessThanOrEqualTo(1.0),
            reason: '${c.tag} typed signed decimal baseline drift',
          );

          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pumpAndSettle();
          expect(editorFinder, findsNothing, reason: '${c.tag} valid submit');
          expect(writes, hasLength(1), reason: '${c.tag} exact one write');
          expect(writes.single.parameterNumber, targetParamNumber);
          expect(writes.single.value, c.expectedRaw);
          expect(writes.single.changing, isFalse);
          expect(stringWrites, isEmpty);

          receipt[c.tag] = {
            'restingBaseline': double.parse(restingBaseline.toStringAsFixed(3)),
            'selectedBaseline': double.parse(
              selectedBaseline.toStringAsFixed(3),
            ),
            'unselectedBaseline': double.parse(
              unselectedBaseline.toStringAsFixed(3),
            ),
            'typedBaseline': double.parse(typedBaseline.toStringAsFixed(3)),
            'baselineDeltaPx': double.parse(unselectedDelta.toStringAsFixed(3)),
            'caretTop': double.parse(caretTop.toStringAsFixed(2)),
            'caretBottom': double.parse(caretBottom.toStringAsFixed(2)),
            'selectionTop': double.parse(selTop.toStringAsFixed(2)),
            'selectionBottom': double.parse(selBottom.toStringAsFixed(2)),
            'slotTop': double.parse(editSlotRect.top.toStringAsFixed(2)),
            'slotBottom': double.parse(editSlotRect.bottom.toStringAsFixed(2)),
          };
        }

        _maybeRecordAuxReceipt('gain_send_editor_baseline', receipt);
      },
    );
  });
}

class _TestShell extends StatelessWidget {
  const _TestShell({
    required this.cubit,
    required this.child,
    this.repaintKey,
    this.onAncestorEscape,
    this.textScale,
    this.platform,
  });

  final DistingCubit cubit;
  final Widget child;
  final GlobalKey? repaintKey;
  final VoidCallback? onAncestorEscape;
  final double? textScale;
  final TargetPlatform? platform;

  @override
  Widget build(BuildContext context) {
    Widget body = child;
    if (onAncestorEscape != null) {
      body = CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.escape): onAncestorEscape!,
        },
        child: body,
      );
    }
    Widget home = Scaffold(body: body);
    if (repaintKey != null) {
      home = RepaintBoundary(key: repaintKey, child: home);
    }
    final baseTheme = AppTheme.build(
      seedColor: AppTheme.defaultSeedColor,
      brightness: Brightness.dark,
    );
    return BlocProvider<DistingCubit>.value(
      value: cubit,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: platform == null
            ? baseTheme
            : baseTheme.copyWith(platform: platform),
        home: home,
        builder: textScale == null
            ? null
            : (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: TextScaler.linear(textScale!)),
                child: child!,
              ),
      ),
    );
  }
}

Future<void> _loadMaterialFontsForCapture() async {
  final artifactsDir = File(Platform.resolvedExecutable).parent.parent.parent;
  final materialFontsDir = '${artifactsDir.path}/material_fonts';
  final dir = Directory(materialFontsDir);
  if (!dir.existsSync()) return;
  final loader = FontLoader('Roboto');
  for (final name in const [
    'Roboto-Regular.ttf',
    'Roboto-Medium.ttf',
    'Roboto-Bold.ttf',
    'Roboto-Italic.ttf',
  ]) {
    final file = File('$materialFontsDir/$name');
    if (file.existsSync()) {
      final bytes = await file.readAsBytes();
      loader.addFont(Future.value(ByteData.sublistView(bytes)));
    }
  }
  await loader.load();
  final iconsFile = File('$materialFontsDir/MaterialIcons-Regular.otf');
  if (iconsFile.existsSync()) {
    final iconsLoader = FontLoader('MaterialIcons');
    iconsLoader.addFont(
      Future.value(ByteData.sublistView(await iconsFile.readAsBytes())),
    );
    await iconsLoader.load();
  }
  final sfnsFile = File('/System/Library/Fonts/SFNS.ttf');
  final sfnsItalicFile = File('/System/Library/Fonts/SFNSItalic.ttf');
  if (sfnsFile.existsSync()) {
    final sfBytes = await sfnsFile.readAsBytes();
    final sfItalicBytes = sfnsItalicFile.existsSync()
        ? await sfnsItalicFile.readAsBytes()
        : null;
    for (final family in const [
      'CupertinoSystemText',
      'CupertinoSystemDisplay',
      '.AppleSystemUIFont',
    ]) {
      final sfLoader = FontLoader(family);
      sfLoader.addFont(Future.value(ByteData.sublistView(sfBytes)));
      if (sfItalicBytes != null) {
        sfLoader.addFont(Future.value(ByteData.sublistView(sfItalicBytes)));
      }
      await sfLoader.load();
    }
  }
}

Future<void> _maybeCaptureScreenshot(
  WidgetTester tester,
  GlobalKey repaintKey,
  String filename,
) async {
  final dirPath = Platform.environment['MIXER_CAPTURE_DIR'];
  if (dirPath == null || dirPath.isEmpty) return;
  final boundary =
      repaintKey.currentContext?.findRenderObject() as RenderRepaintBoundary?;
  if (boundary == null) return;
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2.0);
    try {
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      if (byteData == null) return;
      final dir = Directory(dirPath);
      if (!dir.existsSync()) dir.createSync(recursive: true);
      File('$dirPath/$filename').writeAsBytesSync(
        byteData.buffer.asUint8List(
          byteData.offsetInBytes,
          byteData.lengthInBytes,
        ),
        flush: true,
      );
    } finally {
      image.dispose();
    }
  });
}

void _maybeRecordGeometryReceipt({
  required String viewportLabel,
  required Size viewportSize,
  required Map<String, Rect> monoRects,
  required Map<String, Rect> stereoRects,
  required Map<String, double> deltas,
}) {
  final dirPath = Platform.environment['MIXER_CAPTURE_DIR'];
  if (dirPath == null || dirPath.isEmpty) return;
  final dir = Directory(dirPath);
  if (!dir.existsSync()) dir.createSync(recursive: true);
  final file = File('$dirPath/geometry_receipt.json');
  Map<String, dynamic> existing = {};
  if (file.existsSync()) {
    existing = Map<String, dynamic>.from(
      jsonDecode(file.readAsStringSync()) as Map,
    );
  }
  Map<String, dynamic> serializeRects(Map<String, Rect> rects) => {
    for (final entry in rects.entries)
      entry.key: {
        'left': double.parse(entry.value.left.toStringAsFixed(2)),
        'top': double.parse(entry.value.top.toStringAsFixed(2)),
        'width': double.parse(entry.value.width.toStringAsFixed(2)),
        'height': double.parse(entry.value.height.toStringAsFixed(2)),
      },
  };
  existing[viewportLabel] = {
    'viewport': {'width': viewportSize.width, 'height': viewportSize.height},
    'deltas_logical_px': deltas,
    'mono_rects': serializeRects(monoRects),
    'stereo_rects': serializeRects(stereoRects),
  };
  file.writeAsStringSync(
    const JsonEncoder.withIndent('  ').convert(existing),
    flush: true,
  );
}

void _maybeRecordAuxReceipt(String key, Map<String, Object?> payload) {
  final dirPath = Platform.environment['MIXER_CAPTURE_DIR'];
  if (dirPath == null || dirPath.isEmpty) return;
  final dir = Directory(dirPath);
  if (!dir.existsSync()) dir.createSync(recursive: true);
  final file = File('$dirPath/verification_receipt.json');
  Map<String, dynamic> existing = {};
  if (file.existsSync()) {
    existing = Map<String, dynamic>.from(
      jsonDecode(file.readAsStringSync()) as Map,
    );
  }
  existing[key] = payload;
  file.writeAsStringSync(
    const JsonEncoder.withIndent('  ').convert(existing),
    flush: true,
  );
}
