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
import 'package:nt_helper/ui/widgets/algorithm_controller/algorithm_controller_section_controller.dart';
import 'package:nt_helper/ui/widgets/algorithm_controller/lua_algorithm_controller_view.dart';
import 'package:nt_helper/ui/widgets/routing/bus_picker_dialog.dart';
import 'package:nt_helper/ui/widgets/routing/bus_selection_field.dart';
import 'package:nt_helper/ui/widgets/routing/bus_selection_model.dart';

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
      unit: 13,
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
        unit: 13,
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
          unit: 2,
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
        unit: 26,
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
          unit: 13,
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
    _canonicalUnits = [
      '',
      '',
      '%',
      'Hz',
      'ms',
      's',
      '',
      '',
      '',
      '',
      '',
      '',
      '',
      'dB',
    ];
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

        // Repeated double-click while already at declared default -> zero writes.
        writes.clear();
        await _mouseDoubleClick(tester, ch1GainRect.center);
        expect(writes, isEmpty);

        // Double-click Channel 1 Pan -> declared default (0 = Center).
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

        // Double-click Channel 1 Send 1 -> declared default (-700).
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

        // Double-click Main Gain -> declared default (0 = 0.0 dB).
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

  group('Ticket 7446ae06: Main peer fader, routing placement, compact Sends', () {
    testWidgets(
      'Main vertical peer fader is leftmost and visible before horizontal scroll in Mono & Stereo across compact (overflowing) and wide viewports; channel order, alignment, Stereo-only pan, and routing placement preserved',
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
            if (size.width <= 400) {
              expect(
                scrollView.controller!.position.maxScrollExtent,
                greaterThan(0.0),
                reason:
                    '$guid $size: compact 4-channel bank overflows horizontally',
              );
            }

            final mainStripRect = tester.getRect(
              find.byKey(const ValueKey('mixer-top-strip:main')),
            );
            final ch1StripRect = tester.getRect(
              find.byKey(const ValueKey('mixer-top-strip:channel:1')),
            );
            final ch2StripRect = tester.getRect(
              find.byKey(const ValueKey('mixer-top-strip:channel:2')),
            );
            // Main is leftmost and completely visible BEFORE horizontal scrolling.
            expect(
              mainStripRect.left,
              greaterThanOrEqualTo(viewportRect.left - 0.5),
              reason: '$guid $size: Main left edge visible before scrolling',
            );
            expect(
              mainStripRect.right,
              lessThanOrEqualTo(viewportRect.right + 0.5),
              reason: '$guid $size: Main right edge visible before scrolling',
            );
            expect(
              mainStripRect.right,
              lessThanOrEqualTo(ch1StripRect.left + 0.5),
              reason: '$guid $size: Main is leftmost ahead of Channel 1',
            );
            expect(
              ch1StripRect.right,
              lessThanOrEqualTo(ch2StripRect.left + 0.5),
              reason: '$guid $size: Channel order 1 -> 2 preserved',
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
              mainRail.right,
              lessThan(ch1Rail.left),
              reason: '$guid $size: Main fader sits to the left of Channel 1',
            );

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
