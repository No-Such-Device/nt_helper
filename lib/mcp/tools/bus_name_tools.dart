import 'dart:convert';

import 'package:nt_helper/cubit/disting_cubit.dart';
import 'package:nt_helper/mcp/mcp_constants.dart';
import 'package:nt_helper/mcp/utils/bus_mapping.dart';
import 'package:nt_helper/models/bus_name_edit.dart';
import 'package:nt_helper/models/device_io_profile.dart';

/// MCP and chat tools that rename buses of the current preset (firmware
/// 1.21+). Every change is read back from the module, and the reply carries
/// the name the module stored.
class BusNameTools {
  final DistingCubit _cubit;

  BusNameTools(this._cubit);

  Future<String> renameBus(Map<String, dynamic> params) async {
    final name = params['name'];
    if (name is! String) {
      return jsonEncode(
        MCPUtils.buildError('name is required and must be a string'),
      );
    }
    return _edit(
      params['bus'],
      (bus) => _cubit.renameBus(bus, name),
      requested: name,
    );
  }

  Future<String> resetBusName(Map<String, dynamic> params) =>
      _edit(params['bus'], _cubit.resetBusName);

  Future<String> _edit(
    Object? busArgument,
    Future<BusNameEditResult> Function(int bus) edit, {
    String? requested,
  }) async {
    final state = _cubit.state;
    if (state is! DistingStateSynchronized) {
      return jsonEncode(MCPUtils.buildError('Device not synchronized'));
    }
    final profile = state.deviceIoProfile;
    final bus = BusMapping.parseBus(
      busArgument,
      deviceIoProfile: profile,
      includeEs5: false,
      allowNone: false,
    );
    if (bus == null) {
      return jsonEncode(
        MCPUtils.buildError(
          'Unknown or ambiguous bus: $busArgument. Use a bus number '
          '(1-${profile.maxBus}) or a default name such as "Aux 1".',
          helpCommand: 'show_routing',
        ),
      );
    }

    final result = await edit(bus);
    switch (result) {
      case BusNameEditFailed(:final message, :final written):
        return jsonEncode(
          MCPUtils.buildError(
            message,
            details: {
              'bus': bus,
              'default_name': profile.defaultLabelForBus(bus),
              if (written) 'sent_to_module': true,
            },
          ),
        );
      case BusNameEditApplied(profile: final stored, :final written):
        final custom = stored.customBusName(bus);
        final shared = _sharedWith(stored, bus);
        return jsonEncode({
          'success': true,
          'bus': bus,
          'default_name': stored.defaultLabelForBus(bus),
          'name': stored.labelForBus(bus),
          'is_custom': custom != null,
          if (requested != null && custom != null && requested != custom)
            'requested_name': requested,
          if (shared.isNotEmpty)
            'warning':
                'Same name as ${shared.join(' and ')}. Name lookups cannot '
                'tell these buses apart; use the bus number or default name.',
          'changed': written,
          'persisted': false,
        });
    }
  }

  static List<String> _sharedWith(DeviceIoProfile profile, int bus) {
    if (profile.customBusName(bus) == null) return const [];
    final name = profile.labelForBus(bus)!.trim().toLowerCase();
    return [
      for (final other in profile.buses)
        if (other != bus &&
            profile.labelForBus(other)!.trim().toLowerCase() == name)
          profile.qualifiedLabelForBus(other)!,
    ];
  }
}
