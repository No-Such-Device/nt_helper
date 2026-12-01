import 'package:lua_dardo_plus/lua.dart';
import 'package:nt_helper/algorithm_controller/algorithm_controller.dart';
import 'package:nt_helper/algorithm_controller/parametric_eq_curve_math.dart';
import 'package:nt_helper/cubit/disting_cubit.dart';
import 'package:nt_helper/domain/parameter_number_lookup.dart';

final class LuaAlgorithmControllerException implements Exception {
  const LuaAlgorithmControllerException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Evaluates a controller as a pure function of an immutable [Slot] snapshot.
///
/// The Lua runtime receives data only. It cannot access the MIDI manager,
/// DistingCubit, Flutter widgets, the filesystem, or the network. The returned
/// table is validated into an [AlgorithmControllerDocument] before rendering.
final class LuaAlgorithmControllerEngine {
  const LuaAlgorithmControllerEngine();

  static const _runtimePrelude = r'''
ui = {}
nt = {}

local function element(kind, props)
  props = props or {}
  props.type = kind
  return props
end

function ui.column(props) return element("column", props) end
function ui.row(props) return element("row", props) end
function ui.section(props) return element("section", props) end
function ui.text(props) return element("text", props) end
function ui.slider(props) return element("slider", props) end
function ui.choice(props) return element("choice", props) end
function ui.toggle(props) return element("toggle", props) end
function ui.button(props) return element("button", props) end
function ui.divider(props) return element("divider", props) end
function ui.spacer(props) return element("spacer", props) end
function ui.canvas(props) return element("canvas", props) end
function ui.xy_pad(props) return element("xy_pad", props) end
function ui.note_mask(props) return element("note_mask", props) end
function ui.mixer_strip(props) return element("mixer_strip", props) end
function ui.routing_field(props) return element("routing_field", props) end
function ui.mixer_sends(props) return element("mixer_sends", props) end
function ui.circle(props) return element("circle", props) end
function ui.line(props) return element("line", props) end
function ui.rect(props) return element("rect", props) end
function ui.polyline(props) return element("polyline", props) end

function nt.parameter(name, occurrence)
  occurrence = occurrence or 1
  local seen = 0
  for _, parameter in ipairs(algorithm.parameters) do
    if parameter.name == name then
      seen = seen + 1
      if seen == occurrence then return parameter end
    end
  end
  return nil
end

function nt.parameter_by_number(number)
  for _, parameter in ipairs(algorithm.parameters) do
    if parameter.number == number then return parameter end
  end
  return nil
end

function nt.page(name, occurrence)
  occurrence = occurrence or 1
  local seen = 0
  for _, page in ipairs(algorithm.pages) do
    if page.name == name then
      seen = seen + 1
      if seen == occurrence then return page end
    end
  end
  return nil
end

function nt.channel_parameter(channel, name, occurrence)
  return nt.parameter(tostring(channel) .. ":" .. name, occurrence)
end

function nt.channels()
  local found = {}
  for _, parameter in ipairs(algorithm.parameters) do
    local separator = string.find(parameter.name, ":")
    if separator ~= nil then
      local channel = tonumber(string.sub(parameter.name, 1, separator - 1))
      if channel ~= nil then found[channel] = true end
    end
  end

  local channels = {}
  for channel, _ in pairs(found) do table.insert(channels, channel) end
  table.sort(channels)
  return channels
end
''';

  AlgorithmControllerDocument evaluate({
    required String source,
    required Slot slot,
    required int slotIndex,
    required List<String> units,
  }) {
    final state = LuaState.newState();
    state.openLibs();
    _removeUnsafeGlobals(state);
    _pushValue(state, _slotSnapshot(slot, slotIndex, units));
    state.setGlobal('algorithm');
    if (slot.algorithm.guid == 'eqpa') {
      state.register('_nt_eqpa_curve_db', _evaluateParametricEqCurveDb);
      state.register('_nt_eqpa_curves_db', _evaluateParametricEqCurvesDb);
    }

    final loadStatus = state.loadString('$_runtimePrelude\n$source');
    if (loadStatus != ThreadStatus.luaOk) {
      throw LuaAlgorithmControllerException(
        'Lua controller could not be loaded: ${_takeError(state)}',
      );
    }

    final callStatus = state.pCall(0, 1, 0);
    if (callStatus != ThreadStatus.luaOk) {
      throw LuaAlgorithmControllerException(
        'Lua controller failed: ${_takeError(state)}',
      );
    }

    final result = _readValue(state, -1);
    state.pop(1);
    final document = _AlgorithmControllerDocumentParser().parse(result);
    _validateNoIoBindings(document.root, slot);
    return document;
  }

  /// Data-only companion API. Caller runs this in a disposable isolate with a
  /// deadline. Explicitly loaded SD code has no host APIs; it still requires
  /// a trusted source because the isolate has no hard memory quota.
  Object? evaluateCompanion({
    required String source,
    required String guid,
    required Map<String, Object?> snapshot,
    Map<String, Object?>? event,
    Map<String, Object?>? change,
  }) {
    final state = LuaState.newState();
    state.openLibs();
    _removeUnsafeGlobals(state);
    for (final name in ['io', 'debug', 'collectgarbage']) {
      state.pushNil();
      state.setGlobal(name);
    }
    _pushValue(state, snapshot);
    state.setGlobal('snapshot');
    _pushValue(state, event);
    state.setGlobal('event');
    _pushValue(state, change);
    state.setGlobal('change');
    _pushValue(state, guid);
    state.setGlobal('companion_guid');
    final status = state.loadString(
      'local companion = (function()\n$source\nend)()\n'
      'assert(companion.api_version == 1 and companion.guid == companion_guid, "Incompatible companion")\n'
      'if change ~= nil and companion.on_change ~= nil then return companion.on_change(snapshot, change) end\n'
      'if event == nil then return companion.render(snapshot) else return companion.handle(snapshot, event) end',
    );
    if (status != ThreadStatus.luaOk ||
        state.pCall(0, 1, 0) != ThreadStatus.luaOk) {
      throw LuaAlgorithmControllerException(
        'SD-card companion failed: ${_takeError(state)}',
      );
    }
    return _readValue(state, -1);
  }

  void _removeUnsafeGlobals(LuaState state) {
    const names = [
      'package',
      'os',
      'coroutine',
      'require',
      'dofile',
      'loadfile',
      'load',
      'print',
    ];
    for (final name in names) {
      state.pushNil();
      state.setGlobal(name);
    }
  }

  ({List<ParametricEqRawBand> bands, double sampleRateHz, int pointCount})?
  _parseParametricEqCurveArgs(LuaState state) {
    final argCount = state.getTop();
    if (argCount < 1) return null;

    final rawBandsValue = _readValue(state, 1);
    if (rawBandsValue is! List<Object?>) return null;

    var sampleRateHz = kParametricEqReferenceSampleRateHz;
    if (argCount >= 2 && state.type(2) != LuaType.luaNil) {
      final rawRate = _readValue(state, 2);
      if (rawRate is! num || !rawRate.isFinite) return null;
      sampleRateHz = rawRate.toDouble();
    }

    var pointCount = kParametricEqCurvePointCount;
    if (argCount >= 3 && state.type(3) != LuaType.luaNil) {
      final rawCount = _readValue(state, 3);
      if (rawCount is! int || rawCount < 2 || rawCount > 256) return null;
      pointCount = rawCount;
    }

    final bands = <ParametricEqRawBand>[];
    for (final entry in rawBandsValue) {
      if (entry is! Map<Object, Object?>) return null;
      final enabled = entry['enabled'];
      if (enabled is! bool) return null;
      if (!enabled) {
        bands.add(
          const ParametricEqRawBand(
            enabled: false,
            filterTypeRaw: 0,
            frequencyRaw: 0,
            frequencyMin: 0,
            frequencyMax: 1,
          ),
        );
        continue;
      }
      final filterType = entry['filter_type'];
      final freqRaw = entry['frequency_raw'];
      final freqMin = entry['frequency_min'];
      final freqMax = entry['frequency_max'];
      if (filterType is! int ||
          freqRaw is! num ||
          freqMin is! num ||
          freqMax is! num) {
        return null;
      }
      final qRaw = entry['q_raw'];
      final qMin = entry['q_min'];
      final qMax = entry['q_max'];
      final gainDb = entry['gain_db'];
      if ((qRaw != null && qRaw is! num) ||
          (qMin != null && qMin is! num) ||
          (qMax != null && qMax is! num) ||
          (gainDb != null && gainDb is! num)) {
        return null;
      }
      bands.add(
        ParametricEqRawBand(
          enabled: true,
          filterTypeRaw: filterType,
          frequencyRaw: freqRaw.toDouble(),
          frequencyMin: freqMin.toDouble(),
          frequencyMax: freqMax.toDouble(),
          qRaw: (qRaw as num?)?.toDouble(),
          qMin: (qMin as num?)?.toDouble(),
          qMax: (qMax as num?)?.toDouble(),
          gainDb: (gainDb as num?)?.toDouble(),
        ),
      );
    }

    return (bands: bands, sampleRateHz: sampleRateHz, pointCount: pointCount);
  }

