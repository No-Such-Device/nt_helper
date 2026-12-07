part of 'disting_cubit.dart';

class _CcNotificationDelegate {
  _CcNotificationDelegate(this._cubit);

  final DistingCubit _cubit;

  CcReverseLookup? _lookup;

  // 14-bit CC accumulation: key = (channel * 256 + cc), value = MSB value
  final Map<int, _Pending14Bit> _pending14BitMsb = {};

  // Feedback suppression: key = (algorithmIndex * 10000 + parameterNumber)
  final Map<int, DateTime> _outboundTimestamps = {};
  static const _feedbackWindow = Duration(milliseconds: 150);
  static const _maxOutboundEntries = 100;
  static const _maxPending14BitEntries = 32;

  // Preset load detection
  final Set<int> _batchParams = {};
  Timer? _batchTimer;
  static const _batchWindow = Duration(milliseconds: 200);
  static const _batchThreshold = 8;

  void start() {
    final state = _cubit.state;
    if (state is! DistingStateSynchronized) return;

    _lookup = CcReverseLookup.build(state.slots);
    if (_lookup!.isEmpty) return;

    _cubit.disting()?.setCcCallback(_onCcReceived);
  }

  void stop() {
    _cubit.disting()?.clearCcCallback();
    _lookup = null;
    _pending14BitMsb.clear();
    _outboundTimestamps.clear();
    _batchParams.clear();
    _batchTimer?.cancel();
    _batchTimer = null;
  }

  Map<String, dynamic> get diagnostics => {
    'lookupSize': _lookup?.size ?? 0,
    'callbackRegistered':
        _cubit.disting()?.getSchedulerDiagnostics()?['ccCallbackRegistered'] ??
        false,
  };

  void rebuildLookup() {
    final state = _cubit.state;
    if (state is! DistingStateSynchronized) return;

    final oldLookup = _lookup;
    _lookup = CcReverseLookup.build(state.slots);

    final wasEmpty = oldLookup == null || oldLookup.isEmpty;
    final isNowEmpty = _lookup!.isEmpty;

    if (wasEmpty && !isNowEmpty) {
      // Went from no CC mappings to having some — register callback.
      _cubit.disting()?.setCcCallback(_onCcReceived);
    } else if (!wasEmpty && isNowEmpty) {
      // All CC mappings removed — unregister callback to avoid
      // unnecessary dispatch overhead.
      _cubit.disting()?.clearCcCallback();
    }
  }

  void markOutboundChange(int algorithmIndex, int parameterNumber) {
    final now = DateTime.now();
    _outboundTimestamps[algorithmIndex * 10000 + parameterNumber] = now;

    // Periodically prune expired entries to prevent unbounded growth
    if (_outboundTimestamps.length > _maxOutboundEntries) {
      _outboundTimestamps.removeWhere(
        (_, timestamp) => now.difference(timestamp) > _feedbackWindow,
      );
    }
  }

  void _onCcReceived(int channel, int cc, int value) {
    final lookup = _lookup;
    if (lookup == null) return;

    final targets = lookup.lookup(channel, cc);
    if (targets == null) return;

    // Separate 14-bit and standard targets
    final has14Bit = targets.any((t) => t.is14Bit);

    if (has14Bit) {
      // Handle 14-bit accumulation once for this (channel, cc), then
      // dispatch the combined value to all 14-bit targets.
      // Determine byte order from the first 14-bit target: cc14BitHigh
      // means the higher CC number (32-63) carries the MSB.
      final first14 = targets.firstWhere((t) => t.is14Bit);
      final isHighFirst =
          first14.midiMappingType == MidiMappingType.cc14BitHigh;
      final combined = _accumulate14BitCc(
        channel,
        cc,
        value,
        isHighFirst: isHighFirst,
      );
      if (combined != null) {
        for (final target in targets) {
          if (target.is14Bit) {
            _applyValue(target, combined);
          }
        }
      }
    }

    for (final target in targets) {
      if (!target.is14Bit) {
        _applyValue(target, value);
      }
    }
  }

