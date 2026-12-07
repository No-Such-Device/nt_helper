import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nt_helper/algorithm_controller/algorithm_controller.dart';
import 'package:nt_helper/cubit/disting_cubit.dart';
import 'package:nt_helper/domain/disting_nt_sysex.dart';
import 'package:nt_helper/domain/parameter_number_lookup.dart';
import 'package:nt_helper/models/device_io_profile.dart';
import 'package:nt_helper/ui/parameter_editor_registry.dart';
import 'package:nt_helper/ui/theme/app_theme.dart';
import 'package:nt_helper/ui/widgets/algorithm_controller/algorithm_controller_canvas_input.dart';
import 'package:nt_helper/ui/widgets/digit_shortcut_blocker.dart';
import 'package:nt_helper/ui/widgets/parameter_numeric_editing.dart';
import 'package:nt_helper/ui/widgets/routing_parameter_value.dart';

const double _kMinStripWidth = 124.0;
const double _kMaxStripWidth = 176.0;
const double _kHeaderBarHeight = 44.0;
const double _kTopTintHeight = 3.0;
const double _kStripHeaderHeight = 48.0;
const double _kRoutingBandHeight = 66.0;
const int _kMainStripChannelNumber = 0;
const double _kSendRowHeight = 48.0;
const double _kSendBankVerticalPadding = 8.0;
const double _kPanBandHeight = 58.0;
const double _kGainRailHeight = 168.0;
const double _kGainBandVerticalPadding = 10.0;
const double _kGainRailWidth = 44.0;
const double _kGainTicksWidth = 36.0;
const double _kGainTickFontSize = 10.0;
const double _kGainRailFrom = 0.06;
const double _kGainRailTo = 0.94;
const double _kHorizontalControlFrom = 0.06;
const double _kHorizontalControlTo = 0.94;
const double _kGainReadoutHeight = 46.0;
const double _kScrollbarLaneHeight = 32.0;
const double _kScrollbarThickness = 8.0;
const double _kScrollbarActiveThickness = 10.0;
const double _kScrollbarCrossAxisMargin = 5.0;
const double _kScrollbarMainAxisMargin = 6.0;
const double _kSwitchWidth = 46.0;
const double _kSwitchHeight = 34.0;

typedef _GainTick = ({String label, int rawValue, double fraction});
typedef _StripSendSlot = ({int? sendNumber, String label});
typedef _MixerControlVisualState = ({bool focused, bool hovered, bool active});

enum _MixerNumericParseError { invalidFormat, outOfRange }

typedef _MixerNumericParseResult = ({
  int? rawValue,
  _MixerNumericParseError? error,
});

typedef AlgorithmControllerParameterStringWriteCallback = Future<void> Function(
  int parameterNumber,
  String value,
);

const int _kMaxChannelNameLength = 31;

typedef _MixerChannelNameValidationResult = ({String? value, String? error});

typedef _MixerChannelNameEditTarget = ({
  int channelNumber,
  int parameterNumber,
  String parameterName,
  String channelCode,
  String baselineEditableValue,
  AlgorithmControllerCanvasSlotIdentity slotIdentity,
  int documentGeneration,
  Object? distingSession,
});

typedef _PendingChannelNameWrite = ({
  int requestId,
  _MixerChannelNameEditTarget target,
  String requestedValue,
  bool refreshedSameSlot,
});

typedef _ResolvedEditableChannelName = ({
  Slot liveSlot,
  ParameterInfo info,
  int parameterNumber,
  String editableValue,
});

_MixerChannelNameValidationResult _validateMixerChannelName(String rawText) {
  final candidate = rawText.trim();
  for (final codeUnit in candidate.codeUnits) {
    if (codeUnit < 0x20 || codeUnit > 0x7E) {
      return (value: null, error: 'Use printable ASCII characters');
    }
  }
  if (candidate.length > _kMaxChannelNameLength) {
    return (value: null, error: 'Max $_kMaxChannelNameLength characters');
  }
  return (value: candidate, error: null);
}

typedef _MixerInlineEditTarget = ({
  int channelNumber,
  int? sendNumber,
  int parameterNumber,
  String parameterName,
  String controlLabel,
  int baselineMin,
  int baselineMax,
  int baselinePowerOfTen,
  AlgorithmControllerCanvasSlotIdentity slotIdentity,
  int documentGeneration,
});

final RegExp _kStrictSignedDecimalPattern = RegExp(
  r'^[+-]?(?:\d+(?:\.\d*)?|\.\d+)$',
);

/// Strictly parses user-typed dB / numeric values using the descriptor's exact
/// `powerOfTen` scaling (matching `parameter_numeric_editing.dart`) while
/// rejecting invalid or out-of-range text instead of silently clamping.
_MixerNumericParseResult _parseStrictMixerNumericValue({
  required String text,
  required ParameterInfo info,
  required int min,
  required int max,
  required List<String> units,
}) {
  var candidate = text.trim();
  if (candidate.isEmpty) {
    return (rawValue: null, error: _MixerNumericParseError.invalidFormat);
  }
  final unitText = info.getUnitString(units)?.trim();
  if (unitText != null && unitText.isNotEmpty) {
    final lowerCandidate = candidate.toLowerCase();
    final lowerUnit = unitText.toLowerCase();
    if (lowerCandidate.endsWith(lowerUnit)) {
      final beforeUnit = candidate
          .substring(0, candidate.length - unitText.length)
          .trimRight();
      if (beforeUnit.isNotEmpty) {
        candidate = beforeUnit;
      }
    }
  }
  candidate = candidate.replaceAll('−', '-');
  if (!_kStrictSignedDecimalPattern.hasMatch(candidate)) {
    return (rawValue: null, error: _MixerNumericParseError.invalidFormat);
  }
  final parsed = double.tryParse(candidate);
  if (parsed == null || !parsed.isFinite) {
    return (rawValue: null, error: _MixerNumericParseError.invalidFormat);
  }
  final scale = math.pow(10, info.powerOfTen).toDouble();
  final scaledRaw = parsed / scale;
  if (!scaledRaw.isFinite) {
    return (rawValue: null, error: _MixerNumericParseError.invalidFormat);
  }
  if (info.powerOfTen >= 0 && (scaledRaw - scaledRaw.round()).abs() > 1e-6) {
    return (rawValue: null, error: _MixerNumericParseError.invalidFormat);
  }
  if (scaledRaw < min - 1e-6 || scaledRaw > max + 1e-6) {
    return (rawValue: null, error: _MixerNumericParseError.outOfRange);
  }
  final raw = scaledRaw.round();
  if (raw < min || raw > max) {
    return (rawValue: null, error: _MixerNumericParseError.outOfRange);
  }
  return (rawValue: raw, error: null);
}

double _gainFractionForValue(int rawValue, int min, int max) =>
    max > min ? ((rawValue - min) / (max - min)).clamp(0.0, 1.0) : 0.0;

/// Single source of truth mapping a normalized value fraction [0..1] (0 = min,
/// 1 = max) to vertical pixel coordinate along a vertical Gain rail of
/// [railHeight], matching `AlgorithmControllerCanvasAxisBinding(from: 0.06,
/// to: 0.94, invert: true)`.
double _gainYForFraction(double fraction, double railHeight) {
  final topY = railHeight * _kGainRailFrom;
  final bottomY = railHeight * _kGainRailTo;
  return bottomY - fraction.clamp(0.0, 1.0) * (bottomY - topY);
}

List<_StripSendSlot> _resolveStripSendSlots(
  AlgorithmControllerMixerStrip node,
) {
  final labels = node.sendLabels;
  if (labels.isEmpty) return const [];

  final numbersByLabel = <String, Set<int>>{};
  final allDeclaredNumbers = <int>{};
  for (final channel in node.channels) {
    for (final send in channel.sends) {
      allDeclaredNumbers.add(send.sendNumber);
      numbersByLabel
          .putIfAbsent(send.label, () => <int>{})
          .add(send.sendNumber);
    }
  }
  final sortedDeclared = allDeclaredNumbers.toList()..sort();

  final assigned = List<int?>.filled(labels.length, null);
  final usedNumbers = <int>{};

  // Pass 1: exact unique label match.
  for (var i = 0; i < labels.length; i++) {
    final candidates = numbersByLabel[labels[i]];
    if (candidates != null && candidates.length == 1) {
      final number = candidates.single;
      if (usedNumbers.add(number)) {
        assigned[i] = number;
      }
    }
  }

  // Pass 2: if all strip sends use custom labels that do not match channel
  // send labels AND the declared numeric send set matches sendLabels 1:1,
  // bind strictly in ascending numeric order without reusing any claimed send.
  if (usedNumbers.isEmpty && sortedDeclared.length == labels.length) {
    for (var i = 0; i < labels.length; i++) {
      assigned[i] = sortedDeclared[i];
    }
  }

  return [
    for (var i = 0; i < labels.length; i++)
      (sendNumber: assigned[i], label: labels[i]),
  ];
}

/// Formats a Stereo mixer Pan value using directional Left / Center / Right
/// labels (`L 25%`, `Center`, `R 25%`) for signed bipolar descriptors.
String formatMixerPanValue({
  required Slot slot,
  required int parameterNumber,
  required int value,
  List<String> units = const [],
}) {
  final info = slot.parameters.byParameterNumber(parameterNumber);
  if (info == null || info.ioFlags != 0) return '$value';
  if (info.min < 0 && info.max > 0) {
    if (value == 0) return 'Center';
    final magnitude = formatEditableNumericValue(value.abs(), info.powerOfTen);
    final rawUnit = info.getUnitString(units)?.trim();
    final suffix = rawUnit == null || rawUnit.isEmpty || rawUnit == '%'
        ? '%'
        : ' $rawUnit';
    return value < 0 ? 'L $magnitude$suffix' : 'R $magnitude$suffix';
  }
  return formatCanvasParameterValue(
        slot: slot,
        parameterNumber: parameterNumber,
        value: value,
        units: units,
      ) ??
      '$value';
}

/// Returns the exact raw integer floor representing -70 dB for a custom Mixer
/// level descriptor, or `null` when the descriptor is not a -70 dB floor dB
/// level parameter.
///
/// Validates descriptor metadata strictly (non-I/O, dB unit, valid range,
/// exact `powerOfTen` scaling so `-700` at `powerOfTen == -1` is never
/// confused with `-70` raw or a near-floor rounded value).
int? mixerLevelMinusInfinityRawFloor(
  ParameterInfo info, {
  required List<String> units,
}) {
  if (info.ioFlags != 0 || info.max <= info.min) return null;
  final rawUnit = info.getUnitString(units)?.trim().toLowerCase();
  if (rawUnit != 'db') return null;
  if (info.powerOfTen > 0 || info.powerOfTen < -6) return null;
  var scale = 1;
  for (var i = 0; i < -info.powerOfTen; i++) {
    scale *= 10;
  }
  final expectedFloor = -70 * scale;
  if (info.min != expectedFloor) return null;
  return expectedFloor;
}

/// Whether [value] sits at the true -70 dB floor of a custom Mixer level
/// descriptor.
bool isMixerLevelAtMinusInfinityFloor({
  required ParameterInfo info,
  required int value,
  List<String> units = const [],
}) {
  final floor = mixerLevelMinusInfinityRawFloor(info, units: units);
  return floor != null && value == floor;
}

/// Formats a Mixer Gain or Send gain value for visual display, rendering the
/// true -70 dB floor as `−∞` without mutating numeric/MIDI state.
String formatMixerLevelValue({
  required Slot slot,
  required int parameterNumber,
  required int value,
  List<String> units = const [],
}) {
  final info = slot.parameters.byParameterNumber(parameterNumber);
  if (info != null &&
      isMixerLevelAtMinusInfinityFloor(
        info: info,
        value: value,
        units: units,
      )) {
    return '−∞';
  }
  return formatCanvasParameterValue(
        slot: slot,
        parameterNumber: parameterNumber,
        value: value,
        units: units,
      ) ??
      '$value';
}

/// Formats a Mixer Gain or Send gain value for assistive announcements and
/// semantics nodes, speaking the true -70 dB floor as `minus infinity dB`.
String formatMixerLevelAccessibleValue({
  required Slot slot,
  required int parameterNumber,
  required int value,
  List<String> units = const [],
}) {
  final info = slot.parameters.byParameterNumber(parameterNumber);
  if (info != null &&
      isMixerLevelAtMinusInfinityFloor(
        info: info,
        value: value,
        units: units,
      )) {
    return 'minus infinity dB';
  }
  return formatMixerLevelValue(
    slot: slot,
    parameterNumber: parameterNumber,
    value: value,
    units: units,
  );
}

typedef _PendingWriteEntry = ({int value, ParameterValue? baseline});

/// Typed host presentation for Mono (`mix1`) and Stereo (`mix2`) top strips.
///
/// Reuses [InteractiveAlgorithmControllerCanvas] for continuous mouse drag,
/// wheel, cancellation, and stale-session fencing, and native Material toggle
/// buttons for separate Mute and Solo switches.
final class MixerTopStripView extends StatefulWidget {
  const MixerTopStripView({
    super.key,
    required this.node,
    required this.slot,
    required this.slotIndex,
    required this.units,
    required this.documentGeneration,
    required this.onWriteParameter,
    this.onWriteParameterString,
    this.onCanvasInteraction,
  });

  final AlgorithmControllerMixerStrip node;
  final Slot slot;
  final int slotIndex;
  final List<String> units;
  final int documentGeneration;
  final AlgorithmControllerCanvasWriteCallback onWriteParameter;
  final AlgorithmControllerParameterStringWriteCallback? onWriteParameterString;
  final ValueChanged<AlgorithmControllerCanvasInteractionEvent>?
  onCanvasInteraction;

  @override
  State<MixerTopStripView> createState() => _MixerTopStripViewState();
}

final class _MixerTopStripViewState extends State<MixerTopStripView> {
  final ScrollController _horizontalScrollController = ScrollController();

  DistingCubit? _cubit;
  StreamSubscription<DistingState>? _cubitSubscription;
  bool _everSynchronized = false;
  Object? _lastSynchronizedDisting;
  bool _connectionInvalidated = false;
  bool _disposed = false;

  late AlgorithmControllerCanvasSlotIdentity _slotIdentity =
      AlgorithmControllerCanvasSlotIdentity.fromSlot(
        widget.slotIndex,
        widget.slot,
      );

  /// Optimistic local values while a drag is actively in progress.
  final Map<int, int> _activeDragValues = {};

  /// Parameters currently in an active pointer drag gesture.
  final Set<int> _draggingParameters = {};

  /// Monotonic counter incremented when a drag is cancelled or session resets,
  /// clearing any lingering mouse-pressed visual state immediately.
  int _cancelGeneration = 0;

  /// Settled local values awaiting host/device readback reconciliation.
  final Map<int, _PendingWriteEntry> _pendingValues = {};

  /// Currently active Mixer-local inline dB editor target (Gain or Send level).
  _MixerInlineEditTarget? _activeEditTarget;
  String? _editErrorMessage;
  late final TextEditingController _editTextController =
      TextEditingController();
  late final FocusNode _editFocusNode = FocusNode(
    onKeyEvent: _handleInlineEditKeyEvent,
  );
  bool _editEverFocused = false;
  bool _suppressEditBlurCancel = false;
  bool _escapeEditConsumed = false;
  FocusNode? _editReturnFocusNode;

  /// Currently active channel-name inline editor target.
  _MixerChannelNameEditTarget? _activeNameEditTarget;
  String? _nameEditErrorMessage;
  late final TextEditingController _nameEditTextController =
      TextEditingController();
  late final FocusNode _nameEditFocusNode = FocusNode(
    debugLabel: 'MixerTopStrip.channelNameEditor',
    onKeyEvent: _handleNameEditKeyEvent,
  );
  bool _nameEditEverFocused = false;
  bool _suppressNameEditBlurCancel = false;
  bool _escapeNameEditConsumed = false;
  FocusNode? _nameEditReturnFocusNode;
  int _nameSubmitGeneration = 0;
  final Map<int, _PendingChannelNameWrite> _pendingNameWrites = {};
  final Map<int, FocusNode> _channelNameFocusNodes = {};