  int _evaluateParametricEqCurveDb(LuaState state) {
    final parsed = _parseParametricEqCurveArgs(state);
    if (parsed == null) {
      state.pushNil();
      return 1;
    }

    final curveDb = ParametricEqCurveMath().evaluateRawCompositeCurveDb(
      parsed.bands,
      sampleRateHz: parsed.sampleRateHz,
      pointCount: parsed.pointCount,
    );
    if (curveDb == null) {
      state.pushNil();
      return 1;
    }
    _pushValue(state, curveDb);
    return 1;
  }

  int _evaluateParametricEqCurvesDb(LuaState state) {
    final parsed = _parseParametricEqCurveArgs(state);
    if (parsed == null) {
      state.pushNil();
      return 1;
    }

    final result = ParametricEqCurveMath().evaluateRawCurvesDb(
      parsed.bands,
      sampleRateHz: parsed.sampleRateHz,
      pointCount: parsed.pointCount,
    );
    if (result == null) {
      state.pushNil();
      return 1;
    }
    _pushValue(state, {
      'composite': result.compositeDb,
      'bands': [for (final curve in result.bandCurvesDb) curve ?? false],
    });
    return 1;
  }

  Map<String, Object?> _slotSnapshot(
    Slot slot,
    int slotIndex,
    List<String> units,
  ) {
    final parameters = <Map<String, Object?>>[];
    for (final info in slot.parameters) {
      final parameterNumber = info.parameterNumber;
      final value = slot.values.byParameterNumber(parameterNumber);
      final enums = slot.enums.byParameterNumber(parameterNumber);
      final valueString = slot.valueStrings.byParameterNumber(parameterNumber);
      parameters.add({
        'number': parameterNumber,
        'name': info.name,
        'minimum': info.min,
        'maximum': info.max,
        'default': info.defaultValue,
        'unit': info.getUnitString(units),
        'unit_index': info.unit,
        'power_of_ten': info.powerOfTen,
        'value': value?.value ?? info.defaultValue,
        'disabled': value?.isDisabled ?? false,
        'enum_values': [
          for (final enumValue in enums?.values ?? const <String>[])
            enumValue.trim(),
        ],
        'display_value': valueString?.value.trim() ?? '',
        'io_flags': info.ioFlags,
        'is_input': info.isInput,
        'is_output': info.isOutput,
        'is_output_mode': info.isOutputMode,
      });
    }

    return {
      'slot_index': slotIndex,
      'guid': slot.algorithm.guid,
      'name': slot.algorithm.name,
      'specifications': slot.algorithm.specifications,
      'parameters': parameters,
      'pages': [
        for (final page in slot.pages.pages)
          {'name': page.name, 'parameters': page.parameters},
      ],
      'routing': slot.routing.routingInfo,
    };
  }

  void _validateNoIoBindings(AlgorithmControllerNode node, Slot slot) {
    final parameterNumbers = switch (node) {
      AlgorithmControllerSlider(:final parameterNumber) => [parameterNumber],
      AlgorithmControllerChoice(:final parameterNumber) => [parameterNumber],
      AlgorithmControllerToggle(:final parameterNumber) => [parameterNumber],
      AlgorithmControllerButton(:final action) => [action.parameterNumber],
      AlgorithmControllerXYPad(
        :final xParameterNumber,
        :final yParameterNumber,
      ) =>
        [xParameterNumber, yParameterNumber],
      AlgorithmControllerNoteMask(:final notes) => [
        for (final note in notes) note.parameterNumber,
      ],
      AlgorithmControllerMixerStrip(
        :final channels,
        :final mainGainParameterNumber,
      ) =>
        [
          ?mainGainParameterNumber,
          for (final channel in channels) ...[
            ?channel.nameParameterNumber,
            ?channel.gainParameterNumber,
            ?channel.panParameterNumber,
            ?channel.muteParameterNumber,
            ?channel.soloParameterNumber,
            for (final send in channel.sends) ?send.parameterNumber,
          ],
        ],
      AlgorithmControllerRoutingField(:final widthParameterNumber) => [
        ?widthParameterNumber,
      ],
      AlgorithmControllerMixerSends(:final sends) => [
        for (final send in sends) ...[
          ?send.positionParameterNumber,
          ?send.widthParameterNumber,
        ],
      ],
      AlgorithmControllerCanvas(:final targets, :final plotToggles) => [
        for (final item in plotToggles)
          if (item.toggle case final toggle?) toggle.parameterNumber,
        for (final target in targets) ...[
          if (target.xAxis case final axis?) axis.parameterNumber,
          if (target.yAxis case final axis?) axis.parameterNumber,
          if (target.shiftYAxis case final axis?) axis.parameterNumber,
          if (target.altYAxis case final axis?) axis.parameterNumber,
          if (target.wheel case final wheel?) wheel.parameterNumber,
          if (target.selectionSlider case final slider?) slider.parameterNumber,
          ?target.choiceParameterNumber,
        ],
      ],
      _ => const <int>[],
    };
    for (final parameterNumber in parameterNumbers) {
      final info = slot.parameters.byParameterNumber(parameterNumber);
      if (info != null && info.ioFlags != 0) {
        throw LuaAlgorithmControllerException(
          'Controller controls cannot bind I/O parameter '
          '$parameterNumber (${info.name})',
        );
      }
    }

    final busRoutingParameterNumbers = switch (node) {
      AlgorithmControllerRoutingField(:final parameterNumber) => [
        parameterNumber,
      ],
      AlgorithmControllerMixerStrip(
        :final channels,
        :final mainOutputParameterNumber,
        :final mainSecondaryOutputParameterNumber,
      ) =>
        [
          ?mainOutputParameterNumber,
          ?mainSecondaryOutputParameterNumber,
          for (final channel in channels) ...[
            ?channel.inputParameterNumber,
            ?channel.rightInputParameterNumber,
          ],
        ],
      AlgorithmControllerMixerSends(:final sends) => [
        for (final send in sends) ?send.destinationParameterNumber,
      ],
      _ => const <int>[],
    };
    for (final parameterNumber in busRoutingParameterNumbers) {
      final info = slot.parameters.byParameterNumber(parameterNumber);
      if (info != null && !info.isInput && !info.isOutput) {
        throw LuaAlgorithmControllerException(
          'Routing control requires an input/output bus parameter: '
          '$parameterNumber (${info.name})',
        );
      }
    }

    final outputModeParameterNumbers = switch (node) {
      AlgorithmControllerRoutingField(:final modeParameterNumber) => [
        ?modeParameterNumber,
      ],
      AlgorithmControllerMixerStrip(:final mainOutputModeParameterNumber) => [
        ?mainOutputModeParameterNumber,
      ],
      AlgorithmControllerMixerSends(:final sends) => [
        for (final send in sends) ?send.outputModeParameterNumber,
      ],
      _ => const <int>[],
    };
    for (final parameterNumber in outputModeParameterNumbers) {
      final info = slot.parameters.byParameterNumber(parameterNumber);
      if (info != null && !info.isOutputMode) {
        throw LuaAlgorithmControllerException(
          'Output mode control requires an output-mode parameter: '
          '$parameterNumber (${info.name})',
        );
      }
    }

    final children = switch (node) {
      AlgorithmControllerColumn(:final children) => children,
      AlgorithmControllerRow(:final children) => children,
      AlgorithmControllerSection(:final children) => children,
      _ => const <AlgorithmControllerNode>[],
    };
    for (final child in children) {
      _validateNoIoBindings(child, slot);
    }
  }

