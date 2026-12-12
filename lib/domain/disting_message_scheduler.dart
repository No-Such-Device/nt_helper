// disting_message_scheduler.dart - Simple Sequential Scheduler
// -----------------------------------------------------------------------------
// Redesigned for reliability and performance:
// • Simple state machine: idle → sending → waiting → idle
// • Sequential processing: one request at a time
// • Single timer approach: no complex timer chains
// • Immediate processing when idle
// • Retains device filtering and sysEx ID support
// • Auto-recovery from MIDI stream corruption
// -----------------------------------------------------------------------------

import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_midi_command/flutter_midi_command.dart';

// Domain classes
import 'package:nt_helper/domain/disting_nt_sysex.dart';
import 'package:nt_helper/domain/disting_request_control.dart';
import 'package:nt_helper/domain/request_key.dart';
import 'package:nt_helper/domain/sd_card_operation.dart';
import 'package:nt_helper/domain/sysex/response_factory.dart';
import 'package:nt_helper/domain/sysex/responses/file_chunk_response.dart';
import 'package:nt_helper/domain/sysex/responses/parameter_pages_response.dart';
import 'package:nt_helper/domain/sysex/sysex_parser.dart';
import 'package:nt_helper/domain/transport/disting_transport.dart';
import 'package:nt_helper/domain/transport/midi_disting_transport.dart';

// -----------------------------------------------------------------------------
// Response expectation enum
// -----------------------------------------------------------------------------

enum ResponseExpectation {
  required, // Must get a response or throw TimeoutException
  optional, // OK to get null (no response)
  none, // Fire-and-forget
}

/// Whether a request may be sent again after a timeout/receive failure.
/// A write may already have executed even if its acknowledgement was lost.
enum RequestReplayPolicy { allow, never }

enum ResponseAttributionPolicy {
  bestEffort,
  failWhenAmbiguous,
  rejectAmbiguousResponse,
}

final class AmbiguousResponseAttributionException extends StateError {
  AmbiguousResponseAttributionException({bool sdCard = false})
    : super(
        'Cannot establish response attribution because an earlier request may '
        'still respond.'
        '${sdCard ? ' ${SdCardDownloadException.recoveryInstructions}' : ''}',
      );
}

// -----------------------------------------------------------------------------
// Scheduler state
// -----------------------------------------------------------------------------

typedef CcCallback = void Function(int channel, int cc, int value);

enum _SchedulerState { idle, sending, waitingForResponse }

// -----------------------------------------------------------------------------
// Internal request representation
// -----------------------------------------------------------------------------

class _ScheduledRequest {
  _ScheduledRequest({
    required this.id,
    required this.packet,
    required this.key,
    required this.expectation,
    required this.completer,
    required this.timeout,
    required this.maxRetries,
    required this.retryDelay,
    required this.attributionPolicy,
    required this.replayPolicy,
    this.downloadBytes,
    this.rawResponseMatcher,
    this.preflight,
  });

  final int id;
  final Uint8List packet;
  final RequestKey key;
  final ResponseExpectation expectation;
  final Completer<dynamic> completer;
  final Duration timeout;
  final int maxRetries;
  final Duration retryDelay;
  final ResponseAttributionPolicy attributionPolicy;
  final RequestReplayPolicy replayPolicy;
  final int? downloadBytes;
  final bool Function(Uint8List)? rawResponseMatcher;
  final void Function()? preflight;

  int attemptCount = 0;
  int transferErrorRecoveryCount = 0;
  int sentRequestCount = 0;
  int matchingResponseCount = 0;
  bool attributionStarted = false;
  Timer? timeoutTimer;
  Timer? downloadDeadline;
  void Function()? removeCancellationListener;

  /// Stopwatch to measure round-trip time from send to response
  final Stopwatch stopwatch = Stopwatch();

  void startTimeout(void Function() onTimeout) {
    timeoutTimer?.cancel();
    if (expectation != ResponseExpectation.none) {
      timeoutTimer = Timer(timeout, onTimeout);
    }
  }

  void dispose() {
    timeoutTimer?.cancel();
    downloadDeadline?.cancel();
    removeCancellationListener?.call();
    removeCancellationListener = null;
  }
}

// -----------------------------------------------------------------------------
// Response Demultiplexer
// -----------------------------------------------------------------------------

class _ActiveHandler {
  _ActiveHandler({
    required this.key,
    required this.onMatch,
    required this.onAmbiguous,
  });

  final RequestKey key;
  final void Function(DistingNTParsedMessage) onMatch;
  final void Function() onAmbiguous;
}

class _ExpiredHandler {
  _ExpiredHandler({required this.key, required this.expiredAt});

  final RequestKey key;
  final DateTime expiredAt;
}

final class _AttributionEndpointKey {
  const _AttributionEndpointKey({
    required this.inputDeviceId,
    required this.sysExId,
  });

  final String inputDeviceId;
  final int sysExId;

  @override
  bool operator ==(Object other) =>
      other is _AttributionEndpointKey &&
      inputDeviceId == other.inputDeviceId &&
      sysExId == other.sysExId;

  @override
  int get hashCode => Object.hash(inputDeviceId, sysExId);
}

/// One response that may still arrive for an earlier request.
final class _ResponseDebt {
  const _ResponseDebt({required this.key, required this.fromBestEffortRequest});

  final RequestKey key;
  final bool fromBestEffortRequest;
}

/// Tracks response debt for requests whose wire protocol has no transaction ID.
///
/// The tracker is shared by schedulers using the same MIDI command and endpoint,
/// so disposing and replacing a manager cannot make an old packet attributable
/// to the replacement. Strict callers are always tracked. Ordinary 0x40 reads
/// are also tracked because their late same-slot responses are indistinguishable
/// from a strict respecification readback. Debt remains until matching packets
/// drain it. A confirmed Darwin endpoint loss also retires download debt.
/// Elapsed time cannot make an indistinguishable packet safe to attribute.
final class _StrictResponseAttribution {
  _ScheduledRequest? _activeRequest;
  final List<_ResponseDebt> _responseDebt = [];

  bool begin(_ScheduledRequest request) {
    final blocksBeforeSend =
        request.attributionPolicy ==
        ResponseAttributionPolicy.failWhenAmbiguous;
    if (_activeRequest != null ||
        (blocksBeforeSend &&
            _responseDebt.any(
              (debt) =>
                  debt.key == request.key ||
                  (debt.key.sdCardOperation != null &&
                      request.key.sdCardOperation != null &&
                      debt.key.sysExId == request.key.sysExId),
            ))) {
      return false;
    }
    _activeRequest = request;
    return true;
  }

  void markSent(_ScheduledRequest request) {
    if (_tracksResponseDebt(request)) {
      request.sentRequestCount++;
    }
  }

  void markResponse(_ScheduledRequest request) {
    if (_tracksResponseDebt(request)) {
      request.matchingResponseCount++;
    }
  }

