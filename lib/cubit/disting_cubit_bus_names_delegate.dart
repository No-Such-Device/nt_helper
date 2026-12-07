part of 'disting_cubit.dart';

/// Reads and edits the current preset's bus names (firmware 1.21+).
class _BusNamesDelegate {
  _BusNamesDelegate(this._cubit);

  final DistingCubit _cubit;

  /// Edits run one at a time so each read-back answers its own write.
  Future<void> _tail = Future<void>.value();

  /// [profile] carrying the names the device reports. When the device gives
  /// no answer (no support, unknown version, timeout or a failed read),
  /// [profile] is returned unchanged, the way a refresh keeps other state it
  /// could not read. It never fails the sync or refresh that asked for it.
  Future<DeviceIoProfile> withDeviceBusNames(
    IDistingMidiManager disting,
    DeviceIoProfile profile,
  ) async {
    try {
      final names = await disting.requestBusNames();
      return names == null ? profile : profile.withBusNames(names);
    } catch (_) {
      return profile;
    }
  }

  /// Sends [name] for [bus], then reads every name back. A blank name
  /// restores the default.
  Future<BusNameEditResult> rename(int bus, String name) =>
      _serialized(() => _rename(bus, name));

  /// Restores the default name of every customised bus, then reads back once.
  Future<BusNameEditResult> resetAll() => _serialized(_resetAll);

  Future<BusNameEditResult> _serialized(
    Future<BusNameEditResult> Function() edit,
  ) {
    final result = _tail.then((_) => edit());
    _tail = result.then((_) {}, onError: (_) {});
    return result;
  }

  Future<BusNameEditResult> _rename(int bus, String name) async {
    final state = _cubit.state;
    final refusal = _refusal(state);
    if (refusal != null) return refusal;
    state as DistingStateSynchronized;
    final profile = state.deviceIoProfile;
    if (!profile.contains(bus)) {
      return BusNameEditFailed(
        'Bus $bus is not one of this module\'s ${profile.maxBus} buses.',
      );
    }
    final problem = PresetDataCodec.busNameProblem(name);
    if (problem != null) return BusNameEditFailed(problem);

    final requested = name.trim().isEmpty ? '' : name;
    final current = profile.customBusName(bus) ?? '';
    // The module drops trailing spaces, so they alone change nothing.
    if (requested.trimRight() == current) {
      return BusNameEditApplied(profile: profile, buses: [bus], written: false);
    }
    return _writeThenReadBack(state, [(bus, requested)]);
  }

  Future<BusNameEditResult> _resetAll() async {
    final state = _cubit.state;
    final refusal = _refusal(state);
    if (refusal != null) return refusal;
    state as DistingStateSynchronized;
    final buses = state.deviceIoProfile.customBusNames.keys.toList()..sort();
    if (buses.isEmpty) {
      return BusNameEditApplied(
        profile: state.deviceIoProfile,
        buses: const [],
        written: false,
      );
    }
    return _writeThenReadBack(state, [for (final bus in buses) (bus, '')]);
  }

  BusNameEditFailed? _refusal(DistingState state) {
    if (state is! DistingStateSynchronized || state.offline || state.demo) {
      return const BusNameEditFailed(
        'Bus names can only be changed on a connected module.',
      );
    }
    if (!state.deviceIoProfile.busNamesRead) {
      return const BusNameEditFailed('Bus names need firmware 1.21 or later.');
    }
    return null;
  }

  Future<BusNameEditResult> _writeThenReadBack(
    DistingStateSynchronized state,
    List<(int, String)> writes,
  ) async {
    final disting = state.disting;
    var written = false;
    try {
      for (final (bus, name) in writes) {
        await disting.setBusName(bus, name);
        written = true;
      }
    } catch (error) {
      if (written) _markDirty(disting);
      return BusNameEditFailed(
        error is BusNameRefused
            ? error.message
            : 'The bus name could not be sent: $error',
        written: written,
      );
    }

    List<String>? names;
    try {
      names = await disting.requestBusNames();
    } catch (_) {
      names = null;
    }

    final current = _cubit.state;
    if (current is! DistingStateSynchronized ||
        !identical(current.disting, disting)) {
      return const BusNameEditFailed(
        'The module disconnected before its bus names could be read back.',
        written: true,
      );
    }
    if (names == null) {
      _markDirty(disting);
      return const BusNameEditFailed(
        'The module did not report its bus names, so the change could not '
        'be confirmed.',
        written: true,
      );
    }

    final before = current.deviceIoProfile;
    final after = before.withBusNames(names);
    _cubit._emitState(
      current.copyWith(
        deviceIoProfile: after,
        slots: _withDeviceBusEnumStrings(current.slots, before, after),
        isDirty: true,
      ),
    );
    return BusNameEditApplied(
      profile: after,
      buses: [for (final (bus, _) in writes) bus],
      written: true,
    );
  }

  void _markDirty(IDistingMidiManager disting) {
    final current = _cubit.state;
    if (current is DistingStateSynchronized &&
        identical(current.disting, disting) &&
        !current.isDirty) {
      _cubit._emitState(current.copyWith(isDirty: true));
    }
  }

  /// The module lists each bus parameter's choices by bus number, and an
  /// entry shows that bus's name, so a rename changes it on the module too.
  /// Replaces each cached entry that still shows a bus's previous name with
  /// the name just read back, which costs no requests. An entry that does
  /// not show the previous name is not a bus entry and is left alone.
  static List<Slot> _withDeviceBusEnumStrings(
    List<Slot> slots,
    DeviceIoProfile before,
    DeviceIoProfile after,
  ) {
    final renamed = <int, (String, String)>{
      for (final bus in after.buses)
        if (before.labelForBus(bus) != after.labelForBus(bus))
          bus: (before.labelForBus(bus)!, after.labelForBus(bus)!),
    };
    if (renamed.isEmpty) return slots;

    ParameterEnumStrings relabel(ParameterEnumStrings strings) {
      List<String>? values;
      for (final MapEntry(key: bus, value: (previous, next))
          in renamed.entries) {
        if (bus < strings.values.length && strings.values[bus] == previous) {
          (values ??= List<String>.of(strings.values))[bus] = next;
        }
      }
      if (values == null) return strings;
      return ParameterEnumStrings(
        algorithmIndex: strings.algorithmIndex,
        parameterNumber: strings.parameterNumber,
        values: values,
      );
    }

    return [
      for (final slot in slots)
        () {
          final enums = [for (final strings in slot.enums) relabel(strings)];
          final changed = Iterable<int>.generate(enums.length)
              .any((i) => !identical(enums[i], slot.enums[i]));
          return changed ? slot.copyWith(enums: enums) : slot;
        }(),
    ];
  }
}
