import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nt_helper/algorithm_controller/algorithm_controller.dart';
import 'package:nt_helper/cubit/disting_cubit.dart';
import 'package:nt_helper/domain/disting_nt_sysex.dart';
import 'package:nt_helper/domain/i_disting_midi_manager.dart';
import 'package:nt_helper/models/device_io_profile.dart';
import 'package:nt_helper/models/firmware_version.dart';
import 'package:nt_helper/ui/widgets/algorithm_controller/algorithm_controller_canvas_input.dart';
import 'package:nt_helper/ui/widgets/algorithm_controller/algorithm_controller_section_controller.dart';
import 'package:nt_helper/ui/widgets/algorithm_controller/lua_algorithm_controller_view.dart';
import 'package:nt_helper/ui/widgets/algorithm_controller/mixer_top_strip_view.dart';
import 'package:nt_helper/ui/widgets/routing/bus_picker_dialog.dart';
import 'package:nt_helper/ui/widgets/routing/bus_selection_field.dart';
import 'package:nt_helper/ui/widgets/routing/bus_selection_model.dart';
import 'package:nt_helper/util/ui_helpers.dart';

class _MockDistingCubit extends Mock implements DistingCubit {}

class _MockMidiManager extends Mock implements IDistingMidiManager {}

typedef _RecordedWrite = ({int parameterNumber, int value, bool changing});

late Map<String, dynamic> _metadataByGuid;
late List<String> _canonicalUnits;
late String _monoSource;
late String _stereoSource;

int _paramNumber(Slot slot, String name) =>
    slot.parameters.firstWhere((p) => p.name == name).parameterNumber;

Slot _buildMixerSlot({
  required String guid,
  int slotIndex = 0,
  int channels = 4,
  int sends = 2,
  Map<String, int> valueOverrides = const {},
  Map<String, int> defaultOverrides = const {},
  Set<String> disabledNames = const {},
  Map<String, String> nameOverrides = const {},
}) {
  final isStereo = guid == 'mix2';
  final meta = _metadataByGuid[guid] as Map<String, dynamic>;
  final rawName = meta['name'] as String;

  final parameters = <ParameterInfo>[];
  final values = <ParameterValue>[];
  final enums = <ParameterEnumStrings>[];
  final valueStrings = <ParameterValueString>[];
  final pages = <ParameterPage>[];

  int nextNum = 0;

  int addParam({
    required String name,
    required int min,
    required int max,
    required int defaultValue,
    required int unit,
    required int powerOfTen,
    int ioFlags = 0,
    List<String> enumValues = const [],
    String? stringValue,
  }) {
    final number = nextNum++;
    final effectiveDefault = defaultOverrides[name] ?? defaultValue;
    final rawVal = valueOverrides[name] ?? effectiveDefault;
    final disabled = disabledNames.contains(name);
    parameters.add(
      ParameterInfo(
        algorithmIndex: slotIndex,
        parameterNumber: number,
        min: min,
        max: max,
        defaultValue: effectiveDefault,
        unit: unit,
        name: name,
        powerOfTen: powerOfTen,
        ioFlags: ioFlags,
      ),
    );
    values.add(
      ParameterValue(
        algorithmIndex: slotIndex,
        parameterNumber: number,
        value: rawVal,
        isDisabled: disabled,
      ),
    );
    enums.add(
      ParameterEnumStrings(
        algorithmIndex: slotIndex,
        parameterNumber: number,
        values: enumValues,
      ),
    );
    valueStrings.add(
      ParameterValueString(
        algorithmIndex: slotIndex,
        parameterNumber: number,
        value: stringValue ?? '',
      ),
    );
    return number;
  }

  // Parameter 0: Bypass
  addParam(
    name: 'Bypass',
    min: 0,
    max: 1,
    defaultValue: 0,
    unit: 1,
    powerOfTen: 0,
    enumValues: const ['Off', 'On'],
  );

  // Main mix parameters (matching full_metadata.json for mix1 & mix2).
  final mainPageParams = <int>[];
  if (isStereo) {
    mainPageParams.add(
      addParam(
        name: 'Left output',
        min: 0,
        max: 64,
        defaultValue: 13,
        unit: 0,
        powerOfTen: 0,
        ioFlags: 6,
      ),
    );
    mainPageParams.add(
      addParam(
        name: 'Right output',
        min: 0,
        max: 64,
        defaultValue: 14,
        unit: 0,
        powerOfTen: 0,
        ioFlags: 6,
      ),
    );
  } else {
    mainPageParams.add(
      addParam(
        name: 'Output',
        min: 0,
        max: 64,
        defaultValue: 13,
        unit: 0,
        powerOfTen: 0,
        ioFlags: 6,
      ),
    );
    mainPageParams.add(
      addParam(
        name: 'Duplicate output',
        min: 0,
        max: 64,
        defaultValue: 0,
        unit: 0,
        powerOfTen: 0,
        ioFlags: 6,
      ),
    );
  }
  mainPageParams.add(
    addParam(
      name: 'Output gain',
      min: -700,
      max: 60,
      defaultValue: 0,
      unit: 3,
      powerOfTen: -1,
    ),
  );
  mainPageParams.add(
    addParam(
      name: 'Output mode',
      min: 0,
      max: 1,
      defaultValue: 0,
      unit: 1,
      powerOfTen: 0,
      ioFlags: 8,
      enumValues: const ['Add', 'Replace'],
    ),
  );
  pages.add(ParameterPage(name: 'Main', parameters: mainPageParams));

  // Send config pages.
  for (var s = 1; s <= sends; s++) {
    final sendParams = <int>[];
    sendParams.add(
      addParam(
        name: '$s:Destination',
        min: 1,
        max: 64,
        defaultValue: 20 + s,
        unit: 0,
        powerOfTen: 0,
        ioFlags: 6,
      ),
    );
    sendParams.add(
      addParam(
        name: '$s:Pre/post',
        min: 0,
        max: 1,
        defaultValue: 1,
        unit: 1,
        powerOfTen: 0,
        enumValues: const ['Pre-fade', 'Post-fade'],
      ),
    );
    if (isStereo) {
      sendParams.add(
        addParam(
          name: '$s:Width',
          min: 0,
          max: 1,
          defaultValue: 0,
          unit: 1,
          powerOfTen: 0,
          enumValues: const ['Mono', 'Stereo'],
        ),
      );
    }
    sendParams.add(
      addParam(
        name: '$s:Output mode',
        min: 0,
        max: 1,
        defaultValue: 0,
        unit: 1,
        powerOfTen: 0,
        ioFlags: 8,
        enumValues: const ['Add', 'Replace'],
      ),
    );
    pages.add(ParameterPage(name: 'Send $s', parameters: sendParams));
  }

  // Channel pages.
  for (var ch = 1; ch <= channels; ch++) {
    final chParams = <int>[];
    if (isStereo) {
      chParams.add(
        addParam(
          name: '$ch:Input left/mono',
          min: 0,
          max: 64,
          defaultValue: ch * 2 - 1,
          unit: 0,
          powerOfTen: 0,
          ioFlags: 5,
        ),
      );
      chParams.add(
        addParam(
          name: '$ch:Input right',
          min: 0,
          max: 64,
          defaultValue: ch * 2,
          unit: 0,
          powerOfTen: 0,
          ioFlags: 5,
        ),
      );
    } else {
      chParams.add(
        addParam(
          name: '$ch:Input',
          min: 0,
          max: 64,
          defaultValue: ch,
          unit: 0,
          powerOfTen: 0,
          ioFlags: 5,
        ),
      );
    }
    chParams.add(
      addParam(
        name: '$ch:Gain',
        min: -700,
        max: 60,
        defaultValue: -700,
        unit: 3,
        powerOfTen: -1,
      ),
    );
    if (isStereo) {
      chParams.add(
        addParam(
          name: '$ch:Pan',
          min: -100,
          max: 100,
          defaultValue: 0,
          unit: 4,
          powerOfTen: 0,
        ),
      );
    }
    chParams.add(
      addParam(
        name: '$ch:Mute',
        min: 0,
        max: 1,
        defaultValue: 0,
        unit: 1,
        powerOfTen: 0,
        enumValues: const ['Off', 'On'],
      ),
    );
    chParams.add(
      addParam(
        name: '$ch:Solo',
        min: 0,
        max: 1,
        defaultValue: 0,
        unit: 1,
        powerOfTen: 0,
        enumValues: const ['Off', 'On'],
      ),
    );
    chParams.add(
      addParam(
        name: '$ch:Name',
        min: 0,
        max: 0,
        defaultValue: 0,
        unit: 18,
        powerOfTen: 0,
        stringValue: nameOverrides['$ch:Name'] ?? '',
      ),
    );
    for (var s = 1; s <= sends; s++) {
      chParams.add(
        addParam(
          name: '$ch:$s:Send gain',
          min: -700,
          max: 60,
          defaultValue: -700,
          unit: 3,
          powerOfTen: -1,
        ),
      );
    }
    pages.add(ParameterPage(name: 'Channel $ch', parameters: chParams));
  }

  return Slot(
    algorithm: Algorithm(
      algorithmIndex: slotIndex,
      guid: guid,
      name: rawName,
      specifications: [channels, sends],
    ),
    routing: RoutingInfo(algorithmIndex: slotIndex, routingInfo: const []),
    pages: ParameterPages(algorithmIndex: slotIndex, pages: pages),
    parameters: parameters,
    values: values,
    enums: enums,
    mappings: const [],
    valueStrings: valueStrings,
  );
}