  void finish(_ScheduledRequest request) {
    if (_tracksResponseDebt(request)) {
      final unresolved =
          request.sentRequestCount - request.matchingResponseCount;
      for (var i = 0; i < unresolved; i++) {
        _responseDebt.add(
          _ResponseDebt(
            key: request.key,
            fromBestEffortRequest:
                request.attributionPolicy ==
                ResponseAttributionPolicy.bestEffort,
          ),
        );
      }
    }

    if (identical(_activeRequest, request)) {
      _activeRequest = null;
    }
  }

  bool consumeAmbiguousForActive(DistingNTParsedMessage parsed) {
    final activeRequest = _activeRequest;
    if (activeRequest == null ||
        activeRequest.attributionPolicy !=
            ResponseAttributionPolicy.rejectAmbiguousResponse ||
        !activeRequest.key.matchesStrict(parsed)) {
      return false;
    }

    final debtIndex = _responseDebt.indexWhere(
      (debt) => debt.key.matchesStrict(parsed),
    );
    if (debtIndex == -1) return false;

    _responseDebt.removeAt(debtIndex);
    return true;
  }

  bool consumeUnattributed(
    DistingNTParsedMessage parsed, {
    required bool allowBestEffortDebt,
  }) {
    final activeRequest = _activeRequest;
    if (activeRequest != null && activeRequest.key.matchesStrict(parsed)) {
      return false;
    }

    final debtIndex = _responseDebt.indexWhere(
      (debt) =>
          debt.key.matchesStrict(parsed) &&
          (allowBestEffortDebt || !debt.fromBestEffortRequest),
    );
    if (debtIndex == -1) return false;

    _responseDebt.removeAt(debtIndex);
    return true;
  }

  bool get hasPendingDownload => _responseDebt.any(
    (debt) => debt.key.sdCardOperation == SdCardOperation.fileDownload,
  );

  void retireDownloadReply() {
    _responseDebt.removeWhere(
      (debt) => debt.key.sdCardOperation == SdCardOperation.fileDownload,
    );
  }

  bool _tracksResponseDebt(_ScheduledRequest request) =>
      request.expectation != ResponseExpectation.none &&
      (request.attributionPolicy != ResponseAttributionPolicy.bestEffort ||
          request.key.messageType == DistingNTRespMessageType.respAlgorithm);
}

final Expando<Map<_AttributionEndpointKey, _StrictResponseAttribution>>
_strictAttributionByMidi = Expando('Disting strict response attribution');

_StrictResponseAttribution _strictAttributionFor({
  required Object attributionScope,
  required String endpointId,
  required int sysExId,
}) {
  final endpointStates = _strictAttributionByMidi[attributionScope] ??= {};
  final endpoint = _AttributionEndpointKey(
    inputDeviceId: endpointId,
    sysExId: sysExId,
  );
  return endpointStates.putIfAbsent(endpoint, _StrictResponseAttribution.new);
}

class _ResponseDemux {
  _ResponseDemux(this._strictAttribution);

  final _StrictResponseAttribution _strictAttribution;
  _ActiveHandler? _activeHandler;
  final List<_ExpiredHandler> _expiredHandlers = [];
  final List<void Function(DistingNTParsedMessage)> _observers = [];

  int staleResponsesAbsorbed = 0;
  int unmatchedResponsesDiscarded = 0;

  int get expiredHandlerCount => _expiredHandlers.length;

  static const int _maxExpiredHandlers = 20;
  static const Duration _expiredHandlerMaxAge = Duration(seconds: 30);

  void registerActive(
    RequestKey key,
    void Function(DistingNTParsedMessage) onMatch, {
    required void Function() onAmbiguous,
  }) {
    _activeHandler = _ActiveHandler(
      key: key,
      onMatch: onMatch,
      onAmbiguous: onAmbiguous,
    );
  }

  void expireActive() {
    final handler = _activeHandler;
    if (handler != null) {
      _activeHandler = null;
      _expiredHandlers.add(
        _ExpiredHandler(key: handler.key, expiredAt: clock.now()),
      );
    }
  }

  void discardActive() {
    _activeHandler = null;
  }

  void addObserver(void Function(DistingNTParsedMessage) observer) {
    _observers.add(observer);
  }

  void removeObserver(void Function(DistingNTParsedMessage) observer) {
    _observers.remove(observer);
  }

  void dispatch(DistingNTParsedMessage parsed) {
    // 1. A strict verification request may be sent while an older response is
    // still owed. Reject an indistinguishable stale packet before it crosses
    // either the request or passive-observer boundary.
    if (_strictAttribution.consumeAmbiguousForActive(parsed)) {
      staleResponsesAbsorbed++;
      _removeExpiredMatch(parsed);
      final handler = _activeHandler;
      _activeHandler = null;
      handler?.onAmbiguous();
      return;
    }

    // 2. Drain unattributed strict debt, plus ordinary 0x40 debt when doing so
    // cannot change the historical active-first behavior of a best-effort read.
    final activeHandlerMatches = _activeHandler?.key.matches(parsed) ?? false;
    if (_strictAttribution.consumeUnattributed(
      parsed,
      allowBestEffortDebt: !activeHandlerMatches,
    )) {
      staleResponsesAbsorbed++;
      _removeExpiredMatch(parsed);
      return;
    }

    // 3. Notify passive observers only after stale response debt is excluded.
    for (final observer in _observers) {
      try {
        observer(parsed);
      } catch (_) {}
    }

    // 4. Check the active handler. Best-effort requests retain the historical
    // active-first behavior; strict verification requests reached here only
    // when no indistinguishable response debt exists.
    if (_activeHandler != null && _activeHandler!.key.matches(parsed)) {
      final handler = _activeHandler!;
      _activeHandler = null;
      handler.onMatch(parsed);
      return;
    }

    // 5. Check expired handlers (oldest first) — absorb stale responses
    final expiredMatch = _expiredHandlers.indexWhere(
      (h) => h.key.matchesStrict(parsed),
    );
    if (expiredMatch != -1) {
      _expiredHandlers.removeAt(expiredMatch);
      staleResponsesAbsorbed++;
      return;
    }

    // 6. No match — discard cleanly
    unmatchedResponsesDiscarded++;

    // Lazy cleanup of old expired handlers
    _cleanupExpiredHandlers();
  }

  void _removeExpiredMatch(DistingNTParsedMessage parsed) {
    final expiredMatch = _expiredHandlers.indexWhere(
      (handler) => handler.key.matchesStrict(parsed),
    );
    if (expiredMatch != -1) {
      _expiredHandlers.removeAt(expiredMatch);
    }
  }

  void _cleanupExpiredHandlers() {
    if (_expiredHandlers.isEmpty) return;

    final now = clock.now();
    _expiredHandlers.removeWhere(
      (h) => now.difference(h.expiredAt) > _expiredHandlerMaxAge,
    );

    // Cap the list size
    while (_expiredHandlers.length > _maxExpiredHandlers) {
      _expiredHandlers.removeAt(0);
    }
  }

