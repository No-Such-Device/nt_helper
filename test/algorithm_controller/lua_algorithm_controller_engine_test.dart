import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nt_helper/algorithm_controller/algorithm_controller.dart';
import 'package:nt_helper/algorithm_controller/lua_algorithm_controller_engine.dart';
import 'package:nt_helper/cubit/disting_cubit.dart';
import 'package:nt_helper/domain/disting_nt_sysex.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const engine = LuaAlgorithmControllerEngine();

  test('evaluates generic UI primitives from the latest slot snapshot', () {
    const source = r'''
return {
  version = 1,
  title = algorithm.name,
  root = ui.column {
    children = {
      ui.text { text = "Steps " .. nt.parameter("1:Steps").value },
      ui.slider {
        label = "Steps",
        parameter = nt.parameter("1:Steps").number
      }
    }
  }
}
''';

    final firstDocument = engine.evaluate(
      source: source,
      slot: _euclideanSlot(steps: 16),
      slotIndex: 2,
      units: const [],
    );
    final secondDocument = engine.evaluate(
      source: source,
      slot: _euclideanSlot(steps: 11),
      slotIndex: 2,
      units: const [],
    );

    expect(firstDocument.title, 'Euclidean Patterns');
    final firstRoot = firstDocument.root as AlgorithmControllerColumn;
    final secondRoot = secondDocument.root as AlgorithmControllerColumn;
    expect(
      (firstRoot.children.first as AlgorithmControllerText).text,
      'Steps 16',
    );
    expect(
      (secondRoot.children.first as AlgorithmControllerText).text,
      'Steps 11',
    );
    expect(
      (firstRoot.children.last as AlgorithmControllerSlider).parameterNumber,
      2,
    );
  });

  test('parses an enum-backed choice control', () {
    const source = r'''
return {
  version = 1,
  title = "Choice",
  root = ui.choice {
    label = "Mode",
    parameter = nt.parameter("1:Enable").number
  }
}
''';

    final document = engine.evaluate(
      source: source,
      slot: _euclideanSlot(),
      slotIndex: 2,
      units: const [],
    );

    final choice = document.root as AlgorithmControllerChoice;
    expect(choice.label, 'Mode');
    expect(choice.parameterNumber, 1);
  });

  test('parses optional boolean initially_expanded on ui.section', () {
    const source = r'''
return {
  version = 1,
  title = "Sections",
  root = ui.column {
    children = {
      ui.section {
        title = "First",
        initially_expanded = true,
        children = { ui.text { text = "One" } }
      },
      ui.section {
        title = "Second",
        initially_expanded = false,
        children = { ui.text { text = "Two" } }
      },
      ui.section {
        title = "Default",
        children = { ui.text { text = "Three" } }
      }
    }
  }
}
''';

    final document = engine.evaluate(
      source: source,
      slot: _euclideanSlot(),
      slotIndex: 2,
      units: const [],
    );

    final column = document.root as AlgorithmControllerColumn;
    final sections = column.children
        .cast<AlgorithmControllerSection>()
        .toList();
    expect(sections[0].initiallyExpanded, isTrue);
    expect(sections[1].initiallyExpanded, isFalse);
    expect(sections[2].initiallyExpanded, isNull);

    for (final invalid in ['"yes"', '1', '{}']) {
      expect(
        () => engine.evaluate(
          source:
              '''
return {
  version = 1,
  title = "Bad section",
  root = ui.section {
    title = "Invalid",
    initially_expanded = $invalid,
    children = { ui.text { text = "Oops" } }
  }
}
''',
          slot: _euclideanSlot(),
          slotIndex: 2,
          units: const [],
        ),
        throwsA(
          isA<LuaAlgorithmControllerException>().having(
            (e) => e.message,
            'message',
            contains('initially_expanded must be a boolean'),
          ),
        ),
      );
    }
  });

  test('looks up live parameters by number from a named page', () {
    const source = r'''
local page = nt.page("Patterns")
local first = nt.parameter_by_number(page.parameters[1])
local second = nt.parameter_by_number(page.parameters[2])
return {
  version = 1,
  title = "Page",
  root = ui.text {
    text = first.name .. "|" .. second.name .. "=" .. second.value
  }
}
''';

    final firstDocument = engine.evaluate(
      source: source,
      slot: _euclideanSlot(steps: 16),
      slotIndex: 2,
      units: const [],
    );
    final secondDocument = engine.evaluate(
      source: source,
      slot: _euclideanSlot(steps: 11),
      slotIndex: 2,
      units: const [],
    );

    expect(
      (firstDocument.root as AlgorithmControllerText).text,
      '1:Enable|1:Steps=16',
    );
    expect(
      (secondDocument.root as AlgorithmControllerText).text,
      '1:Enable|1:Steps=11',
    );
  });

  test('exposes I/O flags for read-only previews', () {
    const source = r'''
local steps = nt.parameter("1:Steps")
return {
  version = 1,
  title = "I/O metadata",
  root = ui.text { text = tostring(steps.io_flags) }
}
''';

    final document = engine.evaluate(
      source: source,
      slot: _slotWithIoParameter(),
      slotIndex: 2,
      units: const [],
    );

    expect((document.root as AlgorithmControllerText).text, '5');
  });

  test('rejects controls bound to any I/O parameter', () {
    const source = r'''
return {
  version = 1,
  title = "I/O control",
  root = ui.slider {
    label = "Forbidden routing",
    parameter = nt.parameter("1:Steps").number
  }
}
''';

    expect(
      () => engine.evaluate(
        source: source,
        slot: _slotWithIoParameter(),
        slotIndex: 2,
        units: const [],
      ),
      throwsA(
        isA<LuaAlgorithmControllerException>().having(
          (error) => error.message,
          'message',
          contains('cannot bind I/O parameter 2 (1:Steps)'),
        ),
      ),
    );
  });

  test('selects repeated named pages by occurrence', () {
    const source = r'''
local page = nt.page("Patterns", 2)
return {
  version = 1,
  title = "Page occurrence",
  root = ui.text {
    text = nt.parameter_by_number(page.parameters[1]).name
  }
}
''';
    final slot = _euclideanSlot();
    final repeatedPagesSlot = slot.copyWith(
      pages: ParameterPages(
        algorithmIndex: slot.algorithm.algorithmIndex,
        pages: [
          ...slot.pages.pages,
          ParameterPage(name: 'Patterns', parameters: const [2]),
        ],
      ),
    );

    final document = engine.evaluate(
      source: source,
      slot: repeatedPagesSlot,
      slotIndex: 2,
      units: const [],
    );

    expect((document.root as AlgorithmControllerText).text, '1:Steps');
  });

  test('parses a parameter-bound XY pad', () {
    const source = r'''
return {
  version = 1,
  title = "XY",
  root = ui.xy_pad {
    label = "Position",
    x_label = "Horizontal",
    y_label = "Vertical",
    x_parameter = nt.parameter("1:Steps").number,
    y_parameter = nt.parameter("1:Pulses").number,
    aspect_ratio = 1.5,
    invert_y = false,
    enabled = false
  }
}
''';

    final document = engine.evaluate(
      source: source,
      slot: _euclideanSlot(),
      slotIndex: 2,
      units: const [],
    );

    final pad = document.root as AlgorithmControllerXYPad;
    expect(pad.label, 'Position');
    expect(pad.xLabel, 'Horizontal');
    expect(pad.yLabel, 'Vertical');
    expect(pad.xParameterNumber, 2);
    expect(pad.yParameterNumber, 3);
    expect(pad.aspectRatio, 1.5);
    expect(pad.invertY, isFalse);
    expect(pad.enabled, isFalse);
  });

  test('parses a piano note mask with unique pitch classes', () {
    const source = r'''
return {
  version = 1,
  title = "Notes",
  root = ui.note_mask {
    label = "Allowed notes",
    layout = "piano",
    enabled = false,
    notes = {
      { label = "C", parameter = 10, pitch_class = 0 },
      { label = "F sharp", parameter = 16, pitch_class = 6 },
      { label = "B", parameter = 21, pitch_class = 11 }
    }
  }
}
''';

    final document = engine.evaluate(
      source: source,
      slot: _euclideanSlot(),
      slotIndex: 2,
      units: const [],
    );

    final noteMask = document.root as AlgorithmControllerNoteMask;
    expect(noteMask.label, 'Allowed notes');
    expect(noteMask.layout, AlgorithmControllerNoteMaskLayout.piano);
    expect(noteMask.enabled, isFalse);
    expect(noteMask.notes, hasLength(3));
    expect(noteMask.notes.map((note) => note.label), ['C', 'F sharp', 'B']);
    expect(noteMask.notes.map((note) => note.parameterNumber), [10, 16, 21]);
    expect(noteMask.notes.map((note) => note.pitchClass), [0, 6, 11]);
  });

  test('parses a degree note mask without pitch classes', () {
    const source = r'''
return {
  version = 1,
  title = "Degrees",
  root = ui.note_mask {
    label = "Scale degrees",
    layout = "degrees",
    notes = {
      { label = "1", parameter = 10 },
      { label = "2", parameter = 11 }
    }
  }
}
''';

    final document = engine.evaluate(
      source: source,
      slot: _euclideanSlot(),
      slotIndex: 2,
      units: const [],
    );

    final noteMask = document.root as AlgorithmControllerNoteMask;
    expect(noteMask.layout, AlgorithmControllerNoteMaskLayout.degrees);
    expect(noteMask.enabled, isTrue);
    expect(noteMask.notes.map((note) => note.pitchClass), [null, null]);
  });

  test('rejects invalid piano note-mask pitch classes', () {
    for (final invalidNotes in [
      '{ label = "Missing", parameter = 1 }',
      '{ label = "Low", parameter = 1, pitch_class = -1 }',
      '{ label = "High", parameter = 1, pitch_class = 12 }',
      '{ label = "C", parameter = 1, pitch_class = 0 }, '
          '{ label = "C again", parameter = 2, pitch_class = 0 }',
    ]) {
      final source =
          '''
return {
  version = 1,
  title = "Invalid",
  root = ui.note_mask {
    label = "Notes",
    layout = "piano",
    notes = { $invalidNotes }
  }
}
''';

      expect(
        () => engine.evaluate(
          source: source,
          slot: _euclideanSlot(),
          slotIndex: 2,
          units: const [],
        ),
        throwsA(isA<LuaAlgorithmControllerException>()),
      );
    }
  });

  test('rejects unsupported note-mask layouts', () {
    const source = r'''
return {
  version = 1,
  title = "Invalid",
  root = ui.note_mask {
    label = "Notes",
    layout = "chromatic",
    notes = {}
  }
}
''';

    expect(
      () => engine.evaluate(
        source: source,
        slot: _euclideanSlot(),
        slotIndex: 2,
        units: const [],
      ),
      throwsA(
        isA<LuaAlgorithmControllerException>().having(
          (error) => error.message,
          'message',
          contains('must be "piano" or "degrees"'),
        ),
      ),
    );
  });

  test('rejects pitch classes in a degree note mask', () {
    const source = r'''
return {
  version = 1,
  title = "Invalid",
  root = ui.note_mask {
    label = "Degrees",
    layout = "degrees",
    notes = {
      { label = "1", parameter = 1, pitch_class = 0 }
    }
  }
}
''';

    expect(
      () => engine.evaluate(
        source: source,
        slot: _euclideanSlot(),
        slotIndex: 2,
        units: const [],
      ),
      throwsA(
        isA<LuaAlgorithmControllerException>().having(
          (error) => error.message,
          'message',
          contains('must be omitted'),
        ),
      ),
    );
  });

  test('rejects duplicate parameter bindings in a note mask', () {
    const source = r'''
return {
  version = 1,
  title = "Invalid",
  root = ui.note_mask {
    label = "Degrees",
    layout = "degrees",
    notes = {
      { label = "1", parameter = 7 },
      { label = "2", parameter = 7 }
    }
  }
}
''';

    expect(
      () => engine.evaluate(
        source: source,
        slot: _euclideanSlot(),
        slotIndex: 2,
        units: const [],
      ),
      throwsA(
        isA<LuaAlgorithmControllerException>().having(
          (error) => error.message,
          'message',
          contains('duplicates parameter 7'),
        ),
      ),
    );
  });

  test('rejects note masks with more than 128 notes', () {
    final notes = List.generate(
      129,
      (index) => '{ label = "$index", parameter = $index }',
    ).join(',');
    final source =
        '''
return {
  version = 1,
  title = "Too many",
  root = ui.note_mask {
    label = "Degrees",
    layout = "degrees",
    notes = { $notes }
  }
}
''';

    expect(
      () => engine.evaluate(
        source: source,
        slot: _euclideanSlot(),
        slotIndex: 2,
        units: const [],
      ),
      throwsA(
        isA<LuaAlgorithmControllerException>().having(
          (error) => error.message,
          'message',
          contains('at most 128 notes'),
        ),
      ),
    );
  });

  test('parses a repeatable parameter pulse action', () {
    const source = r'''
return {
  version = 1,
  title = "Pulse",
  root = ui.button {
    label = "Trigger",
    action = {
      type = "pulse_parameter",
      parameter = nt.parameter("1:Enable").number,
      off_value = 2,
      on_value = 7,
      duration_ms = 75
    }
  }
}
''';

    final document = engine.evaluate(
      source: source,
      slot: _euclideanSlot(),
      slotIndex: 2,
      units: const [],
    );

    final action = (document.root as AlgorithmControllerButton).action;
    expect(action.type, AlgorithmControllerActionType.pulseParameter);
    expect(action.parameterNumber, 1);
    expect(action.offValue, 2);
    expect(action.onValue, 7);
    expect(action.durationMs, 75);
  });

  test('matches snapshot values and strings by hardware parameter number', () {
    const source = r'''
local steps = nt.parameter("1:Steps")
return {
  version = 1,
  title = "Numbered snapshot",
  root = ui.text {
    text = steps.value .. "|" .. steps.display_value
  }
}
''';
    final slot = _euclideanSlot(steps: 11);
    final shuffled = slot.copyWith(
      values: slot.values.reversed.toList(),
      enums: slot.enums.reversed.toList(),
      valueStrings: [
        for (final valueString in slot.valueStrings.reversed)
          valueString.parameterNumber == 2
              ? ParameterValueString(
                  algorithmIndex: 2,
                  parameterNumber: 2,
                  value: 'eleven steps',
                )
              : valueString,
      ],
    );

    final document = engine.evaluate(
      source: source,
      slot: shuffled,
      slotIndex: 2,
      units: const [],
    );

    expect((document.root as AlgorithmControllerText).text, '11|eleven steps');
  });

  test('does not expose filesystem and process libraries to controllers', () {
    const source = r'''
return {
  version = 1,
  title = "Unsafe",
  root = ui.text { text = tostring(os) }
}
''';

    final document = engine.evaluate(
      source: source,
      slot: _euclideanSlot(),
      slotIndex: 0,
      units: const [],
    );
    expect((document.root as AlgorithmControllerText).text, 'nil');
  }, tags: ['regression']);

  test('rejects unknown UI primitives', () {
    const source = r'''
return {
  version = 1,
  title = "Unknown",
  root = { type = "native_flutter_widget" }
}
''';

    expect(
      () => engine.evaluate(
        source: source,
        slot: _euclideanSlot(),
        slotIndex: 0,
        units: const [],
      ),
      throwsA(
        isA<LuaAlgorithmControllerException>().having(
          (error) => error.message,
          'message',
          contains('unknown UI node type'),
        ),
      ),
    );
  });

  test(
    'bundled Euclidean controller builds controls and canvas shapes',
    () async {
      final source = await rootBundle.loadString(
        'assets/algorithm_controllers/euclidean_patterns.lua',
      );

      final document = engine.evaluate(
        source: source,
        slot: _euclideanSlot(channelCount: 2),
        slotIndex: 2,
        units: const [],
      );

      final root = document.root as AlgorithmControllerColumn;
      final channelColumn = root.children.last as AlgorithmControllerColumn;
      expect(document.title, 'Euclidean Patterns');
      expect(channelColumn.children, hasLength(2));

      final firstChannel =
          channelColumn.children.first as AlgorithmControllerSection;
      expect(firstChannel.title, 'Channel 1');
      expect(
        firstChannel.children.whereType<AlgorithmControllerSlider>(),
        hasLength(3),
      );
      final canvas = firstChannel.children
          .whereType<AlgorithmControllerCanvas>()
          .single;
      expect(
        canvas.shapes.whereType<AlgorithmControllerCircle>(),
        hasLength(16),
      );
      expect(canvas.targets, isEmpty);
      expect(canvas.isInteractive, isFalse);
    },
  );

  group('canvas opt-in input targets', () {
    test('parses circle and rect targets with axes, wheel, and options', () {
      const source = r'''
return {
  version = 1,
  title = "Interactive canvas",
  root = ui.canvas {
    semantics_label = "Synthetic interactive surface",
    aspect_ratio = 3,
    drag_threshold = 6.5,
    cycle_overlapping_selection = true,
    shapes = {
      ui.circle { x = 0.5, y = 0.5, radius = 0.05, fill = "primary" }
    },
    targets = {
      {
        id = "handle-1",
        label = "Handle 1",
        shape = "circle",
        x = 0.5,
        y = 0.5,
        radius = 0.06,
        selectable = true,
        order = 2,
        x_axis = {
          parameter = nt.parameter("1:Steps").number,
          from = 0.1,
          to = 0.9,
          minimum = 2,
          maximum = 24,
          step = 2
        },
        y_axis = {
          parameter = nt.parameter("1:Pulses").number,
          from = 0.15,
          to = 0.85,
          invert = false
        },
        wheel = {
          parameter = nt.parameter("1:Rotation").number,
          minimum = 0,
          maximum = 16,
          step = 2,
          invert = true
        }
      },
      {
        id = "fader-1",
        label = "Fader 1",
        shape = "rect",
        x = 0.1,
        y = 0.2,
        width = 0.12,
        height = 0.6,
        enabled = false,
        y_axis = {
          parameter = nt.parameter("1:Pulses").number
        }
      }
    }
  }
}
''';

      final document = engine.evaluate(
        source: source,
        slot: _euclideanSlot(),
        slotIndex: 2,
        units: const [],
      );

      final canvas = document.root as AlgorithmControllerCanvas;
      expect(canvas.isInteractive, isTrue);
      expect(canvas.dragThreshold, 6.5);
      expect(canvas.cycleOverlappingSelection, isTrue);
      expect(canvas.dimOtherTargetsOnDrag, isFalse);
      expect(canvas.showReadout, isFalse);
      expect(canvas.idleReadout, isNull);
      expect(canvas.targets, hasLength(2));

      final circleTarget = canvas.targets[0];
      expect(circleTarget.badge, isNull);
      expect(circleTarget.detailParameterNumber, isNull);
      expect(circleTarget.guardParameterNumbers, isEmpty);
      expect(circleTarget.id, 'handle-1');
      expect(circleTarget.label, 'Handle 1');
      expect(
        circleTarget.hitArea,
        const AlgorithmControllerCanvasCircleHitArea(
          x: 0.5,
          y: 0.5,
          radius: 0.06,
        ),
      );
      expect(circleTarget.selectable, isTrue);
      expect(circleTarget.order, 2);
      expect(circleTarget.enabled, isTrue);
      expect(
        circleTarget.xAxis,
        const AlgorithmControllerCanvasAxisBinding(
          parameterNumber: 2,
          from: 0.1,
          to: 0.9,
          minimum: 2,
          maximum: 24,
          step: 2,
          invert: false,
          enabled: true,
        ),
      );
      expect(
        circleTarget.yAxis,
        const AlgorithmControllerCanvasAxisBinding(
          parameterNumber: 3,
          from: 0.15,
          to: 0.85,
          invert: false,
          enabled: true,
        ),
      );
      expect(
        circleTarget.wheel,
        const AlgorithmControllerCanvasWheelBinding(
          parameterNumber: 4,
          minimum: 0,
          maximum: 16,
          step: 2,
          invert: true,
          enabled: true,
          acceptPanZoom: false,
        ),
      );

      final rectTarget = canvas.targets[1];
      expect(rectTarget.id, 'fader-1');
      expect(
        rectTarget.hitArea,
        const AlgorithmControllerCanvasRectHitArea(
          x: 0.1,
          y: 0.2,
          width: 0.12,
          height: 0.6,
        ),
      );
      expect(rectTarget.enabled, isFalse);
      expect(rectTarget.selectable, isFalse);
      expect(rectTarget.yAxis?.invert, isTrue);
      expect(rectTarget.xAxis, isNull);
      expect(rectTarget.wheel, isNull);
    });

    test('parses optional accept_pan_zoom on canvas wheel bindings', () {
      const source = r'''
return {
  version = 1,
  title = "PanZoom Wheel Opt-In",
  root = ui.canvas {
    semantics_label = "Opt-in wheel canvas",
    shapes = {},
    targets = {
      {
        id = "q-handle",
        label = "Q Handle",
        shape = "circle",
        x = 0.5,
        y = 0.5,
        radius = 0.08,
        wheel = {
          parameter = nt.parameter("1:Rotation").number,
          step = 1,
          accept_pan_zoom = true
        }
      }
    }
  }
}
''';
      final document = engine.evaluate(
        source: source,
        slot: _euclideanSlot(),
        slotIndex: 2,
        units: const [],
      );
      final canvas = document.root as AlgorithmControllerCanvas;
      expect(
        canvas.targets.single.wheel,
        const AlgorithmControllerCanvasWheelBinding(
          parameterNumber: 4,
          step: 1,
          invert: false,
          enabled: true,
          acceptPanZoom: true,
        ),
      );
    });

    test(
      'legacy canvas without targets stays non-interactive with defaults',
      () {
        const source = r'''
return {
  version = 1,
  title = "Legacy canvas",
  root = ui.canvas {
    semantics_label = "Paint only",
    shapes = {
      ui.rect { x = 0, y = 0, width = 1, height = 1, fill = "surface" }
    }
  }
}
''';

        final document = engine.evaluate(
          source: source,
          slot: _euclideanSlot(),
          slotIndex: 2,
          units: const [],
        );

        final canvas = document.root as AlgorithmControllerCanvas;
        expect(canvas.targets, isEmpty);
        expect(canvas.isInteractive, isFalse);
        expect(canvas.dragThreshold, 4);
        expect(canvas.cycleOverlappingSelection, isFalse);
      },
    );

    test('rejects invalid canvas target descriptors', () {
      final invalidCases = <({String name, String canvasBody, String error})>[
        (
          name: 'negative drag threshold',
          canvasBody: 'drag_threshold = -1, targets = {}',
          error: 'drag_threshold must be non-negative',
        ),
        (
          name: 'non-array targets',
          canvasBody: 'targets = { id = "not-a-list" }',
          error: 'must be an array table',
        ),
        (
          name: 'empty target id',
          canvasBody: 'targets = { { id = "  ", label = "A", shape = "circle", x = 0.5, y = 0.5, radius = 0.1 } }',
          error: 'must be a non-empty string',
        ),
        (
          name: 'duplicate target id',
          canvasBody:
              'targets = { '
              '{ id = "dup", label = "A", shape = "circle", x = 0.2, y = 0.5, radius = 0.1 }, '
              '{ id = "dup", label = "B", shape = "circle", x = 0.8, y = 0.5, radius = 0.1 } '
              '}',
          error: 'duplicates target "dup"',
        ),
        (
          name: 'missing label',
          canvasBody: 'targets = { { id = "a", shape = "circle", x = 0.5, y = 0.5, radius = 0.1 } }',
          error: '.label must be a string',
        ),
        (
          name: 'unknown shape',
          canvasBody: 'targets = { { id = "a", label = "A", shape = "triangle", x = 0.5, y = 0.5 } }',
          error: 'must be "circle" or "rect"',
        ),
        (
          name: 'non-positive circle radius',
          canvasBody: 'targets = { { id = "a", label = "A", shape = "circle", x = 0.5, y = 0.5, radius = 0 } }',
          error: 'radius must be positive',
        ),
        (
          name: 'non-positive rect width',
          canvasBody: 'targets = { { id = "a", label = "A", shape = "rect", x = 0.1, y = 0.1, width = 0, height = 0.5 } }',
          error: 'width must be positive',
        ),
        (
          name: 'non-positive rect height',
          canvasBody: 'targets = { { id = "a", label = "A", shape = "rect", x = 0.1, y = 0.1, width = 0.2, height = -0.1 } }',
          error: 'height must be positive',
        ),
        (
          name: 'inverted from/to bounds on axis',
          canvasBody:
              'targets = { { id = "a", label = "A", shape = "circle", x = 0.5, y = 0.5, radius = 0.1, '
              'x_axis = { parameter = 2, from = 0.8, to = 0.2 } } }',
          error: 'from must be less than to',
        ),
        (
          name: 'non-positive axis step',
          canvasBody:
              'targets = { { id = "a", label = "A", shape = "circle", x = 0.5, y = 0.5, radius = 0.1, '
              'x_axis = { parameter = 2, step = 0 } } }',
          error: 'step must be at least 1',
        ),
        (
          name: 'non-positive wheel step',
          canvasBody:
              'targets = { { id = "a", label = "A", shape = "circle", x = 0.5, y = 0.5, radius = 0.1, '
              'wheel = { parameter = 2, step = 0 } } }',
          error: 'step must be at least 1',
        ),
      ];

      for (final testCase in invalidCases) {
        final source =
            '''
return {
  version = 1,
  title = "Invalid canvas",
  root = ui.canvas {
    semantics_label = "Invalid",
    shapes = {},
    ${testCase.canvasBody}
  }
}
''';
        expect(
          () => engine.evaluate(
            source: source,
            slot: _euclideanSlot(),
            slotIndex: 2,
            units: const [],
          ),
          throwsA(
            isA<LuaAlgorithmControllerException>().having(
              (error) => error.message,
              'message',
              contains(testCase.error),
            ),
          ),
          reason: testCase.name,
        );
      }
    });

    test('rejects canvas targets bound to I/O parameters', () {
      for (final binding in [
        'x_axis = { parameter = 2 }',
        'y_axis = { parameter = 2 }',
        'wheel = { parameter = 2 }',
      ]) {
        final source =
            '''
return {
  version = 1,
  title = "I/O canvas",
  root = ui.canvas {
    semantics_label = "Forbidden",
    shapes = {},
    targets = {
      {
        id = "io",
        label = "I/O target",
        shape = "circle",
        x = 0.5,
        y = 0.5,
        radius = 0.1,
        $binding
      }
    }
  }
}
''';

        expect(
          () => engine.evaluate(
            source: source,
            slot: _slotWithIoParameter(),
            slotIndex: 2,
            units: const [],
          ),
          throwsA(
            isA<LuaAlgorithmControllerException>().having(
              (error) => error.message,
              'message',
              contains('cannot bind I/O parameter 2 (1:Steps)'),
            ),
          ),
          reason: binding,
        );
      }
    });

    test('parses and validates opt-in badge, readout, detail, and guard parameters', () {
      const validSource = r'''
return {
  version = 1,
  title = "Badge readout canvas",
  root = ui.canvas {
    semantics_label = "Badge canvas",
    dim_other_targets_on_drag = true,
    preserve_grab_offset = true,
    show_readout = true,
    idle_readout = "Select a numbered band",
    shapes = {},
    targets = {
      {
        id = "b1",
        label = "Channel 1 · Band 1",
        badge = "1",
        detail_parameter = 1,
        guard_parameters = { 1, 2 },
        shape = "circle",
        x = 0.5,
        y = 0.5,
        radius = 0.08,
        selectable = true,
        order = 1,
        x_axis = { parameter = 3 }
      }
    }
  }
}
''';
      final doc = engine.evaluate(
        source: validSource,
        slot: _euclideanSlot(),
        slotIndex: 2,
        units: const [],
      );
      expect(doc.headerTopSpacing, 0);
      final canvas = doc.root as AlgorithmControllerCanvas;
      expect(canvas.dimOtherTargetsOnDrag, isTrue);
      expect(canvas.preserveGrabOffset, isTrue);
      expect(canvas.showReadout, isTrue);
      expect(canvas.idleReadout, 'Select a numbered band');
      expect(canvas.targets.single.badge, '1');
      expect(canvas.targets.single.detailParameterNumber, 1);
      expect(canvas.targets.single.guardParameterNumbers, [1, 2]);

      const spacedSource = r'''
return {
  version = 1,
  title = "Spaced document",
  header_top_spacing = 16,
  root = ui.column { children = {} }
}
''';
      final spacedDoc = engine.evaluate(
        source: spacedSource,
        slot: _euclideanSlot(),
        slotIndex: 2,
        units: const [],
      );
      expect(spacedDoc.headerTopSpacing, 16);

      for (final badSpacing in const ['-1', '"16"']) {
        expect(
          () => engine.evaluate(
            source:
                '''
return {
  version = 1,
  title = "Invalid spacing",
  header_top_spacing = $badSpacing,
  root = ui.column { children = {} }
}
''',
            slot: _euclideanSlot(),
            slotIndex: 2,
            units: const [],
          ),
          throwsA(isA<LuaAlgorithmControllerException>()),
          reason: 'header_top_spacing = $badSpacing must be rejected',
        );
      }

      const invalidCases = [
        (
          name: 'non-boolean preserve_grab_offset',
          canvasExtra: 'preserve_grab_offset = "yes",',
          targetExtra: '',
        ),
        (
          name: 'blank idle_readout',
          canvasExtra: 'idle_readout = "   ",',
          targetExtra: '',
        ),
        (name: 'blank badge', canvasExtra: '', targetExtra: 'badge = "  ",'),
        (
          name: 'overlong badge',
          canvasExtra: '',
          targetExtra: 'badge = "1234567",',
        ),
        (
          name: 'non-int detail_parameter',
          canvasExtra: '',
          targetExtra: 'detail_parameter = "Peak",',
        ),
        (
          name: 'duplicate guard_parameters',
          canvasExtra: '',
          targetExtra: 'guard_parameters = { 1, 1 },',
        ),
        (
          name: 'too many guard_parameters',
          canvasExtra: '',
          targetExtra: 'guard_parameters = { 1, 2, 3, 4, 5, 6, 7, 8, 9 },',
        ),
      ];

      for (final invalid in invalidCases) {
        final badSource =
            '''
return {
  version = 1,
  title = "Invalid opt-in",
  root = ui.canvas {
    semantics_label = "Bad",
    ${invalid.canvasExtra}
    shapes = {},
    targets = {
      {
        id = "b1",
        label = "Band 1",
        ${invalid.targetExtra}
        shape = "circle",
        x = 0.5,
        y = 0.5,
        radius = 0.08
      }
    }
  }
}
''';
        expect(
          () => engine.evaluate(
            source: badSource,
            slot: _euclideanSlot(),
            slotIndex: 2,
            units: const [],
          ),
          throwsA(isA<LuaAlgorithmControllerException>()),
          reason: invalid.name,
        );
      }
    });

    test('parses and validates opt-in readout_top_spacing, choice_rail, and choice_parameter (including I/O rejection)', () {
      const validSource = r'''
return {
  version = 1,
  title = "Choice rail canvas",
  root = ui.canvas {
    semantics_label = "EQ canvas",
    show_readout = true,
    readout_top_spacing = 16,
    choice_rail = {
      label = "Type",
      idle_label = "Select a band · Type",
      families = {
        {
          label = "Low cut",
          tone = "low_cut",
          options = {
            { id = "hp1", label = "High pass · 1st order", match = "High pass (1st)", glyph = "high_pass_1st", order_badge = "1" },
            { id = "hp2", label = "High pass · 2nd order", match = "High pass (2nd)", glyph = "high_pass_2nd", order_badge = "2" }
          }
        },
        {
          label = "Shape",
          tone = "shape",
          options = {
            { id = "ls", label = "Low shelf", match = "Low shelf", glyph = "low_shelf" },
            { id = "pk", label = "Peak", match = "Peak", glyph = "peak" },
            { id = "hs", label = "High shelf", match = "High shelf", glyph = "high_shelf" }
          }
        },
        {
          label = "High cut",
          tone = "high_cut",
          options = {
            { id = "lp1", label = "Low pass · 1st order", match = "Low pass (1st)", glyph = "low_pass_1st", order_badge = "1" },
            { id = "lp2", label = "Low pass · 2nd order", match = "Low pass (2nd)", glyph = "low_pass_2nd", order_badge = "2" }
          }
        }
      }
    },
    shapes = {},
    targets = {
      {
        id = "b1",
        label = "Band 1",
        badge = "1",
        choice_parameter = 1,
        shape = "circle",
        x = 0.5,
        y = 0.5,
        radius = 0.08,
        selectable = true
      }
    }
  }
}
''';
      final doc = engine.evaluate(
        source: validSource,
        slot: _euclideanSlot(),
        slotIndex: 2,
        units: const [],
      );
      final canvas = doc.root as AlgorithmControllerCanvas;
      expect(canvas.readoutTopSpacing, 16);
      expect(canvas.choiceRail, isNotNull);
      expect(canvas.choiceRail!.label, 'Type');
      expect(canvas.choiceRail!.idleLabel, 'Select a band · Type');
      expect(canvas.choiceRail!.families.map((f) => f.label), [
        'Low cut',
        'Shape',
        'High cut',
      ]);
      expect(
        canvas.choiceRail!.families
            .expand((f) => f.options)
            .map((o) => o.id)
            .toList(),
        ['hp1', 'hp2', 'ls', 'pk', 'hs', 'lp1', 'lp2'],
      );
      expect(canvas.targets.single.choiceParameterNumber, 1);

      // I/O parameter on choice_parameter must be rejected.
      final ioChoiceSource = validSource.replaceFirst(
        'choice_parameter = 1,',
        'choice_parameter = 2,',
      );
      expect(
        () => engine.evaluate(
          source: ioChoiceSource,
          slot: _slotWithIoParameter(),
          slotIndex: 2,
          units: const [],
        ),
        throwsA(
          isA<LuaAlgorithmControllerException>().having(
            (e) => e.message,
            'message',
            contains('cannot bind I/O parameter 2'),
          ),
        ),
      );

      // Invalid readout_top_spacing / choice_rail configurations must be rejected.
      for (final bad in [
        validSource.replaceFirst(
          'readout_top_spacing = 16,',
          'readout_top_spacing = -4,',
        ),
        validSource.replaceFirst('tone = "low_cut",', 'tone = "unknown",'),
        validSource.replaceFirst('glyph = "peak"', 'glyph = "notch"'),
        validSource.replaceFirst('order_badge = "1"', 'order_badge = "12345"'),
        validSource.replaceFirst('id = "hp2",', 'id = "hp1",'),
        validSource.replaceFirst(
          'choice_parameter = 1,',
          'choice_parameter = "Type",',
        ),
      ]) {
        expect(
          () => engine.evaluate(
            source: bad,
            slot: _euclideanSlot(),
            slotIndex: 2,
            units: const [],
          ),
          throwsA(isA<LuaAlgorithmControllerException>()),
        );
      }
    });

    test(
      'parses opt-in ui.polyline and plot_frame and rejects invalid values',
      () {
        const validSource = '''
return {
  version = 1,
  title = "Scientific Plot",
  root = ui.canvas {
    semantics_label = "Scientific EQ plot",
    aspect_ratio = 3.0,
    plot_frame = {
      style = "scientific",
      x_ticks = {
        { position = 0.04, label = "0%", priority = 0 },
        { position = 0.50, label = "50%", priority = 1 },
        { position = 0.96, label = "100%", priority = 0 }
      },
      y_ticks = {
        { position = 0.1666667, label = "+12 dB", priority = 0 },
        { position = 0.5, label = "0 dB", priority = 0, emphasized = true },
        { position = 0.8333333, label = "-12 dB", priority = 0 }
      }
    },
    shapes = {
      ui.polyline {
        points = {
          { x = 0.04, y = 0.5 },
          { x = 0.50, y = 0.25 },
          { x = 0.96, y = 0.5 }
        },
        stroke = "plot_trace",
        stroke_width = 2.2,
        fill = "plot_fill",
        fill_baseline_y = 0.5
      }
    }
  }
}
''';
        final doc = engine.evaluate(
          source: validSource,
          slot: _euclideanSlot(),
          slotIndex: 2,
          units: const [],
        );
        final canvas = doc.root as AlgorithmControllerCanvas;
        expect(canvas.plotFrame, isNotNull);
        expect(
          canvas.plotFrame!.style,
          AlgorithmControllerCanvasPlotStyle.scientific,
        );
        expect(canvas.plotFrame!.xTicks.map((t) => t.label), [
          '0%',
          '50%',
          '100%',
        ]);
        expect(canvas.plotFrame!.yTicks.map((t) => t.label), [
          '+12 dB',
          '0 dB',
          '-12 dB',
        ]);
        expect(canvas.plotFrame!.yTicks[1].emphasized, isTrue);

        final poly = canvas.shapes.single as AlgorithmControllerPolyline;
        expect(poly.points, hasLength(3));
        expect(poly.stroke, 'plot_trace');
        expect(poly.strokeWidth, 2.2);
        expect(poly.fill, 'plot_fill');
        expect(poly.fillBaselineY, 0.5);

        for (final bad in [
          validSource.replaceFirst('style = "scientific",', 'style = "polar",'),
          validSource.replaceFirst('position = 0.04,', 'position = -0.1,'),
          validSource.replaceFirst('position = 0.96,', 'position = 1.2,'),
          validSource.replaceFirst('label = "0%",', 'label = "   ",'),
          validSource.replaceFirst('priority = 1', 'priority = -1'),
          validSource.replaceFirst('stroke_width = 2.2,', 'stroke_width = -1,'),
          validSource.replaceFirst(
            'points = {\n          { x = 0.04, y = 0.5 },\n          { x = 0.50, y = 0.25 },\n          { x = 0.96, y = 0.5 }\n        },',
            'points = { { x = 0.04, y = 0.5 } },',
          ),
        ]) {
          expect(
            () => engine.evaluate(
              source: bad,
              slot: _euclideanSlot(),
              slotIndex: 2,
              units: const [],
            ),
            throwsA(isA<LuaAlgorithmControllerException>()),
          );
        }
      },
    );

    test('parses opt-in canvas and target selection_slider and rejects invalid or I/O bindings', () {
      const validSource = '''
return {
  version = 1,
  title = "Selection Slider",
  root = ui.canvas {
    semantics_label = "EQ with selection slider",
    aspect_ratio = 3.0,
    selection_slider = {
      label = "Q",
      idle_hint = "Select band",
      unavailable_label = "N/A"
    },
    shapes = {},
    targets = {
      {
        id = "b1",
        label = "Channel 1 · Band 1",
        badge = "1",
        shape = "circle",
        x = 0.5,
        y = 0.5,
        radius = 0.08,
        selectable = true,
        selection_slider = {
          parameter = 1,
          minimum = 1,
          maximum = 16,
          step = 1,
          enabled = true
        }
      }
    }
  }
}
''';
      final doc = engine.evaluate(
        source: validSource,
        slot: _euclideanSlot(),
        slotIndex: 2,
        units: const [],
      );
      final canvas = doc.root as AlgorithmControllerCanvas;
      expect(canvas.selectionSlider, isNotNull);
      expect(canvas.selectionSlider!.label, 'Q');
      expect(canvas.selectionSlider!.idleHint, 'Select band');
      expect(canvas.selectionSlider!.unavailableLabel, 'N/A');
      expect(canvas.targets.single.selectionSlider, isNotNull);
      expect(canvas.targets.single.selectionSlider!.parameterNumber, 1);
      expect(canvas.targets.single.selectionSlider!.minimum, 1);
      expect(canvas.targets.single.selectionSlider!.maximum, 16);
      expect(canvas.targets.single.selectionSlider!.step, 1);
      expect(canvas.targets.single.selectionSlider!.enabled, isTrue);

      // I/O parameter on target selection_slider must be rejected.
      final ioSource = validSource.replaceFirst(
        'parameter = 1,',
        'parameter = 2,',
      );
      expect(
        () => engine.evaluate(
          source: ioSource,
          slot: _slotWithIoParameter(),
          slotIndex: 2,
          units: const [],
        ),
        throwsA(
          isA<LuaAlgorithmControllerException>().having(
            (e) => e.message,
            'message',
            contains('cannot bind I/O parameter 2'),
          ),
        ),
      );

      for (final bad in [
        validSource.replaceFirst('label = "Q",', 'label = "   ",'),
        validSource.replaceFirst(
          'idle_hint = "Select band",',
          'idle_hint = "",',
        ),
        validSource.replaceFirst(
          'unavailable_label = "N/A"',
          'unavailable_label = ""',
        ),
        validSource.replaceFirst('step = 1,', 'step = 0,'),
        validSource.replaceFirst('parameter = 1,', 'parameter = "Q",'),
      ]) {
        expect(
          () => engine.evaluate(
            source: bad,
            slot: _euclideanSlot(),
            slotIndex: 2,
            units: const [],
          ),
          throwsA(isA<LuaAlgorithmControllerException>()),
        );
      }
    });

    test('parses opt-in enable_alt_y_drag / alt_y_axis alongside legacy shift_y_axis and rejects I/O bindings', () {
      const source = '''
return {
  version = 1,
  title = "Modifier Y Drag",
  root = ui.canvas {
    semantics_label = "Modifier drag canvas",
    aspect_ratio = 3.0,
    enable_alt_y_drag = true,
    enable_shift_y_drag = true,
    shapes = {},
    targets = {
      {
        id = "t1",
        label = "Target 1",
        shape = "circle",
        x = 0.5,
        y = 0.5,
        radius = 0.08,
        selectable = true,
        alt_y_axis = {
          parameter = 1,
          from = 0.08,
          to = 0.92,
          step = 1,
          invert = true
        },
        shift_y_axis = {
          parameter = 4,
          from = 0.08,
          to = 0.92,
          step = 1,
          invert = true
        }
      }
    }
  }
}
''';
      final doc = engine.evaluate(
        source: source,
        slot: _euclideanSlot(),
        slotIndex: 2,
        units: const [],
      );
      final canvas = doc.root as AlgorithmControllerCanvas;
      expect(canvas.enableAltYDrag, isTrue);
      expect(canvas.enableShiftYDrag, isTrue);
      expect(canvas.targets.single.altYAxis?.parameterNumber, 1);
      expect(canvas.targets.single.altYAxis?.invert, isTrue);
      expect(canvas.targets.single.shiftYAxis?.parameterNumber, 4);

      // I/O parameter on alt_y_axis must be rejected.
      final ioSource = source.replaceFirst('parameter = 1,', 'parameter = 2,');
      expect(
        () => engine.evaluate(
          source: ioSource,
          slot: _slotWithIoParameter(),
          slotIndex: 2,
          units: const [],
        ),
        throwsA(
          isA<LuaAlgorithmControllerException>().having(
            (e) => e.message,
            'message',
            contains('cannot bind I/O parameter 2'),
          ),
        ),
      );
    });

    test(
      'parses plot_frame x_tick_mode with independent default and validation',
      () {
        String makeSource(String modeField) =>
            '''
return {
  version = 1,
  title = "Plot frame mode",
  root = ui.canvas {
    semantics_label = "Plot",
    shapes = {},
    plot_frame = {
      style = "scientific",
      $modeField
      x_ticks = {
        { position = 0.25, label = "Low", priority = 1 },
        { position = 0.55, label = "Mid", priority = 0 },
        { position = 0.85, label = "High", priority = 1 },
      },
      y_ticks = {
        { position = 0.5, label = "0 dB", priority = 0, emphasized = true },
      },
    }
  }
}
''';

        final defaultDoc = engine.evaluate(
          source: makeSource(''),
          slot: _euclideanSlot(),
          slotIndex: 2,
          units: const [],
        );
        expect(
          (defaultDoc.root as AlgorithmControllerCanvas).plotFrame?.xTickMode,
          AlgorithmControllerCanvasAxisTickMode.independent,
        );

        final explicitIndependent = engine.evaluate(
          source: makeSource('x_tick_mode = "independent",'),
          slot: _euclideanSlot(),
          slotIndex: 2,
          units: const [],
        );
        expect(
          (explicitIndependent.root as AlgorithmControllerCanvas)
              .plotFrame
              ?.xTickMode,
          AlgorithmControllerCanvasAxisTickMode.independent,
        );

        final groupedDoc = engine.evaluate(
          source: makeSource('x_tick_mode = "centered_grouped",'),
          slot: _euclideanSlot(),
          slotIndex: 2,
          units: const [],
        );
        expect(
          (groupedDoc.root as AlgorithmControllerCanvas).plotFrame?.xTickMode,
          AlgorithmControllerCanvasAxisTickMode.centeredGrouped,
        );

        expect(
          () => engine.evaluate(
            source: makeSource('x_tick_mode = "unsupported",'),
            slot: _euclideanSlot(),
            slotIndex: 2,
            units: const [],
          ),
          throwsA(
            isA<LuaAlgorithmControllerException>().having(
              (error) => error.message,
              'message',
              contains(
                'x_tick_mode must be "independent" or "centered_grouped"',
              ),
            ),
          ),
        );
      },
    );
  });

  group('mixer strip node validation', () {
    test('parses valid mono and stereo mixer_strip descriptors', () {
      const source = r'''
return {
  version = 1,
  title = "Stereo Mixer",
  root = ui.mixer_strip {
    variant = "stereo",
    semantics_label = "Configured stereo mixer controls",
    send_labels = { "Send 1", "Send 2" },
    caption = "Configured channel levels",
    channels = {
      {
        number = 1,
        code = "CH 01",
        name = "Kick",
        name_parameter = 5,
        gain_parameter = 2,
        pan_parameter = 3,
        mute_parameter = 1,
        solo_parameter = 4,
        sends = {
          { number = 1, label = "Send 1", parameter = 2 },
          { number = 2, label = "Send 2" }
        }
      }
    }
  }
}
''';
      final document = engine.evaluate(
        source: source,
        slot: _euclideanSlot(),
        slotIndex: 2,
        units: const [],
      );

      final strip = document.root as AlgorithmControllerMixerStrip;
      expect(strip.variant, AlgorithmControllerMixerVariant.stereo);
      expect(strip.semanticsLabel, 'Configured stereo mixer controls');
      expect(strip.sendLabels, ['Send 1', 'Send 2']);
      expect(strip.caption, 'Configured channel levels');
      expect(strip.channels, hasLength(1));
      final channel = strip.channels.single;
      expect(channel.channelNumber, 1);
      expect(channel.code, 'CH 01');
      expect(channel.name, 'Kick');
      expect(channel.nameParameterNumber, 5);
      expect(channel.gainParameterNumber, 2);
      expect(channel.panParameterNumber, 3);
      expect(channel.muteParameterNumber, 1);
      expect(channel.soloParameterNumber, 4);
      expect(channel.sends, hasLength(2));
      expect(channel.sends[0].parameterNumber, 2);
      expect(channel.sends[1].parameterNumber, isNull);
    });

    test('rejects invalid mixer_strip descriptors including mono pan', () {
      final invalidCases = <({String name, String body, String error})>[
        (
          name: 'invalid variant',
          body: 'variant = "quad", semantics_label = "x", channels = {}',
          error: 'variant must be "mono" or "stereo"',
        ),
        (
          name: 'mono pan parameter forbidden',
          body:
              'variant = "mono", semantics_label = "x", '
              'channels = { { number = 1, code = "CH 01", name = "Ch 1", pan_parameter = 3 } }',
          error: 'pan_parameter is not allowed for mono mixer strips',
        ),
        (
          name: 'duplicate channel numbers',
          body:
              'variant = "mono", semantics_label = "x", '
              'channels = { '
              '{ number = 1, code = "CH 01", name = "A" }, '
              '{ number = 1, code = "CH 01", name = "B" } '
              '}',
          error: 'duplicates channel 1',
        ),
        (
          name: 'duplicate send numbers',
          body:
              'variant = "mono", semantics_label = "x", '
              'channels = { { number = 1, code = "CH 01", name = "A", '
              'sends = { { number = 1, label = "Send 1" }, { number = 1, label = "Send 1" } } } }',
          error: 'duplicates send 1',
        ),
        (
          name: 'non-integer name_parameter',
          body:
              'variant = "mono", semantics_label = "x", '
              'channels = { { number = 1, code = "CH 01", name = "A", name_parameter = "bad" } }',
          error: 'name_parameter must be an integer',
        ),
      ];

      for (final testCase in invalidCases) {
        final source =
            '''
return {
  version = 1,
  title = "Invalid mixer",
  root = ui.mixer_strip {
    ${testCase.body}
  }
}
''';
        expect(
          () => engine.evaluate(
            source: source,
            slot: _euclideanSlot(),
            slotIndex: 2,
            units: const [],
          ),
          throwsA(
            isA<LuaAlgorithmControllerException>().having(
              (error) => error.message,
              'message',
              contains(testCase.error),
            ),
          ),
          reason: testCase.name,
        );
      }
    });

    test('rejects mixer_strip controls bound to I/O parameters', () {
      for (final binding in [
        'name_parameter = 2',
        'gain_parameter = 2',
        'pan_parameter = 2',
        'mute_parameter = 2',
        'solo_parameter = 2',
        'sends = { { number = 1, label = "Send 1", parameter = 2 } }',
      ]) {
        final source =
            '''
return {
  version = 1,
  title = "I/O mixer",
  root = ui.mixer_strip {
    variant = "stereo",
    semantics_label = "Forbidden",
    channels = {
      {
        number = 1,
        code = "CH 01",
        name = "Ch 1",
        $binding
      }
    }
  }
}
''';
        expect(
          () => engine.evaluate(
            source: source,
            slot: _slotWithIoParameter(),
            slotIndex: 2,
            units: const [],
          ),
          throwsA(
            isA<LuaAlgorithmControllerException>().having(
              (error) => error.message,
              'message',
              contains('cannot bind I/O parameter 2 (1:Steps)'),
            ),
          ),
          reason: binding,
        );
      }
    });
  });
}

