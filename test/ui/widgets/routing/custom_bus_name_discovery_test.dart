import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nt_helper/core/routing/models/port.dart';
import 'package:nt_helper/cubit/routing_editor_cubit.dart';
import 'package:nt_helper/cubit/routing_editor_state.dart';
import 'package:nt_helper/domain/disting_nt_sysex.dart';
import 'package:nt_helper/models/device_io_profile.dart';
import 'package:nt_helper/ui/widgets/routing/aux_bus_usage_widget.dart';
import 'package:nt_helper/ui/widgets/routing/bus_lanes_painter.dart';
import 'package:nt_helper/ui/widgets/routing/bus_lanes_view.dart';
import 'package:nt_helper/ui/widgets/routing/bus_selection_field.dart';
import 'package:nt_helper/ui/widgets/routing/bus_selection_model.dart';
import 'package:nt_helper/ui/widgets/routing/physical_input_node.dart';
import 'package:nt_helper/ui/widgets/routing/port_widget.dart';
import 'package:nt_helper/ui/widgets/routing/routing_table_view.dart';

const _legacy = DeviceIoProfile.distingLegacy;

DeviceIoProfile _named(Map<int, String> custom) => _legacy.withBusNames([
  for (final bus in _legacy.buses)
    custom[bus] ?? _legacy.defaultLabelForBus(bus)!,
]);

Widget _app(Widget child) => MaterialApp(
  home: Scaffold(body: Center(child: child)),
);