  void clear() {
    _activeHandler = null;
    _expiredHandlers.clear();
  }
}

// -----------------------------------------------------------------------------
// RTT Statistics per message type
// -----------------------------------------------------------------------------

class _RttStats {
  int count = 0;
  int timeouts = 0;
  Duration total = Duration.zero;
  Duration min = const Duration(days: 1);
  Duration max = Duration.zero;
  Duration? last;

  void record(Duration rtt) {
    count++;
    total += rtt;
    last = rtt;
    if (rtt < min) min = rtt;
    if (rtt > max) max = rtt;
  }

  void recordTimeout() {
    timeouts++;
  }

  double get avgMs => count > 0 ? total.inMicroseconds / count / 1000 : 0;
  double get minMs => count > 0 ? min.inMicroseconds / 1000 : 0;
  double get maxMs => count > 0 ? max.inMicroseconds / 1000 : 0;
  double get lastMs => last != null ? last!.inMicroseconds / 1000 : 0;

  Map<String, dynamic> toJson() => {
    'count': count,
    'timeouts': timeouts,
    'avgMs': avgMs.toStringAsFixed(2),
    'minMs': minMs.toStringAsFixed(2),
    'maxMs': maxMs.toStringAsFixed(2),
    'lastMs': lastMs.toStringAsFixed(2),
  };
}

// -----------------------------------------------------------------------------
// Simple Sequential Message Scheduler
// -----------------------------------------------------------------------------

class DistingMessageScheduler {
  DistingMessageScheduler({
    required MidiCommand midiCommand,
    required MidiDevice inputDevice,
    required MidiDevice outputDevice,
    required int sysExId,
    Duration messageInterval = const Duration(milliseconds: 50),
    Duration defaultTimeout = const Duration(milliseconds: 1000),
    int defaultMaxRetries = 5,
    Duration defaultRetryDelay = Duration.zero,
  }) : this.fromTransport(
         transport: MidiDistingTransport(
           midiCommand: midiCommand,
           inputDevice: inputDevice,
           outputDevice: outputDevice,
         ),
         sysExId: sysExId,
         messageInterval: messageInterval,
         defaultTimeout: defaultTimeout,
         defaultMaxRetries: defaultMaxRetries,
         defaultRetryDelay: defaultRetryDelay,
         ownsTransport: true,
       );

  DistingMessageScheduler.fromTransport({
    required DistingTransport transport,
    required this._sysExId,
    Duration messageInterval = const Duration(milliseconds: 50),
    Duration defaultTimeout = const Duration(milliseconds: 1000),
    this.defaultMaxRetries = 5,
    Duration defaultRetryDelay = Duration.zero,
    bool ownsTransport = false,
  }) : _transport = transport,
       _disposeOwnedTransport = ownsTransport,
       messageInterval = _normalizeDuration(messageInterval),
       defaultTimeout = _effectiveDefaultTimeout(
         _normalizeDuration(defaultTimeout),
         transport.minimumDefaultTimeout,
       ),
       defaultRetryDelay = _normalizeDuration(defaultRetryDelay) {
    _transport.onWrongDevicePacket = () => _packetsFromWrongDevice++;
    _strictAttribution = _strictAttributionFor(
      attributionScope: _transport.attributionScope,
      endpointId: _transport.endpointId,
      sysExId: _sysExId,
    );
    _demux = _ResponseDemux(_strictAttribution);
    _subscription = _transport.incomingPackets?.listen(
      _handleIncomingPacket,
      onError: _handleSubscriptionError,
      onDone: _handleSubscriptionDone,
      cancelOnError: false,
    );
    if (_subscription == null) {
      _subscriptionActive = false;
    }
  }

  // Transport and device configuration
  final DistingTransport _transport;
  final bool _disposeOwnedTransport;
  final int _sysExId;

  static Duration _effectiveDefaultTimeout(
    Duration configured,
    Duration minimum,
  ) => configured < minimum ? minimum : configured;

  static const bool _diagnosticsEnabled = true;
  static int _nextRequestId = 0;
  static const int _maxTransferErrorRecoveries = 1;

  // Timing configuration
  final Duration messageInterval;
  final Duration defaultTimeout;
  final int defaultMaxRetries;
  final Duration defaultRetryDelay;

  // State management
  _SchedulerState _state = _SchedulerState.idle;
  bool _disposed = false;
  final Queue<_ScheduledRequest> _queue = Queue();
  _ScheduledRequest? _currentRequest;
  Timer? _nextProcessTimer;
  Timer? _retryTimer;
  StreamSubscription? _subscription;

  // Response demultiplexer
  late final _StrictResponseAttribution _strictAttribution;
  late final _ResponseDemux _demux;

  // CC callback for receiving MIDI CC messages from the device
  CcCallback? _ccCallback;

  void setCcCallback(CcCallback callback) {
    _ccCallback = callback;
  }

  void clearCcCallback() {
    _ccCallback = null;
  }

  // Diagnostic counters
  int _totalPacketsReceived = 0;
  int _sysexPacketsReceived = 0;
  int _nonSysexPacketsReceived = 0;
  int _ccMessagesDispatched = 0;
  int _packetsFromWrongDevice = 0;
  DateTime? _lastPacketTime;
  bool _subscriptionActive = true;
  String? _lastSubscriptionError;

  // RTT (Round-Trip Time) tracking - overall stats
  int _totalRequestsCompleted = 0;
  int _totalRequestsTimedOut = 0;
  Duration _totalRtt = Duration.zero;
  Duration _minRtt = const Duration(days: 1); // Start high
  Duration _maxRtt = Duration.zero;
  Duration? _lastRtt;

  // RTT tracking per message type
  final Map<DistingNTRespMessageType, _RttStats> _rttByMessageType = {};

  // Track slow Algorithm Info requests by algorithm index (for debugging)
  static const Duration _slowThreshold = Duration(milliseconds: 50);
  final Map<int, Duration> _slowAlgorithmInfoByIndex = {};

  // Consecutive timeout tracking for stream health detection
  int _consecutiveTimeouts = 0;
  static const int _maxConsecutiveTimeoutsBeforeRecovery = 3;

  // Track if device connection is suspected broken (to skip risky disconnect)
  bool _deviceConnectionSuspectedBroken = false;

  static const _maxBufferedSysExBytes = 1024 * 1024;
  final List<int> _sysExBuffer = [];
  bool _isBufferingSysEx = false;
  bool _drainingDownload = false;
  FileDownloadDecoder? _downloadFrame;

  // ---------------------------------------------------------------------------
  // Public API
  // ---------------------------------------------------------------------------

  static Duration _normalizeDuration(Duration duration) {
    if (duration.isNegative) {
      return Duration.zero;
    }
    return duration;
  }

