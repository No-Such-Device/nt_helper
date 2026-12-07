import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nt_helper/cubit/disting_cubit.dart';
import 'package:nt_helper/domain/i_disting_midi_manager.dart';
import 'package:nt_helper/mcp/tool_registry.dart';
import 'package:nt_helper/models/bus_name_edit.dart';
import 'package:nt_helper/models/device_io_profile.dart';
import 'package:nt_helper/models/firmware_version.dart';

class _Cubit extends Mock implements DistingCubit {}

class _Manager extends Mock implements IDistingMidiManager {}

const _extended = DeviceIoProfile.distingExtended;

DeviceIoProfile _profile(Map<int, String> custom) => _extended.withBusNames([
  for (final bus in _extended.buses)
    custom[bus] ?? _extended.defaultLabelForBus(bus)!,
]);

void main() {
  late _Cubit cubit;
  late ToolRegistry registry;

  void connect(Map<int, String> custom) {
    cubit = _Cubit();
    when(() => cubit.state).thenReturn(
      DistingState.synchronized(
        disting: _Manager(),
        distingVersion: 'v1.21.0beta',
        firmwareVersion: FirmwareVersion('v1.21.0beta'),
        deviceIoProfile: _profile(custom),
        presetName: 'Drums',
        algorithms: const [],
        slots: const [],
        unitStrings: const [],
      ),
    );
    registry = ToolRegistry(cubit);
  }

  Future<Map<String, dynamic>> run(
    String tool,
    Map<String, dynamic> args,
  ) async =>
      jsonDecode(await registry.executeTool(tool, args))
          as Map<String, dynamic>;

  BusNameEditApplied applied(Map<int, String> custom, int bus) =>
      BusNameEditApplied(
        profile: _profile(custom),
        buses: [bus],
        written: true,
      );

  test('both tools are registered with their arguments', () {
    connect({});
    final rename = registry.findByName('rename_bus')!;
    final reset = registry.findByName('reset_bus_name')!;
    expect(rename.inputSchema['required'], ['bus', 'name']);
    expect(reset.inputSchema['required'], ['bus']);
    expect(rename.description, contains('read back'));
    expect(rename.description, contains('persisted=false'));
  });

  test('requested_name appears whenever the stored name differs', () async {
    connect({21: 'Kick'});
    for (final requested in ['   ', 'Aux 1 ']) {
      when(() => cubit.renameBus(21, requested))
          .thenAnswer((_) async => applied({}, 21));

      final result = await run('rename_bus', {'bus': 21, 'name': requested});

      expect(result['name'], 'Aux 1', reason: requested);
      expect(result['is_custom'], isFalse, reason: requested);
      expect(result['requested_name'], requested);
    }
  });

  test('rename_bus returns the name the module stored', () async {
    connect({});
    when(() => cubit.renameBus(21, 'Kick   '))
        .thenAnswer((_) async => applied({21: 'Kick'}, 21));

    final result = await run('rename_bus', {'bus': 'Aux 1', 'name': 'Kick   '});

    expect(result, {
      'success': true,
      'bus': 21,
      'default_name': 'Aux 1',
      'name': 'Kick',
      'is_custom': true,
      'requested_name': 'Kick   ',
      'changed': true,
      'persisted': false,
    });
  });

  test('a bus may be named by number or by a unique custom name', () async {
    connect({22: 'Snare'});
    when(() => cubit.renameBus(any(), any()))
        .thenAnswer((_) async => applied({22: 'Snare'}, 22));

    await run('rename_bus', {'bus': 22, 'name': 'Snare'});
    await run('rename_bus', {'bus': 'Snare', 'name': 'Snare'});
    await run('rename_bus', {'bus': '22', 'name': 'Snare'});

    verify(() => cubit.renameBus(22, 'Snare')).called(3);
  });

  test('a stored duplicate is reported with a warning', () async {
    connect({});
    when(() => cubit.renameBus(21, 'Input 2'))
        .thenAnswer((_) async => applied({21: 'Input 2'}, 21));

    final result = await run('rename_bus', {'bus': 21, 'name': 'Input 2'});

    expect(result['success'], isTrue);
    expect(result['warning'], contains('Same name as Input 2'));
  });

  test('reset_bus_name reports the default name', () async {
    connect({21: 'Kick'});
    when(() => cubit.resetBusName(21)).thenAnswer((_) async => applied({}, 21));

    final result = await run('reset_bus_name', {'bus': 'Kick'});

    expect(result['success'], isTrue);
    expect(result['name'], 'Aux 1');
    expect(result['is_custom'], isFalse);
  });

  group('refuses', () {
    test('unknown, ambiguous and out-of-range buses without editing', () async {
      connect({21: 'Kick', 22: 'Kick'});

      for (final bus in <Object>[0, 65, 'Kick', 'Aux 45', 'ES-5 L', 'None']) {
        final result = await run('rename_bus', {'bus': bus, 'name': 'X'});
        expect(result['success'], isFalse, reason: '$bus');
        expect(result['error'], contains('Unknown or ambiguous bus'));
      }
      verifyNever(() => cubit.renameBus(any(), any()));
    });

    test('a missing name', () async {
      connect({});

      final result = await run('rename_bus', {'bus': 21});

      expect(result['success'], isFalse);
      verifyNever(() => cubit.renameBus(any(), any()));
    });

    test('with the cubit\'s reason when it cannot apply the name', () async {
      connect({});
      when(() => cubit.renameBus(21, 'Twelve chars')).thenAnswer(
        (_) async =>
            const BusNameEditFailed('Bus names may be at most 11 characters.'),
      );
      when(() => cubit.renameBus(22, 'Kick')).thenAnswer(
        (_) async =>
            const BusNameEditFailed('Bus names need firmware 1.21 or later.'),
      );
      when(() => cubit.resetBusName(23)).thenAnswer(
        (_) async => const BusNameEditFailed(
          'The module did not report its bus names, so the change could not '
          'be confirmed.',
          written: true,
        ),
      );

      final long = await run('rename_bus', {'bus': 21, 'name': 'Twelve chars'});
      final old = await run('rename_bus', {'bus': 22, 'name': 'Kick'});
      final silent = await run('reset_bus_name', {'bus': 23});

      expect(long['error'], contains('at most 11'));
      expect(old['error'], contains('1.21'));
      expect(silent['success'], isFalse);
      expect(silent['details'], containsPair('sent_to_module', true));
    });

    test('when the device is not synchronized', () async {
      cubit = _Cubit();
      when(() => cubit.state).thenReturn(const DistingState.initial());
      registry = ToolRegistry(cubit);

      final result = await run('reset_bus_name', {'bus': 21});

      expect(result['success'], isFalse);
      verifyNever(() => cubit.resetBusName(any()));
    });
  });
}