  void _pushValue(LuaState state, Object? value) {
    switch (value) {
      case null:
        state.pushNil();
      case bool value:
        state.pushBoolean(value);
      case int value:
        state.pushInteger(value);
      case double value:
        state.pushNumber(value);
      case String value:
        state.pushString(value);
      case List<Object?> value:
        state.createTable(value.length, 0);
        for (var index = 0; index < value.length; index++) {
          _pushValue(state, value[index]);
          state.rawSetI(-2, index + 1);
        }
      case Map<String, Object?> value:
        state.createTable(0, value.length);
        for (final entry in value.entries) {
          _pushValue(state, entry.value);
          state.setField(-2, entry.key);
        }
      default:
        throw LuaAlgorithmControllerException(
          'Unsupported controller snapshot value: ${value.runtimeType}',
        );
    }
  }

  Object? _readValue(LuaState state, int index, {int depth = 0}) {
    if (depth > 32) {
      throw const LuaAlgorithmControllerException(
        'Lua controller returned a table deeper than 32 levels',
      );
    }

    return switch (state.type(index)) {
      LuaType.luaNil => null,
      LuaType.luaBoolean => state.toBoolean(index),
      LuaType.luaNumber =>
        state.isInteger(index) ? state.toInteger(index) : state.toNumber(index),
      LuaType.luaString => state.toStr(index),
      LuaType.luaTable => _readTable(state, index, depth),
      final type => throw LuaAlgorithmControllerException(
        'Lua controller returned unsupported ${state.typeName(type)} value',
      ),
    };
  }

  Object _readTable(LuaState state, int index, int depth) {
    final absoluteIndex = state.absIndex(index);
    final entries = <Object, Object?>{};
    state.pushNil();
    while (state.next(absoluteIndex)) {
      final key = _readValue(state, -2, depth: depth + 1);
      if (key == null) {
        throw const LuaAlgorithmControllerException(
          'Lua controller returned an invalid table key',
        );
      }
      entries[key] = _readValue(state, -1, depth: depth + 1);
      state.pop(1);
    }

    if (entries.isEmpty) return <Object?>[];
    final integerKeys = entries.keys.whereType<int>().toList()..sort();
    final isList =
        integerKeys.length == entries.length &&
        integerKeys.first == 1 &&
        integerKeys.last == integerKeys.length;
    if (isList) {
      return [
        for (var index = 1; index <= entries.length; index++) entries[index],
      ];
    }
    return entries;
  }

  String _takeError(LuaState state) {
    if (state.getTop() == 0) return 'Unknown Lua error';
    final message = state.toStr(-1) ?? state.typeName2(-1);
    state.pop(1);
    return message;
  }
}

final class _AlgorithmControllerDocumentParser {
  static const _maximumNodes = 512;
  static const _maximumShapes = 2048;
  static const _maximumCanvasTargets = 256;

  var _nodeCount = 0;
  var _shapeCount = 0;
  var _canvasTargetCount = 0;

  AlgorithmControllerDocument parse(Object? value) {
    final document = _map(value, 'document');
    final version = _integer(document['version'], 'document.version');
    if (version != 1) {
      throw LuaAlgorithmControllerException(
        'Unsupported controller document version $version',
      );
    }
    final headerTopSpacing =
        _optionalNumber(
          document['header_top_spacing'],
          'document.header_top_spacing',
        ) ??
        0;
    if (headerTopSpacing < 0) {
      throw const LuaAlgorithmControllerException(
        'document.header_top_spacing must be non-negative',
      );
    }
    return AlgorithmControllerDocument(
      version: version,
      title: _string(document['title'], 'document.title'),
      root: _node(document['root'], 'document.root', 0),
      headerTopSpacing: headerTopSpacing,
    );
  }

  AlgorithmControllerNode _node(Object? value, String path, int depth) {
    if (depth > 32) {
      throw LuaAlgorithmControllerException('$path exceeds 32 levels');
    }
    _nodeCount++;
    if (_nodeCount > _maximumNodes) {
      throw const LuaAlgorithmControllerException(
        'Controller document exceeds 512 UI nodes',
      );
    }

    final node = _map(value, path);
    final type = _string(node['type'], '$path.type');
    return switch (type) {
      'column' => AlgorithmControllerColumn(
        children: _children(node['children'], '$path.children', depth),
        gap: _optionalNumber(node['gap'], '$path.gap') ?? 12,
        padding: _optionalNumber(node['padding'], '$path.padding') ?? 0,
      ),
      'row' => AlgorithmControllerRow(
        children: _children(node['children'], '$path.children', depth),
        gap: _optionalNumber(node['gap'], '$path.gap') ?? 8,
      ),
      'section' => AlgorithmControllerSection(
        title: _string(node['title'], '$path.title'),
        subtitle: _optionalString(node['subtitle'], '$path.subtitle'),
        initiallyExpanded: _optionalBoolean(
          node['initially_expanded'],
          '$path.initially_expanded',
        ),
        children: _children(node['children'], '$path.children', depth),
      ),
      'text' => AlgorithmControllerText(
        text: _string(node['text'], '$path.text'),
        style: _optionalString(node['style'], '$path.style') ?? 'body',
        align: _optionalString(node['align'], '$path.align') ?? 'start',
      ),
      'slider' => AlgorithmControllerSlider(
        label: _string(node['label'], '$path.label'),
        parameterNumber: _integer(node['parameter'], '$path.parameter'),
        minimum: _optionalInteger(node['minimum'], '$path.minimum'),
        maximum: _optionalInteger(node['maximum'], '$path.maximum'),
        enabled: _optionalBoolean(node['enabled'], '$path.enabled') ?? true,
      ),
      'choice' => AlgorithmControllerChoice(
        label: _string(node['label'], '$path.label'),
        parameterNumber: _integer(node['parameter'], '$path.parameter'),
        enabled: _optionalBoolean(node['enabled'], '$path.enabled') ?? true,
      ),
      'toggle' => _toggle(node, path),
      'button' => AlgorithmControllerButton(
        label: _string(node['label'], '$path.label'),
        action: _action(node['action'], '$path.action'),
        style: _optionalString(node['style'], '$path.style') ?? 'filled',
        enabled: _optionalBoolean(node['enabled'], '$path.enabled') ?? true,
      ),
      'divider' => const AlgorithmControllerDivider(),
      'spacer' => AlgorithmControllerSpacer(
        size: _optionalNumber(node['size'], '$path.size') ?? 8,
      ),
      'canvas' => _canvas(node, path),
      'xy_pad' => AlgorithmControllerXYPad(
        label: _string(node['label'], '$path.label'),
        xParameterNumber: _integer(node['x_parameter'], '$path.x_parameter'),
        yParameterNumber: _integer(node['y_parameter'], '$path.y_parameter'),
        xLabel: _optionalString(node['x_label'], '$path.x_label') ?? 'X',
        yLabel: _optionalString(node['y_label'], '$path.y_label') ?? 'Y',
        aspectRatio:
            _optionalNumber(node['aspect_ratio'], '$path.aspect_ratio') ?? 1,
        invertY: _optionalBoolean(node['invert_y'], '$path.invert_y') ?? true,
        enabled: _optionalBoolean(node['enabled'], '$path.enabled') ?? true,
      ),
      'note_mask' => _noteMask(node, path),
      'mixer_strip' => _mixerStrip(node, path),
      'routing_field' => _routingField(node, path),
      'mixer_sends' => _mixerSends(node, path),
      _ => throw LuaAlgorithmControllerException(
        '$path has unknown UI node type "$type"',
      ),
    };
  }

  List<AlgorithmControllerNode> _children(
    Object? value,
    String path,
    int depth,
  ) {
    final children = _list(value, path);
    return [
      for (var index = 0; index < children.length; index++)
        _node(children[index], '$path[$index]', depth + 1),
    ];
  }