  /// Returns diagnostic information about the scheduler's MIDI stream health.
  Map<String, dynamic> getDiagnostics() {
    final now = clock.now();
    final timeSinceLastPacket = _lastPacketTime != null
        ? now.difference(_lastPacketTime!).inMilliseconds
        : -1;

    final avgRttMs = _totalRequestsCompleted > 0
        ? (_totalRtt.inMicroseconds / _totalRequestsCompleted / 1000)
              .toStringAsFixed(2)
        : 'N/A';

    return {
      'subscriptionActive': _subscriptionActive,
      'lastSubscriptionError': _lastSubscriptionError,
      'totalPacketsReceived': _totalPacketsReceived,
      'sysexPacketsReceived': _sysexPacketsReceived,
      'nonSysexPacketsReceived': _nonSysexPacketsReceived,
      'ccMessagesDispatched': _ccMessagesDispatched,
      'ccCallbackRegistered': _ccCallback != null,
      'packetsFromWrongDevice': _packetsFromWrongDevice,
      'timeSinceLastPacketMs': timeSinceLastPacket,
      'currentState': _state.name,
      'queueLength': _queue.length,
      'hasCurrentRequest': _currentRequest != null,
      'currentRequestCompleted':
          _currentRequest?.completer.isCompleted ?? false,
      // RTT statistics
      'rttRequestsCompleted': _totalRequestsCompleted,
      'rttRequestsTimedOut': _totalRequestsTimedOut,
      'rttLastMs': _lastRtt?.inMicroseconds != null
          ? (_lastRtt!.inMicroseconds / 1000).toStringAsFixed(2)
          : 'N/A',
      'rttAvgMs': avgRttMs,
      'rttMinMs': _totalRequestsCompleted > 0
          ? (_minRtt.inMicroseconds / 1000).toStringAsFixed(2)
          : 'N/A',
      'rttMaxMs': _totalRequestsCompleted > 0
          ? (_maxRtt.inMicroseconds / 1000).toStringAsFixed(2)
          : 'N/A',
      // Response demux diagnostics
      'staleResponsesAbsorbed': _demux.staleResponsesAbsorbed,
      'unmatchedResponsesDiscarded': _demux.unmatchedResponsesDiscarded,
      'expiredHandlerCount': _demux.expiredHandlerCount,
    };
  }

  /// Returns RTT statistics broken down by message type.
  Map<String, Map<String, dynamic>> getRttStatsByMessageType() {
    final result = <String, Map<String, dynamic>>{};
    for (final entry in _rttByMessageType.entries) {
      result[entry.key.name] = entry.value.toJson();
    }
    return result;
  }

  /// Returns slow Algorithm Info requests by algorithm index.
  /// Only includes requests that exceeded the slow threshold (50ms).
  /// Returns map of algorithmIndex -> duration in milliseconds.
  Map<int, double> getSlowAlgorithmInfo() {
    return _slowAlgorithmInfoByIndex.map(
      (index, duration) => MapEntry(index, duration.inMicroseconds / 1000),
    );
  }

  /// Records an RTT measurement for both overall and per-message-type stats.
  void _recordRtt(
    Duration rtt,
    DistingNTRespMessageType messageType, {
    int? libraryIndex,
  }) {
    // Update overall stats
    _totalRequestsCompleted++;
    _totalRtt += rtt;
    _lastRtt = rtt;
    if (rtt < _minRtt) _minRtt = rtt;
    if (rtt > _maxRtt) _maxRtt = rtt;

    // Update per-message-type stats
    _rttByMessageType.putIfAbsent(messageType, () => _RttStats());
    _rttByMessageType[messageType]!.record(rtt);

    // Track slow Algorithm Info requests by library index
    if (messageType == DistingNTRespMessageType.respAlgorithmInfo &&
        libraryIndex != null &&
        rtt > _slowThreshold) {
      // Keep the slowest time for each library index
      final existing = _slowAlgorithmInfoByIndex[libraryIndex];
      if (existing == null || rtt > existing) {
        _slowAlgorithmInfoByIndex[libraryIndex] = rtt;
      }
    }
  }

  /// Records a timeout for stats tracking.
  void _recordTimeout(DistingNTRespMessageType? messageType) {
    _totalRequestsTimedOut++;
    // Track timeout per message type if known
    if (messageType != null) {
      _rttByMessageType.putIfAbsent(messageType, () => _RttStats());
      _rttByMessageType[messageType]!.recordTimeout();
    }
  }

  /// Attempts to re-establish the MIDI subscription if it's dead.
  void tryReconnectSubscription() {
    if (_disposed) return;
    _subscription?.cancel();
    _subscriptionActive = false;

    _subscription = _transport.incomingPackets?.listen(
      _handleIncomingPacket,
      onError: _handleSubscriptionError,
      onDone: _handleSubscriptionDone,
      cancelOnError: false,
    );

    if (_subscription != null) {
      _subscriptionActive = true;
      _lastSubscriptionError = null;
    }
  }

  /// Resets internal MIDI state without full disconnect/reconnect.
  /// Clears buffers, resets counters, and re-subscribes to the stream.
  /// Does NOT affect the current request - caller is responsible for that.
  void _resetInternalState() {
    if (_disposed) return;
    _consecutiveTimeouts = 0;
    if (_hasPendingDownloadFrame) return;
    _resetSysExFrame();

    // Re-establish subscription
    _subscription?.cancel();
    _subscriptionActive = false;

    _subscription = _transport.incomingPackets?.listen(
      _handleIncomingPacket,
      onError: _handleSubscriptionError,
      onDone: _handleSubscriptionDone,
      cancelOnError: false,
    );

    if (_subscription != null) {
      _subscriptionActive = true;
      _lastSubscriptionError = null;
      _totalPacketsReceived = 0;
      _sysexPacketsReceived = 0;
      _nonSysexPacketsReceived = 0;
      _ccMessagesDispatched = 0;
      _packetsFromWrongDevice = 0;
    }
  }

  /// Forces a full transport disconnect/reconnect cycle.
  /// This is used to recover from corrupted MIDI state caused by rogue
  /// non-SysEx bytes that break CoreMIDI/flutter_midi_command.
  Future<void> forceDeviceReconnect() async {
    if (_disposed) return;
    // Cancel current subscription first (safe operation)
    _subscription?.cancel();
    _subscription = null;
    _subscriptionActive = false;

    // IMPORTANT: If we suspect the device connection is broken (e.g., device was
    // unplugged), we skip the disconnect call entirely. Calling disconnectDevice
    // on an invalid handle can crash the native MIDI library on Windows.
    if (!_deviceConnectionSuspectedBroken) {
      try {
        await _transport.disconnect();
      } catch (e) {
        _deviceConnectionSuspectedBroken = true;
      }
    }

    // Brief delay to let the system settle
    await Future.delayed(const Duration(milliseconds: 500));
    if (_disposed) return;

    // Try to reconnect the transport
    try {
      await _transport.connect();
      if (_disposed) return;
      _deviceConnectionSuspectedBroken = false;
    } catch (e) {
      _deviceConnectionSuspectedBroken = true;
      return;
    }

    // Re-establish subscription
    await Future.delayed(const Duration(milliseconds: 200));
    if (_disposed) return;
    _subscription = _transport.incomingPackets?.listen(
      _handleIncomingPacket,
      onError: _handleSubscriptionError,
      onDone: _handleSubscriptionDone,
      cancelOnError: false,
    );

    if (_subscription != null) {
      _subscriptionActive = true;
      _lastSubscriptionError = null;
      // Reset diagnostic counters
      _totalPacketsReceived = 0;
      _sysexPacketsReceived = 0;
      _nonSysexPacketsReceived = 0;
      _ccMessagesDispatched = 0;
      _packetsFromWrongDevice = 0;
    }
  }

