import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nt_helper/cubit/routing_editor_state.dart';
import 'package:nt_helper/models/device_io_profile.dart';
import 'package:nt_helper/ui/widgets/routing/aux_bus_usage_widget.dart';
import 'package:nt_helper/ui/widgets/routing/bus_selection_field.dart';
import 'package:nt_helper/ui/widgets/routing/bus_selection_model.dart';
import 'package:nt_helper/ui/widgets/routing/port_widget.dart';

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
    await tester.tap(find.text('A1'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(announcements, contains('Output: A1, Kick'));
  });
}