  /// Accumulates 14-bit CC values. Returns the combined 14-bit value when
  /// both MSB and LSB have been received, or null if still waiting.
  ///
  /// When [isHighFirst] is false (cc14BitLow), cc 0-31 = MSB, cc 32-63 = LSB.
  /// When [isHighFirst] is true (cc14BitHigh), cc 32-63 = MSB, cc 0-31 = LSB.
  int? _accumulate14BitCc(
    int channel,
    int cc,
    int value, {
    required bool isHighFirst,
  }) {
    final baseCc = cc < 32 ? cc : cc - 32;
    final isLowCc = cc < 32;
    final isMsb = isHighFirst ? !isLowCc : isLowCc;
    final pendingKey = channel * 256 + baseCc;

    if (isMsb) {
      final now = DateTime.now();
      _pending14BitMsb[pendingKey] = _Pending14Bit(value, now);

      // Prune stale pending entries to prevent unbounded growth from
      // orphaned MSBs that never received a matching LSB
      if (_pending14BitMsb.length > _maxPending14BitEntries) {
        _pending14BitMsb.removeWhere(
          (_, pending) =>
              now.difference(pending.timestamp).inMilliseconds > 500,
        );
      }
      return null;
    } else {
      // LSB arrived — combine with pending MSB
      final pending = _pending14BitMsb.remove(pendingKey);
      if (pending == null) return null;

      // Stale MSB check (500ms)
      if (DateTime.now().difference(pending.timestamp).inMilliseconds > 500) {
        return null;
      }

      return (pending.msb << 7) | value;
    }
  }

  void _applyValue(CcTarget target, int ccValue) {
    // Check feedback suppression
    final suppressKey = target.algorithmIndex * 10000 + target.parameterNumber;
    final lastOutbound = _outboundTimestamps[suppressKey];
    if (lastOutbound != null &&
        DateTime.now().difference(lastOutbound) < _feedbackWindow) {
      return;
    }

    // Convert CC value to parameter value
    // Re-read state fresh each time since prior _applyValue calls in the
    // same dispatch loop may have emitted a new state.
    final state = _cubit.state;
    if (state is! DistingStateSynchronized) return;

    int? currentValue;
    if (target.algorithmIndex < state.slots.length) {
      final slot = state.slots[target.algorithmIndex];
      if (target.parameterNumber < slot.values.length) {
        currentValue = slot.values[target.parameterNumber].value;
      }
    }

    final paramValue = CcReverseLookup.convertCcToParamValue(
      target,
      ccValue,
      currentParamValue: currentValue,
    );

    // Skip if value hasn't changed
    if (currentValue != null && currentValue == paramValue) return;

    // Track for preset load detection
    _batchParams.add(suppressKey);
    _batchTimer?.cancel();
    _batchTimer = Timer(_batchWindow, _checkBatch);

    // Re-read state again before emitting — another _applyValue in the same
    // dispatch loop may have emitted between our read above and now.
    final freshState = _cubit.state;
    if (freshState is! DistingStateSynchronized) return;

    if (target.algorithmIndex < freshState.slots.length) {
      final slot = freshState.slots[target.algorithmIndex];
      final currentPV = target.parameterNumber < slot.values.length
          ? slot.values[target.parameterNumber]
          : null;
      final newValue = ParameterValue(
        algorithmIndex: target.algorithmIndex,
        parameterNumber: target.parameterNumber,
        value: paramValue,
        isDisabled: currentPV?.isDisabled ?? false,
      );

      _cubit._emitState(
        freshState.copyWith(
          slots: _cubit.updateSlot(target.algorithmIndex, freshState.slots, (
            slot,
          ) {
            if (target.parameterNumber >= slot.values.length) return slot;
            return slot.copyWith(
              values: _cubit.replaceInList(
                slot.values,
                newValue,
                index: target.parameterNumber,
              ),
            );
          }),
        ),
      );
    }
  }

  void _checkBatch() {
    if (_cubit.isClosed) return;
    if (_batchParams.length > _batchThreshold) {
      // Many parameters changed at once — likely a preset load.
      // Trigger a full state refresh instead of individual updates.
      _batchParams.clear();
      _cubit._refreshStateFromManager(refreshBusNames: true);
    } else {
      _batchParams.clear();
    }
  }
}

class _Pending14Bit {
  final int msb;
  final DateTime timestamp;
  const _Pending14Bit(this.msb, this.timestamp);
}