  void _handleSubscriptionError(Object error, StackTrace stackTrace) {
    _lastSubscriptionError = error.toString();

    // The listener uses cancelOnError: false, so a single stream error does
    // not end the subscription. If it interrupted a split SysEx response,
    // discard the unusable partial frame. Only replay explicitly eligible
    // requests; SD requests lack transaction IDs and must fail closed instead.
    _subscriptionActive = _subscription != null;
    final request = _currentRequest;
    if (_state != _SchedulerState.waitingForResponse ||
        !_isBufferingSysEx ||
        request == null ||
        request.rawResponseMatcher != null ||
        request.completer.isCompleted ||
        request.transferErrorRecoveryCount >= _maxTransferErrorRecoveries) {
      return;
    }

    if (_downloadFrame case final frame?) {
      _finishDownloadFrame(
        error: frame.interrupted('receive interrupted'),
        drainTail: true,
      );
      return;
    }
    _resetUncorrelatedSysExFrame();
    request.timeoutTimer?.cancel();
    request.stopwatch.stop();
    if (request.replayPolicy == RequestReplayPolicy.never) {
      _demux.discardActive();
      request.completer.completeError(
        StateError(
          'Receive interrupted; the request may already have executed. It was not replayed.',
        ),
      );
      _finishCurrentRequest();
      return;
    }
    request.transferErrorRecoveryCount++;
    _state = _SchedulerState.sending;
    if (request.retryDelay == Duration.zero) {
      _sendCurrentRequest();
    } else {
      _retryTimer = Timer(request.retryDelay, _sendCurrentRequest);
    }
  }

  void _handleSubscriptionDone() {
    _subscriptionActive = false;
    final request = _currentRequest;
    if (request == null || request.downloadBytes == null) return;
    if (_downloadFrame case final frame?) {
      _finishDownloadFrame(error: frame.interrupted('MIDI disconnected'));
      return;
    }
    _resetSysExFrame();
    _demux.discardActive();
    request.completer.completeError(
      const SdCardDownloadException('MIDI disconnected during SD download.'),
    );
    _finishCurrentRequest();
  }

  /// Adds a passive observer that receives attributable parsed Disting NT SysEx
  /// messages, regardless of whether they match a pending request. Packets owed
  /// to an earlier request are excluded.
  void addMessageObserver(void Function(DistingNTParsedMessage) observer) {
    _demux.addObserver(observer);
  }

  /// Removes a previously added message observer.
  void removeMessageObserver(void Function(DistingNTParsedMessage) observer) {
    _demux.removeObserver(observer);
  }

  /// Plug-in traffic shares the normal queue and selected-device receive path.
  /// Responses must carry their own transaction identity. Never replay writes.
  Future<Uint8List> sendPluginRequest(
    Uint8List packet,
    bool Function(Uint8List) matches,
  ) async {
    if (packet.length > 1024 ||
        packet.length < 2 ||
        packet.first != 0xf0 ||
        packet.last != 0xf7) {
      throw ArgumentError('Expected a SysEx frame of at most 1024 bytes');
    }
    final result = await sendRequest<Uint8List>(
      packet,
      RequestKey(sysExId: _sysExId),
      maxRetries: 1,
      rawResponseMatcher: matches,
    );
    return result!;
  }

  Future<T?> sendRequest<T>(
    Uint8List packet,
    RequestKey key, {
    ResponseExpectation responseExpectation = ResponseExpectation.required,
    int? maxRetries,
    Duration? timeout,
    Duration? retryDelay,
    ResponseAttributionPolicy attributionPolicy =
        ResponseAttributionPolicy.bestEffort,
    DistingRequestCancellation? cancellation,
    RequestReplayPolicy replayPolicy = RequestReplayPolicy.allow,
    void Function()? preflight,
    int? downloadBytes,
    bool Function(Uint8List)? rawResponseMatcher,
  }) {
    if (_disposed) {
      return Future<T?>.error(_closedRequestError(key));
    }
    final effectiveTimeout = timeout != null
        ? _normalizeDuration(timeout) + _transport.requestTimeoutHeadroom
        : defaultTimeout;
    final completer = Completer<T?>();
    final request = _ScheduledRequest(
      id: ++_nextRequestId,
      packet: packet,
      key: key,
      expectation: responseExpectation,
      completer: completer,
      timeout: effectiveTimeout,
      maxRetries: replayPolicy == RequestReplayPolicy.never
          ? 1
          : maxRetries ?? defaultMaxRetries,
      retryDelay: _normalizeDuration(retryDelay ?? defaultRetryDelay),
      attributionPolicy: attributionPolicy,
      replayPolicy: replayPolicy,
      preflight: preflight,
      downloadBytes: downloadBytes,
      rawResponseMatcher: rawResponseMatcher,
    );

    _queue.add(request);
    request.removeCancellationListener = cancellation?.addListener(
      () => _cancelRequest(request),
    );
    _diag(
      'queued #${request.id} ${request.expectation.name} '
      'timeout=${request.timeout.inMilliseconds}ms '
      'maxRetries=${request.maxRetries} queue=${_queue.length} key=$key',
    );

    // Process immediately if idle
    if (_state == _SchedulerState.idle) {
      _processNext();
    }

    return completer.future;
  }

  void dispose({bool darwinEndpointsRemoved = false}) {
    if (_disposed) return;
    _disposed = true;
    _subscription?.cancel();
    _subscription = null;
    _subscriptionActive = false;
    _nextProcessTimer?.cancel();
    _nextProcessTimer = null;
    _retryTimer?.cancel();
    _retryTimer = null;
    final current = _currentRequest;
    final download = _downloadFrame;
    _resetSysExFrame();
    _demux.clear();
    _finishResponseAttribution(current);
    if (darwinEndpointsRemoved) {
      _strictAttribution.retireDownloadReply();
    }
    if (current != null && !current.completer.isCompleted) {
      current.completer.completeError(
        download?.interrupted('MIDI disconnected') ??
            _closedRequestError(current.key),
      );
    }
    current?.dispose();
    _currentRequest = null;
    _state = _SchedulerState.idle;

    // Fail all pending requests
    for (final request in _queue) {
      if (!request.completer.isCompleted) {
        request.completer.completeError(_closedRequestError(request.key));
      }
      request.dispose();
    }
    _queue.clear();
    _transport.onWrongDevicePacket = null;
    if (_disposeOwnedTransport) {
      _transport.dispose();
    }
  }

