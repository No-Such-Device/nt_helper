part of 'disting_cubit.dart';

/// Reads and edits the current preset's bus names (firmware 1.21+).
class _BusNamesDelegate {
  _BusNamesDelegate(this._cubit);

  final DistingCubit _cubit;

  /// Edits run one at a time so each read-back answers its own write.
  Future<void> _tail = Future<void>.value();

  /// Bumped before anything replaces the preset. An edit that sees it change
  /// was overtaken: it stops sending and applies nothing.
  int _presetEpoch = 0;

  /// Called by every path that replaces the preset, before it reaches the
  /// module. Edits in flight are abandoned rather than waited for.
  void presetReplaced() => _presetEpoch++;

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
    // The module drops trailing spaces, so they alone change nothing, and a
    // bus's own default name is what an unnamed bus already shows.
    final stored = requested.trimRight();
    if (stored == current ||
        (current.isEmpty && stored == profile.defaultLabelForBus(bus))) {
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
    final epoch = _presetEpoch;
    var written = false;
    try {
      for (final (bus, name) in writes) {
        final overtaken = _overtaken(epoch, disting, written: written);
        if (overtaken != null) return overtaken;
        await disting.setBusName(bus, name);
        written = true;
      }
    } catch (error) {
      final overtaken = _overtaken(epoch, disting, written: written);
      if (overtaken != null) return overtaken;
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

    final overtaken = _overtaken(epoch, disting, written: true);
    if (overtaken != null) return overtaken;
    final current = _cubit.state as DistingStateSynchronized;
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
    if (!const MapEquality<int, String>().equals(
      before.customBusNames,
      after.customBusNames,
    )) {
      _cubit._emitState(
        current.copyWith(
          deviceIoProfile: after,
          slots: _withDeviceBusEnumStrings(current.slots, before, after),
          isDirty: true,
        ),
      );
    }
    return BusNameEditApplied(
      profile: after,
      buses: [for (final (bus, _) in writes) bus],
      written: true,
    );
  }

  /// A failure when the preset was replaced, the module disconnected or the
  /// cubit closed since the edit began; nothing may be applied or marked.
  BusNameEditFailed? _overtaken(
    int epoch,
    IDistingMidiManager disting, {
    required bool written,
  }) {
    final current = _cubit.state;
    if (!_cubit.isClosed && epoch != _presetEpoch) {
      return BusNameEditFailed(
        'The preset changed before the bus name change was confirmed, so it '
        'was not applied.',
        written: written,
      );
    }
    if (_cubit.isClosed ||
        current is! DistingStateSynchronized ||
        !identical(current.disting, disting)) {
      return BusNameEditFailed(
        'The module disconnected before the bus name change was confirmed.',
        written: written,
      );
    }
    return null;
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
  /// the name just read back, which costs no requests. Only bus parameters
  /// are touched, and only where the entry still shows the previous name.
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

    ParameterEnumStrings relabel(
      ParameterEnumStrings strings,
      Set<int> busParameters,
    ) {
      if (!busParameters.contains(strings.parameterNumber)) return strings;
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
          final busParameters = {
            for (final parameter in slot.parameters)
              if (BusMapping.isBusParameter(parameter))
                parameter.parameterNumber,
          };
          final enums = [
            for (final strings in slot.enums) relabel(strings, busParameters),
          ];
          final changed = Iterable<int>.generate(enums.length)
              .any((i) => !identical(enums[i], slot.enums[i]));
          return changed ? slot.copyWith(enums: enums) : slot;
        }(),
    ];
  }
}
