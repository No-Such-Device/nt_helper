part of 'disting_cubit.dart';

class _AlgorithmLibraryDelegate {
  _AlgorithmLibraryDelegate(this._cubit);

  final DistingCubit _cubit;
  int _session = 0;
  Object? _owner;
  IDistingMidiManager? _manager;
  Future<List<AlgorithmInfo>>? _flight;
  Completer<void>? _cancelled;
  DistingRequestCancellation? _requestCancellation;
  bool _flightRescans = false;

  int get session => _session;
  bool get isLoadingInBackground => _flight != null;
  bool get isAvailable {
    final state = _cubit.state;
    return state is DistingStateSynchronized &&
        ownsSession(state.disting, _session);
  }

  bool ownsSession(IDistingMidiManager manager, int session) {
    final state = _cubit.state;
    return !_cubit.isClosed &&
        session == _session &&
        state is DistingStateSynchronized &&
        !state.offline &&
        !state.demo &&
        identical(state.disting, manager) &&
        !_cubit._connectionDelegate.isTransportDisconnected;
  }

  void onStateWillChange(DistingState next) {
    final previous = _cubit.state;
    if (previous is DistingStateSynchronized &&
        (next is! DistingStateSynchronized ||
            !identical(previous.disting, next.disting) ||
            previous.offline != next.offline ||
            previous.demo != next.demo)) {
      dispose();
    }
  }

  void dispose({bool clearStatus = false}) {
    _session++;
    _cancelled?.complete();
    _requestCancellation?.cancel();
    _requestCancellation = null;
    _cancelled = null;
    _owner = null;
    _manager = null;
    _flight = null;
    final state = _cubit.state;
    if (clearStatus &&
        state is DistingStateSynchronized &&
        state.algorithmLibraryLoading) {
      _cubit._emitState(
        state.copyWith(
          algorithmLibraryLoading: false,
          algorithmLibraryError:
              'Algorithm refresh cancelled because connection changed.',
        ),
      );
    }
  }

  Future<bool> waitForBackgroundLoads(Duration timeout) async {
    final flight = _flight;
    if (flight == null) {
      final state = _cubit.state;
      return state is DistingStateSynchronized &&
          state.algorithmLibraryError == null;
    }
    try {
      await flight.timeout(timeout);
      return true;
    } on TimeoutException {
      return false;
    } catch (_) {
      return false;
    }
  }

  // Demo uses its own manager and never reads or writes the legacy live cache.
  Future<List<AlgorithmInfo>> fetchAlgorithmsWithPriority(
    IDistingMidiManager manager,
  ) async {
    final count = await manager.requestNumberOfAlgorithms();
    if (count == null || count < 0) {
      throw StateError('Algorithm count is unavailable.');
    }
    final algorithms = <AlgorithmInfo>[];
    for (var index = 0; index < count; index++) {
      final info = await manager.requestAlgorithmInfo(index);
      if (info == null || info.algorithmIndex != index) {
        throw StateError('Algorithm $index is unavailable.');
      }
      algorithms.add(info);
    }
    return algorithms;
  }

  bool shouldRefreshAlgorithms(DistingStateSynchronized state) =>
      !state.demo && state.algorithms.isEmpty;

  Future<void> refreshAlgorithmsInBackground() async {
    try {
      await refreshAlgorithmsNow();
    } catch (_) {
      // The transaction retains the usable list and publishes its error.
    }
  }

  Future<List<AlgorithmInfo>> refreshAlgorithms() => _refresh(rescan: true);
  Future<void> rescanPlugins() async => await refreshAlgorithms();
  Future<List<AlgorithmInfo>> refreshAlgorithmsNow() => _refresh(rescan: false);

  Future<List<AlgorithmInfo>> refreshAfterInstall(
    IDistingMidiManager manager,
    int session,
  ) async {
    if (!ownsSession(manager, session)) {
      throw StateError('Connection changed during installation.');
    }
    // An earlier read must finish before discovery of the newly uploaded file.
    final earlier = _flight;
    if (earlier != null) {
      try {
        await earlier;
      } catch (_) {}
    }
    if (!ownsSession(manager, session)) {
      throw StateError('Connection changed during installation.');
    }
    return _refresh(rescan: true);
  }