  Object _closedRequestError(RequestKey key) =>
      key.sdCardOperation == SdCardOperation.fileDownload
      ? const SdCardDownloadException('MIDI disconnected during SD download.')
      : StateError('Scheduler disposed');

  // ---------------------------------------------------------------------------
  // Core processing logic
  // ---------------------------------------------------------------------------

  void _processNext() {
    if (_disposed) return;
    // Cancel any pending timer
    _nextProcessTimer?.cancel();
    _nextProcessTimer = null;

    if (_state != _SchedulerState.idle || _queue.isEmpty) {
      return;
    }

    _currentRequest = _queue.removeFirst();
    _state = _SchedulerState.sending;
    _sendCurrentRequest();
  }

  void _sendCurrentRequest() {
    if (_disposed) return;
    _retryTimer?.cancel();
    _retryTimer = null;

    final request = _currentRequest;
    if (request == null || request.completer.isCompleted) {
      _finishCurrentRequest();
      return;
    }

    try {
      request.preflight?.call();
    } catch (error, stack) {
      request.completer.completeError(error, stack);
      _finishCurrentRequest();
      return;
    }

    if (request.attributionPolicy != ResponseAttributionPolicy.bestEffort &&
        !request.attributionStarted) {
      if (!_strictAttribution.begin(request)) {
        request.completer.completeError(
          AmbiguousResponseAttributionException(
            sdCard: request.key.sdCardOperation != null,
          ),
        );
        _finishCurrentRequest();
        return;
      }
      request.attributionStarted = true;
    }

    // If device is suspected broken, fail immediately instead of trying to send.
    // This prevents flooding the native layer with failed send attempts.
    if (_deviceConnectionSuspectedBroken) {
      _handleSendFailure(
        request,
        StateError('Device connection is broken - cannot send'),
      );
      return;
    }

    request.attemptCount++;
    _diag(
      'send #${request.id} attempt=${request.attemptCount}/'
      '${request.maxRetries} packetBytes=${request.packet.length} '
      'queue=${_queue.length} key=${request.key}',
    );

    // Start/restart stopwatch for RTT measurement
    request.stopwatch.reset();
    request.stopwatch.start();

    // Register handler with demux BEFORE sending (first attempt only).
    // Handler persists across retries — only moved to expired on final timeout.
    if (request.expectation != ResponseExpectation.none &&
        request.rawResponseMatcher == null) {
      _demux.registerActive(
        request.key,
        (parsed) {
          _onResponseMatched(request, parsed);
        },
        onAmbiguous: () {
          _onResponseAttributionAmbiguous(request);
        },
      );
    }

    // Send the message
    try {
      // Sending can throw after bytes reached the device. Conservatively retain
      // attribution debt even when transmission itself reports failure.
      _strictAttribution.markSent(request);
      _transport.send(request.packet);
    } catch (e) {
      request.stopwatch.stop();
      _handleSendFailure(request, e);
      return;
    }

    if (!identical(_currentRequest, request)) return;

    if (request.expectation == ResponseExpectation.none) {
      // Fire-and-forget: complete immediately and schedule next
      _diag('complete #${request.id} fire-and-forget key=${request.key}');
      request.completer.complete(null);
      _finishCurrentRequest();
    } else {
      // Wait for response
      _state = _SchedulerState.waitingForResponse;
      request.startTimeout(_onTimeout);
      if (request.downloadBytes case final bytes?) {
        // DIN's theoretical rate is 3,125 wire bytes/s. Allow 20% headroom
        // and device startup time. Larger files need a faster transport.
        final seconds = math.min(300, 10 + (2 * bytes + 10 + 2499) ~/ 2500);
        request.downloadDeadline = Timer(
          Duration(seconds: seconds),
          _onTimeout,
        );
      }
    }
  }

  void _cancelRequest(_ScheduledRequest request) {
    if (request.completer.isCompleted) return;

    if (identical(_currentRequest, request)) {
      request.timeoutTimer?.cancel();
      _retryTimer?.cancel();
      _retryTimer = null;
      request.stopwatch.stop();
      if (_downloadFrame != null) {
        _drainDownloadTail();
      } else {
        _resetUncorrelatedSysExFrame();
      }
      if (request.attributionStarted) {
        _demux.discardActive();
      } else {
        _demux.expireActive();
      }
      request.completer.completeError(const DistingRequestCancelledException());
      _finishCurrentRequest();
      return;
    }

    if (_queue.remove(request)) {
      request.completer.completeError(const DistingRequestCancelledException());
      request.dispose();
    }
  }

  void _onResponseAttributionAmbiguous(_ScheduledRequest request) {
    if (!identical(_currentRequest, request) || request.completer.isCompleted) {
      return;
    }

    request.timeoutTimer?.cancel();
    request.stopwatch.stop();
    request.completer.completeError(AmbiguousResponseAttributionException());
    _finishCurrentRequest();
  }

  /// Called by the demux when a response matches the active handler.
  void _onResponseMatched(
    _ScheduledRequest request,
    DistingNTParsedMessage parsed,
  ) {
    // Guard against race conditions
    if (request.completer.isCompleted) {
      _finishCurrentRequest();
      return;
    }

    _strictAttribution.markResponse(request);

    // Cancel timeout timer since we got a response
    request.timeoutTimer?.cancel();

    // Reset consecutive timeout counter
    _consecutiveTimeouts = 0;

    // Record RTT measurement
    request.stopwatch.stop();
    final rtt = request.stopwatch.elapsed;
    _recordRtt(rtt, parsed.messageType, libraryIndex: request.key.libraryIndex);
    _diag(
      'response #${request.id} rtt=${rtt.inMicroseconds / 1000}ms '
      'messageType=${parsed.messageType.name} key=${request.key}',
    );

    final sdCardOperation = request.key.sdCardOperation;
    final isSdCardError =
        sdCardOperation != null &&
        parsed.messageType == DistingNTRespMessageType.respDirectoryListing &&
        parsed.payload.isNotEmpty &&
        parsed.payload[0] != 0;
    if (isSdCardError) {
      request.completer.completeError(
        request.downloadBytes != null && parsed.payload.first != 1
            ? const SdCardDownloadException(
                'Invalid SD download response status.',
              )
            : SdCardOperationException.fromPayload(
                operation: sdCardOperation,
                payload: parsed.payload,
              ),
      );
      _finishCurrentRequest();
      return;
    }

    // Parse and complete the response
    final response = ResponseFactory.fromMessageType(
      parsed.messageType,
      parsed.payload,
    );

    if (response != null) {
      try {
        final parsedResponse = response.parse();
        request.completer.complete(parsedResponse);
      } catch (e) {
        if (request.expectation == ResponseExpectation.optional) {
          _diag('parse-null #${request.id} optional key=${request.key}');
          request.completer.complete(null);
        } else {
          _diag(
            'parse-error #${request.id} key=${request.key} '
            'payloadLength=${parsed.payload.length} '
            'payloadHex=${_hex(parsed.payload)} error=$e',
          );
          final shouldRetryParseError = e is! TruncatedParameterPagesException;
          if (shouldRetryParseError &&
              request.attemptCount < request.maxRetries) {
            _state = _SchedulerState.sending;
            if (request.retryDelay == Duration.zero) {
              _sendCurrentRequest();
            } else {
              _retryTimer = Timer(request.retryDelay, _sendCurrentRequest);
            }
            return;
          }
          request.completer.completeError(
            StateError(
              'Failed to parse response: ${response.runtimeType} - $e',
            ),
          );
        }
      }
    } else {
      if (request.expectation == ResponseExpectation.optional) {
        _diag('unhandled-null #${request.id} optional key=${request.key}');
        request.completer.complete(null);
      } else {
        _diag(
          'unhandled-error #${request.id} messageType=${parsed.messageType.name} '
          'key=${request.key}',
        );
        request.completer.completeError(
          StateError('Unhandled response type: ${parsed.messageType}'),
        );
      }
    }

    _finishCurrentRequest();
  }