  AlgorithmControllerNoteMask _noteMask(
    Map<Object, Object?> node,
    String path,
  ) {
    final layoutName = _string(node['layout'], '$path.layout');
    final layout = switch (layoutName) {
      'piano' => AlgorithmControllerNoteMaskLayout.piano,
      'degrees' => AlgorithmControllerNoteMaskLayout.degrees,
      _ => throw LuaAlgorithmControllerException(
        '$path.layout must be "piano" or "degrees"',
      ),
    };
    final rawNotes = _list(node['notes'], '$path.notes');
    if (rawNotes.length > 128) {
      throw LuaAlgorithmControllerException(
        '$path.notes must contain at most 128 notes',
      );
    }

    final pitchClasses = <int>{};
    final parameterNumbers = <int>{};
    final notes = <AlgorithmControllerNoteMaskEntry>[];
    for (var index = 0; index < rawNotes.length; index++) {
      final notePath = '$path.notes[$index]';
      final note = _map(rawNotes[index], notePath);
      final label = _string(note['label'], '$notePath.label');
      final parameterNumber = _integer(
        note['parameter'],
        '$notePath.parameter',
      );
      if (!parameterNumbers.add(parameterNumber)) {
        throw LuaAlgorithmControllerException(
          '$notePath.parameter duplicates parameter $parameterNumber',
        );
      }
      int? pitchClass;
      switch (layout) {
        case AlgorithmControllerNoteMaskLayout.piano:
          pitchClass = _integer(note['pitch_class'], '$notePath.pitch_class');
          if (pitchClass < 0 || pitchClass > 11) {
            throw LuaAlgorithmControllerException(
              '$notePath.pitch_class must be between 0 and 11',
            );
          }
          if (!pitchClasses.add(pitchClass)) {
            throw LuaAlgorithmControllerException(
              '$notePath.pitch_class duplicates pitch class $pitchClass',
            );
          }
        case AlgorithmControllerNoteMaskLayout.degrees:
          if (note.containsKey('pitch_class')) {
            throw LuaAlgorithmControllerException(
              '$notePath.pitch_class must be omitted for degrees layout',
            );
          }
      }
      notes.add(
        AlgorithmControllerNoteMaskEntry(
          label: label,
          parameterNumber: parameterNumber,
          pitchClass: pitchClass,
        ),
      );
    }

    return AlgorithmControllerNoteMask(
      label: _string(node['label'], '$path.label'),
      layout: layout,
      notes: List.unmodifiable(notes),
      enabled: _optionalBoolean(node['enabled'], '$path.enabled') ?? true,
    );
  }

  AlgorithmControllerMixerStrip _mixerStrip(
    Map<Object, Object?> node,
    String path,
  ) {
    final variantName = _string(node['variant'], '$path.variant');
    final variant = switch (variantName) {
      'mono' => AlgorithmControllerMixerVariant.mono,
      'stereo' => AlgorithmControllerMixerVariant.stereo,
      _ => throw LuaAlgorithmControllerException(
        '$path.variant must be "mono" or "stereo"',
      ),
    };
    final semanticsLabel = _nonEmptyString(
      node['semantics_label'],
      '$path.semantics_label',
    );
    final rawSendLabels = node['send_labels'] == null
        ? const <Object?>[]
        : _list(node['send_labels'], '$path.send_labels');
    if (rawSendLabels.length > 8) {
      throw LuaAlgorithmControllerException(
        '$path.send_labels must contain at most 8 sends',
      );
    }
    final sendLabels = <String>[
      for (var index = 0; index < rawSendLabels.length; index++)
        _nonEmptyString(rawSendLabels[index], '$path.send_labels[$index]'),
    ];

    final rawChannels = _list(node['channels'], '$path.channels');
    if (rawChannels.length > 32) {
      throw LuaAlgorithmControllerException(
        '$path.channels must contain at most 32 channels',
      );
    }
    final seenChannelNumbers = <int>{};
    final channels = <AlgorithmControllerMixerChannel>[];
    for (var index = 0; index < rawChannels.length; index++) {
      final channelPath = '$path.channels[$index]';
      final channel = _map(rawChannels[index], channelPath);
      final channelNumber = _integer(channel['number'], '$channelPath.number');
      if (channelNumber < 1) {
        throw LuaAlgorithmControllerException(
          '$channelPath.number must be at least 1',
        );
      }
      if (!seenChannelNumbers.add(channelNumber)) {
        throw LuaAlgorithmControllerException(
          '$channelPath.number duplicates channel $channelNumber',
        );
      }
      final code = _nonEmptyString(channel['code'], '$channelPath.code');
      final name = _nonEmptyString(channel['name'], '$channelPath.name');
      final nameParameter = _optionalInteger(
        channel['name_parameter'],
        '$channelPath.name_parameter',
      );
      final inputParameter = _optionalInteger(
        channel['input_parameter'],
        '$channelPath.input_parameter',
      );
      final rightInputParameter = _optionalInteger(
        channel['right_input_parameter'],
        '$channelPath.right_input_parameter',
      );
      if (variant == AlgorithmControllerMixerVariant.mono &&
          rightInputParameter != null) {
        throw LuaAlgorithmControllerException(
          '$channelPath.right_input_parameter is not allowed for mono mixer strips',
        );
      }
      final gainParameter = _optionalInteger(
        channel['gain_parameter'],
        '$channelPath.gain_parameter',
      );
      final panParameter = _optionalInteger(
        channel['pan_parameter'],
        '$channelPath.pan_parameter',
      );
      if (variant == AlgorithmControllerMixerVariant.mono &&
          panParameter != null) {
        throw LuaAlgorithmControllerException(
          '$channelPath.pan_parameter is not allowed for mono mixer strips',
        );
      }
      final muteParameter = _optionalInteger(
        channel['mute_parameter'],
        '$channelPath.mute_parameter',
      );
      final soloParameter = _optionalInteger(
        channel['solo_parameter'],
        '$channelPath.solo_parameter',
      );

      final rawSends = channel['sends'] == null
          ? const <Object?>[]
          : _list(channel['sends'], '$channelPath.sends');
      if (rawSends.length > 8) {
        throw LuaAlgorithmControllerException(
          '$channelPath.sends must contain at most 8 sends',
        );
      }
      final seenSendNumbers = <int>{};
      final sends = <AlgorithmControllerMixerSend>[];
      for (var sendIndex = 0; sendIndex < rawSends.length; sendIndex++) {
        final sendPath = '$channelPath.sends[$sendIndex]';
        final send = _map(rawSends[sendIndex], sendPath);
        final sendNumber = _integer(send['number'], '$sendPath.number');
        if (sendNumber < 1) {
          throw LuaAlgorithmControllerException(
            '$sendPath.number must be at least 1',
          );
        }
        if (!seenSendNumbers.add(sendNumber)) {
          throw LuaAlgorithmControllerException(
            '$sendPath.number duplicates send $sendNumber',
          );
        }
        sends.add(
          AlgorithmControllerMixerSend(
            sendNumber: sendNumber,
            label: _nonEmptyString(send['label'], '$sendPath.label'),
            parameterNumber: _optionalInteger(
              send['parameter'],
              '$sendPath.parameter',
            ),
          ),
        );
      }

      channels.add(
        AlgorithmControllerMixerChannel(
          channelNumber: channelNumber,
          code: code,
          name: name,
          nameParameterNumber: nameParameter,
          inputParameterNumber: inputParameter,
          rightInputParameterNumber: rightInputParameter,
          gainParameterNumber: gainParameter,
          panParameterNumber: panParameter,
          muteParameterNumber: muteParameter,
          soloParameterNumber: soloParameter,
          sends: List.unmodifiable(sends),
        ),
      );
    }

    return AlgorithmControllerMixerStrip(
      semanticsLabel: semanticsLabel,
      variant: variant,
      channels: List.unmodifiable(channels),
      sendLabels: List.unmodifiable(sendLabels),
      caption: _optionalString(node['caption'], '$path.caption'),
      mainGainParameterNumber: _optionalInteger(
        node['main_gain_parameter'],
        '$path.main_gain_parameter',
      ),
      mainOutputParameterNumber: _optionalInteger(
        node['main_output_parameter'],
        '$path.main_output_parameter',
      ),
      mainSecondaryOutputParameterNumber: _optionalInteger(
        node['main_secondary_output_parameter'],
        '$path.main_secondary_output_parameter',
      ),
      mainOutputModeParameterNumber: _optionalInteger(
        node['main_output_mode_parameter'],
        '$path.main_output_mode_parameter',
      ),
    );
  }

  AlgorithmControllerRoutingField _routingField(
    Map<Object, Object?> node,
    String path,
  ) {
    return AlgorithmControllerRoutingField(
      label: _nonEmptyString(node['label'], '$path.label'),
      parameterNumber: _integer(node['parameter'], '$path.parameter'),
      modeParameterNumber: _optionalInteger(
        node['mode_parameter'],
        '$path.mode_parameter',
      ),
      widthParameterNumber: _optionalInteger(
        node['width_parameter'],
        '$path.width_parameter',
      ),
      inPlaceWhenNone:
          _optionalBoolean(
            node['in_place_when_none'],
            '$path.in_place_when_none',
          ) ??
          false,
      enabled: _optionalBoolean(node['enabled'], '$path.enabled') ?? true,
    );
  }

