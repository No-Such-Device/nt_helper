part of 'disting_cubit.dart';

mixin _DistingCubitPresetOps on _DistingCubitBase {
  CancelableOperation<void>? _renamePresetVerificationOperation;

  @visibleForTesting
  PresetLoadCompletion presetLoadCompletion = const PresetLoadCompletion();

  bool _isLoadingPresetOn(IDistingMidiManager disting) {
    final current = state;
    return !isClosed &&
        current is DistingStateConnected &&
        identical(current.disting, disting);
  }

  Future<void> newPresetImpl() async {
    final currentState = state;
    if (currentState is DistingStateSynchronized) {
      final disting = requireDisting();
      _presetReplaced();
      await disting.requestNewPreset();
      _forgetSlotSpecificationsAfterPresetReplacement(disting);
      await _refreshStateFromManager(refreshBusNames: true);
    }
  }

  Future<void> loadPresetImpl(String name, bool append) async {
    final currentState = state;
    if (currentState is! DistingStateSynchronized || currentState.offline) {
      return;
    }
    final disting = requireDisting();
    _presetReplaced();

    // Loading a file changes the whole preset. Leave the old synchronized view
    // before sending it, then use the same full sync as a device connection.
    final loadingState = DistingState.connected(
      disting: disting,
      inputDevice: currentState.inputDevice,
      outputDevice: currentState.outputDevice,
      bridgeNt: currentState.bridgeNt,
      bridgeUrl: currentState.bridgeUrl,
      loading: true,
      syncStatus: 'Loading preset...',
      syncProgress: 0,
    );
    emit(loadingState);
    final fileSlotCount = await presetLoadCompletion.readPresetSlotCount(
      disting,
      name,
    );
    if (!_isLoadingPresetOn(disting)) return;
    try {
      await disting.requestLoadPreset(name, append);
    } catch (_) {
      if (!isClosed && identical(state, loadingState)) {
        emit(currentState.copyWith(loading: false));
      }
      rethrow;
    }

    // Cancel/disconnect while the load was being sent must not sync a different
    // connection or bring the old connection back into the UI.
    if (!_isLoadingPresetOn(disting)) return;

    // The NT builds the loaded algorithms after reporting the new preset name;
    // syncing straight away reads an empty or partial preset.
    final targetSlotCount = fileSlotCount == null
        ? null
        : math.min(
            DistingLimits.maxPresetSlots,
            (append ? currentState.slots.length : 0) + fileSlotCount,
          );
    await presetLoadCompletion.waitForSlots(
      disting,
      targetSlotCount: targetSlotCount,
      isCurrent: () => _isLoadingPresetOn(disting),
      onSlotCount: (count) {
        final waiting = state;
        if (waiting is! DistingStateConnected) return;
        emit(
          waiting.copyWith(
            syncStatus: targetSlotCount == null
                ? 'Loading preset... ($count slots)'
                : 'Loading preset... ($count of $targetSlotCount slots)',
          ),
        );
      },
    );
    if (!_isLoadingPresetOn(disting)) return;

    await _performSyncAndEmit(
      preserveSlotSpecificationsFrom: append ? currentState : null,
    );
    _refreshMemoryAfterDeviceMutation();
  }

  void _forgetSlotSpecificationsAfterPresetReplacement(
    IDistingMidiManager disting,
  ) {
    final currentState = state;
    if (currentState is! DistingStateSynchronized ||
        !identical(currentState.disting, disting)) {
      return;
    }
    emit(
      currentState.copyWith(
        slots: [
          for (final slot in currentState.slots)
            slot.copyWith(
              algorithm: slot.algorithm.copyWith(
                specifications: const [],
                hasAuthoritativeSpecifications: false,
              ),
            ),
        ],
      ),
    );
  }

  Future<void> renamePresetImpl(String newName) async {
    final currentState = state;
    if (currentState is! DistingStateSynchronized) return;

    final trimmed = newName.trim();
    // 1. Basic validation: no empty names, and no-op if name is unchanged
    if (trimmed.isEmpty || trimmed == currentState.presetName) return;

    // 2. Hardware limit: max 31 chars (plus null terminator).
    // We truncate to ensure the hardware doesn't reject or behave unpredictably.
    final finalName = trimmed.length > 31 ? trimmed.substring(0, 31) : trimmed;

    // 3. Final check: if truncation resulted in the same name, skip the write.
    if (finalName == currentState.presetName) return;

    // Optimistic update
    emit(currentState.copyWith(presetName: finalName, isDirty: true));

    final disting = currentState.disting;
    try {
      await disting.requestSetPresetName(finalName);
      await disting.requestSavePreset();
    } catch (_) {
      // Reconcile the optimistic state with device truth after a failed write.
      _renamePresetVerificationOperation?.cancel();
      _renamePresetVerificationOperation = CancelableOperation.fromFuture(
        Future.delayed(const Duration(milliseconds: 250), () async {
          final syncState = state;
          if (syncState is! DistingStateSynchronized ||
              !identical(syncState.disting, disting)) {
            return;
          }
          String? actual;
          try {
            actual = await disting.requestPresetName();
          } catch (_) {
            return;
          }
          final latestState = state;
          if (actual != null &&
              latestState is DistingStateSynchronized &&
              identical(latestState.disting, disting) &&
              latestState.presetName != actual) {
            emit(latestState.copyWith(presetName: actual));
          }
        }),
        onCancel: () {},
      );
      rethrow;
    }

    // Verification loop to ensure the name actually took
    _renamePresetVerificationOperation?.cancel();
    _renamePresetVerificationOperation = CancelableOperation.fromFuture(
      Future.delayed(const Duration(milliseconds: 500), () async {
        final syncState = state;
        if (syncState is! DistingStateSynchronized ||
            !identical(syncState.disting, disting)) {
          return;
        }
        String? actual;
        try {
          actual = await disting.requestPresetName();
        } catch (_) {
          return;
        }
        final latestState = state;
        if (actual != null &&
            latestState is DistingStateSynchronized &&
            identical(latestState.disting, disting) &&
            latestState.presetName != actual) {
          emit(latestState.copyWith(presetName: actual));
        }
      }),
      onCancel: () {},
    );
  }
}