  void _onTimeout() {
    if (_disposed) return;
    final request = _currentRequest;

    if (_downloadFrame case final frame?) {
      _finishDownloadFrame(
        error: frame.interrupted('timed out'),
        drainTail: true,
      );
      return;
    }
    _resetUncorrelatedSysExFrame();

    // Guard against race conditions where response arrived just before timeout
    if (request == null || request.completer.isCompleted) {
      _consecutiveTimeouts = 0;
      _finishCurrentRequest();
      return;
    }

    if (request.downloadBytes case final bytes?) {
      _recordTimeout(request.key.messageType);
      _demux.discardActive();
      request.completer.completeError(
        SdCardDownloadException(
          'SD download timed out waiting for a reply ($bytes bytes expected). '
          '${SdCardDownloadException.recoveryInstructions}',
        ),
      );
      _finishCurrentRequest();
      return;
    }

    if (request.attemptCount >= request.maxRetries) {
      // Out of retries — strict requests use shared response debt across
      // manager replacement. Ordinary requests retain the local stale handler;
      // indistinguishable 0x40 attempts are also retained as shared debt.
      if (request.attributionStarted) {
        _demux.discardActive();
      } else {
        _demux.expireActive();
      }

      // Record timeout for stats
      request.stopwatch.stop();
      _recordTimeout(request.key.messageType);
      _consecutiveTimeouts++;

      // Auto-recovery: after consecutive timeouts, reset MIDI state (buffers, subscription)
      // This is lighter than full disconnect/reconnect and handles most buffer corruption.
      if (_consecutiveTimeouts >= _maxConsecutiveTimeoutsBeforeRecovery) {
        _resetInternalState();
      }

      if (request.expectation == ResponseExpectation.required) {
        _diag(
          'timeout-final #${request.id} attempts=${request.attemptCount} '
          'timeout=${request.timeout.inMilliseconds}ms '
          'consecutiveTimeouts=$_consecutiveTimeouts key=${request.key}',
        );
        request.completer.completeError(
          TimeoutException(
            'No response after ${request.attemptCount} attempts',
            request.timeout,
          ),
        );
      } else {
        _diag(
          'timeout-final #${request.id} optional attempts=${request.attemptCount} '
          'timeout=${request.timeout.inMilliseconds}ms key=${request.key}',
        );
        request.completer.complete(null);
      }
      _finishCurrentRequest();
    } else {
      // Retry after delay — handler persists across retries
      _state = _SchedulerState.sending;
      _diag(
        'timeout-retry #${request.id} attempt=${request.attemptCount} '
        'nextAttempt=${request.attemptCount + 1} retryDelay='
        '${request.retryDelay.inMilliseconds}ms key=${request.key}',
      );

      if (request.retryDelay == Duration.zero) {
        _sendCurrentRequest();
      } else {
        _retryTimer = Timer(request.retryDelay, _sendCurrentRequest);
      }
    }
  }

  void _handleSendFailure(_ScheduledRequest request, Object error) {
    if (request.completer.isCompleted) {
      _finishCurrentRequest();
      return;
    }

    if (request.attemptCount >= request.maxRetries) {
      if (request.attributionStarted) {
        _demux.discardActive();
      } else {
        _demux.expireActive();
      }
      _diag(
        'send-failed-final #${request.id} attempts=${request.attemptCount} '
        'key=${request.key} error=$error',
      );
      request.completer.completeError(
        StateError(
          'Failed to send request after ${request.attemptCount} attempts: $error',
        ),
      );
      _finishCurrentRequest();
      return;
    }

    _state = _SchedulerState.sending;
    _diag(
      'send-failed-retry #${request.id} attempt=${request.attemptCount} '
      'retryDelay=${request.retryDelay.inMilliseconds}ms '
      'key=${request.key} error=$error',
    );
    if (request.retryDelay == Duration.zero) {
      _sendCurrentRequest();
    } else {
      _retryTimer = Timer(request.retryDelay, _sendCurrentRequest);
    }
  }

  void _diag(String message) {
    if (!_diagnosticsEnabled) return;
    final important =
        (message.startsWith('timeout-final #') &&
            !message.contains(' optional ')) ||
        message.startsWith('send-failed') ||
        message.startsWith('parse-error') ||
        message.startsWith('parameter-pages-raw') ||
        message.startsWith('unhandled-error');
    if (!important) return;
    debugPrint('[NT_DIAG scheduler ${clock.now().toIso8601String()}] $message');
  }

  String _hex(Uint8List bytes) {
    return bytes
        .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
        .join(' ');
  }

  void _finishCurrentRequest() {
    _finishResponseAttribution(_currentRequest);
    _currentRequest?.dispose();
    _currentRequest = null;
    _state = _SchedulerState.idle;
    _retryTimer?.cancel();
    _retryTimer = null;

    // Schedule next request after message interval
    if (_queue.isNotEmpty) {
      _nextProcessTimer?.cancel();
      _nextProcessTimer = Timer(messageInterval, _processNext);
    }
  }

  void _finishResponseAttribution(_ScheduledRequest? request) {
    if (request == null) return;
    _strictAttribution.finish(request);
    request.attributionStarted = false;
  }

  // ---------------------------------------------------------------------------
  // Incoming message handling
  // ---------------------------------------------------------------------------

  void _handleIncomingPacket(Uint8List data) {
    if (_disposed) return;
    _totalPacketsReceived++;
    _lastPacketTime = clock.now();
    _handleIncoming(data);
  }