  AlgorithmControllerMixerSends _mixerSends(
    Map<Object, Object?> node,
    String path,
  ) {
    final rawSends = _list(node['sends'], '$path.sends');
    if (rawSends.length > 8) {
      throw LuaAlgorithmControllerException(
        '$path.sends must contain at most 8 sends',
      );
    }
    final seenNumbers = <int>{};
    final sends = <AlgorithmControllerMixerSendConfig>[];
    for (var index = 0; index < rawSends.length; index++) {
      final sendPath = '$path.sends[$index]';
      final send = _map(rawSends[index], sendPath);
      final number = _integer(send['number'], '$sendPath.number');
      if (number < 1) {
        throw LuaAlgorithmControllerException(
          '$sendPath.number must be at least 1',
        );
      }
      if (!seenNumbers.add(number)) {
        throw LuaAlgorithmControllerException(
          '$sendPath.number duplicates send $number',
        );
      }
      sends.add(
        AlgorithmControllerMixerSendConfig(
          sendNumber: number,
          label: _nonEmptyString(send['label'], '$sendPath.label'),
          destinationParameterNumber: _optionalInteger(
            send['destination_parameter'],
            '$sendPath.destination_parameter',
          ),
          outputModeParameterNumber: _optionalInteger(
            send['output_mode_parameter'],
            '$sendPath.output_mode_parameter',
          ),
          positionParameterNumber: _optionalInteger(
            send['position_parameter'],
            '$sendPath.position_parameter',
          ),
          widthParameterNumber: _optionalInteger(
            send['width_parameter'],
            '$sendPath.width_parameter',
          ),
        ),
      );
    }
    return AlgorithmControllerMixerSends(sends: List.unmodifiable(sends));
  }

  AlgorithmControllerAction _action(Object? value, String path) {
    final action = _map(value, path);
    final type = _string(action['type'], '$path.type');
    final parameter = _integer(action['parameter'], '$path.parameter');
    return switch (type) {
      'set_parameter' => AlgorithmControllerAction.setParameter(
        parameterNumber: parameter,
        value: _integer(action['value'], '$path.value'),
      ),
      'adjust_parameter' => AlgorithmControllerAction.adjustParameter(
        parameterNumber: parameter,
        delta: _integer(action['delta'], '$path.delta'),
      ),
      'pulse_parameter' => AlgorithmControllerAction.pulseParameter(
        parameterNumber: parameter,
        offValue: _optionalInteger(action['off_value'], '$path.off_value') ?? 0,
        onValue: _optionalInteger(action['on_value'], '$path.on_value') ?? 1,
        durationMs:
            (_optionalInteger(action['duration_ms'], '$path.duration_ms') ??
                    100)
                .clamp(0, 1000),
      ),
      _ => throw LuaAlgorithmControllerException(
        '$path has unknown action type "$type"',
      ),
    };
  }

  AlgorithmControllerToggle _toggle(Map<Object, Object?> node, String path) {
    return AlgorithmControllerToggle(
      label: _string(node['label'], '$path.label'),
      parameterNumber: _integer(node['parameter'], '$path.parameter'),
      onValue: _optionalInteger(node['on_value'], '$path.on_value') ?? 1,
      offValue: _optionalInteger(node['off_value'], '$path.off_value') ?? 0,
      enabled: _optionalBoolean(node['enabled'], '$path.enabled') ?? true,
    );
  }

  AlgorithmControllerCanvas _canvas(Map<Object, Object?> node, String path) {
    final dragThreshold =
        _optionalNumber(node['drag_threshold'], '$path.drag_threshold') ?? 4;
    if (dragThreshold < 0) {
      throw LuaAlgorithmControllerException(
        '$path.drag_threshold must be non-negative',
      );
    }
    final readoutTopSpacing =
        _optionalNumber(
          node['readout_top_spacing'],
          '$path.readout_top_spacing',
        ) ??
        0;
    if (readoutTopSpacing < 0) {
      throw LuaAlgorithmControllerException(
        '$path.readout_top_spacing must be non-negative',
      );
    }
    final rawTargets = node['targets'];
    final targets = rawTargets == null
        ? const <AlgorithmControllerCanvasTarget>[]
        : _canvasTargets(rawTargets, '$path.targets');
    final rawChoiceRail = node['choice_rail'];
    final choiceRail = rawChoiceRail == null
        ? null
        : _canvasChoiceRail(rawChoiceRail, '$path.choice_rail');
    final rawSelectionSlider = node['selection_slider'];
    final selectionSlider = rawSelectionSlider == null
        ? null
        : _canvasSelectionSlider(rawSelectionSlider, '$path.selection_slider');
    final rawPlotFrame = node['plot_frame'];
    final plotFrame = rawPlotFrame == null
        ? null
        : _canvasPlotFrame(rawPlotFrame, '$path.plot_frame');
    final rawPlotToggles = node['plot_toggles'];
    final plotToggles = rawPlotToggles == null
        ? const <AlgorithmControllerCanvasPlotToggle>[]
        : _canvasPlotToggles(rawPlotToggles, '$path.plot_toggles');
    if (plotToggles.isNotEmpty && plotFrame == null) {
      throw LuaAlgorithmControllerException(
        '$path.plot_toggles requires a plot frame',
      );
    }
    return AlgorithmControllerCanvas(
      semanticsLabel: _string(node['semantics_label'], '$path.semantics_label'),
      aspectRatio:
          _optionalNumber(node['aspect_ratio'], '$path.aspect_ratio') ?? 4,
      shapes: _shapes(node['shapes'], '$path.shapes'),
      targets: targets,
      dragThreshold: dragThreshold,
      cycleOverlappingSelection:
          _optionalBoolean(
            node['cycle_overlapping_selection'],
            '$path.cycle_overlapping_selection',
          ) ??
          false,
      dimOtherTargetsOnDrag:
          _optionalBoolean(
            node['dim_other_targets_on_drag'],
            '$path.dim_other_targets_on_drag',
          ) ??
          false,
      preserveGrabOffset:
          _optionalBoolean(
            node['preserve_grab_offset'],
            '$path.preserve_grab_offset',
          ) ??
          false,
      enableShiftYDrag:
          _optionalBoolean(
            node['enable_shift_y_drag'],
            '$path.enable_shift_y_drag',
          ) ??
          false,
      enableAltYDrag:
          _optionalBoolean(
            node['enable_alt_y_drag'],
            '$path.enable_alt_y_drag',
          ) ??
          false,
      showReadout:
          _optionalBoolean(node['show_readout'], '$path.show_readout') ?? false,
      readoutTopSpacing: readoutTopSpacing,
      idleReadout: _optionalNonEmptyString(
        node['idle_readout'],
        '$path.idle_readout',
      ),
      choiceRail: choiceRail,
      selectionSlider: selectionSlider,
      plotFrame: plotFrame,
      plotToggles: plotToggles,
    );
  }

  List<AlgorithmControllerCanvasPlotToggle> _canvasPlotToggles(
    Object? value,
    String path,
  ) {
    final items = _list(value, path);
    if (items.length > 4) {
      throw LuaAlgorithmControllerException(
        '$path supports up to four toggles',
      );
    }
    return List.unmodifiable([
      for (var index = 0; index < items.length; index++)
        _canvasPlotToggle(items[index], '$path[$index]'),
    ]);
  }

  AlgorithmControllerCanvasPlotToggle _canvasPlotToggle(
    Object? value,
    String path,
  ) {
    final entry = _map(value, path);
    final toggle = entry['toggle'];
    return AlgorithmControllerCanvasPlotToggle(
      targetId: _nonEmptyString(entry['target_id'], '$path.target_id'),
      badge: _nonEmptyString(entry['badge'], '$path.badge'),
      label: _nonEmptyString(entry['label'], '$path.label'),
      toggle: toggle == null
          ? null
          : _toggle(_map(toggle, '$path.toggle'), '$path.toggle'),
    );
  }

  AlgorithmControllerCanvasSelectionSlider _canvasSelectionSlider(
    Object? value,
    String path,
  ) {
    final slider = _map(value, path);
    final label = _nonEmptyString(slider['label'], '$path.label').trim();
    final idleHint =
        _optionalNonEmptyString(
          slider['idle_hint'],
          '$path.idle_hint',
        )?.trim() ??
        'Select band';
    final unavailableLabel =
        _optionalNonEmptyString(
          slider['unavailable_label'],
          '$path.unavailable_label',
        )?.trim() ??
        'N/A';
    return AlgorithmControllerCanvasSelectionSlider(
      label: label,
      idleHint: idleHint,
      unavailableLabel: unavailableLabel,
    );
  }