void main() {
  testWidgets('a jack keeps its code and gains its custom name', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    Widget jack({String? description}) => PortWidget(
      label: 'I1',
      description: description,
      isInput: false,
      style: PortStyle.jack,
      labelPosition: PortLabelPosition.left,
    );

    await tester.pumpWidget(_app(jack()));
    final plain = tester.getRect(find.byType(PortWidget));
    expect(find.byType(Tooltip), findsNothing);

    await tester.pumpWidget(_app(jack(description: 'Mic, Input 1')));

    expect(find.text('I1'), findsOneWidget);
    expect(find.text('Mic, Input 1'), findsNothing);
    expect(
      tester.widget<Tooltip>(find.byType(Tooltip)).message,
      'Mic, Input 1',
    );
    expect(find.bySemanticsLabel(RegExp(r'^Mic, Input 1, ')), findsOneWidget);
    expect(tester.getRect(find.byType(PortWidget)), plain);
    semantics.dispose();
  });

  testWidgets('an AUX usage square\'s tooltip includes the custom name', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        SizedBox(
          width: 200,
          child: AuxBusUsageWidget(
            auxBusUsage: {21: AuxBusUsageInfo(busNumber: 21)},
            deviceIoProfile: _named({21: 'Kick'}),
            focusedBusNumber: null,
            onBusTapped: (_) {},
          ),
        ),
      ),
    );

    expect(find.byTooltip('A1, Kick: unused'), findsOneWidget);
    expect(find.byTooltip('A2: unused'), findsOneWidget);
  });

  testWidgets('choosing a bus announces its custom name', (tester) async {
    final announcements = <Object?>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockDecodedMessageHandler<Object?>(
      SystemChannels.accessibility,
      (message) async {
        announcements.add((message as Map)['data']?['message']);
        return null;
      },
    );
    addTearDown(
      () => messenger.setMockDecodedMessageHandler<Object?>(
        SystemChannels.accessibility,
        null,
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: child!,
        ),
        home: Scaffold(
          body: BusSelectionField(
            label: 'Output',
            model: BusSelectionModel.fromProfile(
              deviceIoProfile: _named({21: 'Kick'}),
              currentValue: 22,
              minimum: 0,
              maximum: 28,
              allowNone: true,
            ),
            onChanged: (_) {},
          ),
        ),
      ),
    );

    await tester.tap(find.text('A2'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('Kick'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(announcements, contains('Output: A1, Kick'));
  });

  testWidgets(
    'Bus Lanes shows vertical custom bus names at top and bottom with bus-code tooltips',
    (tester) async {
      final semantics = tester.ensureSemantics();
      final profile = _named({1: 'Sidechain L', 21: 'Kick'});
      final cubit = _StaticRoutingEditorCubit(
        RoutingEditorState.loaded(
          deviceIoProfile: profile,
          physicalInputs: const [],
          physicalOutputs: const [],
          algorithms: [
            RoutingAlgorithm(
              id: 'algo_1',
              index: 0,
              algorithm: Algorithm(
                algorithmIndex: 0,
                guid: 'test',
                name: 'Synth',
              ),
              inputPorts: const [
                Port(
                  id: 'in_1',
                  name: 'In',
                  type: PortType.audio,
                  direction: PortDirection.input,
                  busValue: 1,
                ),
              ],
              outputPorts: const [
                Port(
                  id: 'out_1',
                  name: 'Out',
                  type: PortType.audio,
                  direction: PortDirection.output,
                  busValue: 21,
                  outputMode: OutputMode.add,
                ),
              ],
            ),
          ],
          connections: const [],
        ),
      );
      addTearDown(cubit.close);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 500,
              height: 400,
              child: BlocProvider<RoutingEditorCubit>.value(
                value: cubit,
                child: const BusLanesView(),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.byKey(const ValueKey('bus-header-1')), findsOneWidget);
      expect(find.byKey(const ValueKey('bus-footer-1')), findsOneWidget);
      expect(find.text('Sidechain L'), findsNWidgets(2));
      expect(find.text('Kick'), findsNWidgets(2));
      expect(find.byTooltip('I1'), findsNWidgets(2));
      expect(find.byTooltip('A1'), findsNWidgets(2));
      expect(find.bySemanticsLabel('I1, Sidechain L'), findsNWidgets(2));
      expect(find.bySemanticsLabel('A1, Kick'), findsNWidgets(2));

      // Named headers are rotated vertically; None ("—") and Add ("＋") stay upright.
      expect(
        find.ancestor(
          of: find.byKey(const ValueKey('bus-header-1')),
          matching: find.byType(RotatedBox),
        ),
        findsOneWidget,
      );
      expect(
        find.ancestor(
          of: find.byKey(const ValueKey('bus-footer-1')),
          matching: find.byType(RotatedBox),
        ),
        findsOneWidget,
      );
      expect(
        find.ancestor(
          of: find.byKey(const ValueKey('bus-header-0')),
          matching: find.byType(RotatedBox),
        ),
        findsNothing,
      );
      expect(
        find.ancestor(
          of: find.byKey(const ValueKey('bus-footer-0')),
          matching: find.byType(RotatedBox),
        ),
        findsNothing,
      );

      final painter = tester
          .widgetList<CustomPaint>(find.byType(CustomPaint))
          .map((p) => p.painter)
          .whereType<BusLanesPainter>()
          .single;
      expect(
        painter.metrics.headerHeight,
        BusLanesMetrics.verticalHeaderHeight,
      );
      expect(
        painter.metrics.footerHeight,
        BusLanesMetrics.verticalFooterHeight,
      );
      expect(tester.takeException(), isNull);

      // Dragging on the vertical sticky header still pans without throwing.
      final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await gesture.down(const Offset(240, 40));
      await gesture.moveBy(const Offset(-20, 0));
      await gesture.up();
      await tester.pump();
      expect(tester.takeException(), isNull);

      semantics.dispose();
    },
  );

  testWidgets(
    'Table view shows vertical custom bus names at top and bottom with bus-code tooltips',
    (tester) async {
      final semantics = tester.ensureSemantics();
      final profile = _named({1: 'Sidechain L', 13: 'Mains L'});
      final cubit = _StaticRoutingEditorCubit(
        RoutingEditorState.loaded(
          deviceIoProfile: profile,
          physicalInputs: const [],
          physicalOutputs: const [],
          algorithms: [
            RoutingAlgorithm(
              id: 'algo_1',
              index: 0,
              algorithm: Algorithm(
                algorithmIndex: 0,
                guid: 'test',
                name: 'Synth',
              ),
              inputPorts: const [
                Port(
                  id: 'in_1',
                  name: 'In',
                  type: PortType.audio,
                  direction: PortDirection.input,
                  busValue: 1,
                ),
              ],
              outputPorts: const [
                Port(
                  id: 'out_1',
                  name: 'Out',
                  type: PortType.audio,
                  direction: PortDirection.output,
                  busValue: 13,
                  outputMode: OutputMode.add,
                ),
              ],
            ),
          ],
          connections: const [],
        ),
      );
      addTearDown(cubit.close);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 800,
              height: 400,
              child: BlocProvider<RoutingEditorCubit>.value(
                value: cubit,
                child: const RoutingTableView(),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('Sidechain L'), findsNWidgets(2));
      expect(find.text('Mains L'), findsNWidgets(2));
      expect(find.byTooltip('I1'), findsNWidgets(2));
      expect(find.byTooltip('O1'), findsNWidgets(2));
      expect(find.bySemanticsLabel('I1, Sidechain L'), findsNWidgets(2));
      expect(find.bySemanticsLabel('O1, Mains L'), findsNWidgets(2));
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('table-bus-top-1')),
          matching: find.byType(RotatedBox),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('table-bus-bottom-1')),
          matching: find.byType(RotatedBox),
        ),
        findsOneWidget,
      );
      expect(
        tester.getSize(find.byKey(const ValueKey('table-bus-top-1'))).height,
        84,
      );
      expect(
        tester.getSize(find.byKey(const ValueKey('table-bus-bottom-1'))).height,
        84,
      );
      expect(tester.takeException(), isNull);

      semantics.dispose();
    },
  );

  testWidgets(
    'PhysicalInputNode displays custom names and keeps jack sockets right-aligned',
    (tester) async {
      final positions = <String, Offset>{};
      await tester.pumpWidget(
        _app(
          PhysicalInputNode(
            ports: const [
              Port(
                id: 'hw_in_1',
                name: 'Sidechain L',
                description: 'Sidechain L, Input 1',
                type: PortType.cv,
                direction: PortDirection.output,
                hardwareIndex: 1,
                role: PortRole.physicalInputBus,
              ),
              Port(
                id: 'hw_in_2',
                name: 'I2',
                type: PortType.cv,
                direction: PortDirection.output,
                hardwareIndex: 2,
                role: PortRole.physicalInputBus,
              ),
            ],
            onPortPositionResolved: (port, center) {
              positions[port.id] = center;
            },
          ),
        ),
      );
      await tester.pump();

      expect(find.text('Sidechain L'), findsOneWidget);
      expect(find.text('I2'), findsOneWidget);
      expect(
        tester.widget<Tooltip>(find.byType(Tooltip)).message,
        'Sidechain L, Input 1',
      );
      expect(positions['hw_in_1'], isNotNull);
      expect(positions['hw_in_2'], isNotNull);
      expect(positions['hw_in_1']!.dx, closeTo(positions['hw_in_2']!.dx, 0.5));
    },
  );
}

class _StaticRoutingEditorCubit extends RoutingEditorCubit {
  _StaticRoutingEditorCubit(RoutingEditorState initialState) : super(null) {
    emit(initialState);
  }
}