  void _handleIncoming(Uint8List raw) {
    // Other transports can deliver channel messages as separate events while
    // an ordinary SysEx is split. Preserve that behavior outside SD downloads.
    if (_isBufferingSysEx &&
        _downloadFrame == null &&
        !_drainingDownload &&
        raw.isNotEmpty &&
        raw.first >= 0x80 &&
        raw.first < 0xf0 &&
        !raw.contains(0xf0) &&
        !raw.contains(0xf7)) {
      _dispatchCcMessages(raw);
      _nonSysexPacketsReceived++;
      return;
    }

    final previousFrame = _downloadFrame;
    final previousProgress = previousFrame?.nibbleCount;
    var hasSysEx = _isBufferingSysEx;
    var ordinaryStart = 0;
    for (var i = 0; i < raw.length; i++) {
      final byte = raw[i];
      if (byte == 0xf0) {
        if (i > ordinaryStart) {
          _dispatchCcMessages(Uint8List.sublistView(raw, ordinaryStart, i));
        }
        _abortSysExFrame();
        _isBufferingSysEx = true;
        _sysExBuffer.add(byte);
        hasSysEx = true;
      } else if (!_isBufferingSysEx || byte >= 0xf8) {
        continue;
      } else if (byte == 0xf7) {
        _completeSysExFrame();
      } else if (byte >= 0x80) {
        _abortSysExFrame();
        ordinaryStart = i;
        continue;
      } else {
        _receiveSysExData(byte);
      }
      ordinaryStart = i + 1;
    }
    if (ordinaryStart < raw.length) {
      _dispatchCcMessages(Uint8List.sublistView(raw, ordinaryStart));
    }
    if (hasSysEx) {
      _sysexPacketsReceived++;
    } else {
      _nonSysexPacketsReceived++;
    }
    if (_downloadFrame case final frame?) {
      if (!identical(previousFrame, frame) ||
          previousProgress != frame.nibbleCount) {
        _currentRequest?.startTimeout(_onTimeout);
      }
    }
  }

  void _receiveSysExData(int byte) {
    if (_downloadFrame case final frame?) {
      frame.addNibble(byte);
      return;
    }
    if (_drainingDownload) return;
    if (_sysExBuffer.length == _maxBufferedSysExBytes - 1) {
      _resetSysExFrame();
      return;
    }
    _sysExBuffer.add(byte);
    if (_sysExBuffer.length != 9 || !_isDownloadHeaderPrefix) return;

    if (_strictAttribution.hasPendingDownload) {
      _drainingDownload = true;
    } else if (_currentRequest?.downloadBytes case final bytes?) {
      _downloadFrame = FileDownloadDecoder(bytes);
    } else if (_currentRequest?.key.sdCardOperation ==
            SdCardOperation.fileDownload ||
        _currentRequest?.rawResponseMatcher != null) {
      return;
    } else {
      _drainingDownload = true;
    }
    _sysExBuffer.clear();
  }

  bool get _isDownloadHeaderPrefix {
    if (_sysExBuffer.isEmpty || _sysExBuffer.length > 9) return false;
    final header = [
      0xf0,
      ...kExpertSleepersManufacturerId,
      kDistingNTPrefix,
      _sysExId,
      DistingNTRespMessageType.respDirectoryListing.value,
      0,
      SdCardOperation.fileDownload.code,
    ];
    for (var i = 0; i < _sysExBuffer.length; i++) {
      if (_sysExBuffer[i] != header[i]) return false;
    }
    return true;
  }

  bool get _hasPendingDownloadFrame =>
      _drainingDownload ||
      ((_strictAttribution.hasPendingDownload ||
              _currentRequest?.downloadBytes != null) &&
          _isDownloadHeaderPrefix);

  void _resetUncorrelatedSysExFrame() {
    if (!_hasPendingDownloadFrame) _resetSysExFrame();
  }

  void _drainDownloadTail() {
    _downloadFrame = null;
    _drainingDownload = true;
  }

  void _completeSysExFrame() {
    if (_downloadFrame != null) {
      _finishDownloadFrame();
    } else if (_drainingDownload) {
      _strictAttribution.retireDownloadReply();
      _resetSysExFrame();
    } else {
      _sysExBuffer.add(0xf7);
      final complete = Uint8List.fromList(_sysExBuffer);
      _resetSysExFrame();
      _dispatchSysEx(complete);
    }
  }

  void _abortSysExFrame() {
    if (_downloadFrame case final frame?) {
      _finishDownloadFrame(error: frame.interrupted('missing terminator'));
    } else {
      _resetSysExFrame();
    }
  }

  void _resetSysExFrame() {
    _sysExBuffer.clear();
    _isBufferingSysEx = false;
    _drainingDownload = false;
    _downloadFrame = null;
  }

  void _finishDownloadFrame({
    SdCardDownloadException? error,
    bool drainTail = false,
  }) {
    final frame = _downloadFrame!;
    final request = _currentRequest!;
    if (drainTail) {
      _drainDownloadTail();
    } else {
      _resetSysExFrame();
    }
    if (error == null) _strictAttribution.markResponse(request);
    _demux.discardActive();
    request.stopwatch.stop();
    _consecutiveTimeouts = 0;
    try {
      if (error != null) throw error;
      final chunk = frame.finish();
      _recordRtt(
        request.stopwatch.elapsed,
        DistingNTRespMessageType.respDirectoryListing,
      );
      request.completer.complete(chunk);
    } on SdCardDownloadException catch (failure) {
      request.completer.completeError(failure);
    }
    _finishCurrentRequest();
  }

  void _dispatchCcMessages(Uint8List raw) {
    final callback = _ccCallback;
    if (callback == null) return;
    for (int i = 0; i < raw.length; i++) {
      final byte = raw[i];
      if (byte & 0xF0 == 0xB0 && i + 2 < raw.length) {
        final data1 = raw[i + 1];
        final data2 = raw[i + 2];
        if (data1 < 0x80 && data2 < 0x80) {
          callback(byte & 0x0F, data1, data2);
          _ccMessagesDispatched++;
          i += 2;
        }
      }
    }
  }

  void _dispatchSysEx(Uint8List sysex) {
    try {
      final request = _currentRequest;
      if (request != null &&
          !request.completer.isCompleted &&
          request.rawResponseMatcher?.call(sysex) == true) {
        request.timeoutTimer?.cancel();
        request.stopwatch.stop();
        _consecutiveTimeouts = 0;
        request.completer.complete(sysex);
        _finishCurrentRequest();
        return;
      }
      final parsed = decodeDistingNTSysEx(sysex);
      if (parsed == null) return;
      if (parsed.sysExId != _sysExId) return;

      if (parsed.messageType == DistingNTRespMessageType.respParameterPages) {
        _diag(
          'parameter-pages-raw rawLength=${sysex.length} '
          'payloadLength=${parsed.payload.length} '
          'payloadHex=${_hex(parsed.payload)} rawHex=${_hex(sysex)}',
        );
      }

      _demux.dispatch(parsed);
    } catch (e) {
      // Catch any unexpected exceptions to prevent scheduler from getting stuck.
    }
  }
}