  @override
  void initState() {
    super.initState();
    _editFocusNode.addListener(_handleInlineEditFocusChange);
    _editTextController.addListener(_handleInlineEditTextChanged);
    _nameEditFocusNode.addListener(_handleNameEditFocusChange);
    _nameEditTextController.addListener(_handleNameEditTextChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final cubit = context.read<DistingCubit>();
    if (!identical(cubit, _cubit)) {
      _clearLocalPreviews();
      unawaited(_cubitSubscription?.cancel());
      _cubit = cubit;
      _everSynchronized = false;
      _lastSynchronizedDisting = null;
      _connectionInvalidated = false;
      _observeCubitState(cubit.state, isStreamEvent: false);
      _cubitSubscription = cubit.stream.listen(
        (state) => _observeCubitState(state, isStreamEvent: true),
        onDone: () {
          _connectionInvalidated = true;
          _clearLocalPreviews();
        },
      );
    } else {
      _observeCubitState(cubit.state, isStreamEvent: false);
    }
  }

  @override
  void didUpdateWidget(covariant MixerTopStripView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final nextSlotIdentity = AlgorithmControllerCanvasSlotIdentity.fromSlot(
      widget.slotIndex,
      widget.slot,
    );
    final slotReplaced =
        nextSlotIdentity != _slotIdentity ||
        widget.documentGeneration != oldWidget.documentGeneration;
    _slotIdentity = nextSlotIdentity;
    _pruneUnusedChannelNameFocusNodes();
    if (slotReplaced) {
      _activeDragValues.clear();
      _draggingParameters.clear();
      _pendingValues.clear();
      _clearInlineEditState();
      _clearNameEditState();
      _retainOnlySameSlotPendingNameWrites(widget.slot, nextSlotIdentity);
      _cancelGeneration++;
    } else {
      final liveSlot = _currentLiveSlot();
      _reconcilePendingValues(liveSlot);
      _revalidateActiveEditTarget();
      _revalidateActiveNameEditTarget();
      _reconcilePendingNameWrites(liveSlot);
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _clearInlineEditState();
    _clearNameEditState();
    _pendingNameWrites.clear();
    _nameSubmitGeneration++;
    _editFocusNode.removeListener(_handleInlineEditFocusChange);
    _editTextController.removeListener(_handleInlineEditTextChanged);
    _editFocusNode.dispose();
    _editTextController.dispose();
    _nameEditFocusNode.removeListener(_handleNameEditFocusChange);
    _nameEditTextController.removeListener(_handleNameEditTextChanged);
    _nameEditFocusNode.dispose();
    _nameEditTextController.dispose();
    for (final node in _channelNameFocusNodes.values) {
      node.dispose();
    }
    _channelNameFocusNodes.clear();
    unawaited(_cubitSubscription?.cancel());
    _cubitSubscription = null;
    _horizontalScrollController.dispose();
    super.dispose();
  }

  FocusNode _focusNodeForChannelName(int channelNumber) {
    return _channelNameFocusNodes.putIfAbsent(
      channelNumber,
      () => FocusNode(debugLabel: 'MixerTopStrip.channelName.$channelNumber'),
    );
  }

  void _pruneUnusedChannelNameFocusNodes() {
    final activeChannels = {
      for (final channel in widget.node.channels) channel.channelNumber,
    };
    final staleNumbers = [
      for (final key in _channelNameFocusNodes.keys)
        if (!activeChannels.contains(key)) key,
    ];
    for (final key in staleNumbers) {
      final node = _channelNameFocusNodes.remove(key);
      if (identical(_nameEditReturnFocusNode, node)) {
        _nameEditReturnFocusNode = null;
      }
      node?.dispose();
    }
  }

  void _clearInlineEditState() {
    _activeEditTarget = null;
    _editErrorMessage = null;
    _editEverFocused = false;
    _escapeEditConsumed = false;
    _editReturnFocusNode = null;
  }

  void _clearNameEditState() {
    _activeNameEditTarget = null;
    _nameEditErrorMessage = null;
    _nameEditEverFocused = false;
    _escapeNameEditConsumed = false;
    _nameEditReturnFocusNode = null;
  }

  void _clearLocalPreviewsForSlotMismatch(Slot? replacementSlot) {
    if (_activeDragValues.isEmpty &&
        _draggingParameters.isEmpty &&
        _pendingValues.isEmpty &&
        _activeEditTarget == null &&
        _editErrorMessage == null &&
        _activeNameEditTarget == null &&
        _nameEditErrorMessage == null &&
        _pendingNameWrites.isEmpty) {
      return;
    }
    void apply() {
      _activeDragValues.clear();
      _draggingParameters.clear();
      _pendingValues.clear();
      _clearInlineEditState();
      _clearNameEditState();
      if (replacementSlot != null) {
        final nextIdentity = AlgorithmControllerCanvasSlotIdentity.fromSlot(
          widget.slotIndex,
          replacementSlot,
        );
        _retainOnlySameSlotPendingNameWrites(replacementSlot, nextIdentity);
      } else {
        _pendingNameWrites.clear();
        _nameSubmitGeneration++;
      }
      _cancelGeneration++;
    }

    if (mounted && !_disposed) {
      setState(apply);
    } else {
      apply();
    }
  }

  void _clearLocalPreviews() {
    if (_activeDragValues.isEmpty &&
        _draggingParameters.isEmpty &&
        _pendingValues.isEmpty &&
        _activeEditTarget == null &&
        _editErrorMessage == null &&
        _activeNameEditTarget == null &&
        _nameEditErrorMessage == null &&
        _pendingNameWrites.isEmpty) {
      return;
    }
    if (mounted && !_disposed) {
      setState(() {
        _activeDragValues.clear();
        _draggingParameters.clear();
        _pendingValues.clear();
        _clearInlineEditState();
        _clearNameEditState();
        _pendingNameWrites.clear();
        _nameSubmitGeneration++;
        _cancelGeneration++;
      });
    } else {
      _activeDragValues.clear();
      _draggingParameters.clear();
      _pendingValues.clear();
      _clearInlineEditState();
      _clearNameEditState();
      _pendingNameWrites.clear();
      _nameSubmitGeneration++;
      _cancelGeneration++;
    }
  }

  void _reconcilePendingValues(Slot liveSlot) {
    if (_pendingValues.isEmpty) return;
    final reconciled = <int>[];
    for (final entry in _pendingValues.entries) {
      final current = liveSlot.values.byParameterNumber(entry.key);
      if (!identical(current, entry.value.baseline) ||
          current?.value == entry.value.value) {
        reconciled.add(entry.key);
      }
    }
    for (final param in reconciled) {
      _pendingValues.remove(param);
    }
  }

  void _observeCubitState(DistingState state, {required bool isStreamEvent}) {
    if (_disposed) return;
    switch (state) {
      case DistingStateSynchronized(
        :final disting,
        :final loading,
        :final slots,
      ):
        final reconnectDetected =
            loading ||
            (_everSynchronized &&
                !identical(disting, _lastSynchronizedDisting));
        final slotMismatch =
            widget.slotIndex < 0 ||
            widget.slotIndex >= slots.length ||
            AlgorithmControllerCanvasSlotIdentity.fromSlot(
                  widget.slotIndex,
                  slots[widget.slotIndex],
                ) !=
                _slotIdentity;
        if (!_everSynchronized && !loading) {
          _everSynchronized = true;
          _lastSynchronizedDisting = disting;
          _connectionInvalidated = false;
          if (isStreamEvent) _clearLocalPreviews();
          return;
        }
        if (reconnectDetected) {
          _connectionInvalidated = loading;
          if (!loading) _lastSynchronizedDisting = disting;
          _clearLocalPreviews();
          return;
        }
        _connectionInvalidated = false;
        if (slotMismatch) {
          final replacementSlot =
              widget.slotIndex >= 0 && widget.slotIndex < slots.length
              ? slots[widget.slotIndex]
              : null;
          _clearLocalPreviewsForSlotMismatch(replacementSlot);
        } else if (isStreamEvent && mounted) {
          final liveSlot = slots[widget.slotIndex];
          final beforeCount = _pendingValues.length;
          final beforePendingNames = _pendingNameWrites.length;
          final hadActiveEdit = _activeEditTarget != null;
          final hadActiveNameEdit = _activeNameEditTarget != null;
          _reconcilePendingValues(liveSlot);
          final editInvalidated =
              hadActiveEdit &&
              _resolveValidatedEditContext(liveSlotOverride: liveSlot) == null;
          if (editInvalidated) {
            _clearInlineEditState();
          }
          final nameEditInvalidated =
              hadActiveNameEdit &&
              _resolveValidatedNameEditContext(liveSlotOverride: liveSlot) ==
                  null;
          if (nameEditInvalidated) {
            _clearNameEditState();
          }
          _reconcilePendingNameWrites(liveSlot);
          if (_pendingValues.length != beforeCount ||
              _pendingNameWrites.length != beforePendingNames ||
              editInvalidated ||
              nameEditInvalidated ||
              _hasLiveChannelNameDelta(liveSlot)) {
            setState(() {});
          }
        }
      case DistingStateInitial():
        if (_everSynchronized || isStreamEvent) {
          _connectionInvalidated = true;
          _clearLocalPreviews();
        }
      case DistingStateSelectDevice():
      case DistingStateConnected():
        _connectionInvalidated = true;
        _clearLocalPreviews();
    }
  }

  Slot _currentLiveSlot() {
    final state = _cubit?.state;
    if (state is DistingStateSynchronized &&
        !state.loading &&
        (!_everSynchronized ||
            identical(state.disting, _lastSynchronizedDisting)) &&
        widget.slotIndex >= 0 &&
        widget.slotIndex < state.slots.length) {
      final liveSlot = state.slots[widget.slotIndex];
      if (AlgorithmControllerCanvasSlotIdentity.fromSlot(
            widget.slotIndex,
            liveSlot,
          ) ==
          _slotIdentity) {
        return liveSlot;
      }
    }
    return widget.slot;
  }

  bool _isSessionLive() {
    if (_disposed || !mounted) return false;
    final cubit = _cubit;
    if (cubit == null || cubit.isClosed) return false;
    final state = cubit.state;
    switch (state) {
      case DistingStateSynchronized(
        :final disting,
        :final loading,
        :final slots,
      ):
        if (loading) return false;
        if (_everSynchronized &&
            !identical(disting, _lastSynchronizedDisting)) {
          return false;
        }
        if (widget.slotIndex < 0 || widget.slotIndex >= slots.length) {
          return false;
        }
        final liveSlotIdentity = AlgorithmControllerCanvasSlotIdentity.fromSlot(
          widget.slotIndex,
          slots[widget.slotIndex],
        );
        return liveSlotIdentity == _slotIdentity;
      case DistingStateInitial():
        return !_everSynchronized && !_connectionInvalidated;
      case DistingStateSelectDevice():
      case DistingStateConnected():
        return false;
    }
  }

  int _effectiveValue(Slot liveSlot, int parameterNumber, int fallback) {
    final active = _activeDragValues[parameterNumber];
    if (active != null) return active;
    final pending = _pendingValues[parameterNumber];
    if (pending != null) return pending.value;
    return liveSlot.values.byParameterNumber(parameterNumber)?.value ??
        fallback;
  }

  bool _isPending(int parameterNumber) =>
      _pendingValues.containsKey(parameterNumber) &&
      !_activeDragValues.containsKey(parameterNumber);

  int _stepForLevelParameter(ParameterInfo info) {
    final span = info.max - info.min;
    if (info.powerOfTen < 0 && span >= 200) {
      return 10;
    }
    return 1;
  }

  void _handleCanvasInteraction({
    required int parameterNumber,
    required bool isHorizontal,
    required AlgorithmControllerCanvasInteractionEvent event,
    int? channelNumber,
    int? sendNumber,
    String? controlLabel,
  }) {
    widget.onCanvasInteraction?.call(event);
    if (_disposed || !mounted) return;
    final liveSlot = _currentLiveSlot();
    switch (event.type) {
      case AlgorithmControllerCanvasInteractionEventType.dragStart:
        if (_draggingParameters.add(parameterNumber)) {
          setState(() {});
        }
      case AlgorithmControllerCanvasInteractionEventType.dragUpdate:
        final value = isHorizontal ? event.xValue : event.yValue;
        final addedDrag = _draggingParameters.add(parameterNumber);
        if ((value != null && _activeDragValues[parameterNumber] != value) ||
            addedDrag) {
          setState(() {
            if (value != null) {
              _activeDragValues[parameterNumber] = value;
            }
          });
        }
      case AlgorithmControllerCanvasInteractionEventType.dragEnd:
        final value = isHorizontal ? event.xValue : event.yValue;
        setState(() {
          _activeDragValues.remove(parameterNumber);
          _draggingParameters.remove(parameterNumber);
          if (value != null) {
            final current = liveSlot.values.byParameterNumber(parameterNumber);
            if (current?.value != value) {
              _pendingValues[parameterNumber] = (
                value: value,
                baseline: current,
              );
            }
          }
        });
      case AlgorithmControllerCanvasInteractionEventType.dragCancel:
        final value = isHorizontal ? event.xValue : event.yValue;
        final sameSession =
            event.cancelReason ==
                AlgorithmControllerCanvasCancelReason.escapeKey ||
            event.cancelReason ==
                AlgorithmControllerCanvasCancelReason.pointerCancel ||
            event.cancelReason ==
                AlgorithmControllerCanvasCancelReason.gestureRejected;
        setState(() {
          _activeDragValues.remove(parameterNumber);
          _draggingParameters.remove(parameterNumber);
          _cancelGeneration++;
          if (sameSession && value != null) {
            final current = liveSlot.values.byParameterNumber(parameterNumber);
            if (current?.value != value) {
              _pendingValues[parameterNumber] = (
                value: value,
                baseline: current,
              );
            }
          } else {
            _pendingValues.remove(parameterNumber);
          }
        });
      case AlgorithmControllerCanvasInteractionEventType.wheel:
        final value = event.wheelValue;
        if (value != null) {
          final current = liveSlot.values.byParameterNumber(parameterNumber);
          setState(() {
            if (current?.value != value) {
              _pendingValues[parameterNumber] = (
                value: value,
                baseline: current,
              );
            }
          });
        }
      case AlgorithmControllerCanvasInteractionEventType.selected:
        if (channelNumber != null && controlLabel != null) {
          final pressed = HardwareKeyboard.instance.logicalKeysPressed;
          if (pressed.contains(LogicalKeyboardKey.enter) ||
              pressed.contains(LogicalKeyboardKey.numpadEnter)) {
            _beginInlineEdit(
              channelNumber: channelNumber,
              sendNumber: sendNumber,
              parameterNumber: parameterNumber,
              controlLabel: controlLabel,
              returnFocusNode: FocusManager.instance.primaryFocus,
            );
          }
        }
    }
  }

  void _handleLevelFaderDoubleClick({
    required int parameterNumber,
    required String label,
  }) {
    if (!_isSessionLive()) return;
    final liveSlot = _currentLiveSlot();
    final info = liveSlot.parameters.byParameterNumber(parameterNumber);
    if (info == null || info.ioFlags != 0) return;
    final range = resolveWritableParameterRange(
      slot: liveSlot,
      parameterNumber: parameterNumber,
      minimumOverride: null,
      maximumOverride: null,
      step: 1,
      bindingEnabled: true,
    );
    if (range == null) return;
    final currentVal = _effectiveValue(
      liveSlot,
      parameterNumber,
      range.value,
    ).clamp(range.minimum, range.maximum).toInt();

    final jumpToUnity =
        isMixerLevelAtMinusInfinityFloor(
          info: info,
          value: currentVal,
          units: widget.units,
        ) &&
        range.minimum <= 0 &&
        range.maximum >= 0;
    final targetValue = jumpToUnity ? 0 : info.defaultValue;
    if (targetValue < range.minimum || targetValue > range.maximum) return;
    if (targetValue == currentVal) return;

    final baseline = liveSlot.values.byParameterNumber(parameterNumber);
    setState(() {
      _pendingValues[parameterNumber] = (
        value: targetValue,
        baseline: baseline,
      );
    });
    widget.onWriteParameter(parameterNumber, targetValue, changing: false);
    if (mounted) {
      final formatted = formatMixerLevelAccessibleValue(
        slot: liveSlot,
        parameterNumber: parameterNumber,
        value: targetValue,
        units: widget.units,
      );
      SemanticsService.sendAnnouncement(
        View.of(context),
        jumpToUnity ? '$label set to $formatted' : '$label reset to $formatted',
        Directionality.of(context),
      );
    }
  }

  void _resetParameterToDeclaredDefault({
    required int parameterNumber,
    required String label,
    required bool isPan,
  }) {
    if (!_isSessionLive()) return;
    final liveSlot = _currentLiveSlot();
    final info = liveSlot.parameters.byParameterNumber(parameterNumber);
    if (info == null || info.ioFlags != 0) return;
    final range = resolveWritableParameterRange(
      slot: liveSlot,
      parameterNumber: parameterNumber,
      minimumOverride: null,
      maximumOverride: null,
      step: 1,
      bindingEnabled: true,
    );
    if (range == null) return;
    final targetValue = info.defaultValue;
    if (targetValue < range.minimum || targetValue > range.maximum) return;
    final currentVal = _effectiveValue(
      liveSlot,
      parameterNumber,
      range.value,
    ).clamp(range.minimum, range.maximum).toInt();
    if (targetValue == currentVal) return;

    final baseline = liveSlot.values.byParameterNumber(parameterNumber);
    setState(() {
      _pendingValues[parameterNumber] = (
        value: targetValue,
        baseline: baseline,
      );
    });
    widget.onWriteParameter(parameterNumber, targetValue, changing: false);
    if (mounted) {
      final formatted = isPan
          ? formatMixerPanValue(
              slot: liveSlot,
              parameterNumber: parameterNumber,
              value: targetValue,
              units: widget.units,
            )
          : formatMixerLevelAccessibleValue(
              slot: liveSlot,
              parameterNumber: parameterNumber,
              value: targetValue,
              units: widget.units,
            );
      SemanticsService.sendAnnouncement(
        View.of(context),
        '$label reset to $formatted',
        Directionality.of(context),
      );
    }
  }

  DeviceIoProfile _deviceIoProfile({required int parameterMax}) {
    final state = _cubit?.state;
    if (state is DistingStateSynchronized) {
      return state.deviceIoProfile;
    }
    return parameterMax > DeviceIoProfile.distingLegacy.maxBus
        ? DeviceIoProfile.distingExtended
        : DeviceIoProfile.distingLegacy;
  }

  void _writeRoutingParameter({
    required int parameterNumber,
    required int newBus,
    required String portLabel,
  }) {
    if (!_isSessionLive()) return;
    final liveSlot = _currentLiveSlot();
    final info = liveSlot.parameters.byParameterNumber(parameterNumber);
    if (info == null || (!info.isInput && !info.isOutput)) return;
    final paramValue = liveSlot.values.byParameterNumber(parameterNumber);
    if (paramValue?.isDisabled ?? false) return;
    if (newBus < info.min || newBus > info.max) return;
    final currentVal = _effectiveValue(
      liveSlot,
      parameterNumber,
      info.defaultValue,
    );
    if (newBus == currentVal) return;

    setState(() {
      _pendingValues[parameterNumber] = (value: newBus, baseline: paramValue);
    });
    widget.onWriteParameter(parameterNumber, newBus, changing: false);
    if (mounted) {
      final profile = _deviceIoProfile(parameterMax: info.max);
      final busLabel = newBus == 0
          ? 'None'
          : (profile.qualifiedLabelForBus(newBus) ?? 'Bus $newBus');
      SemanticsService.sendAnnouncement(
        View.of(context),
        '$portLabel routed to $busLabel',
        Directionality.of(context),
      );
    }
  }

  void _nudgeParameter({
    required int parameterNumber,
    required int delta,
    required String label,
    required bool isPan,
  }) {
    if (!_isSessionLive()) return;
    final liveSlot = _currentLiveSlot();
    final range = resolveWritableParameterRange(
      slot: liveSlot,
      parameterNumber: parameterNumber,
      minimumOverride: null,
      maximumOverride: null,
      step: 1,
      bindingEnabled: true,
    );
    if (range == null) return;
    final currentVal = _effectiveValue(
      liveSlot,
      parameterNumber,
      range.value,
    ).clamp(range.minimum, range.maximum).toInt();
    final nextVal = (currentVal + delta)
        .clamp(range.minimum, range.maximum)
        .toInt();
    if (nextVal == currentVal) return;

    final baseline = liveSlot.values.byParameterNumber(parameterNumber);
    setState(() {
      _pendingValues[parameterNumber] = (value: nextVal, baseline: baseline);
    });
    widget.onWriteParameter(parameterNumber, nextVal, changing: false);
    if (mounted) {
      final formatted = isPan
          ? formatMixerPanValue(
              slot: liveSlot,
              parameterNumber: parameterNumber,
              value: nextVal,
              units: widget.units,
            )
          : formatMixerLevelAccessibleValue(
              slot: liveSlot,
              parameterNumber: parameterNumber,
              value: nextVal,
              units: widget.units,
            );
      SemanticsService.sendAnnouncement(
        View.of(context),
        '$label $formatted',
        Directionality.of(context),
      );
    }
  }

  void _toggleSwitch({
    required int parameterNumber,
    required String controlLabel,
  }) {
    if (!_isSessionLive()) return;
    final liveSlot = _currentLiveSlot();
    final range = resolveWritableParameterRange(
      slot: liveSlot,
      parameterNumber: parameterNumber,
      minimumOverride: null,
      maximumOverride: null,
      step: 1,
      bindingEnabled: true,
    );
    if (range == null) return;
    final offValue = range.minimum <= 0 ? 0 : range.minimum;
    final onValue = range.maximum >= 1 ? 1 : range.maximum;
    if (offValue == onValue) return;

    final currentVal = _effectiveValue(liveSlot, parameterNumber, range.value);
    final nextVal = currentVal != offValue ? offValue : onValue;
    final baseline = liveSlot.values.byParameterNumber(parameterNumber);
    setState(() {
      _pendingValues[parameterNumber] = (value: nextVal, baseline: baseline);
    });
    widget.onWriteParameter(parameterNumber, nextVal, changing: false);
    if (mounted) {
      SemanticsService.sendAnnouncement(
        View.of(context),
        '$controlLabel ${nextVal != offValue ? 'on' : 'off'}',
        Directionality.of(context),
      );
    }
  }

  ({Slot liveSlot, ParameterInfo info, ResolvedCanvasParameterRange range})?
  _resolveValidatedEditContext({
    _MixerInlineEditTarget? target,
    Slot? liveSlotOverride,
  }) {
    final active = target ?? _activeEditTarget;
    if (active == null) return null;
    if (!_isSessionLive()) return null;
    if (active.slotIdentity != _slotIdentity ||
        active.documentGeneration != widget.documentGeneration) {
      return null;
    }

    if (active.channelNumber == _kMainStripChannelNumber) {
      if (active.sendNumber != null ||
          widget.node.mainGainParameterNumber != active.parameterNumber) {
        return null;
      }
    } else {
      AlgorithmControllerMixerChannel? matchingChannel;
      for (final channel in widget.node.channels) {
        if (channel.channelNumber == active.channelNumber) {
          matchingChannel = channel;
          break;
        }
      }
      if (matchingChannel == null) return null;

      if (active.sendNumber == null) {
        if (matchingChannel.gainParameterNumber != active.parameterNumber) {
          return null;
        }
      } else {
        final sendSlots = _resolveStripSendSlots(widget.node);
        final slotPresent = sendSlots.any(
          (slot) => slot.sendNumber == active.sendNumber,
        );
        if (!slotPresent) return null;
        AlgorithmControllerMixerSend? matchingSend;
        for (final send in matchingChannel.sends) {
          if (send.sendNumber == active.sendNumber) {
            matchingSend = send;
            break;
          }
        }
        if (matchingSend == null ||
            matchingSend.parameterNumber != active.parameterNumber) {
          return null;
        }
      }
    }

    final liveSlot = liveSlotOverride ?? _currentLiveSlot();
    final info = liveSlot.parameters.byParameterNumber(active.parameterNumber);
    if (info == null ||
        info.ioFlags != 0 ||
        info.name != active.parameterName ||
        info.min != active.baselineMin ||
        info.max != active.baselineMax ||
        info.powerOfTen != active.baselinePowerOfTen) {
      return null;
    }
    final range = resolveWritableParameterRange(
      slot: liveSlot,
      parameterNumber: active.parameterNumber,
      minimumOverride: null,
      maximumOverride: null,
      step: 1,
      bindingEnabled: true,
    );
    if (range == null) return null;
    return (liveSlot: liveSlot, info: info, range: range);
  }

  void _revalidateActiveEditTarget() {
    if (_activeEditTarget == null) return;
    if (_resolveValidatedEditContext() == null) {
      _clearInlineEditState();
    }
  }

  bool _isEditingTarget({required int channelNumber, int? sendNumber}) {
    final active = _activeEditTarget;
    return active != null &&
        active.channelNumber == channelNumber &&
        active.sendNumber == sendNumber;
  }

  void _beginInlineEdit({
    required int channelNumber,
    int? sendNumber,
    required int parameterNumber,
    required String controlLabel,
    FocusNode? returnFocusNode,
  }) {
    if (!_isSessionLive()) return;
    final liveSlot = _currentLiveSlot();
    final info = liveSlot.parameters.byParameterNumber(parameterNumber);
    if (info == null || info.ioFlags != 0) return;
    final range = resolveWritableParameterRange(
      slot: liveSlot,
      parameterNumber: parameterNumber,
      minimumOverride: null,
      maximumOverride: null,
      step: 1,
      bindingEnabled: true,
    );
    if (range == null) return;

    final candidateTarget = (
      channelNumber: channelNumber,
      sendNumber: sendNumber,
      parameterNumber: parameterNumber,
      parameterName: info.name,
      controlLabel: controlLabel,
      baselineMin: info.min,
      baselineMax: info.max,
      baselinePowerOfTen: info.powerOfTen,
      slotIdentity: _slotIdentity,
      documentGeneration: widget.documentGeneration,
    );
    if (_resolveValidatedEditContext(target: candidateTarget) == null) return;

    final currentVal = _effectiveValue(
      liveSlot,
      parameterNumber,
      range.value,
    ).clamp(range.minimum, range.maximum).toInt();
    final initialText = formatEditableNumericValue(currentVal, info.powerOfTen);

    _cancelNameEdit(restoreFocus: false);
    _suppressEditBlurCancel = true;
    _editTextController.value = TextEditingValue(
      text: initialText,
      selection: TextSelection(baseOffset: 0, extentOffset: initialText.length),
    );
    setState(() {
      _activeEditTarget = candidateTarget;
      _editErrorMessage = null;
      _editEverFocused = false;
      _escapeEditConsumed = false;
      _editReturnFocusNode = returnFocusNode;
    });

    WidgetsBinding.instance.addPostFrameCallback((_) {
      _suppressEditBlurCancel = false;
      if (_disposed || !mounted || _activeEditTarget != candidateTarget) return;
      _editFocusNode.requestFocus();
      final text = _editTextController.text;
      _editTextController.selection = TextSelection(
        baseOffset: 0,
        extentOffset: text.length,
      );
    });
  }

  void _cancelInlineEdit({required bool restoreFocus}) {
    if (_activeEditTarget == null && _editErrorMessage == null) return;
    final returnFocus = restoreFocus ? _editReturnFocusNode : null;
    _suppressEditBlurCancel = true;
    if (mounted && !_disposed) {
      setState(_clearInlineEditState);
    } else {
      _clearInlineEditState();
    }
    _suppressEditBlurCancel = false;
    if (returnFocus != null &&
        returnFocus.context != null &&
        returnFocus.canRequestFocus) {
      returnFocus.requestFocus();
    }
  }

  void _handleInlineEditFocusChange() {
    if (_disposed || !mounted) return;
    if (_editFocusNode.hasFocus) {
      _editEverFocused = true;
      return;
    }
    if (_editEverFocused &&
        !_suppressEditBlurCancel &&
        _activeEditTarget != null) {
      _cancelInlineEdit(restoreFocus: false);
    }
  }

  void _handleInlineEditTextChanged() {
    if (_disposed || !mounted) return;
    if (_editErrorMessage != null) {
      setState(() => _editErrorMessage = null);
    }
  }

  KeyEventResult _handleInlineEditKeyEvent(FocusNode node, KeyEvent event) {
    if (_activeEditTarget == null) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      if (event is KeyDownEvent) {
        _escapeEditConsumed = true;
        _cancelInlineEdit(restoreFocus: true);
        return KeyEventResult.handled;
      }
      if (event is KeyRepeatEvent && _escapeEditConsumed) {
        return KeyEventResult.handled;
      }
      if (event is KeyUpEvent && _escapeEditConsumed) {
        _escapeEditConsumed = false;
        return KeyEventResult.handled;
      }
    }
    if (event is KeyDownEvent &&
        (event.logicalKey == LogicalKeyboardKey.enter ||
            event.logicalKey == LogicalKeyboardKey.numpadEnter)) {
      _submitInlineEdit();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _submitInlineEdit() {
    if (_disposed || !mounted) return;
    final target = _activeEditTarget;
    if (target == null) return;

    final validated = _resolveValidatedEditContext(target: target);
    if (validated == null) {
      _cancelInlineEdit(restoreFocus: false);
      return;
    }

    final liveSlot = validated.liveSlot;
    final info = validated.info;
    final range = validated.range;
    final parseResult = _parseStrictMixerNumericValue(
      text: _editTextController.text,
      info: info,
      min: range.minimum,
      max: range.maximum,
      units: widget.units,
    );
    if (parseResult.error != null || parseResult.rawValue == null) {
      final minStr = formatEditableNumericValue(range.minimum, info.powerOfTen);
      final maxStr = formatEditableNumericValue(range.maximum, info.powerOfTen);
      final unitText = info.getUnitString(widget.units)?.trim();
      final unitSuffix = unitText == null || unitText.isEmpty
          ? ''
          : ' $unitText';
      final isRangeError =
          parseResult.error == _MixerNumericParseError.outOfRange;
      final compactError = isRangeError
          ? 'Range $minStr to $maxStr$unitSuffix'
          : 'Enter a valid number ($minStr to $maxStr$unitSuffix)';
      setState(() => _editErrorMessage = compactError);
      _editFocusNode.requestFocus();
      SemanticsService.sendAnnouncement(
        View.of(context),
        '${target.controlLabel}: $compactError',
        Directionality.of(context),
      );
      return;
    }

    final nextVal = parseResult.rawValue!;
    final currentVal = _effectiveValue(
      liveSlot,
      target.parameterNumber,
      range.value,
    ).clamp(range.minimum, range.maximum).toInt();
    if (nextVal == currentVal) {
      _cancelInlineEdit(restoreFocus: true);
      return;
    }

    final returnFocus = _editReturnFocusNode;
    final baseline = liveSlot.values.byParameterNumber(target.parameterNumber);
    _suppressEditBlurCancel = true;
    setState(() {
      _pendingValues[target.parameterNumber] = (
        value: nextVal,
        baseline: baseline,
      );
      _clearInlineEditState();
    });
    _suppressEditBlurCancel = false;
    widget.onWriteParameter(target.parameterNumber, nextVal, changing: false);
    if (returnFocus != null &&
        returnFocus.context != null &&
        returnFocus.canRequestFocus) {
      returnFocus.requestFocus();
    }
    if (mounted) {
      final formatted = formatMixerLevelAccessibleValue(
        slot: liveSlot,
        parameterNumber: target.parameterNumber,
        value: nextVal,
        units: widget.units,
      );
      SemanticsService.sendAnnouncement(
        View.of(context),
        '${target.controlLabel} $formatted',
        Directionality.of(context),
      );
    }
  }

  bool _hasLiveChannelNameDelta(Slot liveSlot) {
    for (final channel in widget.node.channels) {
      final param = channel.nameParameterNumber;
      if (param == null) continue;
      final liveRaw =
          liveSlot.valueStrings.byParameterNumber(param)?.value.trim() ?? '';
      final widgetRaw =
          widget.slot.valueStrings.byParameterNumber(param)?.value.trim() ?? '';
      if (liveRaw != widgetRaw) return true;
    }
    return false;
  }

  String _displayedChannelName(
    Slot liveSlot,
    AlgorithmControllerMixerChannel channel,
  ) {
    final param = channel.nameParameterNumber;
    if (param != null) {
      final liveRaw =
          liveSlot.valueStrings.byParameterNumber(param)?.value.trim() ?? '';
      final widgetRaw =
          widget.slot.valueStrings.byParameterNumber(param)?.value.trim() ?? '';
      if (liveRaw != widgetRaw) {
        return liveRaw.isNotEmpty
            ? liveRaw
            : 'Channel ${channel.channelNumber}';
      }
    }
    return channel.name;
  }

  _ResolvedEditableChannelName? _resolveEditableNameParameter(
    Slot liveSlot,
    AlgorithmControllerMixerChannel channel,
  ) {
    if (!_isSessionLive()) return null;
    final paramNumber = channel.nameParameterNumber;
    if (paramNumber == null) return null;

    final cubitState = _cubit?.state;
    final ParameterUnitScheme unitScheme;
    if (cubitState is DistingStateSynchronized) {
      if (!cubitState.firmwareVersion.hasSetPropertyStringSupport) {
        return null;
      }
      unitScheme = ParameterUnits.schemeFor(cubitState.firmwareVersion);
    } else {
      unitScheme = ParameterEditorRegistry.currentScheme;
    }

    final info = liveSlot.parameters.byParameterNumber(paramNumber);
    if (info == null || info.ioFlags != 0) return null;
    final colonIndex = info.name.lastIndexOf(':');
    if (colonIndex <= 0) return null;
    final unprefixedName = info.name
        .substring(colonIndex + 1)
        .trim()
        .toLowerCase();
    if (unprefixedName != 'name') return null;

    final isTextInputUnit = switch (unitScheme) {
      ParameterUnitScheme.modern => info.unit == ParameterUnits.modernTextInput,
      ParameterUnitScheme.legacy => info.unit == ParameterUnits.legacyTextInput,
    };
    if (!isTextInputUnit) return null;

    final value = liveSlot.values.byParameterNumber(paramNumber);
    if (value?.isDisabled ?? false) return null;

    final editableValue =
        liveSlot.valueStrings.byParameterNumber(paramNumber)?.value ?? '';
    return (
      liveSlot: liveSlot,
      info: info,
      parameterNumber: paramNumber,
      editableValue: editableValue,
    );
  }

  _ResolvedEditableChannelName? _resolveValidatedNameEditContext({
    _MixerChannelNameEditTarget? target,
    Slot? liveSlotOverride,
  }) {
    final active = target ?? _activeNameEditTarget;
    if (active == null) return null;
    if (!_isSessionLive()) return null;
    if (active.slotIdentity != _slotIdentity ||
        active.documentGeneration != widget.documentGeneration ||
        !identical(active.distingSession, _lastSynchronizedDisting)) {
      return null;
    }

    AlgorithmControllerMixerChannel? matchingChannel;
    for (final channel in widget.node.channels) {
      if (channel.channelNumber == active.channelNumber) {
        matchingChannel = channel;
        break;
      }
    }
    if (matchingChannel == null ||
        matchingChannel.nameParameterNumber != active.parameterNumber) {
      return null;
    }

    final liveSlot = liveSlotOverride ?? _currentLiveSlot();
    final resolved = _resolveEditableNameParameter(liveSlot, matchingChannel);
    if (resolved == null || resolved.info.name != active.parameterName) {
      return null;
    }
    return resolved;
  }

  void _revalidateActiveNameEditTarget() {
    if (_activeNameEditTarget == null) return;
    if (_resolveValidatedNameEditContext() == null) {
      _clearNameEditState();
    }
  }

  ParameterInfo? _resolveSameSlotRefreshedNameInfo(
    Slot candidateSlot,
    _PendingChannelNameWrite pending,
  ) {
    if (_disposed || !mounted) return null;
    final target = pending.target;
    if (target.documentGeneration != widget.documentGeneration ||
        !identical(target.distingSession, _lastSynchronizedDisting)) {
      return null;
    }
    if (candidateSlot.algorithm.algorithmIndex != widget.slotIndex ||
        candidateSlot.algorithm.guid != target.slotIdentity.guid ||
        !listEquals(
          candidateSlot.algorithm.specifications,
          target.slotIdentity.specifications,
        ) ||
        candidateSlot.parameters.length !=
            target.slotIdentity.parameters.length) {
      return null;
    }
    final cubitState = _cubit?.state;
    final ParameterUnitScheme unitScheme;
    if (cubitState is DistingStateSynchronized) {
      if (cubitState.loading ||
          !identical(cubitState.disting, target.distingSession) ||
          !cubitState.firmwareVersion.hasSetPropertyStringSupport) {
        return null;
      }
      unitScheme = ParameterUnits.schemeFor(cubitState.firmwareVersion);
    } else {
      unitScheme = ParameterEditorRegistry.currentScheme;
    }

    final paramNumber = target.parameterNumber;
    final info = candidateSlot.parameters.byParameterNumber(paramNumber);
    if (info == null || info.ioFlags != 0) return null;
    final colonIndex = info.name.lastIndexOf(':');
    if (colonIndex <= 0) return null;
    final suffix = info.name.substring(colonIndex + 1).trim().toLowerCase();
    if (suffix != 'name') return null;
    final isTextInputUnit = switch (unitScheme) {
      ParameterUnitScheme.modern => info.unit == ParameterUnits.modernTextInput,
      ParameterUnitScheme.legacy => info.unit == ParameterUnits.legacyTextInput,
    };
    if (!isTextInputUnit) return null;
    if (candidateSlot.values.byParameterNumber(paramNumber)?.isDisabled ??
        false) {
      return null;
    }

    // When authoritative pages are present, confirm the parameter still belongs
    // uniquely to this channel's page.
    if (candidateSlot.pages.pages.isNotEmpty) {
      final expectedPage = 'channel ${target.channelNumber}';
      final matchingPages = candidateSlot.pages.pages
          .where((p) => p.name.trim().toLowerCase() == expectedPage)
          .toList();
      if (matchingPages.length != 1 ||
          !matchingPages.single.parameters.contains(paramNumber)) {
        return null;
      }
    }

    final liveValue =
        candidateSlot.valueStrings
            .byParameterNumber(paramNumber)
            ?.value
            .trim() ??
        '';
    if (liveValue != pending.requestedValue) return null;
    return info;
  }

  void _retainOnlySameSlotPendingNameWrites(
    Slot replacementSlot,
    AlgorithmControllerCanvasSlotIdentity nextIdentity,
  ) {
    if (_pendingNameWrites.isEmpty) {
      _nameSubmitGeneration++;
      return;
    }
    final retained = <int, _PendingChannelNameWrite>{};
    var droppedAny = false;
    for (final entry in _pendingNameWrites.entries) {
      final pending = entry.value;
      final refreshedInfo = _resolveSameSlotRefreshedNameInfo(
        replacementSlot,
        pending,
      );
      if (refreshedInfo != null) {
        retained[entry.key] = (
          requestId: pending.requestId,
          target: (
            channelNumber: pending.target.channelNumber,
            parameterNumber: pending.target.parameterNumber,
            parameterName: refreshedInfo.name,
            channelCode: pending.target.channelCode,
            baselineEditableValue: pending.target.baselineEditableValue,
            slotIdentity: nextIdentity,
            documentGeneration: pending.target.documentGeneration,
            distingSession: pending.target.distingSession,
          ),
          requestedValue: pending.requestedValue,
          refreshedSameSlot: true,
        );
      } else {
        droppedAny = true;
      }
    }
    _pendingNameWrites
      ..clear()
      ..addAll(retained);
    if (droppedAny) {
      _nameSubmitGeneration++;
    }
  }

  void _reconcilePendingNameWrites(Slot liveSlot) {
    if (_pendingNameWrites.isEmpty) return;
    final staleChannels = <int>[];
    for (final entry in _pendingNameWrites.entries) {
      if (_resolveValidatedNameEditContext(
            target: entry.value.target,
            liveSlotOverride: liveSlot,
          ) ==
          null) {
        staleChannels.add(entry.key);
      }
    }
    for (final channelNumber in staleChannels) {
      _pendingNameWrites.remove(channelNumber);
    }
  }

  bool _isEditingChannelName(int channelNumber) {
    final active = _activeNameEditTarget;
    return active != null && active.channelNumber == channelNumber;
  }

  void _beginNameEdit({
    required AlgorithmControllerMixerChannel channel,
    FocusNode? returnFocusNode,
  }) {
    if (!_isSessionLive()) return;
    if (_pendingNameWrites.containsKey(channel.channelNumber)) return;
    final liveSlot = _currentLiveSlot();
    final resolved = _resolveEditableNameParameter(liveSlot, channel);
    if (resolved == null) return;

    final candidateTarget = (
      channelNumber: channel.channelNumber,
      parameterNumber: resolved.parameterNumber,
      parameterName: resolved.info.name,
      channelCode: channel.code,
      baselineEditableValue: resolved.editableValue,
      slotIdentity: _slotIdentity,
      documentGeneration: widget.documentGeneration,
      distingSession: _lastSynchronizedDisting,
    );
    if (_resolveValidatedNameEditContext(
          target: candidateTarget,
          liveSlotOverride: liveSlot,
        ) ==
        null) {
      return;
    }

    _cancelInlineEdit(restoreFocus: false);
    final initialText = resolved.editableValue;
    _suppressNameEditBlurCancel = true;
    _nameEditTextController.value = TextEditingValue(
      text: initialText,
      selection: TextSelection(baseOffset: 0, extentOffset: initialText.length),
    );
    setState(() {
      _activeNameEditTarget = candidateTarget;
      _nameEditErrorMessage = null;
      _nameEditEverFocused = false;
      _escapeNameEditConsumed = false;
      _nameEditReturnFocusNode =
          returnFocusNode ?? _focusNodeForChannelName(channel.channelNumber);
    });

    WidgetsBinding.instance.addPostFrameCallback((_) {
      _suppressNameEditBlurCancel = false;
      if (_disposed || !mounted || _activeNameEditTarget != candidateTarget) {
        return;
      }
      _nameEditFocusNode.requestFocus();
      final text = _nameEditTextController.text;
      _nameEditTextController.selection = TextSelection(
        baseOffset: 0,
        extentOffset: text.length,
      );
    });
  }

  void _cancelNameEdit({required bool restoreFocus}) {
    if (_activeNameEditTarget == null && _nameEditErrorMessage == null) return;
    final returnFocus = restoreFocus ? _nameEditReturnFocusNode : null;
    _suppressNameEditBlurCancel = true;
    if (mounted && !_disposed) {
      setState(_clearNameEditState);
    } else {
      _clearNameEditState();
    }
    _suppressNameEditBlurCancel = false;
    if (returnFocus != null &&
        returnFocus.context != null &&
        returnFocus.canRequestFocus) {
      returnFocus.requestFocus();
    }
  }

  void _handleNameEditFocusChange() {
    if (_disposed || !mounted) return;
    if (_nameEditFocusNode.hasFocus) {
      _nameEditEverFocused = true;
      return;
    }
    if (_nameEditEverFocused &&
        !_suppressNameEditBlurCancel &&
        _activeNameEditTarget != null) {
      _cancelNameEdit(restoreFocus: false);
    }
  }

  void _handleNameEditTextChanged() {
    if (_disposed || !mounted) return;
    if (_nameEditErrorMessage != null) {
      setState(() => _nameEditErrorMessage = null);
    }
  }

  KeyEventResult _handleNameEditKeyEvent(FocusNode node, KeyEvent event) {
    if (_activeNameEditTarget == null) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      if (event is KeyDownEvent) {
        _escapeNameEditConsumed = true;
        _cancelNameEdit(restoreFocus: true);
        return KeyEventResult.handled;
      }
      if (event is KeyRepeatEvent && _escapeNameEditConsumed) {
        return KeyEventResult.handled;
      }
      if (event is KeyUpEvent && _escapeNameEditConsumed) {
        _escapeNameEditConsumed = false;
        return KeyEventResult.handled;
      }
    }
    if (event is KeyDownEvent &&
        (event.logicalKey == LogicalKeyboardKey.enter ||
            event.logicalKey == LogicalKeyboardKey.numpadEnter)) {
      _submitNameEdit();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _submitNameEdit() {
    if (_disposed || !mounted) return;
    final target = _activeNameEditTarget;
    if (target == null) return;

    final validated = _resolveValidatedNameEditContext(target: target);
    if (validated == null) {
      _cancelNameEdit(restoreFocus: false);
      return;
    }

    final validation = _validateMixerChannelName(_nameEditTextController.text);
    if (validation.error != null || validation.value == null) {
      final errorText = validation.error ?? 'Invalid channel name';
      setState(() => _nameEditErrorMessage = errorText);
      _nameEditFocusNode.requestFocus();
      SemanticsService.sendAnnouncement(
        View.of(context),
        '${target.channelCode}: $errorText',
        Directionality.of(context),
      );
      return;
    }

    final candidate = validation.value!;
    final currentEditable = validated.editableValue.trim();
    if (candidate == currentEditable) {
      _cancelNameEdit(restoreFocus: true);
      return;
    }

    final returnFocus = _nameEditReturnFocusNode;
    final requestId = ++_nameSubmitGeneration;
    _suppressNameEditBlurCancel = true;
    setState(() {
      _pendingNameWrites[target.channelNumber] = (
        requestId: requestId,
        target: target,
        requestedValue: candidate,
        refreshedSameSlot: false,
      );
      _clearNameEditState();
    });
    _suppressNameEditBlurCancel = false;
    if (returnFocus != null &&
        returnFocus.context != null &&
        returnFocus.canRequestFocus) {
      returnFocus.requestFocus();
    }

    unawaited(
      _performChannelNameWrite(
        target: target,
        candidate: candidate,
        requestId: requestId,
      ),
    );
  }

  Future<void> _performChannelNameWrite({
    required _MixerChannelNameEditTarget target,
    required String candidate,
    required int requestId,
  }) async {
    try {
      final writer = widget.onWriteParameterString;
      if (writer != null) {
        await writer(target.parameterNumber, candidate);
      } else {
        final cubit = _cubit;
        if (cubit == null || cubit.isClosed) return;
        await cubit.updateParameterString(
          algorithmIndex: widget.slotIndex,
          parameterNumber: target.parameterNumber,
          value: candidate,
        );
      }
      if (_disposed || !mounted) return;
      final pending = _pendingNameWrites[target.channelNumber];
      if (pending == null || pending.requestId != requestId) return;
      _pendingNameWrites.remove(target.channelNumber);

      final cubitState = _cubit?.state;
      final latestLiveSlot =
          cubitState is DistingStateSynchronized &&
              !cubitState.loading &&
              identical(cubitState.disting, target.distingSession) &&
              widget.slotIndex >= 0 &&
              widget.slotIndex < cubitState.slots.length
          ? cubitState.slots[widget.slotIndex]
          : _currentLiveSlot();

      final stillValid = _resolveValidatedNameEditContext(
        target: pending.target,
        liveSlotOverride: latestLiveSlot,
      );
      final confirmedAfterRefresh =
          stillValid == null &&
          _resolveSameSlotRefreshedNameInfo(latestLiveSlot, pending) != null;
      if (stillValid == null && !confirmedAfterRefresh) {
        setState(() {});
        return;
      }

      setState(() {});
      final liveConfirmed = confirmedAfterRefresh
          ? candidate
          : stillValid!.editableValue.trim();
      if (liveConfirmed == candidate) {
        final announcedName = candidate.isEmpty
            ? 'Channel ${target.channelNumber}'
            : candidate;
        SemanticsService.sendAnnouncement(
          View.of(context),
          '${target.channelCode} renamed to $announcedName',
          Directionality.of(context),
        );
      }
    } catch (_) {
      if (_disposed || !mounted) return;
      final pending = _pendingNameWrites[target.channelNumber];
      if (pending == null ||
          pending.requestId != requestId ||
          pending.refreshedSameSlot) {
        return;
      }
      _pendingNameWrites.remove(target.channelNumber);

      final stillValid = _resolveValidatedNameEditContext(target: target);
      if (stillValid == null) {
        setState(() {});
        return;
      }

      const errorText = 'Could not save channel name';
      _suppressNameEditBlurCancel = true;
      _nameEditTextController.value = TextEditingValue(
        text: candidate,
        selection: TextSelection(baseOffset: 0, extentOffset: candidate.length),
      );
      setState(() {
        _activeNameEditTarget = target;
        _nameEditErrorMessage = errorText;
        _nameEditEverFocused = false;
        _escapeNameEditConsumed = false;
        _nameEditReturnFocusNode = _focusNodeForChannelName(
          target.channelNumber,
        );
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _suppressNameEditBlurCancel = false;
        if (_disposed || !mounted || _activeNameEditTarget != target) return;
        _nameEditFocusNode.requestFocus();
      });
      SemanticsService.sendAnnouncement(
        View.of(context),
        '${target.channelCode}: $errorText',
        Directionality.of(context),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final liveSlot = _currentLiveSlot();
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final textScaler = MediaQuery.textScalerOf(context);
    final textScale = textScaler.scale(1.0).clamp(1.0, 2.0);
    final scaledTickHeight = textScaler
        .scale(_kGainTickFontSize)
        .clamp(_kGainTickFontSize, _kGainTickFontSize * 2.2);

    final useStackedControlLabels = textScale >= 1.5;
    final minStripWidth = (_kMinStripWidth * textScale).ceilToDouble();
    final maxStripWidth = (_kMaxStripWidth * textScale).ceilToDouble();
    final stripHeaderHeight = (_kStripHeaderHeight * textScale).ceilToDouble();
    final hasMainStrip =
        widget.node.mainGainParameterNumber != null ||
        widget.node.mainOutputParameterNumber != null;
    final hasRoutingBand =
        widget.node.channels.any(
          (channel) =>
              channel.inputParameterNumber != null ||
              channel.rightInputParameterNumber != null,
        ) ||
        widget.node.mainOutputParameterNumber != null ||
        widget.node.mainSecondaryOutputParameterNumber != null;
    final routingBandHeight = (_kRoutingBandHeight * textScale).ceilToDouble();
    final sendRowHeight = useStackedControlLabels
        ? (52.0 * textScale).ceilToDouble()
        : (_kSendRowHeight * textScale).ceilToDouble();
    final panBandHeight = (_kPanBandHeight * textScale).ceilToDouble();
    final horizontalSliderHeight = (22.0 * math.max(1.0, textScale * 0.65))
        .ceilToDouble();
    final panSliderHeight = (24.0 * math.max(1.0, textScale * 0.65))
        .ceilToDouble();
    final gainRailHeight = (_kGainRailHeight * textScale).ceilToDouble();
    final gainBandHeight = gainRailHeight + _kGainBandVerticalPadding * 2;
    final gainTicksWidth = (_kGainTicksWidth * textScale).ceilToDouble();
    final gainRailWidth = (_kGainRailWidth * math.max(1.0, textScale * 0.75))
        .ceilToDouble();
    final gainReadoutHeight = (_kGainReadoutHeight * textScale).ceilToDouble();
    final switchWidth = (_kSwitchWidth * math.max(1.0, textScale * 0.85))
        .ceilToDouble();
    final switchHeight = (_kSwitchHeight * math.max(1.0, textScale * 0.85))
        .ceilToDouble();
    final stateRowHeight = switchHeight + 14.0;

    final sendSlots = _resolveStripSendSlots(widget.node);
    final sendCount = sendSlots.length;
    final variantTag =
        widget.node.variant == AlgorithmControllerMixerVariant.mono
        ? 'Mono · mix1'
        : 'Stereo · mix2';
    final channelSummary =
        '${widget.node.channels.length} ch · '
        '${sendCount == 0 ? 'no sends' : '$sendCount ${sendCount == 1 ? 'send' : 'sends'}'}';

    return Semantics(
      container: true,
      label: widget.node.semanticsLabel,
      child: LayoutBuilder(
        builder: (context, outerConstraints) {
          final outerAvailableWidth = outerConstraints.maxWidth.isFinite
              ? outerConstraints.maxWidth
              : 0.0;
          final channelCount = widget.node.channels.length;
          final totalStripCount = channelCount + (hasMainStrip ? 1 : 0);
          final naturalPanelWidth = totalStripCount <= 0
              ? outerAvailableWidth
              : math.max(360.0, totalStripCount * maxStripWidth + 2.0);
          final panelWidth = outerAvailableWidth > 0
              ? math.min(outerAvailableWidth, naturalPanelWidth)
              : naturalPanelWidth;
          final innerWidth = math.max(0.0, panelWidth - 2.0);
          final stripWidth = totalStripCount <= 0
              ? 0.0
              : (innerWidth / totalStripCount).clamp(
                  minStripWidth,
                  maxStripWidth,
                );
          final totalStripsWidth = stripWidth * totalStripCount;
          final hasHorizontalOverflow = totalStripsWidth > innerWidth + 0.5;

          final innerHeaderWidth = math.max(0.0, innerWidth - 24.0);
          final int headerRowCount;
          final double headerBarHeight;
          if (innerHeaderWidth >= 360.0 * textScale) {
            headerRowCount = 1;
            headerBarHeight = (_kHeaderBarHeight * textScale).ceilToDouble();
          } else if (innerHeaderWidth >= 230.0 * textScale) {
            headerRowCount = 2;
            headerBarHeight = (62.0 * textScale).ceilToDouble();
          } else {
            headerRowCount = 3;
            headerBarHeight = (88.0 * textScale).ceilToDouble();
          }

          return Align(
            alignment: AlignmentDirectional.centerStart,
            child: SizedBox(
              width: panelWidth > 0 ? panelWidth : null,
              child: DecoratedBox(
                key: const ValueKey('mixer-top-strip:frame'),
                decoration: BoxDecoration(
                  color: colorScheme.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: colorScheme.outlineVariant),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(9),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // Fixed-height frame header (never shifts across Mono/Stereo).
                      Container(
                        key: const ValueKey('mixer-top-strip:header'),
                        height: headerBarHeight,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: colorScheme.surfaceContainer,
                          border: Border(
                            bottom: BorderSide(
                              color: colorScheme.outlineVariant,
                            ),
                          ),
                        ),
                        child: _buildFrameHeaderContent(
                          theme: theme,
                          colorScheme: colorScheme,
                          rowCount: headerRowCount,
                          channelSummary: channelSummary,
                          variantTag: variantTag,
                        ),
                      ),
                      // Horizontally scrollable channel strips with a dedicated
                      // bottom scrollbar lane clear of the Mute/Solo buttons.
                      MediaQuery.removePadding(
                        context: context,
                        removeBottom: true,
                        child: ScrollbarTheme(
                          data: ScrollbarThemeData(
                            thumbVisibility: WidgetStatePropertyAll(
                              hasHorizontalOverflow,
                            ),
                            trackVisibility: WidgetStatePropertyAll(
                              hasHorizontalOverflow,
                            ),
                            interactive: true,
                            thickness: WidgetStateProperty.resolveWith((
                              states,
                            ) {
                              if (states.contains(WidgetState.hovered) ||
                                  states.contains(WidgetState.dragged)) {
                                return _kScrollbarActiveThickness;
                              }
                              return _kScrollbarThickness;
                            }),
                            radius: const Radius.circular(6),
                            crossAxisMargin: _kScrollbarCrossAxisMargin,
                            mainAxisMargin: _kScrollbarMainAxisMargin,
                            thumbColor: WidgetStateProperty.resolveWith((
                              states,
                            ) {
                              if (states.contains(WidgetState.dragged)) {
                                return colorScheme.onSurface.withValues(
                                  alpha: 0.72,
                                );
                              }
                              if (states.contains(WidgetState.hovered)) {
                                return colorScheme.onSurface.withValues(
                                  alpha: 0.58,
                                );
                              }
                              return colorScheme.onSurfaceVariant.withValues(
                                alpha: 0.55,
                              );
                            }),
                            trackColor: WidgetStatePropertyAll(
                              colorScheme.surfaceContainerHighest.withValues(
                                alpha: 0.55,
                              ),
                            ),
                            trackBorderColor: WidgetStatePropertyAll(
                              colorScheme.outlineVariant.withValues(alpha: 0.5),
                            ),
                          ),
                          child: Scrollbar(
                            key: const ValueKey('mixer-top-strip:scrollbar'),
                            controller: _horizontalScrollController,
                            scrollbarOrientation: ScrollbarOrientation.bottom,
                            child: ScrollConfiguration(
                              behavior: ScrollConfiguration.of(context)
                                  .copyWith(scrollbars: false),
                              child: SingleChildScrollView(
                                key: const ValueKey('mixer-top-strip:scroll'),
                                controller: _horizontalScrollController,
                                scrollDirection: Axis.horizontal,
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    SizedBox(
                                      width: math.max(
                                        innerWidth,
                                        totalStripsWidth,
                                      ),
                                      child: FocusTraversalGroup(
                                        policy: WidgetOrderTraversalPolicy(),
                                        child: Row(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            for (
                                              var index = 0;
                                              index <
                                                  widget.node.channels.length;
                                              index++
                                            )
                                              _buildChannelStrip(
                                                context: context,
                                                liveSlot: liveSlot,
                                                channel:
                                                    widget.node.channels[index],
                                                index: index,
                                                sendSlots: sendSlots,
                                                stripWidth: stripWidth,
                                                textScale: textScale,
                                                showTrailingDivider:
                                                    !hasMainStrip &&
                                                    index ==
                                                        widget
                                                                .node
                                                                .channels
                                                                .length -
                                                            1 &&
                                                    totalStripsWidth <
                                                        innerWidth - 0.5,
                                                useStackedControlLabels:
                                                    useStackedControlLabels,
                                                stripHeaderHeight:
                                                    stripHeaderHeight,
                                                hasRoutingBand: hasRoutingBand,
                                                routingBandHeight:
                                                    routingBandHeight,
                                                sendRowHeight: sendRowHeight,
                                                horizontalSliderHeight:
                                                    horizontalSliderHeight,
                                                panBandHeight: panBandHeight,
                                                panSliderHeight:
                                                    panSliderHeight,
                                                gainBandHeight: gainBandHeight,
                                                gainRailHeight: gainRailHeight,
                                                gainRailWidth: gainRailWidth,
                                                gainTicksWidth: gainTicksWidth,
                                                scaledTickHeight:
                                                    scaledTickHeight,
                                                gainReadoutHeight:
                                                    gainReadoutHeight,
                                                stateRowHeight: stateRowHeight,
                                                switchWidth: switchWidth,
                                                switchHeight: switchHeight,
                                              ),
                                            if (hasMainStrip)
                                              _buildMainStrip(
                                                context: context,
                                                liveSlot: liveSlot,
                                                sendCount: sendSlots.length,
                                                stripWidth: stripWidth,
                                                textScale: textScale,
                                                showTrailingDivider:
                                                    totalStripsWidth <
                                                    innerWidth - 0.5,
                                                stripHeaderHeight:
                                                    stripHeaderHeight,
                                                hasRoutingBand: hasRoutingBand,
                                                routingBandHeight:
                                                    routingBandHeight,
                                                sendRowHeight: sendRowHeight,
                                                panBandHeight: panBandHeight,
                                                gainBandHeight: gainBandHeight,
                                                gainRailHeight: gainRailHeight,
                                                gainRailWidth: gainRailWidth,
                                                gainTicksWidth: gainTicksWidth,
                                                scaledTickHeight:
                                                    scaledTickHeight,
                                                gainReadoutHeight:
                                                    gainReadoutHeight,
                                                stateRowHeight: stateRowHeight,
                                              ),
                                          ],
                                        ),
                                      ),
                                    ),
                                    Container(
                                      key: const ValueKey(
                                        'mixer-top-strip:scrollbar-lane',
                                      ),
                                      width: math.max(
                                        innerWidth,
                                        totalStripsWidth,
                                      ),
                                      height: _kScrollbarLaneHeight,
                                      decoration: BoxDecoration(
                                        color: colorScheme.surfaceContainer,
                                        border: Border(
                                          top: BorderSide(
                                            color: colorScheme.outlineVariant,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildFrameHeaderContent({
    required ThemeData theme,
    required ColorScheme colorScheme,
    required int rowCount,
    required String channelSummary,
    required String variantTag,
  }) {
    final titleText = Text(
      'Channel strip',
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: theme.textTheme.titleSmall?.copyWith(
        fontWeight: FontWeight.w700,
        height: 1.2,
      ),
    );
    final summaryText = Text(
      channelSummary,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: theme.textTheme.bodySmall?.copyWith(
        color: colorScheme.onSurfaceVariant,
        height: 1.2,
      ),
    );
    final variantBadge = Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(5),
        border: Border.all(color: colorScheme.outlineVariant),
      ),
      child: Text(
        variantTag,
        maxLines: 1,
        softWrap: false,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.labelSmall?.copyWith(
          color: colorScheme.onSurfaceVariant,
          height: 1.2,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
    );

    if (rowCount == 1) {
      return Row(
        children: [
          Expanded(
            child: Row(
              children: [
                Flexible(child: titleText),
                const SizedBox(width: 8),
                Flexible(child: summaryText),
              ],
            ),
          ),
          const SizedBox(width: 8),
          variantBadge,
        ],
      );
    }

    if (rowCount == 2) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Row(
            children: [
              Expanded(child: titleText),
              const SizedBox(width: 8),
              variantBadge,
            ],
          ),
          const SizedBox(height: 2),
          summaryText,
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        titleText,
        const SizedBox(height: 2),
        summaryText,
        const SizedBox(height: 4),
        variantBadge,
      ],
    );
  }

  Widget _buildChannelStrip({
    required BuildContext context,
    required Slot liveSlot,
    required AlgorithmControllerMixerChannel channel,
    required int index,
    required List<_StripSendSlot> sendSlots,
    required double stripWidth,
    required double textScale,
    required bool showTrailingDivider,
    required bool useStackedControlLabels,
    required double stripHeaderHeight,
    required bool hasRoutingBand,
    required double routingBandHeight,
    required double sendRowHeight,
    required double horizontalSliderHeight,
    required double panBandHeight,
    required double panSliderHeight,
    required double gainBandHeight,
    required double gainRailHeight,
    required double gainRailWidth,
    required double gainTicksWidth,
    required double scaledTickHeight,
    required double gainReadoutHeight,
    required double stateRowHeight,
    required double switchWidth,
    required double switchHeight,
  }) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final channelTints = AppThemeColors.mixerChannelTints;
    final tint = channelTints[index % channelTints.length];

    final muteParam = channel.muteParameterNumber;
    final soloParam = channel.soloParameterNumber;
    final isMuted =
        muteParam != null && _effectiveValue(liveSlot, muteParam, 0) != 0;
    final isSoloed =
        soloParam != null && _effectiveValue(liveSlot, soloParam, 0) != 0;

    final sendsByNumber = {
      for (final send in channel.sends) send.sendNumber: send,
    };
    final stripInnerWidth = math.max(0.0, stripWidth - 20.0);
    final displayedName = _displayedChannelName(liveSlot, channel);
    final editableName = _resolveEditableNameParameter(liveSlot, channel);
    final isEditingName =
        editableName != null && _isEditingChannelName(channel.channelNumber);
    final isSavingName = _pendingNameWrites.containsKey(channel.channelNumber);
    final nameSlotHeight = (20.0 * textScale).ceilToDouble();
    final nameStyle = theme.textTheme.titleSmall?.copyWith(
      fontWeight: FontWeight.w700,
      height: 1.2,
      fontStyle: isSavingName ? FontStyle.italic : FontStyle.normal,
      color: isSavingName ? colorScheme.onSurfaceVariant : null,
    );

    final Widget channelNameWidget;
    if (isEditingName) {
      channelNameWidget = _MixerInlineNameEditor(
        key: ValueKey('mixer-top-strip:channel:${channel.channelNumber}:name'),
        controller: _nameEditTextController,
        focusNode: _nameEditFocusNode,
        textStyle: nameStyle,
        semanticLabel: 'Rename ${channel.code} channel name',
        errorMessage: _nameEditErrorMessage,
        onSubmitted: _submitNameEdit,
        onTapOutside: () => _cancelNameEdit(restoreFocus: false),
      );
    } else if (editableName != null) {
      final nameFocusNode = _focusNodeForChannelName(channel.channelNumber);
      channelNameWidget = _MixerChannelNameTarget(
        key: ValueKey('mixer-top-strip:channel:${channel.channelNumber}:name'),
        channelCode: channel.code,
        displayedName: displayedName,
        textStyle: nameStyle,
        focusNode: nameFocusNode,
        saving: isSavingName,
        onActivate: () =>
            _beginNameEdit(channel: channel, returnFocusNode: nameFocusNode),
      );
    } else {
      channelNameWidget = KeyedSubtree(
        key: ValueKey('mixer-top-strip:channel:${channel.channelNumber}:name'),
        child: ExcludeSemantics(
          child: _OverflowTooltipText(text: displayedName, style: nameStyle),
        ),
      );
    }

    return Container(
      key: ValueKey('mixer-top-strip:channel:${channel.channelNumber}'),
      width: stripWidth,
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerLowest,
        border: Border(
          left: index == 0
              ? BorderSide.none
              : BorderSide(color: colorScheme.outlineVariant),
          right: showTrailingDivider
              ? BorderSide(color: colorScheme.outlineVariant)
              : BorderSide.none,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          // Channel accent stripe.
          Container(height: _kTopTintHeight, color: tint),
          // Fixed-height channel header (code + name) with accessible full name.
          Semantics(
            container: true,
            label: '${channel.code} $displayedName',
            child: Container(
              key: ValueKey(
                'mixer-top-strip:channel:${channel.channelNumber}:header',
              ),
              height: stripHeaderHeight,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  ExcludeSemantics(
                    child: Text(
                      channel.code,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 0.4,
                        height: 1.2,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                  SizedBox(height: nameSlotHeight, child: channelNameWidget),
                ],
              ),
            ),
          ),
          // Channel routing directly beneath editable channel name.
          if (hasRoutingBand)
            Container(
              key: ValueKey(
                'mixer-top-strip:channel:${channel.channelNumber}:routing',
              ),
              height: routingBandHeight,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                border: Border(
                  top: BorderSide(color: colorScheme.outlineVariant),
                ),
              ),
              child: _buildChannelRoutingContent(
                context: context,
                liveSlot: liveSlot,
                channel: channel,
              ),
            ),
          // Configured Sends bank (omitted entirely on zero-send slots).
          if (sendSlots.isNotEmpty)
            Container(
              padding: const EdgeInsets.symmetric(
                horizontal: 10,
                vertical: _kSendBankVerticalPadding,
              ),
              decoration: BoxDecoration(
                border: Border(
                  top: BorderSide(color: colorScheme.outlineVariant),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var sendIdx = 0; sendIdx < sendSlots.length; sendIdx++)
                    _buildSendRow(
                      context: context,
                      liveSlot: liveSlot,
                      channel: channel,
                      slot: sendSlots[sendIdx],
                      slotIndex: sendIdx,
                      send: sendSlots[sendIdx].sendNumber != null
                          ? sendsByNumber[sendSlots[sendIdx].sendNumber!]
                          : null,
                      height: sendRowHeight,
                      sliderHeight: horizontalSliderHeight,
                      stripInnerWidth: stripInnerWidth,
                      textScale: textScale,
                      useStackedLabels: useStackedControlLabels,
                    ),
                ],
              ),
            ),
          // Fixed Pan band: interactive ONLY in Stereo with writable Pan;
          // quiet neutral matching space in Mono or unavailable/read-only Pan.
          Container(
            key: ValueKey(
              'mixer-top-strip:channel:${channel.channelNumber}:pan-band',
            ),
            height: panBandHeight,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              border: Border(
                top: BorderSide(color: colorScheme.outlineVariant),
              ),
            ),
            child: _buildPanBandContent(
              context: context,
              liveSlot: liveSlot,
              channel: channel,
              sliderHeight: panSliderHeight,
              stripInnerWidth: stripInnerWidth,
              useStackedLabels: useStackedControlLabels,
            ),
          ),
          // Fixed vertical Gain rail band.
          Container(
            key: ValueKey(
              'mixer-top-strip:channel:${channel.channelNumber}:gain:rail',
            ),
            height: gainBandHeight,
            decoration: BoxDecoration(
              color: colorScheme.surfaceContainerLow,
              border: Border(
                top: BorderSide(color: colorScheme.outlineVariant),
              ),
            ),
            child: _buildGainRailContent(
              context: context,
              liveSlot: liveSlot,
              channel: channel,
              isMuted: isMuted,
              isSoloed: isSoloed,
              railHeight: gainRailHeight,
              railWidth: gainRailWidth,
              ticksWidth: gainTicksWidth,
              scaledTickHeight: scaledTickHeight,
            ),
          ),
          // Fixed persistent Gain readout.
          Container(
            key: ValueKey(
              'mixer-top-strip:channel:${channel.channelNumber}:gain:readout',
            ),
            height: gainReadoutHeight,
            padding: const EdgeInsets.symmetric(horizontal: 6),
            alignment: Alignment.center,
            child: _buildGainReadoutContent(
              context: context,
              liveSlot: liveSlot,
              channel: channel,
              isMuted: isMuted,
              textScale: textScale,
            ),
          ),
          // Fixed separate Mute & Solo toggle buttons row.
          Container(
            height: stateRowHeight,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            decoration: BoxDecoration(
              border: Border(
                top: BorderSide(color: colorScheme.outlineVariant),
              ),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                _buildStateSwitchSlot(
                  context: context,
                  liveSlot: liveSlot,
                  channel: channel,
                  parameterNumber: muteParam,
                  shortLabel: 'M',
                  semanticRole: 'Mute',
                  isMute: true,
                  width: switchWidth,
                  height: switchHeight,
                ),
                const SizedBox(width: 8),
                _buildStateSwitchSlot(
                  context: context,
                  liveSlot: liveSlot,
                  channel: channel,
                  parameterNumber: soloParam,
                  shortLabel: 'S',
                  semanticRole: 'Solo',
                  isMute: false,
                  width: switchWidth,
                  height: switchHeight,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildRoutingSlotRow({
    required BuildContext context,
    required Slot liveSlot,
    required Key buttonKey,
    required String shortLabel,
    required String portLabel,
    required int? parameterNumber,
  }) {
    if (parameterNumber == null) return const SizedBox.shrink();
    final info = liveSlot.parameters.byParameterNumber(parameterNumber);
    if (info == null || (!info.isInput && !info.isOutput)) {
      return const SizedBox.shrink();
    }
    final paramVal = liveSlot.values.byParameterNumber(parameterNumber);
    final disabled = paramVal?.isDisabled ?? false;
    final enabled = !disabled && _isSessionLive();
    final currentBus = _effectiveValue(
      liveSlot,
      parameterNumber,
      info.defaultValue,
    );
    final profile = _deviceIoProfile(parameterMax: info.max);
    final theme = Theme.of(context);

    return Row(
      children: [
        SizedBox(
          width: 24,
          child: Text(
            shortLabel,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
              fontWeight: FontWeight.w600,
              fontSize: 10.5,
            ),
          ),
        ),
        const SizedBox(width: 4),
        Expanded(
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: RoutingParameterValue(
              key: buttonKey,
              portLabel: portLabel,
              currentBus: currentBus,
              parameterMin: info.min,
              parameterMax: info.max,
              showEs5: false,
              deviceIoProfile: profile,
              canDisconnect: info.min <= 0 && info.max >= 0,
              enabled: enabled,
              compact: true,
              showDisconnectButton: false,
              onValueChanged: (newBus) => _writeRoutingParameter(
                parameterNumber: parameterNumber,
                newBus: newBus,
                portLabel: portLabel,
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildChannelRoutingContent({
    required BuildContext context,
    required Slot liveSlot,
    required AlgorithmControllerMixerChannel channel,
  }) {
    final isStereo =
        widget.node.variant == AlgorithmControllerMixerVariant.stereo;
    final leftParam = channel.inputParameterNumber;
    final rightParam = channel.rightInputParameterNumber;
    if (leftParam == null && rightParam == null) {
      return const SizedBox.shrink();
    }
    if (!isStereo || rightParam == null) {
      return Center(
        child: _buildRoutingSlotRow(
          context: context,
          liveSlot: liveSlot,
          buttonKey: ValueKey(
            'mixer-top-strip:channel:${channel.channelNumber}:routing:input',
          ),
          shortLabel: 'In',
          portLabel: '${channel.code} Input',
          parameterNumber: leftParam ?? rightParam,
        ),
      );
    }
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildRoutingSlotRow(
          context: context,
          liveSlot: liveSlot,
          buttonKey: ValueKey(
            'mixer-top-strip:channel:${channel.channelNumber}:routing:input-left',
          ),
          shortLabel: 'L',
          portLabel: '${channel.code} Left input',
          parameterNumber: leftParam,
        ),
        const SizedBox(height: 2),
        _buildRoutingSlotRow(
          context: context,
          liveSlot: liveSlot,
          buttonKey: ValueKey(
            'mixer-top-strip:channel:${channel.channelNumber}:routing:input-right',
          ),
          shortLabel: 'R',
          portLabel: '${channel.code} Right input',
          parameterNumber: rightParam,
        ),
      ],
    );
  }

  Widget _buildMainRoutingContent({
    required BuildContext context,
    required Slot liveSlot,
  }) {
    final isStereo =
        widget.node.variant == AlgorithmControllerMixerVariant.stereo;
    final primaryParam = widget.node.mainOutputParameterNumber;
    final secondaryParam = widget.node.mainSecondaryOutputParameterNumber;
    if (primaryParam == null && secondaryParam == null) {
      return const SizedBox.shrink();
    }
    if (secondaryParam == null) {
      return Center(
        child: _buildRoutingSlotRow(
          context: context,
          liveSlot: liveSlot,
          buttonKey: const ValueKey('mixer-top-strip:main:routing:output'),
          shortLabel: 'Out',
          portLabel: 'Main Output',
          parameterNumber: primaryParam,
        ),
      );
    }
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildRoutingSlotRow(
          context: context,
          liveSlot: liveSlot,
          buttonKey: const ValueKey('mixer-top-strip:main:routing:output'),
          shortLabel: isStereo ? 'L' : 'Out',
          portLabel: isStereo ? 'Main Left output' : 'Main Output',
          parameterNumber: primaryParam,
        ),
        const SizedBox(height: 2),
        _buildRoutingSlotRow(
          context: context,
          liveSlot: liveSlot,
          buttonKey: const ValueKey(
            'mixer-top-strip:main:routing:output-secondary',
          ),
          shortLabel: isStereo ? 'R' : 'Dup',
          portLabel: isStereo ? 'Main Right output' : 'Main Duplicate output',
          parameterNumber: secondaryParam,
        ),
      ],
    );
  }

  Widget _buildMainStrip({
    required BuildContext context,
    required Slot liveSlot,
    required int sendCount,
    required double stripWidth,
    required double textScale,
    required bool showTrailingDivider,
    required double stripHeaderHeight,
    required bool hasRoutingBand,
    required double routingBandHeight,
    required double sendRowHeight,
    required double panBandHeight,
    required double gainBandHeight,
    required double gainRailHeight,
    required double gainRailWidth,
    required double gainTicksWidth,
    required double scaledTickHeight,
    required double gainReadoutHeight,
    required double stateRowHeight,
  }) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final sendsBankHeight = sendCount > 0
        ? sendCount * sendRowHeight + _kSendBankVerticalPadding * 2 + 1.0
        : 0.0;

    return Container(
      key: const ValueKey('mixer-top-strip:main'),
      width: stripWidth,
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainer,
        border: Border(
          left: BorderSide(color: colorScheme.outline, width: 1.5),
          right: showTrailingDivider
              ? BorderSide(color: colorScheme.outlineVariant)
              : BorderSide.none,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(height: _kTopTintHeight, color: colorScheme.primary),
          Semantics(
            container: true,
            label: 'Main mix output strip',
            child: Container(
              key: const ValueKey('mixer-top-strip:main:header'),
              height: stripHeaderHeight,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    'MAIN',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: colorScheme.primary,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.6,
                      height: 1.2,
                    ),
                  ),
                  Text(
                    'Main mix',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                      height: 1.2,
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (hasRoutingBand)
            Container(
              key: const ValueKey('mixer-top-strip:main:routing'),
              height: routingBandHeight,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                border: Border(
                  top: BorderSide(color: colorScheme.outlineVariant),
                ),
              ),
              child: _buildMainRoutingContent(
                context: context,
                liveSlot: liveSlot,
              ),
            ),
          if (sendCount > 0)
            Container(
              height: sendsBankHeight,
              decoration: BoxDecoration(
                border: Border(
                  top: BorderSide(color: colorScheme.outlineVariant),
                ),
              ),
            ),
          // Aligned neutral Pan band — Main NEVER has a Pan control in Mono or Stereo.
          Container(
            height: panBandHeight,
            decoration: BoxDecoration(
              border: Border(
                top: BorderSide(color: colorScheme.outlineVariant),
              ),
            ),
          ),
          Container(
            key: const ValueKey('mixer-top-strip:main:gain:rail'),
            height: gainBandHeight,
            decoration: BoxDecoration(
              color: colorScheme.surfaceContainerLow,
              border: Border(
                top: BorderSide(color: colorScheme.outlineVariant),
              ),
            ),
            child: _buildMainGainRailContent(
              context: context,
              liveSlot: liveSlot,
              railHeight: gainRailHeight,
              railWidth: gainRailWidth,
              ticksWidth: gainTicksWidth,
              scaledTickHeight: scaledTickHeight,
            ),
          ),
          Container(
            key: const ValueKey('mixer-top-strip:main:gain:readout'),
            height: gainReadoutHeight,
            padding: const EdgeInsets.symmetric(horizontal: 6),
            alignment: Alignment.center,
            child: _buildMainGainReadoutContent(
              context: context,
              liveSlot: liveSlot,
              textScale: textScale,
            ),
          ),
          Container(
            height: stateRowHeight,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            decoration: BoxDecoration(
              border: Border(
                top: BorderSide(color: colorScheme.outlineVariant),
              ),
            ),
            child: _buildMainOutputModeControl(
              context: context,
              liveSlot: liveSlot,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMainGainRailContent({
    required BuildContext context,
    required Slot liveSlot,
    required double railHeight,
    required double railWidth,
    required double ticksWidth,
    required double scaledTickHeight,
  }) {
    final paramNumber = widget.node.mainGainParameterNumber;
    if (paramNumber == null) return const SizedBox.shrink();
    final info = liveSlot.parameters.byParameterNumber(paramNumber);
    if (info == null || info.ioFlags != 0) return const SizedBox.shrink();

    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final writableRange = resolveWritableParameterRange(
      slot: liveSlot,
      parameterNumber: paramNumber,
      minimumOverride: null,
      maximumOverride: null,
      step: 1,
      bindingEnabled: true,
    );
    final currentValue = _effectiveValue(
      liveSlot,
      paramNumber,
      info.defaultValue,
    ).clamp(info.min, info.max).toInt();
    final fraction = _gainFractionForValue(currentValue, info.min, info.max);
    final double? zeroFraction = (info.min < 0 && info.max > 0)
        ? _gainFractionForValue(0, info.min, info.max)
        : null;
    final wheelStep = _stepForLevelParameter(info);
    const controlLabel = 'Main Gain';
    final ticks = _buildGainTicks(
      info,
      railHeight: railHeight,
      labelHeight: scaledTickHeight,
    );
    final tickFractions = [for (final tick in ticks) tick.fraction];
    final fillColor = writableRange == null
        ? colorScheme.outlineVariant
        : colorScheme.primary;

    final Widget faderControl;
    if (writableRange != null) {
      final canvasNode = AlgorithmControllerCanvas(
        semanticsLabel: controlLabel,
        aspectRatio: railWidth / railHeight,
        dragThreshold: 4,
        shapes: const [],
        targets: [
          AlgorithmControllerCanvasTarget(
            id: 'mixer-main-gain',
            label: controlLabel,
            hitArea: const AlgorithmControllerCanvasRectHitArea(
              x: 0,
              y: 0,
              width: 1,
              height: 1,
            ),
            selectable: true,
            order: 0,
            yAxis: AlgorithmControllerCanvasAxisBinding(
              parameterNumber: paramNumber,
              from: _kGainRailFrom,
              to: _kGainRailTo,
              step: 1,
              invert: true,
            ),
            wheel: AlgorithmControllerCanvasWheelBinding(
              parameterNumber: paramNumber,
              step: wheelStep,
              invert: false,
            ),
          ),
        ],
      );
      final atMinusInfFloor =
          isMixerLevelAtMinusInfinityFloor(
            info: info,
            value: currentValue,
            units: widget.units,
          ) &&
          writableRange.minimum <= 0 &&
          writableRange.maximum >= 0;
      faderControl = Semantics(
        customSemanticsActions: {
          CustomSemanticsAction(
            label: atMinusInfFloor
                ? 'Set Main Gain to 0.0 dB'
                : 'Reset Main Gain to default',
          ): () => _handleLevelFaderDoubleClick(
            parameterNumber: paramNumber,
            label: controlLabel,
          ),
        },
        child: _MixerInteractiveControlFrame(
          isDragging: _draggingParameters.contains(paramNumber),
          cancelGeneration: _cancelGeneration,
          builder: (context, visualState) {
            final painter = _MixerVerticalFaderPainter(
              fraction: fraction,
              zeroFraction: zeroFraction,
              tickFractions: tickFractions,
              enabled: true,
              fillColor: fillColor,
              colorScheme: colorScheme,
              focused: visualState.focused,
              hovered: visualState.hovered,
              active: visualState.active,
            );
            return CallbackShortcuts(
              bindings: {
                const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
                    _nudgeParameter(
                      parameterNumber: paramNumber,
                      delta: wheelStep,
                      label: controlLabel,
                      isPan: false,
                    ),
                const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
                    _nudgeParameter(
                      parameterNumber: paramNumber,
                      delta: wheelStep,
                      label: controlLabel,
                      isPan: false,
                    ),
                const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
                    _nudgeParameter(
                      parameterNumber: paramNumber,
                      delta: -wheelStep,
                      label: controlLabel,
                      isPan: false,
                    ),
                const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
                    _nudgeParameter(
                      parameterNumber: paramNumber,
                      delta: -wheelStep,
                      label: controlLabel,
                      isPan: false,
                    ),
                const SingleActivator(LogicalKeyboardKey.pageUp): () =>
                    _nudgeParameter(
                      parameterNumber: paramNumber,
                      delta: wheelStep * 5,
                      label: controlLabel,
                      isPan: false,
                    ),
                const SingleActivator(LogicalKeyboardKey.pageDown): () =>
                    _nudgeParameter(
                      parameterNumber: paramNumber,
                      delta: -wheelStep * 5,
                      label: controlLabel,
                      isPan: false,
                    ),
                const SingleActivator(LogicalKeyboardKey.enter): () =>
                    _beginInlineEdit(
                      channelNumber: _kMainStripChannelNumber,
                      parameterNumber: paramNumber,
                      controlLabel: controlLabel,
                      returnFocusNode: FocusManager.instance.primaryFocus,
                    ),
                const SingleActivator(LogicalKeyboardKey.numpadEnter): () =>
                    _beginInlineEdit(
                      channelNumber: _kMainStripChannelNumber,
                      parameterNumber: paramNumber,
                      controlLabel: controlLabel,
                      returnFocusNode: FocusManager.instance.primaryFocus,
                    ),
                const SingleActivator(LogicalKeyboardKey.f2): () =>
                    _beginInlineEdit(
                      channelNumber: _kMainStripChannelNumber,
                      parameterNumber: paramNumber,
                      controlLabel: controlLabel,
                      returnFocusNode: FocusManager.instance.primaryFocus,
                    ),
              },
              child: InteractiveAlgorithmControllerCanvas(
                key: const ValueKey('mixer-top-strip:main:gain:control'),
                node: canvasNode,
                slot: liveSlot,
                slotIndex: widget.slotIndex,
                units: widget.units,
                documentGeneration: widget.documentGeneration,
                painter: painter,
                formatSemanticsValue: (slot, paramNum, value) =>
                    formatMixerLevelAccessibleValue(
                      slot: slot,
                      parameterNumber: paramNum,
                      value: value,
                      units: widget.units,
                    ),
                onWriteParameter: widget.onWriteParameter,
                onTargetDoubleClick: (_) => _handleLevelFaderDoubleClick(
                  parameterNumber: paramNumber,
                  label: controlLabel,
                ),
                onInteraction: (event) => _handleCanvasInteraction(
                  parameterNumber: paramNumber,
                  isHorizontal: false,
                  event: event,
                  channelNumber: _kMainStripChannelNumber,
                  controlLabel: controlLabel,
                ),
              ),
            );
          },
        ),
      );
    } else {
      final accessibleValue = formatMixerLevelAccessibleValue(
        slot: liveSlot,
        parameterNumber: paramNumber,
        value: currentValue,
        units: widget.units,
      );
      final painter = _MixerVerticalFaderPainter(
        fraction: fraction,
        zeroFraction: zeroFraction,
        tickFractions: tickFractions,
        enabled: false,
        fillColor: fillColor,
        colorScheme: colorScheme,
      );
      faderControl = Semantics(
        key: const ValueKey('mixer-top-strip:main:gain:control'),
        enabled: false,
        readOnly: true,
        label: controlLabel,
        value: accessibleValue,
        child: ExcludeSemantics(child: CustomPaint(painter: painter)),
      );
    }

    final tickBoxHeight = scaledTickHeight.ceilToDouble() + 2.0;
    return Center(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          ExcludeSemantics(
            child: SizedBox(
              width: ticksWidth,
              height: railHeight,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  for (final tick in ticks)
                    Positioned(
                      top:
                          _gainYForFraction(tick.fraction, railHeight) -
                          tickBoxHeight / 2,
                      left: 0,
                      right: 0,
                      height: tickBoxHeight,
                      child: Align(
                        alignment: Alignment.centerRight,
                        child: Text(
                          tick.label,
                          key: ValueKey(
                            'mixer-top-strip:main:gain:tick:${tick.rawValue}',
                          ),
                          maxLines: 1,
                          softWrap: false,
                          style: theme.textTheme.labelSmall?.copyWith(
                            fontSize: _kGainTickFontSize,
                            height: 1.0,
                            color: colorScheme.onSurfaceVariant,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 6),
          SizedBox(width: railWidth, height: railHeight, child: faderControl),
        ],
      ),
    );
  }

  Widget _buildMainGainReadoutContent({
    required BuildContext context,
    required Slot liveSlot,
    required double textScale,
  }) {
    final paramNumber = widget.node.mainGainParameterNumber;
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    if (paramNumber == null) {
      return ExcludeSemantics(
        child: Text(
          '—',
          maxLines: 1,
          style: theme.textTheme.bodySmall?.copyWith(
            color: colorScheme.onSurfaceVariant,
          ),
        ),
      );
    }
    final info = liveSlot.parameters.byParameterNumber(paramNumber);
    if (info == null || info.ioFlags != 0) return const SizedBox.shrink();

    final writableRange = resolveWritableParameterRange(
      slot: liveSlot,
      parameterNumber: paramNumber,
      minimumOverride: null,
      maximumOverride: null,
      step: 1,
      bindingEnabled: true,
    );
    final currentValue = _effectiveValue(
      liveSlot,
      paramNumber,
      info.defaultValue,
    ).clamp(info.min, info.max).toInt();
    final formatted = formatMixerLevelValue(
      slot: liveSlot,
      parameterNumber: paramNumber,
      value: currentValue,
      units: widget.units,
    );
    final accessibleValue = formatMixerLevelAccessibleValue(
      slot: liveSlot,
      parameterNumber: paramNumber,
      value: currentValue,
      units: widget.units,
    );
    final pending = _isPending(paramNumber);
    const controlLabel = 'Main Gain';
    final isEditing =
        writableRange != null &&
        _isEditingTarget(channelNumber: _kMainStripChannelNumber);
    final valueSlotHeight = (24.0 * textScale).ceilToDouble();
    final valueStyle = theme.textTheme.labelLarge?.copyWith(
      fontWeight: FontWeight.w700,
      height: 1.15,
      color: colorScheme.primary,
      fontStyle: pending ? FontStyle.italic : FontStyle.normal,
      fontFeatures: const [FontFeature.tabularFigures()],
    );

    final Widget valueWidget;
    if (isEditing) {
      valueWidget = SizedBox(
        key: const ValueKey('mixer-top-strip:main:gain:value'),
        height: valueSlotHeight,
        child: _MixerInlineDbEditor(
          controller: _editTextController,
          focusNode: _editFocusNode,
          textStyle: valueStyle,
          textAlign: TextAlign.center,
          semanticLabel: 'Edit $controlLabel value',
          errorMessage: _editErrorMessage,
          allowNegative: info.min < 0,
          allowDecimal: info.powerOfTen < 0,
          onSubmitted: _submitInlineEdit,
          onTapOutside: () => _cancelInlineEdit(restoreFocus: false),
        ),
      );
    } else {
      final valueText = Center(
        child: Text(
          formatted,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: valueStyle,
        ),
      );
      if (writableRange != null) {
        const editActionLabel = 'Edit $controlLabel value';
        valueWidget = Semantics(
          container: true,
          button: true,
          label: editActionLabel,
          value: accessibleValue,
          hint: 'Double-click or activate to type dB value',
          onTap: () => _beginInlineEdit(
            channelNumber: _kMainStripChannelNumber,
            parameterNumber: paramNumber,
            controlLabel: controlLabel,
          ),
          customSemanticsActions: {
            const CustomSemanticsAction(label: editActionLabel): () =>
                _beginInlineEdit(
                  channelNumber: _kMainStripChannelNumber,
                  parameterNumber: paramNumber,
                  controlLabel: controlLabel,
                ),
          },
          child: ExcludeSemantics(
            child: MouseRegion(
              cursor: SystemMouseCursors.text,
              child: GestureDetector(
                key: const ValueKey('mixer-top-strip:main:gain:value'),
                behavior: HitTestBehavior.opaque,
                onDoubleTap: () => _beginInlineEdit(
                  channelNumber: _kMainStripChannelNumber,
                  parameterNumber: paramNumber,
                  controlLabel: controlLabel,
                ),
                child: SizedBox(height: valueSlotHeight, child: valueText),
              ),
            ),
          ),
        );
      } else {
        valueWidget = ExcludeSemantics(
          child: SizedBox(
            key: const ValueKey('mixer-top-strip:main:gain:value'),
            height: valueSlotHeight,
            child: valueText,
          ),
        );
      }
    }

    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        valueWidget,
        ExcludeSemantics(
          child: Text(
            'MAIN',
            maxLines: 1,
            style: theme.textTheme.labelSmall?.copyWith(
              fontSize: 9.5,
              height: 1.15,
              letterSpacing: 0.7,
              color: colorScheme.primary,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildMainOutputModeControl({
    required BuildContext context,
    required Slot liveSlot,
  }) {
    final paramNumber = widget.node.mainOutputModeParameterNumber;
    if (paramNumber == null) return const SizedBox.shrink();
    final info = liveSlot.parameters.byParameterNumber(paramNumber);
    if (info == null || !info.isOutputMode) return const SizedBox.shrink();
    final paramVal = liveSlot.values.byParameterNumber(paramNumber);
    final disabled = paramVal?.isDisabled ?? false;
    final enabled = !disabled && _isSessionLive();
    final currentVal = _effectiveValue(
      liveSlot,
      paramNumber,
      info.defaultValue,
    ).clamp(info.min, info.max).toInt();
    final enums =
        liveSlot.enums.byParameterNumber(paramNumber)?.values ??
        const ['Add', 'Replace'];
    final label = (currentVal >= 0 && currentVal < enums.length)
        ? enums[currentVal].trim()
        : (currentVal == 0 ? 'Add' : 'Replace');
    final nextVal = currentVal == info.min ? info.max : info.min;
    final theme = Theme.of(context);

    return Center(
      child: Semantics(
        button: true,
        label: 'Main output mode: $label',
        enabled: enabled,
        child: OutlinedButton(
          key: const ValueKey('mixer-top-strip:main:output-mode'),
          style: OutlinedButton.styleFrom(
            visualDensity: VisualDensity.compact,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            minimumSize: const Size(72, 30),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
          onPressed: enabled
              ? () {
                  setState(() {
                    _pendingValues[paramNumber] = (
                      value: nextVal,
                      baseline: paramVal,
                    );
                  });
                  widget.onWriteParameter(
                    paramNumber,
                    nextVal,
                    changing: false,
                  );
                  final nextLabel = (nextVal >= 0 && nextVal < enums.length)
                      ? enums[nextVal].trim()
                      : (nextVal == 0 ? 'Add' : 'Replace');
                  SemanticsService.sendAnnouncement(
                    View.of(context),
                    'Main output mode $nextLabel',
                    Directionality.of(context),
                  );
                }
              : null,
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.labelSmall?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSendRow({
    required BuildContext context,
    required Slot liveSlot,
    required AlgorithmControllerMixerChannel channel,
    required _StripSendSlot slot,
    required int slotIndex,
    required AlgorithmControllerMixerSend? send,
    required double height,
    required double sliderHeight,
    required double stripInnerWidth,
    required double textScale,
    required bool useStackedLabels,
  }) {
    final sendNumber = slot.sendNumber;
    final rowKey = sendNumber != null
        ? ValueKey(
            'mixer-top-strip:channel:${channel.channelNumber}:send:$sendNumber',
          )
        : ValueKey(
            'mixer-top-strip:channel:${channel.channelNumber}:send:slot:$slotIndex',
          );

    // Fail closed with neutral alignment space when the slot has no verified
    // exact-number binding or this channel lacks this send.
    if (sendNumber == null ||
        send == null ||
        send.sendNumber != sendNumber ||
        send.parameterNumber == null) {
      return SizedBox(key: rowKey, height: height);
    }

    final sendLabel = send.label;
    final paramNumber = send.parameterNumber!;

    final info = liveSlot.parameters.byParameterNumber(paramNumber);
    if (info == null || info.ioFlags != 0) {
      return SizedBox(key: rowKey, height: height);
    }

    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final writableRange = resolveWritableParameterRange(
      slot: liveSlot,
      parameterNumber: paramNumber,
      minimumOverride: null,
      maximumOverride: null,
      step: 1,
      bindingEnabled: true,
    );
    final currentValue = _effectiveValue(
      liveSlot,
      paramNumber,
      info.defaultValue,
    ).clamp(info.min, info.max).toInt();
    final formatted = formatMixerLevelValue(
      slot: liveSlot,
      parameterNumber: paramNumber,
      value: currentValue,
      units: widget.units,
    );
    final accessibleValue = formatMixerLevelAccessibleValue(
      slot: liveSlot,
      parameterNumber: paramNumber,
      value: currentValue,
      units: widget.units,
    );
    final pending = _isPending(paramNumber);
    final fraction = info.max > info.min
        ? ((currentValue - info.min) / (info.max - info.min)).clamp(0.0, 1.0)
        : 0.0;
    final wheelStep = _stepForLevelParameter(info);
    final controlLabel = '${channel.name} $sendLabel';
    final accent = colorScheme.secondary;

    final Widget sliderWidget;
    if (writableRange != null) {
      final canvasNode = AlgorithmControllerCanvas(
        semanticsLabel: controlLabel,
        aspectRatio: 4,
        dragThreshold: 4,
        shapes: const [],
        targets: [
          AlgorithmControllerCanvasTarget(
            id: 'mixer-ch-${channel.channelNumber}-send-$sendNumber',
            label: controlLabel,
            hitArea: const AlgorithmControllerCanvasRectHitArea(
              x: 0,
              y: 0,
              width: 1,
              height: 1,
            ),
            selectable: true,
            order: 0,
            xAxis: AlgorithmControllerCanvasAxisBinding(
              parameterNumber: paramNumber,
              from: _kHorizontalControlFrom,
              to: _kHorizontalControlTo,
              step: 1,
              invert: false,
            ),
            wheel: AlgorithmControllerCanvasWheelBinding(
              parameterNumber: paramNumber,
              step: wheelStep,
              invert: false,
            ),
          ),
        ],
      );
      sliderWidget = _MixerInteractiveControlFrame(
        isDragging: _draggingParameters.contains(paramNumber),
        cancelGeneration: _cancelGeneration,
        builder: (context, visualState) {
          final sliderPainter = _MixerHorizontalSliderPainter(
            fraction: fraction,
            centerMarked: false,
            enabled: true,
            accentColor: accent,
            colorScheme: colorScheme,
            focused: visualState.focused,
            hovered: visualState.hovered,
            active: visualState.active,
          );
          return CallbackShortcuts(
            bindings: {
              const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
                  _nudgeParameter(
                    parameterNumber: paramNumber,
                    delta: wheelStep,
                    label: controlLabel,
                    isPan: false,
                  ),
              const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
                  _nudgeParameter(
                    parameterNumber: paramNumber,
                    delta: wheelStep,
                    label: controlLabel,
                    isPan: false,
                  ),
              const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
                  _nudgeParameter(
                    parameterNumber: paramNumber,
                    delta: -wheelStep,
                    label: controlLabel,
                    isPan: false,
                  ),
              const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
                  _nudgeParameter(
                    parameterNumber: paramNumber,
                    delta: -wheelStep,
                    label: controlLabel,
                    isPan: false,
                  ),
              const SingleActivator(LogicalKeyboardKey.enter): () =>
                  _beginInlineEdit(
                    channelNumber: channel.channelNumber,
                    sendNumber: sendNumber,
                    parameterNumber: paramNumber,
                    controlLabel: controlLabel,
                    returnFocusNode: FocusManager.instance.primaryFocus,
                  ),
              const SingleActivator(LogicalKeyboardKey.numpadEnter): () =>
                  _beginInlineEdit(
                    channelNumber: channel.channelNumber,
                    sendNumber: sendNumber,
                    parameterNumber: paramNumber,
                    controlLabel: controlLabel,
                    returnFocusNode: FocusManager.instance.primaryFocus,
                  ),
              const SingleActivator(LogicalKeyboardKey.f2): () =>
                  _beginInlineEdit(
                    channelNumber: channel.channelNumber,
                    sendNumber: sendNumber,
                    parameterNumber: paramNumber,
                    controlLabel: controlLabel,
                    returnFocusNode: FocusManager.instance.primaryFocus,
                  ),
            },
            child: Semantics(
              customSemanticsActions: {
                CustomSemanticsAction(
                  label:
                      isMixerLevelAtMinusInfinityFloor(
                            info: info,
                            value: currentValue,
                            units: widget.units,
                          ) &&
                          writableRange.minimum <= 0 &&
                          writableRange.maximum >= 0
                      ? 'Set $controlLabel to 0.0 dB'
                      : 'Reset $controlLabel to default',
                ): () => _handleLevelFaderDoubleClick(
                  parameterNumber: paramNumber,
                  label: controlLabel,
                ),
              },
              child: InteractiveAlgorithmControllerCanvas(
                key: ValueKey(
                  'mixer-top-strip:channel:${channel.channelNumber}:send:$sendNumber:control',
                ),
                node: canvasNode,
                slot: liveSlot,
                slotIndex: widget.slotIndex,
                units: widget.units,
                documentGeneration: widget.documentGeneration,
                painter: sliderPainter,
                formatSemanticsValue: (slot, paramNum, value) =>
                    formatMixerLevelAccessibleValue(
                      slot: slot,
                      parameterNumber: paramNum,
                      value: value,
                      units: widget.units,
                    ),
                onWriteParameter: widget.onWriteParameter,
                onTargetDoubleClick: (_) => _handleLevelFaderDoubleClick(
                  parameterNumber: paramNumber,
                  label: controlLabel,
                ),
                onInteraction: (event) => _handleCanvasInteraction(
                  parameterNumber: paramNumber,
                  isHorizontal: true,
                  event: event,
                  channelNumber: channel.channelNumber,
                  sendNumber: sendNumber,
                  controlLabel: controlLabel,
                ),
              ),
            ),
          );
        },
      );
    } else {
      final sliderPainter = _MixerHorizontalSliderPainter(
        fraction: fraction,
        centerMarked: false,
        enabled: false,
        accentColor: accent,
        colorScheme: colorScheme,
      );
      sliderWidget = Semantics(
        key: ValueKey(
          'mixer-top-strip:channel:${channel.channelNumber}:send:$sendNumber:control',
        ),
        enabled: false,
        readOnly: true,
        label: controlLabel,
        value: accessibleValue,
        child: ExcludeSemantics(child: CustomPaint(painter: sliderPainter)),
      );
    }

    final isEditing =
        writableRange != null &&
        _isEditingTarget(
          channelNumber: channel.channelNumber,
          sendNumber: sendNumber,
        );
    final readoutStyle = theme.textTheme.labelSmall?.copyWith(
      color: writableRange != null
          ? colorScheme.onSurface
          : colorScheme.onSurfaceVariant,
      fontStyle: pending ? FontStyle.italic : FontStyle.normal,
      height: 1.15,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final sendValueSlotHeight = useStackedLabels
        ? (19.0 * textScale).ceilToDouble()
        : (20.0 * textScale).ceilToDouble();

    final labelText = ExcludeSemantics(
      child: Text(
        sendLabel,
        key: ValueKey(
          'mixer-top-strip:channel:${channel.channelNumber}:send:$sendNumber:label',
        ),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.labelSmall?.copyWith(
          color: writableRange != null
              ? colorScheme.secondary
              : colorScheme.onSurfaceVariant,
          fontWeight: FontWeight.w600,
          height: 1.15,
        ),
      ),
    );

    final Widget readoutWidget;
    if (isEditing) {
      readoutWidget = SizedBox(
        key: ValueKey(
          'mixer-top-strip:channel:${channel.channelNumber}:send:$sendNumber:readout',
        ),
        height: sendValueSlotHeight,
        child: _MixerInlineDbEditor(
          controller: _editTextController,
          focusNode: _editFocusNode,
          textStyle: readoutStyle,
          textAlign: TextAlign.end,
          semanticLabel: 'Edit $controlLabel value',
          errorMessage: _editErrorMessage,
          allowNegative: info.min < 0,
          allowDecimal: info.powerOfTen < 0,
          onSubmitted: _submitInlineEdit,
          onTapOutside: () => _cancelInlineEdit(restoreFocus: false),
        ),
      );
    } else {
      final rawReadoutText = Align(
        alignment: AlignmentDirectional.centerEnd,
        widthFactor: useStackedLabels ? null : 1.0,
        child: Text(
          formatted,
          key: ValueKey(
            'mixer-top-strip:channel:${channel.channelNumber}:send:$sendNumber:readout',
          ),
          textAlign: TextAlign.end,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: readoutStyle,
        ),
      );
      if (writableRange != null) {
        final editActionLabel = 'Edit $controlLabel value';
        readoutWidget = Semantics(
          container: true,
          button: true,
          label: editActionLabel,
          value: accessibleValue,
          hint: 'Double-click or activate to type dB value',
          onTap: () => _beginInlineEdit(
            channelNumber: channel.channelNumber,
            sendNumber: sendNumber,
            parameterNumber: paramNumber,
            controlLabel: controlLabel,
          ),
          customSemanticsActions: {
            CustomSemanticsAction(label: editActionLabel): () =>
                _beginInlineEdit(
                  channelNumber: channel.channelNumber,
                  sendNumber: sendNumber,
                  parameterNumber: paramNumber,
                  controlLabel: controlLabel,
                ),
          },
          child: ExcludeSemantics(
            child: MouseRegion(
              cursor: SystemMouseCursors.text,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onDoubleTap: () => _beginInlineEdit(
                  channelNumber: channel.channelNumber,
                  sendNumber: sendNumber,
                  parameterNumber: paramNumber,
                  controlLabel: controlLabel,
                ),
                child: SizedBox(
                  height: sendValueSlotHeight,
                  child: rawReadoutText,
                ),
              ),
            ),
          ),
        );
      } else {
        readoutWidget = ExcludeSemantics(
          child: SizedBox(height: sendValueSlotHeight, child: rawReadoutText),
        );
      }
    }

    return SizedBox(
      key: rowKey,
      height: height,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          if (useStackedLabels)
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [labelText, const SizedBox(height: 2), readoutWidget],
            )
          else
            SizedBox(
              height: sendValueSlotHeight,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(child: labelText),
                  const SizedBox(width: 4),
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      minWidth: isEditing
                          ? math.min(62.0, stripInnerWidth * 0.58)
                          : 0.0,
                      maxWidth: math.max(54.0, stripInnerWidth * 0.62),
                    ),
                    child: readoutWidget,
                  ),
                ],
              ),
            ),
          const SizedBox(height: 4),
          SizedBox(height: sliderHeight, child: sliderWidget),
        ],
      ),
    );
  }

  Widget _buildPanBandContent({
    required BuildContext context,
    required Slot liveSlot,
    required AlgorithmControllerMixerChannel channel,
    required double sliderHeight,
    required double stripInnerWidth,
    required bool useStackedLabels,
  }) {
    // Mono NEVER renders any Pan affordance, semantics, hit, focus, or write.
    if (widget.node.variant != AlgorithmControllerMixerVariant.stereo) {
      return const SizedBox.shrink();
    }
    final paramNumber = channel.panParameterNumber;
    if (paramNumber == null) {
      return const SizedBox.shrink();
    }
    // Stereo Pan appears ONLY when writable in the live descriptor.
    final writableRange = resolveWritableParameterRange(
      slot: liveSlot,
      parameterNumber: paramNumber,
      minimumOverride: null,
      maximumOverride: null,
      step: 1,
      bindingEnabled: true,
    );
    if (writableRange == null) {
      return const SizedBox.shrink();
    }

    final info = liveSlot.parameters.byParameterNumber(paramNumber)!;
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final currentValue = _effectiveValue(
      liveSlot,
      paramNumber,
      writableRange.value,
    ).clamp(writableRange.minimum, writableRange.maximum).toInt();
    final formatted = formatMixerPanValue(
      slot: liveSlot,
      parameterNumber: paramNumber,
      value: currentValue,
      units: widget.units,
    );
    final pending = _isPending(paramNumber);
    final fraction =
        ((currentValue - writableRange.minimum) /
                (writableRange.maximum - writableRange.minimum))
            .clamp(0.0, 1.0);
    final controlLabel = '${channel.name} Pan';
    final panStep = _stepForLevelParameter(info);

    final canvasNode = AlgorithmControllerCanvas(
      semanticsLabel: '$controlLabel $formatted',
      aspectRatio: 4,
      dragThreshold: 4,
      shapes: const [],
      targets: [
        AlgorithmControllerCanvasTarget(
          id: 'mixer-ch-${channel.channelNumber}-pan',
          label: controlLabel,
          hitArea: const AlgorithmControllerCanvasRectHitArea(
            x: 0,
            y: 0,
            width: 1,
            height: 1,
          ),
          selectable: true,
          order: 0,
          xAxis: AlgorithmControllerCanvasAxisBinding(
            parameterNumber: paramNumber,
            from: _kHorizontalControlFrom,
            to: _kHorizontalControlTo,
            step: 1,
            invert: false,
          ),
          wheel: AlgorithmControllerCanvasWheelBinding(
            parameterNumber: paramNumber,
            step: panStep,
            invert: false,
          ),
        ),
      ],
    );

    final panLabelText = Text(
      'Pan',
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: theme.textTheme.labelSmall?.copyWith(
        color: colorScheme.tertiary,
        fontWeight: FontWeight.w600,
        height: 1.15,
      ),
    );
    final panReadoutText = Text(
      formatted,
      key: ValueKey(
        'mixer-top-strip:channel:${channel.channelNumber}:pan:readout',
      ),
      textAlign: TextAlign.end,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: theme.textTheme.labelSmall?.copyWith(
        color: colorScheme.onSurface,
        fontWeight: FontWeight.w600,
        fontStyle: pending ? FontStyle.italic : FontStyle.normal,
        height: 1.15,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        if (useStackedLabels) ...[
          panLabelText,
          const SizedBox(height: 2),
          panReadoutText,
        ] else
          Row(
            children: [
              panLabelText,
              const SizedBox(width: 4),
              Expanded(
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: math.max(52.0, stripInnerWidth * 0.72),
                  ),
                  child: panReadoutText,
                ),
              ),
            ],
          ),
        const SizedBox(height: 4),
        SizedBox(
          height: sliderHeight,
          child: _MixerInteractiveControlFrame(
            isDragging: _draggingParameters.contains(paramNumber),
            cancelGeneration: _cancelGeneration,
            builder: (context, visualState) {
              final painter = _MixerHorizontalSliderPainter(
                fraction: fraction,
                centerMarked: true,
                enabled: true,
                accentColor: colorScheme.tertiary,
                colorScheme: colorScheme,
                focused: visualState.focused,
                hovered: visualState.hovered,
                active: visualState.active,
              );
              return CallbackShortcuts(
                bindings: {
                  const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
                      _nudgeParameter(
                        parameterNumber: paramNumber,
                        delta: panStep,
                        label: controlLabel,
                        isPan: true,
                      ),
                  const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
                      _nudgeParameter(
                        parameterNumber: paramNumber,
                        delta: panStep,
                        label: controlLabel,
                        isPan: true,
                      ),
                  const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
                      _nudgeParameter(
                        parameterNumber: paramNumber,
                        delta: -panStep,
                        label: controlLabel,
                        isPan: true,
                      ),
                  const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
                      _nudgeParameter(
                        parameterNumber: paramNumber,
                        delta: -panStep,
                        label: controlLabel,
                        isPan: true,
                      ),
                },
                child: Semantics(
                  customSemanticsActions: {
                    CustomSemanticsAction(
                      label: 'Reset $controlLabel to default',
                    ): () => _resetParameterToDeclaredDefault(
                      parameterNumber: paramNumber,
                      label: controlLabel,
                      isPan: true,
                    ),
                  },
                  child: InteractiveAlgorithmControllerCanvas(
                    key: ValueKey(
                      'mixer-top-strip:channel:${channel.channelNumber}:pan:control',
                    ),
                    node: canvasNode,
                    slot: liveSlot,
                    slotIndex: widget.slotIndex,
                    units: widget.units,
                    documentGeneration: widget.documentGeneration,
                    painter: painter,
                    onWriteParameter: widget.onWriteParameter,
                    onTargetDoubleClick: (_) =>
                        _resetParameterToDeclaredDefault(
                          parameterNumber: paramNumber,
                          label: controlLabel,
                          isPan: true,
                        ),
                    onInteraction: (event) => _handleCanvasInteraction(
                      parameterNumber: paramNumber,
                      isHorizontal: true,
                      event: event,
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildGainRailContent({
    required BuildContext context,
    required Slot liveSlot,
    required AlgorithmControllerMixerChannel channel,
    required bool isMuted,
    required bool isSoloed,
    required double railHeight,
    required double railWidth,
    required double ticksWidth,
    required double scaledTickHeight,
  }) {
    final paramNumber = channel.gainParameterNumber;
    if (paramNumber == null) {
      return const SizedBox.shrink();
    }
    final info = liveSlot.parameters.byParameterNumber(paramNumber);
    if (info == null || info.ioFlags != 0) {
      return const SizedBox.shrink();
    }

    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final writableRange = resolveWritableParameterRange(
      slot: liveSlot,
      parameterNumber: paramNumber,
      minimumOverride: null,
      maximumOverride: null,
      step: 1,
      bindingEnabled: true,
    );
    final currentValue = _effectiveValue(
      liveSlot,
      paramNumber,
      info.defaultValue,
    ).clamp(info.min, info.max).toInt();
    final fraction = _gainFractionForValue(currentValue, info.min, info.max);
    final double? zeroFraction = (info.min < 0 && info.max > 0)
        ? _gainFractionForValue(0, info.min, info.max)
        : null;
    final wheelStep = _stepForLevelParameter(info);
    final controlLabel = '${channel.name} Gain';
    final ticks = _buildGainTicks(
      info,
      railHeight: railHeight,
      labelHeight: scaledTickHeight,
    );
    final tickFractions = [for (final tick in ticks) tick.fraction];

    final fillColor = writableRange == null
        ? colorScheme.outlineVariant
        : isMuted
        ? colorScheme.outline
        : isSoloed
        ? colorScheme.tertiary
        : colorScheme.primary;

    final Widget faderControl;
    if (writableRange != null) {
      final canvasNode = AlgorithmControllerCanvas(
        semanticsLabel: controlLabel,
        aspectRatio: railWidth / railHeight,
        dragThreshold: 4,
        shapes: const [],
        targets: [
          AlgorithmControllerCanvasTarget(
            id: 'mixer-ch-${channel.channelNumber}-gain',
            label: controlLabel,
            hitArea: const AlgorithmControllerCanvasRectHitArea(
              x: 0,
              y: 0,
              width: 1,
              height: 1,
            ),
            selectable: true,
            order: 0,
            yAxis: AlgorithmControllerCanvasAxisBinding(
              parameterNumber: paramNumber,
              from: _kGainRailFrom,
              to: _kGainRailTo,
              step: 1,
              invert: true,
            ),
            wheel: AlgorithmControllerCanvasWheelBinding(
              parameterNumber: paramNumber,
              step: wheelStep,
              invert: false,
            ),
          ),
        ],
      );
      faderControl = _MixerInteractiveControlFrame(
        isDragging: _draggingParameters.contains(paramNumber),
        cancelGeneration: _cancelGeneration,
        builder: (context, visualState) {
          final painter = _MixerVerticalFaderPainter(
            fraction: fraction,
            zeroFraction: zeroFraction,
            tickFractions: tickFractions,
            enabled: true,
            fillColor: fillColor,
            colorScheme: colorScheme,
            focused: visualState.focused,
            hovered: visualState.hovered,
            active: visualState.active,
          );
          return CallbackShortcuts(
            bindings: {
              const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
                  _nudgeParameter(
                    parameterNumber: paramNumber,
                    delta: wheelStep,
                    label: controlLabel,
                    isPan: false,
                  ),
              const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
                  _nudgeParameter(
                    parameterNumber: paramNumber,
                    delta: wheelStep,
                    label: controlLabel,
                    isPan: false,
                  ),
              const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
                  _nudgeParameter(
                    parameterNumber: paramNumber,
                    delta: -wheelStep,
                    label: controlLabel,
                    isPan: false,
                  ),
              const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
                  _nudgeParameter(
                    parameterNumber: paramNumber,
                    delta: -wheelStep,
                    label: controlLabel,
                    isPan: false,
                  ),
              const SingleActivator(LogicalKeyboardKey.pageUp): () =>
                  _nudgeParameter(
                    parameterNumber: paramNumber,
                    delta: wheelStep * 5,
                    label: controlLabel,
                    isPan: false,
                  ),
              const SingleActivator(LogicalKeyboardKey.pageDown): () =>
                  _nudgeParameter(
                    parameterNumber: paramNumber,
                    delta: -wheelStep * 5,
                    label: controlLabel,
                    isPan: false,
                  ),
              const SingleActivator(LogicalKeyboardKey.enter): () =>
                  _beginInlineEdit(
                    channelNumber: channel.channelNumber,
                    parameterNumber: paramNumber,
                    controlLabel: controlLabel,
                    returnFocusNode: FocusManager.instance.primaryFocus,
                  ),
              const SingleActivator(LogicalKeyboardKey.numpadEnter): () =>
                  _beginInlineEdit(
                    channelNumber: channel.channelNumber,
                    parameterNumber: paramNumber,
                    controlLabel: controlLabel,
                    returnFocusNode: FocusManager.instance.primaryFocus,
                  ),
              const SingleActivator(LogicalKeyboardKey.f2): () =>
                  _beginInlineEdit(
                    channelNumber: channel.channelNumber,
                    parameterNumber: paramNumber,
                    controlLabel: controlLabel,
                    returnFocusNode: FocusManager.instance.primaryFocus,
                  ),
            },
            child: Semantics(
              customSemanticsActions: {
                CustomSemanticsAction(
                  label:
                      isMixerLevelAtMinusInfinityFloor(
                            info: info,
                            value: currentValue,
                            units: widget.units,
                          ) &&
                          writableRange.minimum <= 0 &&
                          writableRange.maximum >= 0
                      ? 'Set $controlLabel to 0.0 dB'
                      : 'Reset $controlLabel to default',
                ): () => _handleLevelFaderDoubleClick(
                  parameterNumber: paramNumber,
                  label: controlLabel,
                ),
              },
              child: InteractiveAlgorithmControllerCanvas(
                key: ValueKey(
                  'mixer-top-strip:channel:${channel.channelNumber}:gain:control',
                ),
                node: canvasNode,
                slot: liveSlot,
                slotIndex: widget.slotIndex,
                units: widget.units,
                documentGeneration: widget.documentGeneration,
                painter: painter,
                formatSemanticsValue: (slot, paramNum, value) =>
                    formatMixerLevelAccessibleValue(
                      slot: slot,
                      parameterNumber: paramNum,
                      value: value,
                      units: widget.units,
                    ),
                onWriteParameter: widget.onWriteParameter,
                onTargetDoubleClick: (_) => _handleLevelFaderDoubleClick(
                  parameterNumber: paramNumber,
                  label: controlLabel,
                ),
                onInteraction: (event) => _handleCanvasInteraction(
                  parameterNumber: paramNumber,
                  isHorizontal: false,
                  event: event,
                  channelNumber: channel.channelNumber,
                  controlLabel: controlLabel,
                ),
              ),
            ),
          );
        },
      );
    } else {
      final accessibleValue = formatMixerLevelAccessibleValue(
        slot: liveSlot,
        parameterNumber: paramNumber,
        value: currentValue,
        units: widget.units,
      );
      final painter = _MixerVerticalFaderPainter(
        fraction: fraction,
        zeroFraction: zeroFraction,
        tickFractions: tickFractions,
        enabled: false,
        fillColor: fillColor,
        colorScheme: colorScheme,
      );
      faderControl = Semantics(
        key: ValueKey(
          'mixer-top-strip:channel:${channel.channelNumber}:gain:control',
        ),
        enabled: false,
        readOnly: true,
        label: controlLabel,
        value: accessibleValue,
        child: ExcludeSemantics(child: CustomPaint(painter: painter)),
      );
    }

    final tickBoxHeight = scaledTickHeight.ceilToDouble() + 2.0;

    return Center(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          ExcludeSemantics(
            child: SizedBox(
              width: ticksWidth,
              height: railHeight,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  for (final tick in ticks)
                    Positioned(
                      top:
                          _gainYForFraction(tick.fraction, railHeight) -
                          tickBoxHeight / 2,
                      left: 0,
                      right: 0,
                      height: tickBoxHeight,
                      child: Align(
                        alignment: Alignment.centerRight,
                        child: Text(
                          tick.label,
                          key: ValueKey(
                            'mixer-top-strip:channel:${channel.channelNumber}:gain:tick:${tick.rawValue}',
                          ),
                          maxLines: 1,
                          softWrap: false,
                          style: theme.textTheme.labelSmall?.copyWith(
                            fontSize: _kGainTickFontSize,
                            height: 1.0,
                            color: colorScheme.onSurfaceVariant,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 6),
          SizedBox(width: railWidth, height: railHeight, child: faderControl),
        ],
      ),
    );
  }

  Widget _buildGainReadoutContent({
    required BuildContext context,
    required Slot liveSlot,
    required AlgorithmControllerMixerChannel channel,
    required bool isMuted,
    required double textScale,
  }) {
    final paramNumber = channel.gainParameterNumber;
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    if (paramNumber == null) {
      return ExcludeSemantics(
        child: Text(
          '—',
          maxLines: 1,
          style: theme.textTheme.bodySmall?.copyWith(
            color: colorScheme.onSurfaceVariant,
          ),
        ),
      );
    }
    final info = liveSlot.parameters.byParameterNumber(paramNumber);
    if (info == null || info.ioFlags != 0) {
      return const SizedBox.shrink();
    }
    final writableRange = resolveWritableParameterRange(
      slot: liveSlot,
      parameterNumber: paramNumber,
      minimumOverride: null,
      maximumOverride: null,
      step: 1,
      bindingEnabled: true,
    );
    final currentValue = _effectiveValue(
      liveSlot,
      paramNumber,
      info.defaultValue,
    ).clamp(info.min, info.max).toInt();
    final formatted = formatMixerLevelValue(
      slot: liveSlot,
      parameterNumber: paramNumber,
      value: currentValue,
      units: widget.units,
    );
    final accessibleValue = formatMixerLevelAccessibleValue(
      slot: liveSlot,
      parameterNumber: paramNumber,
      value: currentValue,
      units: widget.units,
    );
    final pending = _isPending(paramNumber);
    final controlLabel = '${channel.name} Gain';
    final isEditing =
        writableRange != null &&
        _isEditingTarget(channelNumber: channel.channelNumber);
    final valueSlotHeight = (24.0 * textScale).ceilToDouble();
    final valueStyle = theme.textTheme.labelLarge?.copyWith(
      fontWeight: FontWeight.w700,
      height: 1.15,
      color: isMuted ? colorScheme.onSurfaceVariant : colorScheme.primary,
      fontStyle: pending ? FontStyle.italic : FontStyle.normal,
      fontFeatures: const [FontFeature.tabularFigures()],
    );

    final Widget valueWidget;
    if (isEditing) {
      valueWidget = SizedBox(
        key: ValueKey(
          'mixer-top-strip:channel:${channel.channelNumber}:gain:value',
        ),
        height: valueSlotHeight,
        child: _MixerInlineDbEditor(
          controller: _editTextController,
          focusNode: _editFocusNode,
          textStyle: valueStyle,
          textAlign: TextAlign.center,
          semanticLabel: 'Edit $controlLabel value',
          errorMessage: _editErrorMessage,
          allowNegative: info.min < 0,
          allowDecimal: info.powerOfTen < 0,
          onSubmitted: _submitInlineEdit,
          onTapOutside: () => _cancelInlineEdit(restoreFocus: false),
        ),
      );
    } else {
      final valueText = Center(
        child: Text(
          formatted,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: valueStyle,
        ),
      );
      if (writableRange != null) {
        final editActionLabel = 'Edit $controlLabel value';
        valueWidget = Semantics(
          container: true,
          button: true,
          label: editActionLabel,
          value: accessibleValue,
          hint: 'Double-click or activate to type dB value',
          onTap: () => _beginInlineEdit(
            channelNumber: channel.channelNumber,
            parameterNumber: paramNumber,
            controlLabel: controlLabel,
          ),
          customSemanticsActions: {
            CustomSemanticsAction(label: editActionLabel): () =>
                _beginInlineEdit(
                  channelNumber: channel.channelNumber,
                  parameterNumber: paramNumber,
                  controlLabel: controlLabel,
                ),
          },
          child: ExcludeSemantics(
            child: MouseRegion(
              cursor: SystemMouseCursors.text,
              child: GestureDetector(
                key: ValueKey(
                  'mixer-top-strip:channel:${channel.channelNumber}:gain:value',
                ),
                behavior: HitTestBehavior.opaque,
                onDoubleTap: () => _beginInlineEdit(
                  channelNumber: channel.channelNumber,
                  parameterNumber: paramNumber,
                  controlLabel: controlLabel,
                ),
                child: SizedBox(height: valueSlotHeight, child: valueText),
              ),
            ),
          ),
        );
      } else {
        valueWidget = ExcludeSemantics(
          child: SizedBox(
            key: ValueKey(
              'mixer-top-strip:channel:${channel.channelNumber}:gain:value',
            ),
            height: valueSlotHeight,
            child: valueText,
          ),
        );
      }
    }

    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        valueWidget,
        ExcludeSemantics(
          child: Text(
            'GAIN',
            maxLines: 1,
            style: theme.textTheme.labelSmall?.copyWith(
              fontSize: 9.5,
              height: 1.15,
              letterSpacing: 0.7,
              color: colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildStateSwitchSlot({
    required BuildContext context,
    required Slot liveSlot,
    required AlgorithmControllerMixerChannel channel,
    required int? parameterNumber,
    required String shortLabel,
    required String semanticRole,
    required bool isMute,
    required double width,
    required double height,
  }) {
    if (parameterNumber == null) {
      return SizedBox(width: width, height: height);
    }
    final info = liveSlot.parameters.byParameterNumber(parameterNumber);
    if (info == null || info.ioFlags != 0) {
      return SizedBox(width: width, height: height);
    }

    final writableRange = resolveWritableParameterRange(
      slot: liveSlot,
      parameterNumber: parameterNumber,
      minimumOverride: null,
      maximumOverride: null,
      step: 1,
      bindingEnabled: true,
    );
    final offValue = info.min <= 0 ? 0 : info.min;
    final currentVal = _effectiveValue(
      liveSlot,
      parameterNumber,
      info.defaultValue,
    );
    final isActive = currentVal != offValue;
    final enabled = writableRange != null;
    final controlLabel = '${channel.name} $semanticRole';

    return _MixerStateSwitch(
      key: ValueKey(
        'mixer-top-strip:channel:${channel.channelNumber}:'
        '${isMute ? 'mute' : 'solo'}',
      ),
      shortLabel: shortLabel,
      tooltip: semanticRole,
      semanticLabel: controlLabel,
      active: isActive,
      enabled: enabled,
      isMute: isMute,
      width: width,
      height: height,
      onPressed: enabled
          ? () => _toggleSwitch(
              parameterNumber: parameterNumber,
              controlLabel: controlLabel,
            )
          : null,
    );
  }

  String _formatTickValue(int rawValue, ParameterInfo info) {
    if (isMixerLevelAtMinusInfinityFloor(
      info: info,
      value: rawValue,
      units: widget.units,
    )) {
      return '−∞';
    }
    final scaled = info.powerOfTen < 0
        ? rawValue * math.pow(10, info.powerOfTen).toDouble()
        : rawValue.toDouble();
    final roundedInt = scaled.round();
    final isWhole = (scaled - roundedInt).abs() < 1e-6;
    final magnitude = isWhole
        ? roundedInt.abs().toString()
        : formatEditableNumericValue(rawValue.abs(), info.powerOfTen);
    if (rawValue < 0) return '−$magnitude';
    if (rawValue > 0 && info.min < 0) return '+$magnitude';
    return magnitude;
  }

  List<_GainTick> _buildGainTicks(
    ParameterInfo info, {
    required double railHeight,
    required double labelHeight,
  }) {
    if (info.max <= info.min) {
      return [
        (
          label: _formatTickValue(info.min, info),
          rawValue: info.min,
          fraction: 0.0,
        ),
      ];
    }

    final primaryRaw = <int>[];
    final secondaryRaw = <int>[];

    if (info.min == -700 && info.max == 60 && info.powerOfTen == -1) {
      primaryRaw.addAll(const [60, 0, -700]);
      secondaryRaw.addAll(const [-120, -280, -440]);
    } else {
      primaryRaw.add(info.max);
      primaryRaw.add(info.min);
      if (info.min < 0 && info.max > 0) {
        primaryRaw.add(0);
      }
      for (final frac in const [0.75, 0.5, 0.25]) {
        final raw = (info.min + frac * (info.max - info.min)).round();
        secondaryRaw.add(raw);
      }
    }

    final minSpacing = labelHeight + 1.5;
    final accepted = <_GainTick>[];
    final seenRaw = <int>{};

    void tryAdd(int rawValue) {
      if (rawValue < info.min || rawValue > info.max) return;
      if (!seenRaw.add(rawValue)) return;
      final frac = _gainFractionForValue(rawValue, info.min, info.max);
      final y = _gainYForFraction(frac, railHeight);
      for (final existing in accepted) {
        final existingY = _gainYForFraction(existing.fraction, railHeight);
        if ((y - existingY).abs() < minSpacing) {
          return;
        }
      }
      accepted.add((
        label: _formatTickValue(rawValue, info),
        rawValue: rawValue,
        fraction: frac,
      ));
    }

    for (final raw in primaryRaw) {
      tryAdd(raw);
    }
    for (final raw in secondaryRaw) {
      tryAdd(raw);
    }

    accepted.sort((a, b) => b.rawValue.compareTo(a.rawValue));
    return accepted;
  }
}

/// Non-traversable focus, hover, and pointer-press observer for Mixer canvas
/// controls. Adds zero Tab stops and preserves descendant keyboard semantics.
final class _MixerInteractiveControlFrame extends StatefulWidget {
  const _MixerInteractiveControlFrame({
    required this.isDragging,
    required this.cancelGeneration,
    required this.builder,
  });

  final bool isDragging;
  final int cancelGeneration;
  final Widget Function(
    BuildContext context,
    _MixerControlVisualState visualState,
  )
  builder;

  @override
  State<_MixerInteractiveControlFrame> createState() =>
      _MixerInteractiveControlFrameState();
}

final class _MixerInteractiveControlFrameState
    extends State<_MixerInteractiveControlFrame> {
  bool _focused = false;
  bool _hovered = false;
  bool _pressed = false;
  int? _pressedPointer;
  bool _deactivated = false;
  bool _disposed = false;

  void _clearLocalTracking() {
    _pressed = false;
    _pressedPointer = null;
    _hovered = false;
    _focused = false;
  }

  @override
  void didUpdateWidget(covariant _MixerInteractiveControlFrame oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.cancelGeneration != oldWidget.cancelGeneration && _pressed) {
      _pressed = false;
      _pressedPointer = null;
    }
  }

  @override
  void activate() {
    super.activate();
    _deactivated = false;
  }

  @override
  void deactivate() {
    _deactivated = true;
    _clearLocalTracking();
    super.deactivate();
  }

  @override
  void dispose() {
    _disposed = true;
    _deactivated = true;
    _clearLocalTracking();
    super.dispose();
  }

  void _handleFocusChange(bool hasFocus) {
    if (_disposed || _deactivated || !mounted) return;
    if (_focused != hasFocus) {
      setState(() => _focused = hasFocus);
    }
  }

  void _handleHoverChange(bool hovered) {
    if (_disposed || _deactivated || !mounted) return;
    if (_hovered != hovered) {
      setState(() => _hovered = hovered);
    }
  }

  void _handlePointerDown(PointerDownEvent event) {
    if (_disposed || _deactivated || !mounted) return;
    if (event.kind != PointerDeviceKind.mouse ||
        event.buttons != kPrimaryMouseButton) {
      return;
    }
    if (!_pressed || _pressedPointer != event.pointer) {
      setState(() {
        _pressed = true;
        _pressedPointer = event.pointer;
      });
    }
  }

  void _handlePointerUpOrCancel(int pointer) {
    if (_disposed || _deactivated || !mounted) {
      _pressed = false;
      _pressedPointer = null;
      return;
    }
    if (_pressed && _pressedPointer == pointer) {
      setState(() {
        _pressed = false;
        _pressedPointer = null;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final active = widget.isDragging || _pressed;
    final visualState = (focused: _focused, hovered: _hovered, active: active);

    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      descendantsAreFocusable: true,
      descendantsAreTraversable: true,
      includeSemantics: false,
      onFocusChange: _handleFocusChange,
      child: MouseRegion(
        cursor: active ? SystemMouseCursors.grabbing : SystemMouseCursors.grab,
        onEnter: (_) => _handleHoverChange(true),
        onExit: (_) => _handleHoverChange(false),
        child: Listener(
          behavior: HitTestBehavior.translucent,
          onPointerDown: _handlePointerDown,
          onPointerUp: (event) => _handlePointerUpOrCancel(event.pointer),
          onPointerCancel: (event) => _handlePointerUpOrCancel(event.pointer),
          child: widget.builder(context, visualState),
        ),
      ),
    );
  }
}

final class _MixerStateSwitch extends StatefulWidget {
  const _MixerStateSwitch({
    super.key,
    required this.shortLabel,
    required this.tooltip,
    required this.semanticLabel,
    required this.active,
    required this.enabled,
    required this.isMute,
    required this.width,
    required this.height,
    required this.onPressed,
  });

  final String shortLabel;
  final String tooltip;
  final String semanticLabel;
  final bool active;
  final bool enabled;
  final bool isMute;
  final double width;
  final double height;
  final VoidCallback? onPressed;

  @override
  State<_MixerStateSwitch> createState() => _MixerStateSwitchState();
}

final class _MixerStateSwitchState extends State<_MixerStateSwitch> {
  bool _focused = false;
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final activeBg = widget.isMute ? colorScheme.error : colorScheme.primary;
    final activeFg = widget.isMute
        ? colorScheme.onError
        : colorScheme.onPrimary;
    final activeBorder = widget.isMute
        ? colorScheme.error
        : colorScheme.primary;

    final backgroundColor = !widget.enabled
        ? colorScheme.surfaceContainerHighest.withValues(alpha: 0.45)
        : widget.active
        ? activeBg
        : _hovered
        ? colorScheme.surfaceContainerHigh
        : colorScheme.surfaceContainerLow;
    final foregroundColor = !widget.enabled
        ? colorScheme.onSurfaceVariant.withValues(alpha: 0.5)
        : widget.active
        ? activeFg
        : colorScheme.onSurface;
    final borderColor = _focused
        ? colorScheme.onSurface
        : !widget.enabled
        ? colorScheme.outlineVariant
        : widget.active
        ? activeBorder
        : _hovered
        ? colorScheme.onSurfaceVariant
        : colorScheme.outline;
    final borderWidth = _focused
        ? 2.5
        : widget.active
        ? 2.0
        : 1.0;

    return Semantics(
      button: true,
      enabled: widget.enabled,
      toggled: widget.active,
      label: widget.semanticLabel,
      value: widget.active ? 'On' : 'Off',
      onTap: widget.onPressed,
      child: ExcludeSemantics(
        child: Tooltip(
          message: widget.tooltip,
          child: SizedBox(
            width: widget.width,
            height: widget.height,
            child: OutlinedButton(
              onPressed: widget.onPressed,
              onFocusChange: (hasFocus) {
                if (!mounted) return;
                if (_focused != hasFocus) {
                  setState(() => _focused = hasFocus);
                }
              },
              onHover: (hovered) {
                if (!mounted) return;
                if (_hovered != hovered) {
                  setState(() => _hovered = hovered);
                }
              },
              style: OutlinedButton.styleFrom(
                padding: EdgeInsets.zero,
                alignment: Alignment.center,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                minimumSize: Size(widget.width, widget.height),
                maximumSize: Size(widget.width, widget.height),
                backgroundColor: backgroundColor,
                foregroundColor: foregroundColor,
                disabledBackgroundColor: backgroundColor,
                disabledForegroundColor: foregroundColor,
                side: BorderSide(color: borderColor, width: borderWidth),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(6),
                ),
              ),
              child: Center(
                child: Text(
                  widget.shortLabel,
                  maxLines: 1,
                  textAlign: TextAlign.center,
                  textHeightBehavior: const TextHeightBehavior(
                    applyHeightToFirstAscent: false,
                    applyHeightToLastDescent: false,
                  ),
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: foregroundColor,
                    fontWeight: widget.active
                        ? FontWeight.w900
                        : FontWeight.w500,
                    height: 1.0,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

final class _MixerVerticalFaderPainter extends CustomPainter {
  const _MixerVerticalFaderPainter({
    required this.fraction,
    required this.zeroFraction,
    required this.tickFractions,
    required this.enabled,
    required this.fillColor,
    required this.colorScheme,
    this.focused = false,
    this.hovered = false,
    this.active = false,
  });

  final double fraction;
  final double? zeroFraction;
  final List<double> tickFractions;
  final bool enabled;
  final Color fillColor;
  final ColorScheme colorScheme;
  final bool focused;
  final bool hovered;
  final bool active;

  @override
  void paint(Canvas canvas, Size size) {
    final centerX = size.width / 2;
    final topY = size.height * _kGainRailFrom;
    final bottomY = size.height * _kGainRailTo;
    final trackHeight = bottomY - topY;
    final trackRect = Rect.fromLTWH(centerX - 3, topY, 6, trackHeight);

    // Inset interaction background & border strictly inside canvas bounds so
    // the shared canvas clipRect never hides hover, focus, or active cues.
    if (enabled && (active || focused || hovered)) {
      final frameRect = (Offset.zero & size).deflate(1.5);
      final frameRRect = RRect.fromRectAndRadius(
        frameRect,
        const Radius.circular(6),
      );
      final bgAlpha = active
          ? 0.18
          : focused
          ? 0.13
          : 0.06;
      final bgColor = active || focused ? fillColor : colorScheme.onSurface;
      canvas.drawRRect(
        frameRRect,
        Paint()..color = bgColor.withValues(alpha: bgAlpha),
      );

      if (active) {
        canvas.drawRRect(
          frameRRect,
          Paint()
            ..color = fillColor
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.5,
        );
      } else if (focused) {
        canvas
          ..drawRRect(
            frameRRect,
            Paint()
              ..color = colorScheme.onSurface
              ..style = PaintingStyle.stroke
              ..strokeWidth = 2.0,
          )
          ..drawRRect(
            RRect.fromRectAndRadius(
              frameRect.deflate(2.0),
              const Radius.circular(4),
            ),
            Paint()
              ..color = fillColor
              ..style = PaintingStyle.stroke
              ..strokeWidth = 1.2,
          );
      } else if (hovered) {
        canvas.drawRRect(
          frameRRect,
          Paint()
            ..color = colorScheme.outline
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.0,
        );
      }
    }

    // Track groove.
    canvas.drawRRect(
      RRect.fromRectAndRadius(trackRect, const Radius.circular(3)),
      Paint()..color = colorScheme.surfaceContainerHighest,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(trackRect, const Radius.circular(3)),
      Paint()
        ..color = colorScheme.outlineVariant
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );

    // Aligned rail tick marks matching the positioned tick labels.
    final tickPaint = Paint()
      ..color = colorScheme.outlineVariant
      ..strokeWidth = 1.0;
    for (final tf in tickFractions) {
      final y = _gainYForFraction(tf, size.height);
      canvas.drawLine(Offset(5, y), Offset(centerX - 6, y), tickPaint);
    }

    // 0 dB reference line when 0 lies inside range.
    if (zeroFraction case final zf?) {
      final zeroY = _gainYForFraction(zf, size.height);
      canvas.drawLine(
        Offset(centerX - 11, zeroY),
        Offset(centerX + 11, zeroY),
        Paint()
          ..color = colorScheme.outline
          ..strokeWidth = 1.2,
      );
    }

    // Active fill from bottom to thumb.
    final thumbY = _gainYForFraction(fraction, size.height);
    if (bottomY - thumbY > 0.5) {
      final fillRect = Rect.fromLTRB(centerX - 3, thumbY, centerX + 3, bottomY);
      canvas.drawRRect(
        RRect.fromRectAndRadius(fillRect, const Radius.circular(3)),
        Paint()..color = fillColor,
      );
    }

    // Fader thumb cap with non-color-only state cues (size, fill, double grip).
    final capWidth = active
        ? 30.0
        : focused
        ? 28.0
        : 26.0;
    final capHeight = active ? 15.0 : 14.0;
    final capRect = Rect.fromCenter(
      center: Offset(centerX, thumbY),
      width: capWidth,
      height: capHeight,
    );
    final capRRect = RRect.fromRectAndRadius(capRect, const Radius.circular(4));
    final capFill = !enabled
        ? colorScheme.surfaceContainerHighest
        : active
        ? fillColor
        : colorScheme.surfaceContainerHigh;
    final capBorderColor = !enabled
        ? colorScheme.outlineVariant
        : active || focused
        ? colorScheme.onSurface
        : fillColor;
    final capBorderWidth = active
        ? 2.4
        : focused || hovered
        ? 2.2
        : 1.8;
    final gripColor = !enabled
        ? colorScheme.onSurfaceVariant
        : active
        ? colorScheme.surface
        : colorScheme.onSurface;

    canvas
      ..drawRRect(capRRect, Paint()..color = capFill)
      ..drawRRect(
        capRRect,
        Paint()
          ..color = capBorderColor
          ..style = PaintingStyle.stroke
          ..strokeWidth = capBorderWidth,
      )
      ..drawLine(
        Offset(centerX - 7, thumbY),
        Offset(centerX + 7, thumbY),
        Paint()
          ..color = gripColor
          ..strokeWidth = active ? 2.0 : 1.5
          ..strokeCap = StrokeCap.round,
      );

    if (enabled && (focused || active)) {
      final secondaryGripPaint = Paint()
        ..color = gripColor.withValues(alpha: 0.75)
        ..strokeWidth = 1.0
        ..strokeCap = StrokeCap.round;
      canvas
        ..drawLine(
          Offset(centerX - 5, thumbY - 3.2),
          Offset(centerX + 5, thumbY - 3.2),
          secondaryGripPaint,
        )
        ..drawLine(
          Offset(centerX - 5, thumbY + 3.2),
          Offset(centerX + 5, thumbY + 3.2),
          secondaryGripPaint,
        );
    }
  }

  @override
  bool shouldRepaint(covariant _MixerVerticalFaderPainter oldDelegate) {
    if (oldDelegate.fraction != fraction ||
        oldDelegate.zeroFraction != zeroFraction ||
        oldDelegate.enabled != enabled ||
        oldDelegate.fillColor != fillColor ||
        oldDelegate.colorScheme != colorScheme ||
        oldDelegate.focused != focused ||
        oldDelegate.hovered != hovered ||
        oldDelegate.active != active ||
        oldDelegate.tickFractions.length != tickFractions.length) {
      return true;
    }
    for (var i = 0; i < tickFractions.length; i++) {
      if (oldDelegate.tickFractions[i] != tickFractions[i]) return true;
    }
    return false;
  }
}

final class _MixerHorizontalSliderPainter extends CustomPainter {
  const _MixerHorizontalSliderPainter({
    required this.fraction,
    required this.centerMarked,
    required this.enabled,
    required this.accentColor,
    required this.colorScheme,
    this.focused = false,
    this.hovered = false,
    this.active = false,
  });

  final double fraction;
  final bool centerMarked;
  final bool enabled;
  final Color accentColor;
  final ColorScheme colorScheme;
  final bool focused;
  final bool hovered;
  final bool active;

  @override
  void paint(Canvas canvas, Size size) {
    final centerY = size.height / 2;
    final leftX = size.width * _kHorizontalControlFrom;
    final rightX = size.width * _kHorizontalControlTo;
    final trackWidth = rightX - leftX;
    final trackRect = Rect.fromLTWH(leftX, centerY - 2.5, trackWidth, 5);

    // Inset focus, hover, and drag/active frame strictly within canvas bounds.
    if (enabled && (active || focused || hovered)) {
      final frameRect = (Offset.zero & size).deflate(1.25);
      final frameRRect = RRect.fromRectAndRadius(
        frameRect,
        const Radius.circular(5),
      );
      final bgAlpha = active
          ? 0.20
          : focused
          ? 0.14
          : 0.06;
      final bgColor = active || focused ? accentColor : colorScheme.onSurface;
      canvas.drawRRect(
        frameRRect,
        Paint()..color = bgColor.withValues(alpha: bgAlpha),
      );

      if (active) {
        canvas.drawRRect(
          frameRRect,
          Paint()
            ..color = accentColor
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.4,
        );
      } else if (focused) {
        canvas.drawRRect(
          frameRRect,
          Paint()
            ..color = colorScheme.onSurface
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.0,
        );
      } else if (hovered) {
        canvas.drawRRect(
          frameRRect,
          Paint()
            ..color = colorScheme.outline
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.0,
        );
      }
    }

    canvas.drawRRect(
      RRect.fromRectAndRadius(trackRect, const Radius.circular(2.5)),
      Paint()..color = colorScheme.surfaceContainerHighest,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(trackRect, const Radius.circular(2.5)),
      Paint()
        ..color = colorScheme.outlineVariant
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );

    final thumbX = leftX + fraction.clamp(0.0, 1.0) * trackWidth;
    final fillColor = enabled ? accentColor : colorScheme.outlineVariant;

    if (centerMarked) {
      final midX = leftX + trackWidth / 2;
      // Center detent tick mark.
      canvas.drawLine(
        Offset(midX, centerY - 7),
        Offset(midX, centerY + 7),
        Paint()
          ..color = colorScheme.outline
          ..strokeWidth = 1.4
          ..strokeCap = StrokeCap.round,
      );
      final fillLeft = math.min(midX, thumbX);
      final fillRight = math.max(midX, thumbX);
      if (fillRight - fillLeft > 0.5) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTRB(fillLeft, centerY - 2.5, fillRight, centerY + 2.5),
            const Radius.circular(2.5),
          ),
          Paint()..color = fillColor,
        );
      }
    } else if (thumbX - leftX > 0.5) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTRB(leftX, centerY - 2.5, thumbX, centerY + 2.5),
          const Radius.circular(2.5),
        ),
        Paint()..color = fillColor,
      );
    }

    // Thumb handle with non-color-only state cues (size, solid active fill,
    // high-contrast center dot when focused or active).
    final baseRadius = centerMarked ? 6.0 : 5.5;
    final radius = !enabled
        ? baseRadius
        : active
        ? baseRadius + 1.4
        : focused
        ? baseRadius + 0.8
        : baseRadius;
    final thumbFill = !enabled
        ? colorScheme.surfaceContainerHighest
        : active
        ? fillColor
        : colorScheme.surfaceContainerHigh;
    final thumbStrokeColor = !enabled
        ? fillColor
        : active || focused
        ? colorScheme.onSurface
        : fillColor;
    final thumbStrokeWidth = active
        ? 2.2
        : focused || hovered
        ? 2.4
        : 2.0;

    canvas
      ..drawCircle(Offset(thumbX, centerY), radius, Paint()..color = thumbFill)
      ..drawCircle(
        Offset(thumbX, centerY),
        radius,
        Paint()
          ..color = thumbStrokeColor
          ..style = PaintingStyle.stroke
          ..strokeWidth = thumbStrokeWidth,
      );

    if (enabled && (focused || active)) {
      canvas.drawCircle(
        Offset(thumbX, centerY),
        active ? 2.4 : 2.0,
        Paint()..color = active ? colorScheme.surface : colorScheme.onSurface,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _MixerHorizontalSliderPainter oldDelegate) {
    return oldDelegate.fraction != fraction ||
        oldDelegate.centerMarked != centerMarked ||
        oldDelegate.enabled != enabled ||
        oldDelegate.accentColor != accentColor ||
        oldDelegate.colorScheme != colorScheme ||
        oldDelegate.focused != focused ||
        oldDelegate.hovered != hovered ||
        oldDelegate.active != active;
  }
}

/// Shared Mixer-local presentation frame for compact single-line inline
/// double-click editors (channel Name, Gain, and Send dB).
///
/// Pins [VisualDensity.standard] and horizontal-only padding inside a
/// [Center]ed slot so desktop [VisualDensity.compact] does not push the text
/// baseline downward, and groups the decorated border inside
/// [TextFieldTapRegion] so clicks on the border ring stay inside the editor.
final class _MixerInlineEditorField extends StatelessWidget {
  const _MixerInlineEditorField({
    required this.fieldKey,
    required this.controller,
    required this.focusNode,
    required this.textStyle,
    required this.textAlign,
    required this.hasError,
    required this.onSubmitted,
    required this.onTapOutside,
    this.keyboardType,
    this.hintText,
  });

  final Key fieldKey;
  final TextEditingController controller;
  final FocusNode focusNode;
  final TextStyle? textStyle;
  final TextAlign textAlign;
  final bool hasError;
  final VoidCallback onSubmitted;
  final VoidCallback onTapOutside;
  final TextInputType? keyboardType;
  final String? hintText;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return TextFieldTapRegion(
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: hasError
              ? colorScheme.errorContainer.withValues(alpha: 0.35)
              : colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(4),
          border: Border.all(
            color: hasError ? colorScheme.error : colorScheme.primary,
            width: 1.5,
          ),
        ),
        child: Center(
          child: TextField(
            key: fieldKey,
            controller: controller,
            focusNode: focusNode,
            textAlign: textAlign,
            textAlignVertical: TextAlignVertical.center,
            maxLines: 1,
            keyboardType: keyboardType,
            style: textStyle?.copyWith(
              color: hasError ? colorScheme.error : colorScheme.onSurface,
              fontStyle: FontStyle.normal,
            ),
            decoration: InputDecoration(
              isCollapsed: true,
              visualDensity: VisualDensity.standard,
              border: InputBorder.none,
              hintText: hintText,
              hintMaxLines: hintText == null ? null : 1,
              contentPadding: const EdgeInsets.symmetric(horizontal: 4),
            ),
            onSubmitted: (_) => onSubmitted(),
            onTapOutside: (_) => onTapOutside(),
          ),
        ),
      ),
    );
  }
}

/// Compact Mixer-local inline dB numeric editor that fits strictly inside a
/// Channel Gain or Send readout footprint without changing row or strip height.
final class _MixerInlineDbEditor extends StatefulWidget {
  const _MixerInlineDbEditor({
    required this.controller,
    required this.focusNode,
    required this.textStyle,
    required this.textAlign,
    required this.semanticLabel,
    required this.errorMessage,
    required this.allowNegative,
    required this.allowDecimal,
    required this.onSubmitted,
    required this.onTapOutside,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final TextStyle? textStyle;
  final TextAlign textAlign;
  final String semanticLabel;
  final String? errorMessage;
  final bool allowNegative;
  final bool allowDecimal;
  final VoidCallback onSubmitted;
  final VoidCallback onTapOutside;

  @override
  State<_MixerInlineDbEditor> createState() => _MixerInlineDbEditorState();
}

final class _MixerInlineDbEditorState extends State<_MixerInlineDbEditor> {
  final LayerLink _layerLink = LayerLink();
  final OverlayPortalController _errorOverlayController =
      OverlayPortalController();

  static final Map<ShortcutActivator, Intent> _editorShortcuts = {
    const SingleActivator(LogicalKeyboardKey.escape):
        const DoNothingAndStopPropagationIntent(),
    for (final key in const [
      LogicalKeyboardKey.digit0,
      LogicalKeyboardKey.digit1,
      LogicalKeyboardKey.digit2,
      LogicalKeyboardKey.digit3,
      LogicalKeyboardKey.digit4,
      LogicalKeyboardKey.digit5,
      LogicalKeyboardKey.digit6,
      LogicalKeyboardKey.digit7,
      LogicalKeyboardKey.digit8,
      LogicalKeyboardKey.digit9,
      LogicalKeyboardKey.minus,
      LogicalKeyboardKey.equal,
      LogicalKeyboardKey.period,
      LogicalKeyboardKey.numpad0,
      LogicalKeyboardKey.numpad1,
      LogicalKeyboardKey.numpad2,
      LogicalKeyboardKey.numpad3,
      LogicalKeyboardKey.numpad4,
      LogicalKeyboardKey.numpad5,
      LogicalKeyboardKey.numpad6,
      LogicalKeyboardKey.numpad7,
      LogicalKeyboardKey.numpad8,
      LogicalKeyboardKey.numpad9,
      LogicalKeyboardKey.numpadSubtract,
      LogicalKeyboardKey.numpadAdd,
      LogicalKeyboardKey.numpadDecimal,
    ]) ...{
      SingleActivator(key): const DoNothingAndStopPropagationTextIntent(),
      SingleActivator(key, shift: true):
          const DoNothingAndStopPropagationTextIntent(),
    },
  };

  @override
  void initState() {
    super.initState();
    _syncErrorOverlay();
  }

  @override
  void didUpdateWidget(covariant _MixerInlineDbEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.errorMessage != widget.errorMessage) {
      _syncErrorOverlay();
    }
  }

  void _syncErrorOverlay() {
    final shouldShow = widget.errorMessage != null;
    if (shouldShow == _errorOverlayController.isShowing) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final nowShow = widget.errorMessage != null;
      if (nowShow && !_errorOverlayController.isShowing) {
        _errorOverlayController.show();
      } else if (!nowShow && _errorOverlayController.isShowing) {
        _errorOverlayController.hide();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final hasError = widget.errorMessage != null;

    final field = Shortcuts(
      shortcuts: _editorShortcuts,
      child: Semantics(
        label: widget.semanticLabel,
        textField: true,
        value: hasError ? 'Invalid value, ${widget.errorMessage}' : null,
        child: _MixerInlineEditorField(
          fieldKey: const ValueKey('mixer-top-strip:inline-editor'),
          controller: widget.controller,
          focusNode: widget.focusNode,
          textStyle: widget.textStyle,
          textAlign: widget.textAlign,
          hasError: hasError,
          keyboardType: TextInputType.numberWithOptions(
            signed: widget.allowNegative,
            decimal: widget.allowDecimal,
          ),
          onSubmitted: widget.onSubmitted,
          onTapOutside: widget.onTapOutside,
        ),
      ),
    );

    if (Overlay.maybeOf(context) == null) {
      return field;
    }

    return CompositedTransformTarget(
      link: _layerLink,
      child: OverlayPortal(
        controller: _errorOverlayController,
        overlayChildBuilder: (overlayContext) {
          final error = widget.errorMessage;
          if (error == null) return const SizedBox.shrink();
          return CompositedTransformFollower(
            link: _layerLink,
            showWhenUnlinked: false,
            targetAnchor: Alignment.bottomCenter,
            followerAnchor: Alignment.topCenter,
            offset: const Offset(0, 4),
            child: UnconstrainedBox(
              alignment: Alignment.topCenter,
              child: Material(
                elevation: 4,
                borderRadius: BorderRadius.circular(4),
                color: colorScheme.errorContainer,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  child: Text(
                    error,
                    key: const ValueKey('mixer-top-strip:inline-editor:error'),
                    maxLines: 1,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: colorScheme.onErrorContainer,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ),
          );
        },
        child: field,
      ),
    );
  }
}

/// Interactive channel-name target strictly inside the channel header's name
/// line. Supports desktop double-click, keyboard focus + Enter/Space/F2, and
/// assistive Rename activation without shifting strip geometry.
final class _MixerChannelNameTarget extends StatefulWidget {
  const _MixerChannelNameTarget({
    super.key,
    required this.channelCode,
    required this.displayedName,
    required this.textStyle,
    required this.focusNode,
    required this.saving,
    required this.onActivate,
  });

  final String channelCode;
  final String displayedName;
  final TextStyle? textStyle;
  final FocusNode focusNode;
  final bool saving;
  final VoidCallback onActivate;

  @override
  State<_MixerChannelNameTarget> createState() =>
      _MixerChannelNameTargetState();
}

final class _MixerChannelNameTargetState
    extends State<_MixerChannelNameTarget> {
  bool _focused = false;
  bool _hovered = false;
  bool _deactivated = false;
  bool _disposed = false;

  @override
  void activate() {
    super.activate();
    _deactivated = false;
  }

  @override
  void deactivate() {
    _deactivated = true;
    _focused = false;
    _hovered = false;
    super.deactivate();
  }

  @override
  void dispose() {
    _disposed = true;
    _deactivated = true;
    _focused = false;
    _hovered = false;
    super.dispose();
  }

  void _handleFocusChange(bool hasFocus) {
    if (_disposed || _deactivated || !mounted) return;
    if (_focused != hasFocus) {
      setState(() => _focused = hasFocus);
    }
  }

  void _handleHoverChange(bool hovered) {
    if (_disposed || _deactivated || !mounted) return;
    if (_hovered != hovered) {
      setState(() => _hovered = hovered);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final renameActionLabel =
        'Rename ${widget.channelCode} ${widget.displayedName}';

    final BoxDecoration? decoration;
    if (_focused) {
      decoration = BoxDecoration(
        color: colorScheme.primary.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: colorScheme.primary, width: 1.5),
      );
    } else if (_hovered && !widget.saving) {
      decoration = BoxDecoration(
        color: colorScheme.onSurface.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(4),
        border: Border(
          bottom: BorderSide(
            color: colorScheme.outline.withValues(alpha: 0.65),
            width: 1.0,
          ),
        ),
      );
    } else {
      decoration = null;
    }

    return Semantics(
      container: true,
      button: true,
      enabled: !widget.saving,
      focusable: true,
      focused: _focused,
      label: renameActionLabel,
      value: widget.saving
          ? '${widget.displayedName}, saving'
          : widget.displayedName,
      hint: widget.saving ? null : 'Double-click or activate to rename',
      onTap: widget.saving ? null : widget.onActivate,
      customSemanticsActions: widget.saving
          ? null
          : {
              CustomSemanticsAction(label: renameActionLabel):
                  widget.onActivate,
            },
      child: Focus(
        focusNode: widget.focusNode,
        includeSemantics: false,
        onFocusChange: _handleFocusChange,
        onKeyEvent: (node, event) {
          if (widget.saving || event is! KeyDownEvent) {
            return KeyEventResult.ignored;
          }
          final key = event.logicalKey;
          if (key == LogicalKeyboardKey.enter ||
              key == LogicalKeyboardKey.numpadEnter ||
              key == LogicalKeyboardKey.space ||
              key == LogicalKeyboardKey.f2) {
            widget.onActivate();
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: ExcludeSemantics(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final textPainter =
                  TextPainter(
                    text: TextSpan(
                      text: widget.displayedName,
                      style:
                          widget.textStyle ??
                          DefaultTextStyle.of(context).style,
                    ),
                    maxLines: 1,
                    textDirection: Directionality.of(context),
                    textScaler: MediaQuery.textScalerOf(context),
                  )..layout(
                    maxWidth: constraints.maxWidth.isFinite
                        ? constraints.maxWidth
                        : double.infinity,
                  );
              final isTruncated = textPainter.didExceedMaxLines;
              final String? tooltipMessage = widget.saving
                  ? (isTruncated
                        ? '${widget.displayedName} — Saving…'
                        : 'Saving…')
                  : (isTruncated ? widget.displayedName : null);

              final target = MouseRegion(
                cursor: widget.saving
                    ? SystemMouseCursors.progress
                    : SystemMouseCursors.text,
                onEnter: (_) => _handleHoverChange(true),
                onExit: (_) => _handleHoverChange(false),
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onDoubleTap: widget.saving ? null : widget.onActivate,
                  child: DecoratedBox(
                    decoration: decoration ?? const BoxDecoration(),
                    child: Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: Text(
                        widget.displayedName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: widget.textStyle,
                      ),
                    ),
                  ),
                ),
              );
              if (tooltipMessage == null) return target;
              return Tooltip(
                message: tooltipMessage,
                excludeFromSemantics: true,
                child: target,
              );
            },
          ),
        ),
      ),
    );
  }
}

final class _OverflowTooltipText extends StatelessWidget {
  const _OverflowTooltipText({required this.text, required this.style});

  final String text;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final effectiveStyle = style ?? DefaultTextStyle.of(context).style;
        final painter =
            TextPainter(
              text: TextSpan(text: text, style: effectiveStyle),
              maxLines: 1,
              textDirection: Directionality.of(context),
              textScaler: MediaQuery.textScalerOf(context),
            )..layout(
              maxWidth: constraints.maxWidth.isFinite
                  ? constraints.maxWidth
                  : double.infinity,
            );
        final child = Align(
          alignment: AlignmentDirectional.centerStart,
          child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: style,
          ),
        );
        if (!painter.didExceedMaxLines) return child;
        return Tooltip(message: text, excludeFromSemantics: true, child: child);
      },
    );
  }
}

/// Compact Mixer-local inline channel-name editor that fits strictly inside
/// the channel header's name line without shifting strip or band height.
final class _MixerInlineNameEditor extends StatefulWidget {
  const _MixerInlineNameEditor({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.textStyle,
    required this.semanticLabel,
    required this.errorMessage,
    required this.onSubmitted,
    required this.onTapOutside,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final TextStyle? textStyle;
  final String semanticLabel;
  final String? errorMessage;
  final VoidCallback onSubmitted;
  final VoidCallback onTapOutside;

  @override
  State<_MixerInlineNameEditor> createState() => _MixerInlineNameEditorState();
}

final class _MixerInlineNameEditorState extends State<_MixerInlineNameEditor> {
  final LayerLink _layerLink = LayerLink();
  final OverlayPortalController _errorOverlayController =
      OverlayPortalController();

  static const Map<ShortcutActivator, Intent> _escapeStopperShortcuts = {
    SingleActivator(LogicalKeyboardKey.escape):
        DoNothingAndStopPropagationIntent(),
  };

  @override
  void initState() {
    super.initState();
    _syncErrorOverlay();
  }

  @override
  void didUpdateWidget(covariant _MixerInlineNameEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.errorMessage != widget.errorMessage) {
      _syncErrorOverlay();
    }
  }

  void _syncErrorOverlay() {
    final shouldShow = widget.errorMessage != null;
    if (shouldShow == _errorOverlayController.isShowing) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final nowShow = widget.errorMessage != null;
      if (nowShow && !_errorOverlayController.isShowing) {
        _errorOverlayController.show();
      } else if (!nowShow && _errorOverlayController.isShowing) {
        _errorOverlayController.hide();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final hasError = widget.errorMessage != null;

    final field = Shortcuts(
      shortcuts: _escapeStopperShortcuts,
      child: DigitShortcutBlocker(
        child: Semantics(
          label: widget.semanticLabel,
          textField: true,
          value: hasError ? 'Invalid name, ${widget.errorMessage}' : null,
          child: _MixerInlineEditorField(
            fieldKey: const ValueKey('mixer-top-strip:name-editor'),
            controller: widget.controller,
            focusNode: widget.focusNode,
            textStyle: widget.textStyle,
            textAlign: TextAlign.start,
            hasError: hasError,
            hintText: 'Channel name',
            onSubmitted: widget.onSubmitted,
            onTapOutside: widget.onTapOutside,
          ),
        ),
      ),
    );

    if (Overlay.maybeOf(context) == null) {
      return field;
    }

    return CompositedTransformTarget(
      link: _layerLink,
      child: OverlayPortal(
        controller: _errorOverlayController,
        overlayChildBuilder: (overlayContext) {
          final error = widget.errorMessage;
          if (error == null) return const SizedBox.shrink();
          return CompositedTransformFollower(
            link: _layerLink,
            showWhenUnlinked: false,
            targetAnchor: Alignment.bottomLeft,
            followerAnchor: Alignment.topLeft,
            offset: const Offset(0, 4),
            child: UnconstrainedBox(
              alignment: Alignment.topLeft,
              child: Material(
                elevation: 4,
                borderRadius: BorderRadius.circular(4),
                color: colorScheme.errorContainer,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  child: Text(
                    error,
                    key: const ValueKey('mixer-top-strip:name-editor:error'),
                    maxLines: 1,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: colorScheme.onErrorContainer,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ),
          );
        },
        child: field,
      ),
    );
  }
}