  AlgorithmControllerCanvasPlotFrame _canvasPlotFrame(
    Object? value,
    String path,
  ) {
    final frame = _map(value, path);
    final styleName = _string(frame['style'], '$path.style');
    final style = switch (styleName) {
      'scientific' => AlgorithmControllerCanvasPlotStyle.scientific,
      _ => throw LuaAlgorithmControllerException(
        '$path.style must be "scientific"',
      ),
    };
    final rawXTicks = frame['x_ticks'];
    final xTicks = rawXTicks == null
        ? const <AlgorithmControllerCanvasAxisTick>[]
        : _canvasAxisTicks(rawXTicks, '$path.x_ticks');
    final rawYTicks = frame['y_ticks'];
    final yTicks = rawYTicks == null
        ? const <AlgorithmControllerCanvasAxisTick>[]
        : _canvasAxisTicks(rawYTicks, '$path.y_ticks');
    final rawXTickMode = frame['x_tick_mode'];
    final xTickMode = switch (rawXTickMode) {
      null ||
      'independent' => AlgorithmControllerCanvasAxisTickMode.independent,
      'centered_grouped' =>
        AlgorithmControllerCanvasAxisTickMode.centeredGrouped,
      _ => throw LuaAlgorithmControllerException(
        '$path.x_tick_mode must be "independent" or "centered_grouped"',
      ),
    };
    return AlgorithmControllerCanvasPlotFrame(
      style: style,
      xTicks: xTicks,
      yTicks: yTicks,
      xTickMode: xTickMode,
    );
  }

  List<AlgorithmControllerCanvasAxisTick> _canvasAxisTicks(
    Object? value,
    String path,
  ) {
    final rawTicks = _list(value, path);
    if (rawTicks.length > 16) {
      throw LuaAlgorithmControllerException(
        '$path must contain at most 16 axis ticks',
      );
    }
    final ticks = <AlgorithmControllerCanvasAxisTick>[];
    for (var index = 0; index < rawTicks.length; index++) {
      final tickPath = '$path[$index]';
      final tick = _map(rawTicks[index], tickPath);
      final position = _number(tick['position'], '$tickPath.position');
      if (position < 0 || position > 1) {
        throw LuaAlgorithmControllerException(
          '$tickPath.position must be between 0 and 1',
        );
      }
      final label = _nonEmptyString(tick['label'], '$tickPath.label').trim();
      final priority =
          _optionalInteger(tick['priority'], '$tickPath.priority') ?? 0;
      if (priority < 0) {
        throw LuaAlgorithmControllerException(
          '$tickPath.priority must be non-negative',
        );
      }
      final emphasized =
          _optionalBoolean(tick['emphasized'], '$tickPath.emphasized') ?? false;
      ticks.add(
        AlgorithmControllerCanvasAxisTick(
          position: position,
          label: label,
          priority: priority,
          emphasized: emphasized,
        ),
      );
    }
    return List.unmodifiable(ticks);
  }

  AlgorithmControllerCanvasChoiceOption _canvasChoiceOption(
    Object? value,
    String optPath,
    Set<String> seenOptionIds,
  ) {
    final option = _map(value, optPath);
    final id = _nonEmptyString(option['id'], '$optPath.id');
    if (!seenOptionIds.add(id)) {
      throw LuaAlgorithmControllerException(
        '$optPath.id duplicates choice option "$id"',
      );
    }
    final optLabel = _nonEmptyString(option['label'], '$optPath.label');
    final matchLabel = _nonEmptyString(option['match'], '$optPath.match');
    final glyphName = _string(option['glyph'], '$optPath.glyph');
    final glyph = switch (glyphName) {
      'high_pass_1st' => AlgorithmControllerCanvasChoiceGlyph.highPass1st,
      'high_pass_2nd' => AlgorithmControllerCanvasChoiceGlyph.highPass2nd,
      'low_shelf' => AlgorithmControllerCanvasChoiceGlyph.lowShelf,
      'peak' => AlgorithmControllerCanvasChoiceGlyph.peak,
      'high_shelf' => AlgorithmControllerCanvasChoiceGlyph.highShelf,
      'low_pass_1st' => AlgorithmControllerCanvasChoiceGlyph.lowPass1st,
      'low_pass_2nd' => AlgorithmControllerCanvasChoiceGlyph.lowPass2nd,
      _ => throw LuaAlgorithmControllerException(
        '$optPath.glyph has unknown glyph "$glyphName"',
      ),
    };
    final orderBadge = _optionalOrderBadgeString(
      option['order_badge'],
      '$optPath.order_badge',
    );
    return AlgorithmControllerCanvasChoiceOption(
      id: id,
      label: optLabel,
      matchLabel: matchLabel,
      glyph: glyph,
      orderBadge: orderBadge,
    );
  }

  AlgorithmControllerCanvasChoiceRail _canvasChoiceRail(
    Object? value,
    String path,
  ) {
    final rail = _map(value, path);
    final label = _nonEmptyString(rail['label'], '$path.label');
    final idleLabel = _optionalNonEmptyString(
      rail['idle_label'],
      '$path.idle_label',
    );
    final rawFlatOptions = rail['options'];
    final rawFamiliesValue = rail['families'];
    if (rawFlatOptions != null && rawFamiliesValue != null) {
      throw LuaAlgorithmControllerException(
        '$path cannot declare both options and families',
      );
    }
    final seenOptionIds = <String>{};
    if (rawFlatOptions != null) {
      final rawOptions = _list(rawFlatOptions, '$path.options');
      if (rawOptions.isEmpty || rawOptions.length > 16) {
        throw LuaAlgorithmControllerException(
          '$path.options must contain between 1 and 16 choice options',
        );
      }
      final options = <AlgorithmControllerCanvasChoiceOption>[
        for (var optIndex = 0; optIndex < rawOptions.length; optIndex++)
          _canvasChoiceOption(
            rawOptions[optIndex],
            '$path.options[$optIndex]',
            seenOptionIds,
          ),
      ];
      return AlgorithmControllerCanvasChoiceRail(
        label: label,
        idleLabel: idleLabel,
        options: List.unmodifiable(options),
      );
    }
    final rawFamilies = _list(rawFamiliesValue, '$path.families');
    if (rawFamilies.isEmpty || rawFamilies.length > 8) {
      throw LuaAlgorithmControllerException(
        '$path.families must contain between 1 and 8 families',
      );
    }
    var totalOptions = 0;
    final families = <AlgorithmControllerCanvasChoiceFamily>[];
    for (var familyIndex = 0; familyIndex < rawFamilies.length; familyIndex++) {
      final familyPath = '$path.families[$familyIndex]';
      final family = _map(rawFamilies[familyIndex], familyPath);
      final familyLabel = _nonEmptyString(family['label'], '$familyPath.label');
      final toneName = _string(family['tone'], '$familyPath.tone');
      final tone = switch (toneName) {
        'low_cut' => AlgorithmControllerCanvasChoiceFamilyTone.lowCut,
        'shape' => AlgorithmControllerCanvasChoiceFamilyTone.shape,
        'high_cut' => AlgorithmControllerCanvasChoiceFamilyTone.highCut,
        _ => throw LuaAlgorithmControllerException(
          '$familyPath.tone must be "low_cut", "shape", or "high_cut"',
        ),
      };
      final rawOptions = _list(family['options'], '$familyPath.options');
      if (rawOptions.isEmpty) {
        throw LuaAlgorithmControllerException(
          '$familyPath.options must not be empty',
        );
      }
      final options = <AlgorithmControllerCanvasChoiceOption>[];
      for (var optIndex = 0; optIndex < rawOptions.length; optIndex++) {
        final optPath = '$familyPath.options[$optIndex]';
        totalOptions++;
        if (totalOptions > 16) {
          throw LuaAlgorithmControllerException(
            '$path cannot declare more than 16 choice options',
          );
        }
        options.add(
          _canvasChoiceOption(rawOptions[optIndex], optPath, seenOptionIds),
        );
      }
      families.add(
        AlgorithmControllerCanvasChoiceFamily(
          label: familyLabel,
          tone: tone,
          options: List.unmodifiable(options),
        ),
      );
    }

    return AlgorithmControllerCanvasChoiceRail(
      label: label,
      idleLabel: idleLabel,
      families: List.unmodifiable(families),
    );
  }

