part of 'disting_cubit.dart';

class _RefreshDelegate {
  final DistingCubit _cubit;

  _RefreshDelegate(this._cubit);

  Future<void> cancelSync() async {
    _cubit.disconnect();
    await _cubit.loadDevices();
  }

  /// Refreshes the state from the current manager (online or offline).
  /// By default, performs a fast refresh of preset data only.
  /// Set [fullRefresh] to true to also re-download the algorithm library (online only).
  Future<void> refresh({bool fullRefresh = false}) async {
    final currentState = _cubit.state;
    if (currentState is DistingStateSynchronized) {
      if (!currentState.offline &&
          !currentState.demo &&
          _cubit._connectionDelegate.hasPendingReconnect) {
        final reconnected = await _cubit._connectionDelegate
            .tryReconnectPendingForUserRefresh();
        if (!reconnected) return;
      }
      final refreshedState = _cubit.state;
      if (refreshedState is! DistingStateSynchronized) return;
      if (fullRefresh && !refreshedState.offline) {
        await _cubit._performSyncAndEmit();
        _cubit._memoryDelegate.refreshAfterDeviceMutation();
        return;
      }

      await _cubit._refreshStateFromManager(refreshBusNames: true);

      if (!refreshedState.offline &&
          _cubit._algorithmLibraryDelegate.shouldRefreshAlgorithms(
            refreshedState,
          )) {
        _cubit._algorithmLibraryDelegate.refreshAlgorithmsInBackground();
      }
    }
  }
}