Slot _euclideanSlot({int steps = 16, int channelCount = 1}) {
  final fixtures = <({String name, int value, int min, int max})>[
    (name: 'Bypass', value: 0, min: 0, max: 1),
  ];
  for (var channel = 1; channel <= channelCount; channel++) {
    fixtures.addAll([
      (name: '$channel:Enable', value: channel == 1 ? 1 : 0, min: 0, max: 1),
      (name: '$channel:Steps', value: steps, min: 1, max: 32),
      (name: '$channel:Pulses', value: 4, min: 1, max: 32),
      (name: '$channel:Rotation', value: 0, min: 0, max: 32),
    ]);
  }

  return Slot(
    algorithm: Algorithm(
      algorithmIndex: 2,
      guid: 'eucp',
      name: 'Euclidean Patterns',
      specifications: [channelCount],
    ),
    routing: RoutingInfo.filler(),
    pages: ParameterPages(
      algorithmIndex: 2,
      pages: [
        ParameterPage(
          name: 'Patterns',
          parameters: [
            for (var index = 1; index < fixtures.length; index++) index,
          ],
        ),
        ParameterPage(name: 'Algorithm', parameters: const [0]),
      ],
    ),
    parameters: [
      for (var index = 0; index < fixtures.length; index++)
        ParameterInfo(
          algorithmIndex: 2,
          parameterNumber: index,
          min: fixtures[index].min,
          max: fixtures[index].max,
          defaultValue: fixtures[index].min,
          unit: 0,
          name: fixtures[index].name,
          powerOfTen: 0,
        ),
    ],
    values: [
      for (var index = 0; index < fixtures.length; index++)
        ParameterValue(
          algorithmIndex: 2,
          parameterNumber: index,
          value: fixtures[index].value,
        ),
    ],
    enums: [
      for (var index = 0; index < fixtures.length; index++)
        ParameterEnumStrings(
          algorithmIndex: 2,
          parameterNumber: index,
          values:
              fixtures[index].name.endsWith(':Enable') ||
                  fixtures[index].name == 'Bypass'
              ? const ['Off', 'On']
              : const [],
        ),
    ],
    mappings: [for (final _ in fixtures) Mapping.filler()],
    valueStrings: [
      for (var index = 0; index < fixtures.length; index++)
        ParameterValueString(
          algorithmIndex: 2,
          parameterNumber: index,
          value: '',
        ),
    ],
  );
}

Slot _slotWithIoParameter() {
  final slot = _euclideanSlot();
  return slot.copyWith(
    parameters: [
      for (final parameter in slot.parameters)
        parameter.parameterNumber == 2
            ? ParameterInfo(
                algorithmIndex: parameter.algorithmIndex,
                parameterNumber: parameter.parameterNumber,
                min: parameter.min,
                max: parameter.max,
                defaultValue: parameter.defaultValue,
                unit: parameter.unit,
                name: parameter.name,
                powerOfTen: parameter.powerOfTen,
                ioFlags: 5,
              )
            : parameter,
    ],
  );
}