  List<AlgorithmControllerCanvasTarget> _canvasTargets(
    Object? value,
    String path,
  ) {
    final rawTargets = _list(value, path);
    _canvasTargetCount += rawTargets.length;
    if (_canvasTargetCount > _maximumCanvasTargets) {
      throw const LuaAlgorithmControllerException(
        'Controller document exceeds 256 canvas targets',
      );
    }
    final seenIds = <String>{};
    final targets = <AlgorithmControllerCanvasTarget>[];
    for (var index = 0; index < rawTargets.length; index++) {
      final targetPath = '$path[$index]';
      final target = _canvasTarget(rawTargets[index], targetPath);
      if (!seenIds.add(target.id)) {
        throw LuaAlgorithmControllerException(
          '$targetPath.id duplicates target "${target.id}"',
        );
      }
      targets.add(target);
    }
    return List.unmodifiable(targets);
  }

  AlgorithmControllerCanvasTarget _canvasTarget(Object? value, String path) {
    final target = _map(value, path);
    final id = _nonEmptyString(target['id'], '$path.id');
    final label = _nonEmptyString(target['label'], '$path.label');
    final hitArea = _canvasHitArea(target, path);
    return AlgorithmControllerCanvasTarget(
      id: id,
      label: label,
      hitArea: hitArea,
      selectable:
          _optionalBoolean(target['selectable'], '$path.selectable') ?? false,
      order: _optionalInteger(target['order'], '$path.order'),
      enabled: _optionalBoolean(target['enabled'], '$path.enabled') ?? true,
      xAxis: target['x_axis'] == null
          ? null
          : _canvasAxisBinding(
              target['x_axis'],
              '$path.x_axis',
              defaultInvert: false,
            ),
      yAxis: target['y_axis'] == null
          ? null
          : _canvasAxisBinding(
              target['y_axis'],
              '$path.y_axis',
              defaultInvert: true,
            ),
      shiftYAxis: target['shift_y_axis'] == null
          ? null
          : _canvasAxisBinding(
              target['shift_y_axis'],
              '$path.shift_y_axis',
              defaultInvert: true,
            ),
      altYAxis: target['alt_y_axis'] == null
          ? null
          : _canvasAxisBinding(
              target['alt_y_axis'],
              '$path.alt_y_axis',
              defaultInvert: true,
            ),
      wheel: target['wheel'] == null
          ? null
          : _canvasWheelBinding(target['wheel'], '$path.wheel'),
      selectionSlider: target['selection_slider'] == null
          ? null
          : _canvasTargetSliderBinding(
              target['selection_slider'],
              '$path.selection_slider',
            ),
      badge: _optionalBadgeString(target['badge'], '$path.badge'),
      detailParameterNumber: _optionalInteger(
        target['detail_parameter'],
        '$path.detail_parameter',
      ),
      choiceParameterNumber: _optionalInteger(
        target['choice_parameter'],
        '$path.choice_parameter',
      ),
      guardParameterNumbers: _optionalGuardParameters(
        target['guard_parameters'],
        '$path.guard_parameters',
      ),
      frequencyReadout: _canvasFrequencyReadout(
        target['frequency_readout'],
        '$path.frequency_readout',
      ),
      parametricEqQReadoutParameterNumber: _optionalInteger(
        target['parametric_eq_q_readout_parameter'],
        '$path.parametric_eq_q_readout_parameter',
      ),
    );
  }

  AlgorithmControllerFrequencyReadout? _canvasFrequencyReadout(
    Object? value,
    String path,
  ) {
    if (value == null) return null;
    final readout = _map(value, path);
    final minimumHz = _number(readout['minimum_hz'], '$path.minimum_hz');
    final maximumHz = _number(readout['maximum_hz'], '$path.maximum_hz');
    if (minimumHz <= 0 || maximumHz <= minimumHz) {
      throw LuaAlgorithmControllerException(
        '$path requires positive, ascending Hz endpoints',
      );
    }
    return (
      parameterNumber: _integer(readout['parameter'], '$path.parameter'),
      minimumHz: minimumHz,
      maximumHz: maximumHz,
    );
  }

  AlgorithmControllerCanvasHitArea _canvasHitArea(
    Map<Object, Object?> target,
    String path,
  ) {
    final shape = _string(target['shape'], '$path.shape');
    return switch (shape) {
      'circle' => _circleHitArea(target, path),
      'rect' => _rectHitArea(target, path),
      _ => throw LuaAlgorithmControllerException(
        '$path.shape must be "circle" or "rect"',
      ),
    };
  }

  AlgorithmControllerCanvasCircleHitArea _circleHitArea(
    Map<Object, Object?> target,
    String path,
  ) {
    final x = _number(target['x'], '$path.x');
    final y = _number(target['y'], '$path.y');
    final radius = _number(target['radius'], '$path.radius');
    if (radius <= 0) {
      throw LuaAlgorithmControllerException('$path.radius must be positive');
    }
    return AlgorithmControllerCanvasCircleHitArea(x: x, y: y, radius: radius);
  }

  AlgorithmControllerCanvasRectHitArea _rectHitArea(
    Map<Object, Object?> target,
    String path,
  ) {
    final x = _number(target['x'], '$path.x');
    final y = _number(target['y'], '$path.y');
    final width = _number(target['width'], '$path.width');
    final height = _number(target['height'], '$path.height');
    if (width <= 0) {
      throw LuaAlgorithmControllerException('$path.width must be positive');
    }
    if (height <= 0) {
      throw LuaAlgorithmControllerException('$path.height must be positive');
    }
    return AlgorithmControllerCanvasRectHitArea(
      x: x,
      y: y,
      width: width,
      height: height,
    );
  }

  AlgorithmControllerCanvasAxisBinding _canvasAxisBinding(
    Object? value,
    String path, {
    required bool defaultInvert,
  }) {
    final axis = _map(value, path);
    final from = _optionalNumber(axis['from'], '$path.from') ?? 0;
    final to = _optionalNumber(axis['to'], '$path.to') ?? 1;
    if (from >= to) {
      throw LuaAlgorithmControllerException('$path.from must be less than to');
    }
    final step = _optionalInteger(axis['step'], '$path.step') ?? 1;
    if (step < 1) {
      throw LuaAlgorithmControllerException('$path.step must be at least 1');
    }
    return AlgorithmControllerCanvasAxisBinding(
      parameterNumber: _integer(axis['parameter'], '$path.parameter'),
      from: from,
      to: to,
      minimum: _optionalInteger(axis['minimum'], '$path.minimum'),
      maximum: _optionalInteger(axis['maximum'], '$path.maximum'),
      step: step,
      invert: _optionalBoolean(axis['invert'], '$path.invert') ?? defaultInvert,
      enabled: _optionalBoolean(axis['enabled'], '$path.enabled') ?? true,
    );
  }

  AlgorithmControllerCanvasWheelBinding _canvasWheelBinding(
    Object? value,
    String path,
  ) {
    final wheel = _map(value, path);
    final step = _optionalInteger(wheel['step'], '$path.step') ?? 1;
    if (step < 1) {
      throw LuaAlgorithmControllerException('$path.step must be at least 1');
    }
    return AlgorithmControllerCanvasWheelBinding(
      parameterNumber: _integer(wheel['parameter'], '$path.parameter'),
      minimum: _optionalInteger(wheel['minimum'], '$path.minimum'),
      maximum: _optionalInteger(wheel['maximum'], '$path.maximum'),
      step: step,
      invert: _optionalBoolean(wheel['invert'], '$path.invert') ?? false,
      enabled: _optionalBoolean(wheel['enabled'], '$path.enabled') ?? true,
      acceptPanZoom:
          _optionalBoolean(wheel['accept_pan_zoom'], '$path.accept_pan_zoom') ??
          false,
    );
  }

  AlgorithmControllerCanvasTargetSliderBinding _canvasTargetSliderBinding(
    Object? value,
    String path,
  ) {
    final slider = _map(value, path);
    final step = _optionalInteger(slider['step'], '$path.step') ?? 1;
    if (step < 1) {
      throw LuaAlgorithmControllerException('$path.step must be at least 1');
    }
    return AlgorithmControllerCanvasTargetSliderBinding(
      parameterNumber: _integer(slider['parameter'], '$path.parameter'),
      minimum: _optionalInteger(slider['minimum'], '$path.minimum'),
      maximum: _optionalInteger(slider['maximum'], '$path.maximum'),
      step: step,
      enabled: _optionalBoolean(slider['enabled'], '$path.enabled') ?? true,
    );
  }