Future<void> _mouseDoubleClick(WidgetTester tester, Offset position) async {
  final first = await tester.startGesture(
    position,
    kind: PointerDeviceKind.mouse,
  );
  await first.up();
  await tester.pump(const Duration(milliseconds: 40));
  final second = await tester.startGesture(
    position,
    kind: PointerDeviceKind.mouse,
  );
  await second.up();
  await tester.pump();
}

Future<void> _mouseSingleClick(WidgetTester tester, Offset position) async {
  final gesture = await tester.startGesture(
    position,
    kind: PointerDeviceKind.mouse,
  );
  await gesture.up();
  await tester.pump();
}

void main() {
  setUpAll(() {
    final metadataJson = jsonDecode(
      File('assets/metadata/full_metadata.json').readAsStringSync(),
    ) as Map<String, dynamic>;
    final tables = metadataJson['tables'] as Map<String, dynamic>;
    final metadataCache = tables['metadataCache'] as List<dynamic>? ?? const [];
    final unitCacheEntry = metadataCache
        .cast<Map<String, dynamic>>()
        .firstWhere(
          (entry) => entry['cacheKey'] == 'unit_strings_ordered_list',
        );
    _canonicalUnits = (jsonDecode(
      unitCacheEntry['cacheValue'] as String,
    ) as List<dynamic>).cast<String>();
    _metadataByGuid = {
      for (final algo in (tables['algorithms'] as List<dynamic>))
        (algo as Map<String, dynamic>)['guid'] as String: algo,
    };
    _monoSource = File('assets/algorithm_controllers/mixer_mono.lua')
        .readAsStringSync();
    _stereoSource = File('assets/algorithm_controllers/mixer_stereo.lua')
        .readAsStringSync();
  });

  (_MockDistingCubit, List<_RecordedWrite>) buildCubit({
    required Slot slot,
    DistingState? state,
  }) {
    final cubit = _MockDistingCubit();
    final writes = <_RecordedWrite>[];
    final manager = _MockMidiManager();
    final effectiveState =
        state ??
        DistingState.synchronized(
          disting: manager,
          distingVersion: '1.19.0',
          firmwareVersion: FirmwareVersion('1.19.0'),
          presetName: 'Mixer Test',
          algorithms: const [],
          slots: [slot],
          unitStrings: _canonicalUnits,
          deviceIoProfile: DeviceIoProfile.distingExtended,
        );
    when(() => cubit.state).thenReturn(effectiveState);
    when(() => cubit.stream).thenAnswer((_) => const Stream.empty());
    when(() => cubit.isClosed).thenReturn(false);
    when(
      () => cubit.updateParameterValue(
        algorithmIndex: any(named: 'algorithmIndex'),
        parameterNumber: any(named: 'parameterNumber'),
        value: any(named: 'value'),
        userIsChangingTheValue: any(named: 'userIsChangingTheValue'),
      ),
    ).thenAnswer((invocation) async {
      writes.add((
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
    ).thenAnswer((_) async {});
    return (cubit, writes);
  }

  Widget buildApp({
    required _MockDistingCubit cubit,
    required Slot slot,
    required AlgorithmControllerSectionController sections,
    Brightness brightness = Brightness.dark,
    double textScale = 1.0,
  }) {
    final guid = slot.algorithm.guid;
    final definition = AlgorithmControllerRegistry.bundled.findForGuid(guid)!;
    return BlocProvider<DistingCubit>.value(
      value: cubit,
      child: MaterialApp(
        theme: ThemeData(useMaterial3: true, brightness: brightness),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: Scaffold(
          body: LuaAlgorithmControllerView(
            definition: definition,
            slot: slot,
            slotIndex: slot.algorithm.algorithmIndex,
            units: _canonicalUnits,
            sectionController: sections,
            sourceLoader: (_) async =>
                guid == 'mix2' ? _stereoSource : _monoSource,
          ),
        ),
      ),
    );
  }

  group('Ticket 358ca82f: Mixer double-click reset to declared default', () {
    testWidgets(
      'Stereo and Mono reset Pan, Channel Gain, Send level, and Main Gain to each parameter declared default; repeat at default is no-op; normal click/drag preserved',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1100, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        // Canonical mix2 defaults: Pan=0, Ch Gain=-700, Send=-700, Main Gain=0.
        final stereoSlot = _buildMixerSlot(
          guid: 'mix2',
          channels: 2,
          sends: 1,
          valueOverrides: const {
            '1:Gain': -120,
            '1:Pan': 45,
            '1:1:Send gain': -60,
            'Output gain': -80,
          },
        );
        final (cubit, writes) = buildCubit(slot: stereoSlot);
        final sections = AlgorithmControllerSectionController(
          initiallyCollapsed: false,
        );
        addTearDown(sections.dispose);

        await tester.pumpWidget(
          buildApp(cubit: cubit, slot: stereoSlot, sections: sections),
        );
        await tester.pumpAndSettle();

        // Single click on Channel 1 Gain does NOT write.
        final ch1GainRect = tester.getRect(
          find.byKey(const ValueKey('mixer-top-strip:channel:1:gain:control')),
        );
        await _mouseSingleClick(tester, ch1GainRect.center);
        expect(writes, isEmpty);

        // Wait past double-tap timeout, then normal vertical drag writes.
        await tester.pump(const Duration(milliseconds: 400));
        final drag = await tester.startGesture(
          ch1GainRect.center,
          kind: PointerDeviceKind.mouse,
        );
        await drag.moveTo(ch1GainRect.center + const Offset(0, -24));
        await tester.pump();
        await drag.up();
        await tester.pump();
        expect(writes, isNotEmpty);
        expect(
          writes.every(
            (w) => w.parameterNumber == _paramNumber(stereoSlot, '1:Gain'),
          ),
          isTrue,
        );
        writes.clear();

        // Double-click Channel 1 Gain -> exactly one write to declared default (-700).
        await _mouseDoubleClick(tester, ch1GainRect.center);
        expect(writes, hasLength(1));
        expect(
          writes.single.parameterNumber,
          _paramNumber(stereoSlot, '1:Gain'),
        );
        expect(writes.single.value, -700);
        expect(writes.single.changing, isFalse);

        // Dec 1 Item 6: Double-click while at true -70 dB floor (-700) writes 0 dB ONCE!
        writes.clear();
        await _mouseDoubleClick(tester, ch1GainRect.center);
        expect(writes, hasLength(1));
        expect(
          writes.single.parameterNumber,
          _paramNumber(stereoSlot, '1:Gain'),
        );
        expect(writes.single.value, 0);
        expect(writes.single.changing, isFalse);

        // Double-click Channel 1 Pan -> declared default (0 = Center).
        writes.clear();
        final panRect = tester.getRect(
          find.byKey(const ValueKey('mixer-top-strip:channel:1:pan:control')),
        );
        await _mouseDoubleClick(tester, panRect.center);
        expect(writes, hasLength(1));
        expect(
          writes.single.parameterNumber,
          _paramNumber(stereoSlot, '1:Pan'),
        );
        expect(writes.single.value, 0);
        expect(writes.single.changing, isFalse);

        // Double-click Channel 1 Send 1 (at -60) -> declared default (-700),
        // then double-click at true floor (-700) -> 0 dB ONCE!
        writes.clear();
        final sendRect = tester.getRect(
          find.byKey(
            const ValueKey('mixer-top-strip:channel:1:send:1:control'),
          ),
        );
        await _mouseDoubleClick(tester, sendRect.center);
        expect(writes, hasLength(1));
        expect(
          writes.single.parameterNumber,
          _paramNumber(stereoSlot, '1:1:Send gain'),
        );
        expect(writes.single.value, -700);
        expect(writes.single.changing, isFalse);

        writes.clear();
        await _mouseDoubleClick(tester, sendRect.center);
        expect(writes, hasLength(1));
        expect(
          writes.single.parameterNumber,
          _paramNumber(stereoSlot, '1:1:Send gain'),
        );
        expect(writes.single.value, 0);
        expect(writes.single.changing, isFalse);

        // Double-click Main Gain -> declared default (0 = 0.0 dB), repeat at 0 -> no-op.
        writes.clear();
        final mainGainRect = tester.getRect(
          find.byKey(const ValueKey('mixer-top-strip:main:gain:control')),
        );
        await _mouseDoubleClick(tester, mainGainRect.center);
        expect(writes, hasLength(1));
        expect(
          writes.single.parameterNumber,
          _paramNumber(stereoSlot, 'Output gain'),
        );
        expect(writes.single.value, 0);
        expect(writes.single.changing, isFalse);

        writes.clear();
        await _mouseDoubleClick(tester, mainGainRect.center);
        expect(writes, isEmpty);

        // Mono Mixer (mix1) positive reset across Channel Gain, Send level, and
        // Main Gain using non-unity declared defaults (repeat at default = no-op).
        final monoSlot = _buildMixerSlot(
          guid: 'mix1',
          channels: 2,
          sends: 1,
          defaultOverrides: const {
            '1:Gain': -95,
            '1:1:Send gain': -45,
            'Output gain': -15,
          },
          valueOverrides: const {
            '1:Gain': 0,
            '1:1:Send gain': 0,
            'Output gain': 0,
          },
        );
        final (monoCubit, monoWrites) = buildCubit(slot: monoSlot);
        final monoSections = AlgorithmControllerSectionController(
          initiallyCollapsed: false,
        );
        addTearDown(monoSections.dispose);
        await tester.pumpWidget(
          buildApp(cubit: monoCubit, slot: monoSlot, sections: monoSections),
        );
        await tester.pumpAndSettle();

        for (final (key, paramName, expectedDefault) in const [
          ('mixer-top-strip:channel:1:gain:control', '1:Gain', -95),
          ('mixer-top-strip:channel:1:send:1:control', '1:1:Send gain', -45),
          ('mixer-top-strip:main:gain:control', 'Output gain', -15),
        ]) {
          monoWrites.clear();
          final rect = tester.getRect(find.byKey(ValueKey(key)));
          await _mouseDoubleClick(tester, rect.center);
          expect(monoWrites, hasLength(1));
          expect(
            monoWrites.single.parameterNumber,
            _paramNumber(monoSlot, paramName),
          );
          expect(monoWrites.single.value, expectedDefault);
          expect(monoWrites.single.changing, isFalse);

          // Repeat at declared default -> zero writes.
          monoWrites.clear();
          await _mouseDoubleClick(tester, rect.center);
          expect(monoWrites, isEmpty);
        }
      },
    );

    testWidgets(
      'Differing non-unity declared defaults reset to each parameter own defaultValue (proves no hardcoded 0 dB / -inf)',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1100, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final customSlot = _buildMixerSlot(
          guid: 'mix2',
          channels: 2,
          sends: 1,
          defaultOverrides: const {
            '1:Gain': -120, // -12.0 dB (non-unity, non-min)
            '1:Pan': 25, // R 25% (non-center)
            '1:1:Send gain': -60, // -6.0 dB
            'Output gain': -30, // -3.0 dB
          },
          valueOverrides: const {
            '1:Gain':
                0, // currently at 0 dB — must reset to -120, NOT -700 or 0!
            '1:Pan': 0, // currently at Center — must reset to +25!
            '1:1:Send gain': 0, // currently at 0 dB — must reset to -60!
            'Output gain': 0, // currently at 0 dB — must reset to -30!
          },
        );
        final (cubit, writes) = buildCubit(slot: customSlot);
        final sections = AlgorithmControllerSectionController(
          initiallyCollapsed: false,
        );
        addTearDown(sections.dispose);

        await tester.pumpWidget(
          buildApp(cubit: cubit, slot: customSlot, sections: sections),
        );
        await tester.pumpAndSettle();

        for (final (key, paramName, expectedDefault) in const [
          ('mixer-top-strip:channel:1:gain:control', '1:Gain', -120),
          ('mixer-top-strip:channel:1:pan:control', '1:Pan', 25),
          ('mixer-top-strip:channel:1:send:1:control', '1:1:Send gain', -60),
          ('mixer-top-strip:main:gain:control', 'Output gain', -30),
        ]) {
          writes.clear();
          final rect = tester.getRect(find.byKey(ValueKey(key)));
          await _mouseDoubleClick(tester, rect.center);
          expect(
            writes,
            hasLength(1),
            reason: '$paramName must emit one reset write',
          );
          expect(
            writes.single.parameterNumber,
            _paramNumber(customSlot, paramName),
          );
          expect(
            writes.single.value,
            expectedDefault,
            reason: '$paramName must reset to its own declared defaultValue',
          );
          expect(writes.single.changing, isFalse);
        }
      },
    );

    testWidgets(
      'Zero writes on out-of-range default, disabled parameter, or stale/replaced slot',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1100, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final edgeSlot = _buildMixerSlot(
          guid: 'mix1',
          channels: 2,
          sends: 1,
          defaultOverrides: const {
            '1:Gain': 9999, // invalid out-of-range default
          },
          valueOverrides: const {
            '1:Gain': -100,
            '2:Gain': -100,
            'Output gain': -50,
          },
          disabledNames: const {'2:Gain'},
        );
        final (cubit, writes) = buildCubit(slot: edgeSlot);
        final sections = AlgorithmControllerSectionController(
          initiallyCollapsed: false,
        );
        addTearDown(sections.dispose);

        await tester.pumpWidget(
          buildApp(cubit: cubit, slot: edgeSlot, sections: sections),
        );
        await tester.pumpAndSettle();

        // Out-of-range default on Channel 1 Gain -> zero writes.
        await _mouseDoubleClick(
          tester,
          tester
              .getRect(
                find.byKey(
                  const ValueKey('mixer-top-strip:channel:1:gain:control'),
                ),
              )
              .center,
        );
        expect(writes, isEmpty);

        // Disabled Channel 2 Gain -> zero writes.
        await _mouseDoubleClick(
          tester,
          tester
              .getRect(
                find.byKey(
                  const ValueKey('mixer-top-strip:channel:2:gain:control'),
                ),
              )
              .center,
        );
        expect(writes, isEmpty);

        // Replace live slot in cubit without rebuilding widget -> stale slot emits zero writes.
        final replacementSlot = _buildMixerSlot(
          guid: 'mix2',
          channels: 2,
          sends: 1,
        );
        final manager = _MockMidiManager();
        when(() => cubit.state).thenReturn(
          DistingState.synchronized(
            disting: manager,
            distingVersion: '1.19.0',
            firmwareVersion: FirmwareVersion('1.19.0'),
            presetName: 'Replaced',
            algorithms: const [],
            slots: [replacementSlot],
            unitStrings: _canonicalUnits,
            deviceIoProfile: DeviceIoProfile.distingExtended,
          ),
        );
        await _mouseDoubleClick(
          tester,
          tester
              .getRect(
                find.byKey(const ValueKey('mixer-top-strip:main:gain:control')),
              )
              .center,
        );
        expect(writes, isEmpty);
      },
    );
  });

  group('Dec 1 Os feedback: Main rightmost, -∞ floor display, floor->0 dB double-click, no collapsible channel sections', () {
    testWidgets(
      'Main vertical peer fader sits at the right/end of Mono & Stereo banks across compact (overflowing) and wide viewports; channel order, alignment, Stereo-only pan, routing placement, and horizontal scroll reachability to final Main and back are preserved',
      (tester) async {
        for (final guid in const ['mix1', 'mix2']) {
          for (final size in const [Size(360, 820), Size(1100, 900)]) {
            await tester.binding.setSurfaceSize(size);
            // 4 channels guarantees horizontal overflow on 360px compact viewport.
            final slot = _buildMixerSlot(
              guid: guid,
              channels: 4,
              sends: 2,
              nameOverrides: const {'1:Name': 'Kick', '2:Name': 'Snare'},
            );
            final (cubit, _) = buildCubit(slot: slot);
            final sections = AlgorithmControllerSectionController(
              initiallyCollapsed: false,
            );

            await tester.pumpWidget(
              buildApp(cubit: cubit, slot: slot, sections: sections),
            );
            await tester.pumpAndSettle();

            final scrollFinder = find.byKey(
              const ValueKey('mixer-top-strip:scroll'),
            );
            final viewportRect = tester.getRect(scrollFinder);
            final scrollView = tester.widget<SingleChildScrollView>(
              scrollFinder,
            );
            expect(
              scrollView.controller!.offset,
              0.0,
              reason: '$guid $size: starts at initial horizontal scroll 0.0',
            );

            final ch1StripRect = tester.getRect(
              find.byKey(const ValueKey('mixer-top-strip:channel:1')),
            );
            final ch2StripRect = tester.getRect(
              find.byKey(const ValueKey('mixer-top-strip:channel:2')),
            );
            final ch4StripRect = tester.getRect(
              find.byKey(const ValueKey('mixer-top-strip:channel:4')),
            );
            final mainStripRectInitial = tester.getRect(
              find.byKey(const ValueKey('mixer-top-strip:main')),
            );
            // Channel order 1 -> 2 -> ... -> 4 -> Main (rightmost/end).
            expect(
              ch1StripRect.left,
              greaterThanOrEqualTo(viewportRect.left - 0.5),
              reason: '$guid $size: Channel 1 starts at left edge',
            );
            expect(
              ch1StripRect.right,
              lessThanOrEqualTo(ch2StripRect.left + 0.5),
              reason: '$guid $size: Channel order 1 -> 2 preserved',
            );
            expect(
              ch4StripRect.right,
              lessThanOrEqualTo(mainStripRectInitial.left + 0.5),
              reason:
                  '$guid $size: Main sits at the right/end after final Channel 4',
            );

            final ch1Rail = tester.getRect(
              find.byKey(const ValueKey('mixer-top-strip:channel:1:gain:rail')),
            );
            final mainRail = tester.getRect(
              find.byKey(const ValueKey('mixer-top-strip:main:gain:rail')),
            );
            expect(
              (ch1Rail.top - mainRail.top).abs(),
              lessThanOrEqualTo(0.5),
              reason:
                  '$guid $size: Main fader top must align with channel faders',
            );
            expect(
              (ch1Rail.height - mainRail.height).abs(),
              lessThanOrEqualTo(0.5),
              reason:
                  '$guid $size: Main fader height must match channel faders',
            );
            expect(
              mainRail.left,
              greaterThan(ch4StripRect.left),
              reason: '$guid $size: Main fader sits to the right of Channel 4',
            );

            if (size.width <= 400) {
              expect(
                scrollView.controller!.position.maxScrollExtent,
                greaterThan(0.0),
                reason:
                    '$guid $size: compact 4-channel bank overflows horizontally',
              );
              // Scroll horizontally to the end -> rightmost Main strip becomes fully visible.
              scrollView.controller!.jumpTo(
                scrollView.controller!.position.maxScrollExtent,
              );
              await tester.pumpAndSettle();
              final scrolledMainRect = tester.getRect(
                find.byKey(const ValueKey('mixer-top-strip:main')),
              );
              expect(
                scrolledMainRect.left,
                greaterThanOrEqualTo(viewportRect.left - 0.5),
                reason: '$guid $size: Main reachable on compact scroll to end',
              );
              expect(
                scrolledMainRect.right,
                lessThanOrEqualTo(viewportRect.right + 0.5),
                reason: '$guid $size: Main fits inside viewport at end scroll',
              );
              // Scroll back to 0 -> Channel 1 controls remain reachable.
              scrollView.controller!.jumpTo(0.0);
              await tester.pumpAndSettle();
              final ch1Returned = tester.getRect(
                find.byKey(const ValueKey('mixer-top-strip:channel:1')),
              );
              expect(
                ch1Returned.left,
                greaterThanOrEqualTo(viewportRect.left - 0.5),
              );
            } else {
              // Wide viewport shows all channels AND rightmost Main without clipping.
              expect(
                mainStripRectInitial.right,
                lessThanOrEqualTo(viewportRect.right + 0.5),
              );
            }

            // Channel routing sits directly below editable name and above sends/pan/gain.
            final nameRect = tester.getRect(
              find.byKey(const ValueKey('mixer-top-strip:channel:1:name')),
            );
            final routingRect = tester.getRect(
              find.byKey(const ValueKey('mixer-top-strip:channel:1:routing')),
            );
            final send1Rect = tester.getRect(
              find.byKey(const ValueKey('mixer-top-strip:channel:1:send:1')),
            );
            expect(
              routingRect.top,
              greaterThanOrEqualTo(nameRect.bottom - 1.0),
            );
            expect(routingRect.bottom, lessThanOrEqualTo(send1Rect.top + 1.0));

            // Stereo-only pan preserved on channels; NEVER on Main.
            if (guid == 'mix1') {
              expect(
                find.byKey(
                  const ValueKey('mixer-top-strip:channel:1:pan:control'),
                ),
                findsNothing,
              );
            } else {
              expect(
                find.byKey(
                  const ValueKey('mixer-top-strip:channel:1:pan:control'),
                ),
                findsOneWidget,
              );
            }
            expect(
              find.descendant(
                of: find.byKey(const ValueKey('mixer-top-strip:main')),
                matching: find.text('Pan'),
              ),
              findsNothing,
            );
            expect(tester.takeException(), isNull);
            sections.dispose();
          }
        }
        await tester.binding.setSurfaceSize(null);
      },
    );

    testWidgets(
      'Custom Mixer renders true -70 dB floor (-700 at p10 -1 dB) as −∞ for channel, main, and send levels without mutating state; keeps near-floor (-69.9 dB), -70 raw (-7.0 dB), non-dB, inline finite edit (-70.0), generic formatters, and accessible semantics',
      (tester) async {
        final semanticsHandle = tester.ensureSemantics();
        await tester.binding.setSurfaceSize(const Size(1100, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        try {
          for (final guid in const ['mix1', 'mix2']) {
            final slot = _buildMixerSlot(
              guid: guid,
              channels: 3,
              sends: 2,
              valueOverrides: const {
                '1:Gain': -700, // true -70 dB floor -> −∞
                '2:Gain': -699, // near floor -> -69.9 dB
                '3:Gain': -70, // -7.0 dB (NOT -70 dB floor!)
                'Output gain': -700, // main at true floor -> −∞
                '1:1:Send gain': -700, // send at true floor -> −∞
                '1:2:Send gain': -699, // send near floor -> -69.9 dB
                '2:1:Send gain': -70, // send at -7.0 dB
              },
            );
            final (cubit, writes) = buildCubit(slot: slot);
            final sections = AlgorithmControllerSectionController(
              initiallyCollapsed: false,
            );

            await tester.pumpWidget(
              buildApp(cubit: cubit, slot: slot, sections: sections),
            );
            await tester.pumpAndSettle();

            // Presentation only — zero writes synthesized from formatting.
            expect(writes, isEmpty);

            // Channel 1 Gain (-700), Main Gain (-700), Send 1 (-700) render −∞.
            expect(
              find.descendant(
                of: find.byKey(
                  const ValueKey('mixer-top-strip:channel:1:gain:value'),
                ),
                matching: find.text('−∞'),
              ),
              findsOneWidget,
              reason: '$guid: Ch 1 Gain at -700 must display −∞',
            );
            expect(
              find.descendant(
                of: find.byKey(
                  const ValueKey('mixer-top-strip:main:gain:value'),
                ),
                matching: find.text('−∞'),
              ),
              findsOneWidget,
              reason: '$guid: Main Gain at -700 must display −∞',
            );
            expect(
              tester
                  .widget<Text>(
                    find.byKey(
                      const ValueKey(
                        'mixer-top-strip:channel:1:send:1:readout',
                      ),
                    ),
                  )
                  .data,
              '−∞',
              reason: '$guid: Ch 1 Send 1 at -700 must display −∞',
            );
            // Scale bottom tick at -700 renders −∞.
            expect(
              tester
                  .widget<Text>(
                    find.byKey(
                      const ValueKey(
                        'mixer-top-strip:channel:1:gain:tick:-700',
                      ),
                    ),
                  )
                  .data,
              '−∞',
            );
            expect(
              tester
                  .widget<Text>(
                    find.byKey(
                      const ValueKey('mixer-top-strip:main:gain:tick:-700'),
                    ),
                  )
                  .data,
              '−∞',
            );

            // Near-floor (-699) and -70 raw (-7.0 dB) remain finite!
            expect(
              find.descendant(
                of: find.byKey(
                  const ValueKey('mixer-top-strip:channel:2:gain:value'),
                ),
                matching: find.text('-69.9 dB'),
              ),
              findsOneWidget,
            );
            expect(
              find.descendant(
                of: find.byKey(
                  const ValueKey('mixer-top-strip:channel:3:gain:value'),
                ),
                matching: find.text('-7.0 dB'),
              ),
              findsOneWidget,
            );
            expect(
              tester
                  .widget<Text>(
                    find.byKey(
                      const ValueKey(
                        'mixer-top-strip:channel:1:send:2:readout',
                      ),
                    ),
                  )
                  .data,
              '-69.9 dB',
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
              '-7.0 dB',
            );

            // Accessible semantics use meaningful spoken representation.
            expect(
              tester
                  .getSemantics(
                    find.bySemanticsLabel('Edit Channel 1 Gain value'),
                  )
                  .value,
              'minus infinity dB',
            );
            expect(
              tester
                  .getSemantics(find.bySemanticsLabel('Edit Main Gain value'))
                  .value,
              'minus infinity dB',
            );
            expect(
              tester
                  .getSemantics(
                    find.byKey(
                      const ValueKey(
                        'algorithm-controller-canvas-target:mixer-ch-1-gain',
                      ),
                    ),
                  )
                  .value,
              contains('minus infinity dB'),
            );
            expect(
              tester
                  .getSemantics(
                    find.byKey(
                      const ValueKey(
                        'algorithm-controller-canvas-target:mixer-main-gain',
                      ),
                    ),
                  )
                  .value,
              contains('minus infinity dB'),
            );
            expect(
              tester
                  .getSemantics(
                    find.byKey(
                      const ValueKey(
                        'algorithm-controller-canvas-target:mixer-ch-1-send-1',
                      ),
                    ),
                  )
                  .value,
              contains('minus infinity dB'),
            );

            // Inline numeric edit opens with finite '-70.0', not '−∞'.
            await tester.tap(
              find.byKey(
                const ValueKey('mixer-top-strip:channel:1:gain:value'),
              ),
            );
            await tester.pump(const Duration(milliseconds: 40));
            await tester.tap(
              find.byKey(
                const ValueKey('mixer-top-strip:channel:1:gain:value'),
              ),
            );
            await tester.pumpAndSettle();
            final editable = tester.widget<EditableText>(
              find.byType(EditableText),
            );
            expect(editable.controller.text, '-70.0');
            expect(writes, isEmpty);

            // Generic/non-Mixer formatters stay untouched finite '-70.0 dB'.
            final ch1GainParam = _paramNumber(slot, '1:Gain');
            expect(
              formatCanvasParameterValue(
                slot: slot,
                parameterNumber: ch1GainParam,
                value: -700,
                units: _canonicalUnits,
              ),
              '-70.0 dB',
            );
            expect(
              formatWithUnit(
                -700,
                min: -700,
                max: 60,
                name: '1:Gain',
                unit: 'dB',
                powerOfTen: -1,
              ),
              '-70.0 dB',
            );

            // Non-dB parameter with min=-700 must NOT render −∞.
            final nonDbInfo = ParameterInfo(
              algorithmIndex: 0,
              parameterNumber: 99,
              min: -700,
              max: 60,
              defaultValue: -700,
              unit: 4, // '%'
              name: 'NonDb',
              powerOfTen: -1,
            );
            expect(
              isMixerLevelAtMinusInfinityFloor(
                info: nonDbInfo,
                value: -700,
                units: _canonicalUnits,
              ),
              isFalse,
            );
            // dB parameter with different floor (-120) must NOT render −∞.
            final otherFloorInfo = ParameterInfo(
              algorithmIndex: 0,
              parameterNumber: 100,
              min: -120,
              max: 120,
              defaultValue: 0,
              unit: 3, // 'dB'
              name: 'EqGain',
              powerOfTen: -1,
            );
            expect(
              isMixerLevelAtMinusInfinityFloor(
                info: otherFloorInfo,
                value: -120,
                units: _canonicalUnits,
              ),
              isFalse,
            );

            sections.dispose();
          }
        } finally {
          semanticsHandle.dispose();
        }
      },
    );

    testWidgets(
      'Double-click at true -70 dB floor writes 0 dB ONCE across Channel, Main, and Send faders in Mono & Stereo (even with non-unity defaults); near-floor (-699) resets to default; Pan, out-of-range 0 dB, missing/disabled/stale, and same-slot renamed duplicate-prefix channels stay fenced',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1100, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        for (final guid in const ['mix1', 'mix2']) {
          // Non-unity default fixture: at true floor (-700) -> 0 dB; at near-floor (-699) -> declared default!
          final slot = _buildMixerSlot(
            guid: guid,
            channels: 2,
            sends: 1,
            defaultOverrides: const {
              '1:Gain': -120,
              '2:Gain': -150,
              '1:1:Send gain': -80,
              '2:1:Send gain': -90,
              'Output gain': -40,
            },
            valueOverrides: const {
              '1:Gain': -700, // floor -> double-click writes 0
              '2:Gain': -699, // near floor -> double-click resets to -150
              '1:1:Send gain': -700, // floor -> double-click writes 0
              '2:1:Send gain': -699, // near floor -> double-click resets to -90
              'Output gain': -700, // floor -> double-click writes 0
            },
          );
          final (cubit, writes) = buildCubit(slot: slot);
          final sections = AlgorithmControllerSectionController(
            initiallyCollapsed: false,
          );
          await tester.pumpWidget(
            buildApp(cubit: cubit, slot: slot, sections: sections),
          );
          await tester.pumpAndSettle();

          for (final (key, paramName, expectedValue) in const [
            ('mixer-top-strip:channel:1:gain:control', '1:Gain', 0),
            ('mixer-top-strip:channel:2:gain:control', '2:Gain', -150),
            ('mixer-top-strip:channel:1:send:1:control', '1:1:Send gain', 0),
            ('mixer-top-strip:channel:2:send:1:control', '2:1:Send gain', -90),
            ('mixer-top-strip:main:gain:control', 'Output gain', 0),
          ]) {
            writes.clear();
            final rect = tester.getRect(find.byKey(ValueKey(key)));
            await _mouseDoubleClick(tester, rect.center);
            expect(
              writes,
              hasLength(1),
              reason: '$guid $paramName: must emit exactly one write',
            );
            expect(
              writes.single.parameterNumber,
              _paramNumber(slot, paramName),
              reason: '$guid $paramName: must target exact bound parameter ID',
            );
            expect(writes.single.value, expectedValue);
            expect(writes.single.changing, isFalse);
          }

          // After Ch 1 Gain jumped from -700 -> 0, another double-click uses non-floor default (-120).
          writes.clear();
          final ch1GainCenter = tester
              .getRect(
                find.byKey(
                  const ValueKey('mixer-top-strip:channel:1:gain:control'),
                ),
              )
              .center;
          await _mouseDoubleClick(tester, ch1GainCenter);
          expect(writes, hasLength(1));
          expect(writes.single.parameterNumber, _paramNumber(slot, '1:Gain'));
          expect(writes.single.value, -120);

          sections.dispose();
        }

        // Same-slot rename descriptor refresh with duplicate 4-char prefix ("Grov:") on Ch 1 & Ch 2:
        // stable Channel N page + parameter number binding keeps double-click at floor writing
        // ONLY to the exact channel parameter ID with zero cross-channel aliasing!
        final baseSlot = _buildMixerSlot(
          guid: 'mix2',
          channels: 2,
          sends: 1,
          valueOverrides: const {
            '1:Gain': -700,
            '2:Gain': -700,
            '1:1:Send gain': -700,
            '2:1:Send gain': -700,
          },
          nameOverrides: const {'1:Name': 'Grover', '2:Name': 'Groove'},
        );
        final renamedParams = [
          for (final p in baseSlot.parameters)
            if (p.name.startsWith('1:'))
              ParameterInfo(
                algorithmIndex: p.algorithmIndex,
                parameterNumber: p.parameterNumber,
                min: p.min,
                max: p.max,
                defaultValue: p.defaultValue,
                unit: p.unit,
                name: 'Grov:${p.name.substring(2)}',
                powerOfTen: p.powerOfTen,
                ioFlags: p.ioFlags,
              )
            else if (p.name.startsWith('2:'))
              ParameterInfo(
                algorithmIndex: p.algorithmIndex,
                parameterNumber: p.parameterNumber,
                min: p.min,
                max: p.max,
                defaultValue: p.defaultValue,
                unit: p.unit,
                name: 'Grov:${p.name.substring(2)}',
                powerOfTen: p.powerOfTen,
                ioFlags: p.ioFlags,
              )
            else
              p,
        ];
        final renamedSlot = baseSlot.copyWith(parameters: renamedParams);
        final ch1GainNum = _paramNumber(baseSlot, '1:Gain');
        final ch2GainNum = _paramNumber(baseSlot, '2:Gain');
        final ch1SendNum = _paramNumber(baseSlot, '1:1:Send gain');
        final ch2SendNum = _paramNumber(baseSlot, '2:1:Send gain');
        expect(ch1GainNum, isNot(ch2GainNum));
        expect(ch1SendNum, isNot(ch2SendNum));

        final (renameCubit, renameWrites) = buildCubit(slot: renamedSlot);
        final renameSections = AlgorithmControllerSectionController(
          initiallyCollapsed: false,
        );
        addTearDown(renameSections.dispose);
        await tester.pumpWidget(
          buildApp(
            cubit: renameCubit,
            slot: renamedSlot,
            sections: renameSections,
          ),
        );
        await tester.pumpAndSettle();

        // Double-click Channel 2 Gain -> writes 0 ONLY to ch2GainNum (not ch1GainNum).
        await _mouseDoubleClick(
          tester,
          tester
              .getRect(
                find.byKey(
                  const ValueKey('mixer-top-strip:channel:2:gain:control'),
                ),
              )
              .center,
        );
        expect(renameWrites, hasLength(1));
        expect(renameWrites.single.parameterNumber, ch2GainNum);
        expect(renameWrites.single.value, 0);

        // Double-click Channel 1 Send 1 -> writes 0 ONLY to ch1SendNum (not ch2SendNum).
        renameWrites.clear();
        await _mouseDoubleClick(
          tester,
          tester
              .getRect(
                find.byKey(
                  const ValueKey('mixer-top-strip:channel:1:send:1:control'),
                ),
              )
              .center,
        );
        expect(renameWrites, hasLength(1));
        expect(renameWrites.single.parameterNumber, ch1SendNum);
        expect(renameWrites.single.value, 0);

        // Safe no-op when 0 dB is outside parameter range (min=-700, max=-100, default=-700).
        final cappedSlot = baseSlot.copyWith(
          parameters: [
            for (final p in baseSlot.parameters)
              p.parameterNumber == ch1GainNum
                  ? ParameterInfo(
                      algorithmIndex: p.algorithmIndex,
                      parameterNumber: p.parameterNumber,
                      min: -700,
                      max: -100,
                      defaultValue: -700,
                      unit: p.unit,
                      name: p.name,
                      powerOfTen: p.powerOfTen,
                      ioFlags: p.ioFlags,
                    )
                  : p,
          ],
        );
        final (cappedCubit, cappedWrites) = buildCubit(slot: cappedSlot);
        final cappedSections = AlgorithmControllerSectionController(
          initiallyCollapsed: false,
        );
        addTearDown(cappedSections.dispose);
        await tester.pumpWidget(
          buildApp(
            cubit: cappedCubit,
            slot: cappedSlot,
            sections: cappedSections,
          ),
        );
        await tester.pumpAndSettle();
        await _mouseDoubleClick(
          tester,
          tester
              .getRect(
                find.byKey(
                  const ValueKey('mixer-top-strip:channel:1:gain:control'),
                ),
              )
              .center,
        );
        expect(cappedWrites, isEmpty);
      },
    );

    testWidgets(
      'Custom Mixer removes collapsible per-channel sections in Mono & Stereo while preserving Sends section (zero & multiple sends), compact controls, routing, Name/Mute/Solo/Pan/faders, with zero duplicate or phantom channel sections',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1100, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        for (final guid in const ['mix1', 'mix2']) {
          for (final sendCount in const [0, 2]) {
            final slot = _buildMixerSlot(
              guid: guid,
              channels: 3,
              sends: sendCount,
              nameOverrides: const {'1:Name': 'Kick', '2:Name': 'Bass'},
            );
            final (cubit, _) = buildCubit(slot: slot);
            final sections = AlgorithmControllerSectionController(
              initiallyCollapsed: false,
            );
            await tester.pumpWidget(
              buildApp(cubit: cubit, slot: slot, sections: sections),
            );
            await tester.pumpAndSettle();

            // Exactly ONE ExpansionTile: Sends (ZERO collapsible per-channel sections!).
            expect(
              find.byType(ExpansionTile),
              findsOneWidget,
              reason:
                  '$guid (sends=$sendCount): only Sends section should be collapsible',
            );
            expect(
              find.descendant(
                of: find.byType(ExpansionTile),
                matching: find.text('Sends'),
              ),
              findsOneWidget,
            );
            for (var ch = 1; ch <= 3; ch++) {
              expect(
                find.descendant(
                  of: find.byType(ExpansionTile),
                  matching: find.textContaining('Channel $ch'),
                ),
                findsNothing,
                reason:
                    '$guid (sends=$sendCount): no collapsible Channel $ch section',
              );
              // Top strip retains Name, Routing, Gain, Mute, Solo, and Stereo-only Pan.
              expect(
                find.byKey(ValueKey('mixer-top-strip:channel:$ch:name')),
                findsOneWidget,
              );
              expect(
                find.byKey(ValueKey('mixer-top-strip:channel:$ch:routing')),
                findsOneWidget,
              );
              expect(
                find.byKey(
                  ValueKey('mixer-top-strip:channel:$ch:gain:control'),
                ),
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
            if (sendCount == 0) {
              expect(
                find.text('No sends are configured for this slot.'),
                findsOneWidget,
              );
            } else {
              expect(find.text('Position'), findsNWidgets(sendCount));
            }

            sections.dispose();
          }
        }
      },
    );

    testWidgets(
      'Channel and Send routing use shared BusSelectionField + BusPickerDialog (write on pick, zero writes on dismiss); compact Sends uses Position and measures denser height; zero sends shows empty state without phantom controls',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1000, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final stereoSlot = _buildMixerSlot(guid: 'mix2', channels: 2, sends: 2);
        final (cubit, writes) = buildCubit(slot: stereoSlot);
        final sections = AlgorithmControllerSectionController(
          initiallyCollapsed: false,
        );
        addTearDown(sections.dispose);

        await tester.pumpWidget(
          buildApp(cubit: cubit, slot: stereoSlot, sections: sections),
        );
        await tester.pumpAndSettle();

        // Sends section renamed from Aux sends; Position renamed from Timing.
        expect(find.text('Sends'), findsOneWidget);
        expect(find.text('Aux sends'), findsNothing);
        expect(find.text('Position'), findsNWidgets(2));
        expect(find.textContaining('timing'), findsNothing);

        // Compact Sends section is measurably dense (even under wide Ahem test
        // glyphs, 2 Stereo sends with routing + mode + Position + Width stay
        // far below the legacy ~318px stacked layout that lacked routing).
        final sendsWidgetRect = tester.getRect(
          find.byKey(
            const ValueKey('algorithm-controller-mixer-sends:root/1/0'),
          ),
        );
        expect(
          sendsWidgetRect.height,
          lessThan(180.0),
          reason: 'Compact 2-send block must be measurably denser than legacy stacked layout',
        );

        // Channel 1 Left input routing opens shared BusPickerDialog; dismiss -> zero writes.
        final ch1LeftBtn = find.byKey(
          const ValueKey('mixer-top-strip:channel:1:routing:input-left'),
        );
        expect(
          find.descendant(
            of: ch1LeftBtn,
            matching: find.byType(BusSelectionField),
          ),
          findsOneWidget,
        );
        await tester.tap(ch1LeftBtn);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        expect(find.byType(BusPickerDialog), findsOneWidget);
        await tester.tapAt(const Offset(4, 4));
        await tester.pumpAndSettle();
        expect(find.byType(BusPickerDialog), findsNothing);
        expect(writes, isEmpty);

        // Open again and pick I5 -> writes exact bus 5 to 1:Input left/mono.
        await tester.tap(ch1LeftBtn);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        await tester.tap(find.text('I5'));
        await tester.pumpAndSettle();
        expect(writes, hasLength(1));
        expect(
          writes.single.parameterNumber,
          _paramNumber(stereoSlot, '1:Input left/mono'),
        );
        expect(writes.single.value, 5);
        expect(writes.single.changing, isFalse);

        // Send 1 Destination routing opens BusPickerDialog -> pick A5 (bus 25).
        writes.clear();
        final send1Routing = find.byKey(
          const ValueKey('algorithm-controller-send-routing:1'),
        );
        await tester.ensureVisible(send1Routing);
        await tester.pumpAndSettle();
        await tester.tap(send1Routing);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        expect(find.byType(BusPickerDialog), findsOneWidget);
        await tester.tap(find.text('A5'));
        await tester.pumpAndSettle();
        expect(writes, hasLength(1));
        expect(
          writes.single.parameterNumber,
          _paramNumber(stereoSlot, '1:Destination'),
        );
        expect(writes.single.value, 25);
        expect(writes.single.changing, isFalse);

        // Zero-send configuration renders clean empty state with zero phantom controls.
        final zeroSendSlot = _buildMixerSlot(
          guid: 'mix2',
          channels: 2,
          sends: 0,
        );
        final (zeroCubit, _) = buildCubit(slot: zeroSendSlot);
        final zeroSections = AlgorithmControllerSectionController(
          initiallyCollapsed: false,
        );
        addTearDown(zeroSections.dispose);
        await tester.pumpWidget(
          buildApp(
            cubit: zeroCubit,
            slot: zeroSendSlot,
            sections: zeroSections,
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.text('No sends are configured for this slot.'),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('algorithm-controller-send-routing:1')),
          findsNothing,
        );
        expect(find.text('Position'), findsNothing);
      },
    );

    testWidgets(
      'Stale slot replacement while channel or send BusPickerDialog is open emits zero writes',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1000, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final slot = _buildMixerSlot(guid: 'mix2', channels: 2, sends: 1);
        final (cubit, writes) = buildCubit(slot: slot);
        final sections = AlgorithmControllerSectionController(
          initiallyCollapsed: false,
        );
        addTearDown(sections.dispose);

        await tester.pumpWidget(
          buildApp(cubit: cubit, slot: slot, sections: sections),
        );
        await tester.pumpAndSettle();

        // Open channel routing picker, then swap live slot in cubit before picking.
        await tester.tap(
          find.byKey(
            const ValueKey('mixer-top-strip:channel:1:routing:input-left'),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        expect(find.byType(BusPickerDialog), findsOneWidget);

        final replacementSlot = _buildMixerSlot(
          guid: 'mix1',
          channels: 2,
          sends: 1,
        );
        when(() => cubit.state).thenReturn(
          DistingState.synchronized(
            disting: _MockMidiManager(),
            distingVersion: '1.19.0',
            firmwareVersion: FirmwareVersion('1.19.0'),
            presetName: 'Replaced',
            algorithms: const [],
            slots: [replacementSlot],
            unitStrings: _canonicalUnits,
            deviceIoProfile: DeviceIoProfile.distingExtended,
          ),
        );

        await tester.tap(find.text('I6'));
        await tester.pumpAndSettle();
        expect(writes, isEmpty);

        // Restore synchronized state for slot, open Send 1 routing picker, then swap slot before picking.
        when(() => cubit.state).thenReturn(
          DistingState.synchronized(
            disting: _MockMidiManager(),
            distingVersion: '1.19.0',
            firmwareVersion: FirmwareVersion('1.19.0'),
            presetName: 'Test',
            algorithms: const [],
            slots: [slot],
            unitStrings: _canonicalUnits,
            deviceIoProfile: DeviceIoProfile.distingExtended,
          ),
        );
        final send1Routing = find.byKey(
          const ValueKey('algorithm-controller-send-routing:1'),
        );
        await tester.ensureVisible(send1Routing);
        await tester.pumpAndSettle();
        await tester.tap(send1Routing);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        expect(find.byType(BusPickerDialog), findsOneWidget);

        when(() => cubit.state).thenReturn(
          DistingState.synchronized(
            disting: _MockMidiManager(),
            distingVersion: '1.19.0',
            firmwareVersion: FirmwareVersion('1.19.0'),
            presetName: 'Replaced2',
            algorithms: const [],
            slots: [replacementSlot],
            unitStrings: _canonicalUnits,
            deviceIoProfile: DeviceIoProfile.distingExtended,
          ),
        );
        await tester.tap(find.text('A6'));
        await tester.pumpAndSettle();
        expect(writes, isEmpty);
      },
    );
  });

  group('Ticket afe90a35: Mixer essential-only tooltip audit', () {
    testWidgets(
      'Compact and wide Mono/Stereo Mixer keep only shortened Mute/Solo and truncated channel-name tooltips on actual hover/focus, remove duplicate CH code / short name / rename shortcut tooltips, preserve semantics, and leave standard BusSelectionField I/O tooltips unchanged',
      (tester) async {
        const longName = 'Extremely Long Synthesizer Lead Channel';
        for (final guid in const ['mix1', 'mix2']) {
          for (final size in const [Size(360, 820), Size(1100, 900)]) {
            await tester.binding.setSurfaceSize(size);
            final slot = _buildMixerSlot(
              guid: guid,
              channels: 2,
              sends: 1,
              nameOverrides: const {'1:Name': 'Kick', '2:Name': longName},
            );
            final (cubit, _) = buildCubit(slot: slot);
            final sections = AlgorithmControllerSectionController(
              initiallyCollapsed: false,
            );

            await tester.pumpWidget(
              buildApp(cubit: cubit, slot: slot, sections: sections),
            );
            await tester.pumpAndSettle();

            // 1. Removed tooltips: zero Tooltip on CH 01 code or short non-truncated name.
            final ch1Header = find.byKey(
              const ValueKey('mixer-top-strip:channel:1:header'),
            );
            expect(
              find.descendant(of: ch1Header, matching: find.byType(Tooltip)),
              findsNothing,
              reason: '$guid $size: CH 01 + short name must have zero tooltips',
            );
            for (final tooltip in tester.widgetList<Tooltip>(
              find.byType(Tooltip),
            )) {
              expect(
                tooltip.message ?? '',
                isNot(contains('Double-click to rename')),
              );
              expect(tooltip.message ?? '', isNot(contains('CH 01')));
              expect(tooltip.message ?? '', isNot(contains('CH 02')));
            }

            // 2. Retained shortened Mute/Solo tooltips verify on actual hover.
            final ch1Mute = find.byKey(
              const ValueKey('mixer-top-strip:channel:1:mute'),
            );
            final ch1Solo = find.byKey(
              const ValueKey('mixer-top-strip:channel:1:solo'),
            );
            await tester.ensureVisible(ch1Mute);
            await tester.pumpAndSettle();
            expect(
              tester
                  .widget<Tooltip>(
                    find.descendant(
                      of: ch1Mute,
                      matching: find.byType(Tooltip),
                    ),
                  )
                  .message,
              'Mute',
            );
            expect(
              tester
                  .widget<Tooltip>(
                    find.descendant(
                      of: ch1Solo,
                      matching: find.byType(Tooltip),
                    ),
                  )
                  .message,
              'Solo',
            );
            // Accessible names remain full & descriptive.
            expect(tester.getSemantics(ch1Mute).label, 'Kick Mute');
            expect(tester.getSemantics(ch1Solo).label, 'Kick Solo');

            final mouse = await tester.createGesture(
              kind: PointerDeviceKind.mouse,
            );
            await mouse.addPointer(location: Offset.zero);
            final muteCountBefore = find.text('Mute').evaluate().length;
            await mouse.moveTo(tester.getCenter(ch1Mute));
            await tester.pump(const Duration(seconds: 2));
            expect(find.text('Mute').evaluate().length, muteCountBefore + 1);
            await mouse.moveTo(const Offset(1, 1));
            await tester.pump(const Duration(seconds: 1));

            // 3. Retained truncation-only tooltip on long channel name reveals full name on hover.
            final ch2Name = find.byKey(
              const ValueKey('mixer-top-strip:channel:2:name'),
            );
            await tester.ensureVisible(ch2Name);
            await tester.pumpAndSettle();
            final ch2TooltipFinder = find.descendant(
              of: ch2Name,
              matching: find.byType(Tooltip),
            );
            expect(ch2TooltipFinder, findsOneWidget);
            expect(tester.widget<Tooltip>(ch2TooltipFinder).message, longName);
            await mouse.moveTo(tester.getCenter(ch2Name));
            await tester.pump(const Duration(seconds: 2));
            // Overlay renders the full untruncated name tooltip text.
            expect(find.text(longName), findsNWidgets(2));
            await mouse.removePointer();
            await tester.pumpAndSettle();

            sections.dispose();
          }
        }

        // 4. Standard parameter I/O BusSelectionField (default showDisconnectButton: true)
        // retains its existing 'Disconnect <label>' tooltip unchanged.
        await tester.binding.setSurfaceSize(const Size(600, 400));
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Center(
                child: BusSelectionField(
                  label: 'Input 1',
                  model: BusSelectionModel.fromProfile(
                    deviceIoProfile: DeviceIoProfile.distingExtended,
                    currentValue: 1,
                    minimum: 0,
                    maximum: 64,
                    allowNone: true,
                    includeEs5: false,
                  ),
                  onChanged: (_) {},
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byTooltip('Disconnect Input 1'), findsOneWidget);
        await tester.binding.setSurfaceSize(null);
      },
    );
  });
}