  Future<List<AlgorithmInfo>> _refresh({required bool rescan}) {
    final state = _cubit.state;
    if (state is! DistingStateSynchronized || !isAvailable) {
      return Future.error(
        StateError('Connect a live Disting NT to refresh the algorithm list.'),
      );
    }
    if (_flight != null && identical(_manager, state.disting)) {
      if (rescan && state.firmwareVersion.hasPluginRescan && !_flightRescans) {
        return _rescanAfterRead(state.disting, _session, _flight!);
      }
      return _flight!;
    }
    final owner = Object();
    final cancelled = Completer<void>();
    final cancellation = DistingRequestCancellation();
    final result = Completer<List<AlgorithmInfo>>();
    final session = _session;
    _owner = owner;
    _manager = state.disting;
    _cancelled = cancelled;
    _requestCancellation = cancellation;
    _flight = result.future;
    _flightRescans = rescan && state.firmwareVersion.hasPluginRescan;
    _cubit._emitState(
      state.copyWith(
        algorithmLibraryLoading: true,
        algorithmLibraryError: null,
      ),
    );
    unawaited(() async {
      try {
        final algorithms = await _readCatalog(
          state.disting,
          session,
          owner,
          cancelled.future,
          cancellation,
          rescan: rescan && state.firmwareVersion.hasPluginRescan,
        );
        _checkOwner(state.disting, session, owner);
        final current = _cubit.state as DistingStateSynchronized;
        _cubit._emitState(
          current.copyWith(
            algorithms: algorithms,
            algorithmLibraryLoading: false,
            algorithmLibraryError: null,
          ),
        );
        result.complete(algorithms);
      } catch (error, stack) {
        cancellation.cancel();
        if (_isOwner(state.disting, session, owner)) {
          final current = _cubit.state as DistingStateSynchronized;
          _cubit._emitState(
            current.copyWith(
              algorithmLibraryLoading: false,
              algorithmLibraryError: 'Could not refresh algorithm list: $error',
            ),
          );
        }
        result.completeError(error, stack);
      } finally {
        if (identical(_owner, owner)) {
          _flight = null;
          _owner = null;
          _manager = null;
          _cancelled = null;
          _requestCancellation = null;
        }
      }
    }());
    return result.future;
  }

  Future<List<AlgorithmInfo>> _rescanAfterRead(
    IDistingMidiManager manager,
    int session,
    Future<List<AlgorithmInfo>> read,
  ) async {
    try {
      await read;
    } catch (_) {}
    if (!ownsSession(manager, session)) {
      throw StateError('Connection changed before algorithm rescan.');
    }
    return _refresh(rescan: true);
  }

  bool _isOwner(IDistingMidiManager manager, int session, Object owner) =>
      identical(_owner, owner) && ownsSession(manager, session);

  void _checkOwner(IDistingMidiManager manager, int session, Object owner) {
    if (!_isOwner(manager, session, owner)) {
      throw StateError(
        'Algorithm refresh cancelled because connection changed.',
      );
    }
  }

  Future<List<AlgorithmInfo>> _readCatalog(
    IDistingMidiManager manager,
    int session,
    Object owner,
    Future<void> cancelled,
    DistingRequestCancellation cancellation, {
    required bool rescan,
  }) async {
    final deadline = Stopwatch()..start();
    var totalBudget = const Duration(seconds: 30);
    final requestBudget = Duration(
      milliseconds:
          SettingsService().requestTimeout * 5 +
          SettingsService().interMessageDelay * 20 +
          1000,
    );
    Future<T> read<T>(Future<T> Function() request, {Duration? budget}) async {
      _checkOwner(manager, session, owner);
      final remaining = totalBudget - deadline.elapsed;
      if (remaining <= Duration.zero) {
        throw TimeoutException('Algorithm refresh deadline exceeded.');
      }
      final limit = budget ?? requestBudget;
      try {
        final result = await Future.any<T>([
          request(),
          cancelled.then<T>(
            (_) => throw StateError('Algorithm refresh cancelled.'),
          ),
        ]).timeout(remaining < limit ? remaining : limit);
        _checkOwner(manager, session, owner);
        return result;
      } catch (_) {
        cancellation.cancel();
        _checkOwner(manager, session, owner);
        rethrow;
      }
    }

    final transport = manager is AlgorithmCatalogTransport
        ? manager as AlgorithmCatalogTransport
        : null;
    Future<int?> count() => transport == null
        ? manager.requestNumberOfAlgorithms()
        : transport.requestNumberOfAlgorithms(cancellation: cancellation);
    Future<AlgorithmInfo?> algorithmInfo(int index) => transport == null
        ? manager.requestAlgorithmInfo(index)
        : transport.requestAlgorithmInfo(index, cancellation: cancellation);
    if (rescan) {
      await read(
        () => transport == null
            ? manager.requestRescanPlugins()
            : transport.requestRescanPlugins(cancellation: cancellation),
        budget: const Duration(seconds: 11),
      );
    }
    String? previous;
    for (var attempt = 0; attempt < 3; attempt++) {
      final algorithmCount = await read(count);
      if (algorithmCount == null || algorithmCount < 0) {
        throw StateError('Algorithm count is unavailable.');
      }
      totalBudget = Duration(seconds: (30 + algorithmCount * 3).clamp(30, 600));
      final algorithms = <AlgorithmInfo>[];
      for (var index = 0; index < algorithmCount; index++) {
        final info = await read(() => algorithmInfo(index));
        if (info == null || info.algorithmIndex != index) {
          throw StateError('Incomplete algorithm list at index $index.');
        }
        algorithms.add(info);
      }
      final finalCount = await read(count);
      if (finalCount == null) {
        throw StateError('Algorithm count is unavailable.');
      }
      final signature = jsonEncode(algorithms.map((a) => a.toJson()).toList());
      if (algorithmCount == finalCount && (!rescan || previous == signature)) {
        return List.unmodifiable(algorithms);
      }
      // ACK is not readiness evidence. Compare complete fresh snapshots; never
      // replay the rescan mutation or treat a delay as proof of completion.
      previous = algorithmCount == finalCount ? signature : null;
    }
    throw StateError('Algorithm list did not settle after fresh reads.');
  }
}