  List<AlgorithmControllerCanvasShape> _shapes(Object? value, String path) {
    final shapes = _list(value, path);
    _shapeCount += shapes.length;
    if (_shapeCount > _maximumShapes) {
      throw const LuaAlgorithmControllerException(
        'Controller document exceeds 2048 canvas shapes',
      );
    }
    return [
      for (var index = 0; index < shapes.length; index++)
        _shape(shapes[index], '$path[$index]'),
    ];
  }

  AlgorithmControllerCanvasShape _shape(Object? value, String path) {
    final shape = _map(value, path);
    final type = _string(shape['type'], '$path.type');
    return switch (type) {
      'circle' => AlgorithmControllerCircle(
        x: _number(shape['x'], '$path.x'),
        y: _number(shape['y'], '$path.y'),
        radius: _number(shape['radius'], '$path.radius'),
        fill: _optionalString(shape['fill'], '$path.fill'),
        stroke: _optionalString(shape['stroke'], '$path.stroke'),
        strokeWidth:
            _optionalNumber(shape['stroke_width'], '$path.stroke_width') ?? 1,
      ),
      'line' => AlgorithmControllerLine(
        x1: _number(shape['x1'], '$path.x1'),
        y1: _number(shape['y1'], '$path.y1'),
        x2: _number(shape['x2'], '$path.x2'),
        y2: _number(shape['y2'], '$path.y2'),
        stroke: _optionalString(shape['stroke'], '$path.stroke') ?? 'outline',
        strokeWidth:
            _optionalNumber(shape['stroke_width'], '$path.stroke_width') ?? 1,
      ),
      'rect' => AlgorithmControllerRectangle(
        x: _number(shape['x'], '$path.x'),
        y: _number(shape['y'], '$path.y'),
        width: _number(shape['width'], '$path.width'),
        height: _number(shape['height'], '$path.height'),
        radius: _optionalNumber(shape['radius'], '$path.radius') ?? 0,
        fill: _optionalString(shape['fill'], '$path.fill'),
        stroke: _optionalString(shape['stroke'], '$path.stroke'),
        strokeWidth:
            _optionalNumber(shape['stroke_width'], '$path.stroke_width') ?? 1,
      ),
      'polyline' => _polyline(shape, path),
      _ => throw LuaAlgorithmControllerException(
        '$path has unknown canvas shape type "$type"',
      ),
    };
  }

  AlgorithmControllerPolyline _polyline(
    Map<Object, Object?> shape,
    String path,
  ) {
    final List<AlgorithmControllerCanvasPoint> points;
    if (shape['values'] != null) {
      final rawValues = _list(shape['values'], '$path.values');
      if (rawValues.length < 2 || rawValues.length > 256) {
        throw LuaAlgorithmControllerException(
          '$path.values must contain between 2 and 256 values',
        );
      }
      final xFrom = _number(shape['x_from'], '$path.x_from');
      final xTo = _number(shape['x_to'], '$path.x_to');
      final yOrigin = _number(shape['y_origin'], '$path.y_origin');
      final yDivisor = _optionalNumber(shape['y_divisor'], '$path.y_divisor');
      final yScale = _optionalNumber(shape['y_scale'], '$path.y_scale');
      if (yDivisor != null && yDivisor == 0) {
        throw LuaAlgorithmControllerException(
          '$path.y_divisor must be non-zero',
        );
      }
      final lastIndex = rawValues.length - 1;
      final xSpan = xTo - xFrom;
      points = List<AlgorithmControllerCanvasPoint>.generate(rawValues.length, (
        index,
      ) {
        final rawVal = _number(rawValues[index], '$path.values[$index]');
        final position = index / lastIndex;
        final x = xFrom + position * xSpan;
        final y = yDivisor != null
            ? yOrigin - rawVal / yDivisor
            : yOrigin + rawVal * (yScale ?? 1.0);
        return (x: x, y: y);
      }, growable: false);
    } else {
      final rawPoints = _list(shape['points'], '$path.points');
      if (rawPoints.length < 2 || rawPoints.length > 256) {
        throw LuaAlgorithmControllerException(
          '$path.points must contain between 2 and 256 points',
        );
      }
      points = <AlgorithmControllerCanvasPoint>[];
      for (var index = 0; index < rawPoints.length; index++) {
        final pointPath = '$path.points[$index]';
        final point = _map(rawPoints[index], pointPath);
        points.add((
          x: _number(point['x'], '$pointPath.x'),
          y: _number(point['y'], '$pointPath.y'),
        ));
      }
    }
    final strokeWidth =
        _optionalNumber(shape['stroke_width'], '$path.stroke_width') ?? 2;
    if (strokeWidth < 0) {
      throw LuaAlgorithmControllerException(
        '$path.stroke_width must be non-negative',
      );
    }
    final fillBaselineY = _optionalNumber(
      shape['fill_baseline_y'],
      '$path.fill_baseline_y',
    );
    return AlgorithmControllerPolyline(
      points: List.unmodifiable(points),
      stroke: _optionalString(shape['stroke'], '$path.stroke') ?? 'primary',
      strokeWidth: strokeWidth,
      fill: _optionalString(shape['fill'], '$path.fill'),
      fillBaselineY: fillBaselineY,
    );
  }

  Map<Object, Object?> _map(Object? value, String path) {
    if (value case Map<Object, Object?> map) return map;
    throw LuaAlgorithmControllerException('$path must be a table');
  }

  List<Object?> _list(Object? value, String path) {
    if (value case List<Object?> list) return list;
    throw LuaAlgorithmControllerException('$path must be an array table');
  }

  String _string(Object? value, String path) {
    if (value case String string) return string;
    throw LuaAlgorithmControllerException('$path must be a string');
  }

  String _nonEmptyString(Object? value, String path) {
    final string = _string(value, path);
    if (string.trim().isEmpty) {
      throw LuaAlgorithmControllerException('$path must be a non-empty string');
    }
    return string;
  }

  String? _optionalString(Object? value, String path) {
    if (value == null) return null;
    return _string(value, path);
  }

  String? _optionalNonEmptyString(Object? value, String path) {
    if (value == null) return null;
    return _nonEmptyString(value, path);
  }

  String? _optionalBadgeString(Object? value, String path) {
    if (value == null) return null;
    final trimmed = _nonEmptyString(value, path).trim();
    if (trimmed.runes.length > 6) {
      throw LuaAlgorithmControllerException(
        '$path must be at most 6 characters',
      );
    }
    return trimmed;
  }

  String? _optionalOrderBadgeString(Object? value, String path) {
    if (value == null) return null;
    final trimmed = _nonEmptyString(value, path).trim();
    if (trimmed.runes.length > 4) {
      throw LuaAlgorithmControllerException(
        '$path must be at most 4 characters',
      );
    }
    return trimmed;
  }

  List<int> _optionalGuardParameters(Object? value, String path) {
    if (value == null) return const [];
    final raw = _list(value, path);
    if (raw.length > 8) {
      throw LuaAlgorithmControllerException(
        '$path must contain at most 8 guard parameters',
      );
    }
    final seen = <int>{};
    final result = <int>[];
    for (var index = 0; index < raw.length; index++) {
      final parameter = _integer(raw[index], '$path[$index]');
      if (!seen.add(parameter)) {
        throw LuaAlgorithmControllerException(
          '$path[$index] duplicates guard parameter $parameter',
        );
      }
      result.add(parameter);
    }
    return List.unmodifiable(result);
  }

  int _integer(Object? value, String path) {
    if (value case int integer) return integer;
    throw LuaAlgorithmControllerException('$path must be an integer');
  }

  int? _optionalInteger(Object? value, String path) {
    if (value == null) return null;
    return _integer(value, path);
  }

  double _number(Object? value, String path) {
    if (value case num number when number.isFinite) return number.toDouble();
    throw LuaAlgorithmControllerException('$path must be a finite number');
  }

  double? _optionalNumber(Object? value, String path) {
    if (value == null) return null;
    return _number(value, path);
  }

  bool? _optionalBoolean(Object? value, String path) {
    if (value == null) return null;
    if (value case bool boolean) return boolean;
    throw LuaAlgorithmControllerException('$path must be a boolean');
  }
}
