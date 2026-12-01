import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nt_helper/algorithm_controller/algorithm_controller.dart';
import 'package:nt_helper/algorithm_controller/lua_algorithm_controller_engine.dart';
import 'package:nt_helper/cubit/disting_cubit.dart';
import 'package:nt_helper/domain/disting_nt_sysex.dart';
import 'package:nt_helper/ui/parameter_editor_registry.dart';

typedef _ParamDef = ({
  int number,
  String name,
  int min,
  int max,
  int defaultValue,
  int value,
  int unit,
  int powerOfTen,
  int ioFlags,
  String displayValue,
  bool disabled,
  List<String> enumStrings,
});

_ParamDef _param({
  required int number,
  required String name,
  int min = -700,
  int max = 60,
  int defaultValue = 0,
  int value = 0,
  int unit = 0,
  int powerOfTen = -1,
  int ioFlags = 0,
  String displayValue = '',
  bool disabled = false,
  List<String> enumStrings = const [],
}) => (
  number: number,
  name: name,
  min: min,
  max: max,
  defaultValue: defaultValue,
  value: value,
  unit: unit,
  powerOfTen: powerOfTen,
  ioFlags: ioFlags,
  displayValue: displayValue,
  disabled: disabled,
  enumStrings: enumStrings,
);

Slot _buildSlot({
  required String guid,
  required String name,
  required List<_ParamDef> params,
  required List<ParameterPage> pages,
  List<int> specifications = const [2, 1],
  int algorithmIndex = 0,
}) {
  return Slot(
    algorithm: Algorithm(
      algorithmIndex: algorithmIndex,
      guid: guid,
      name: name,
      specifications: specifications,
    ),
    routing: RoutingInfo.filler(),
    pages: ParameterPages(algorithmIndex: algorithmIndex, pages: pages),
    parameters: [
      for (final p in params)
        ParameterInfo(
          algorithmIndex: algorithmIndex,
          parameterNumber: p.number,
          min: p.min,
          max: p.max,
          defaultValue: p.defaultValue,
          unit: p.unit,
          name: p.name,
          powerOfTen: p.powerOfTen,
          ioFlags: p.ioFlags,
        ),
    ],
    values: [
      for (final p in params)
        ParameterValue(
          algorithmIndex: algorithmIndex,
          parameterNumber: p.number,
          value: p.value,
          isDisabled: p.disabled,
        ),
    ],
    enums: [
      for (final p in params)
        ParameterEnumStrings(
          algorithmIndex: algorithmIndex,
          parameterNumber: p.number,
          values: p.enumStrings,
        ),
    ],
    mappings: [for (final _ in params) Mapping.filler()],
    valueStrings: [
      for (final p in params)
        ParameterValueString(
          algorithmIndex: algorithmIndex,
          parameterNumber: p.number,
          value: p.displayValue,
        ),
    ],
  );
}

List<AlgorithmControllerNode> _flatten(AlgorithmControllerNode root) {
  final nodes = <AlgorithmControllerNode>[];
  void visit(AlgorithmControllerNode node) {
    nodes.add(node);
    switch (node) {
      case AlgorithmControllerColumn(:final children):
      case AlgorithmControllerRow(:final children):
      case AlgorithmControllerSection(:final children):
        children.forEach(visit);
      default:
        break;
    }
  }

  visit(root);
  return nodes;
}

({List<_ParamDef> params, List<int> memberNumbers}) _channelParams({
  required int startNumber,
  required String prefix,
  required bool stereo,
  required String displayName,
  int sendCount = 2,
  bool lowercaseRoles = false,
  int step = 1,
}) {
  final params = <_ParamDef>[];
  final members = <int>[];
  var next = startNumber;
  int alloc() {
    final n = next;
    next += step;
    members.add(n);
    return n;
  }

  if (stereo) {
    params.add(
      _param(
        number: alloc(),
        name:
            '$prefix:${lowercaseRoles ? 'input left/mono' : 'Input left/mono'}',
        min: 0,
        max: 64,
        powerOfTen: 0,
        ioFlags: 5,
      ),
    );
    params.add(
      _param(
        number: alloc(),
        name: '$prefix:${lowercaseRoles ? 'input right' : 'Input right'}',
        min: 0,
        max: 64,
        powerOfTen: 0,
        ioFlags: 5,
      ),
    );
  } else {
    params.add(
      _param(
        number: alloc(),
        name: '$prefix:${lowercaseRoles ? 'input' : 'Input'}',
        min: 0,
        max: 64,
        powerOfTen: 0,
        ioFlags: 5,
      ),
    );
  }

  params.add(
    _param(
      number: alloc(),
      name: '$prefix:${lowercaseRoles ? 'gain' : 'Gain'}',
      value: -60,
    ),
  );
  if (stereo) {
    params.add(
      _param(
        number: alloc(),
        name: '$prefix:${lowercaseRoles ? 'pan' : 'Pan'}',
        min: -100,
        max: 100,
        powerOfTen: 0,
        value: 15,
      ),
    );
  }
  params.add(
    _param(
      number: alloc(),
      name: '$prefix:${lowercaseRoles ? 'mute' : 'Mute'}',
      min: 0,
      max: 1,
      powerOfTen: 0,
    ),
  );
  params.add(
    _param(
      number: alloc(),
      name: '$prefix:${lowercaseRoles ? 'solo' : 'Solo'}',
      min: 0,
      max: 1,
      powerOfTen: 0,
    ),
  );
  params.add(
    _param(
      number: alloc(),
      name: '$prefix:${lowercaseRoles ? 'name' : 'Name'}',
      min: 0,
      max: 0,
      unit: ParameterUnits.modernTextInput,
      powerOfTen: 0,
      displayValue: displayName,
    ),
  );
  for (var s = 1; s <= sendCount; s++) {
    params.add(
      _param(
        number: alloc(),
        name: '$prefix:$s:${lowercaseRoles ? 'send gain' : 'Send gain'}',
        value: -120,
      ),
    );
  }
  return (params: params, memberNumbers: members);
}

void main() {
  const engine = LuaAlgorithmControllerEngine();
  late String monoSource;
  late String stereoSource;

  setUpAll(() async {
    monoSource = await File('assets/algorithm_controllers/mixer_mono.lua')
        .readAsString();
    stereoSource = await File('assets/algorithm_controllers/mixer_stereo.lua')
        .readAsString();
  });

  final variants = [
    (guid: 'mix1', name: 'Mixer Mono', stereo: false),
    (guid: 'mix2', name: 'Mixer Stereo', stereo: true),
  ];

  String sourceFor(bool stereo) => stereo ? stereoSource : monoSource;

  group('Mixer channel page binding and ordering (Mono & Stereo)', () {
    test('hardware-observed rename (Grov:gain / Grov:name -> Grover on Channel 1) preserves channel 1 binding, display name, sends (up to 6), and lower section', () {
      for (final v in variants) {
        final ch1 = _channelParams(
          startNumber: 20,
          prefix: 'Grov',
          stereo: v.stereo,
          displayName: 'Grover',
          sendCount: 6,
          lowercaseRoles: true,
        );
        final ch2 = _channelParams(
          startNumber: 40,
          prefix: '2',
          stereo: v.stereo,
          displayName: '',
          sendCount: 6,
        );

        final params = <_ParamDef>[
          _param(number: 0, name: 'Bypass', min: 0, max: 1, powerOfTen: 0),
          _param(number: 3, name: 'Output gain', value: 0),
          for (var s = 1; s <= 6; s++)
            _param(
              number: 10 + s,
              name: '$s:Pre/post',
              min: 0,
              max: 1,
              powerOfTen: 0,
            ),
          ...ch1.params,
          ...ch2.params,
        ];
        final slot = _buildSlot(
          guid: v.guid,
          name: v.name,
          specifications: const [2, 6],
          params: params,
          pages: [
            ParameterPage(name: 'Common', parameters: const [3]),
            for (var s = 1; s <= 6; s++)
              ParameterPage(name: 'Send $s', parameters: [10 + s]),
            ParameterPage(name: 'Channel 1', parameters: ch1.memberNumbers),
            ParameterPage(name: 'Channel 2', parameters: ch2.memberNumbers),
            ParameterPage(name: 'Algorithm', parameters: const [0]),
          ],
        );

        final doc = engine.evaluate(
          source: sourceFor(v.stereo),
          slot: slot,
          slotIndex: 0,
          units: const ['dB', '%'],
        );
        final nodes = _flatten(doc.root);
        final strip = nodes.whereType<AlgorithmControllerMixerStrip>().single;

        expect(strip.channels.map((c) => c.channelNumber).toList(), [
          1,
          2,
        ], reason: '${v.guid}: channel order must stay [1, 2]');
        expect(strip.sendLabels, [
          'Send 1',
          'Send 2',
          'Send 3',
          'Send 4',
          'Send 5',
          'Send 6',
        ]);

        final c1 = strip.channels[0];
        expect(c1.code, 'CH 01');
        expect(c1.name, 'Grover'); // full valueString, never 'Grov'
        expect(
          c1.gainParameterNumber,
          ch1.params.singleWhere((p) => p.name == 'Grov:gain').number,
        );
        expect(
          c1.panParameterNumber,
          v.stereo
              ? ch1.params.singleWhere((p) => p.name == 'Grov:pan').number
              : isNull,
        );
        expect(
          c1.muteParameterNumber,
          ch1.params.singleWhere((p) => p.name == 'Grov:mute').number,
        );
        expect(
          c1.soloParameterNumber,
          ch1.params.singleWhere((p) => p.name == 'Grov:solo').number,
        );
        expect(
          c1.nameParameterNumber,
          ch1.params.singleWhere((p) => p.name == 'Grov:name').number,
        );
        expect(c1.sends.map((s) => s.parameterNumber).toList(), [
          for (var s = 1; s <= 6; s++)
            ch1.params.singleWhere((p) => p.name == 'Grov:$s:send gain').number,
        ]);

        final c2 = strip.channels[1];
        expect(c2.code, 'CH 02');
        expect(c2.name, 'Channel 2');
        expect(
          c2.gainParameterNumber,
          ch2.params.singleWhere((p) => p.name == '2:Gain').number,
        );
        expect(
          c2.nameParameterNumber,
          ch2.params.singleWhere((p) => p.name == '2:Name').number,
        );

        final sections = nodes.whereType<AlgorithmControllerSection>().toList();
        expect(
          sections.map((s) => s.title),
          ['Sends'],
          reason: 'Custom Mixer retains only the Sends section and omits redundant per-channel collapsible sections',
        );
      }
    });

    test('duplicate 4-char prefix, duplicate display names, and channel renamed to another channel number never cross-wire or reorder', () {
      for (final v in variants) {
        final ch1 = _channelParams(
          startNumber: 10,
          prefix: 'Grov',
          stereo: v.stereo,
          displayName: 'Grover',
          sendCount: 2,
          lowercaseRoles: true,
        );
        final ch2 = _channelParams(
          startNumber: 30,
          prefix: 'Grov',
          stereo: v.stereo,
          displayName: 'Groove',
          sendCount: 2,
        );
        final ch3 = _channelParams(
          startNumber: 50,
          prefix: 'Grov',
          stereo: v.stereo,
          displayName: 'Grover',
          sendCount: 2,
        );
        // Channel 4 renamed literally to "2" while Channel 5 is unrenamed "5"
        // and Channel 6 is renamed to "5" — colliding prefixes cannot steal!
        final ch4 = _channelParams(
          startNumber: 70,
          prefix: '2',
          stereo: v.stereo,
          displayName: '2',
          sendCount: 2,
        );
        final ch5 = _channelParams(
          startNumber: 90,
          prefix: '5',
          stereo: v.stereo,
          displayName: '',
          sendCount: 2,
        );
        final ch6 = _channelParams(
          startNumber: 110,
          prefix: '5',
          stereo: v.stereo,
          displayName: '5',
          sendCount: 2,
        );

        final slot = _buildSlot(
          guid: v.guid,
          name: v.name,
          specifications: const [6, 2],
          params: [
            _param(number: 0, name: 'Bypass', min: 0, max: 1, powerOfTen: 0),
            ...ch1.params,
            ...ch2.params,
            ...ch3.params,
            ...ch4.params,
            ...ch5.params,
            ...ch6.params,
          ],
          pages: [
            ParameterPage(name: 'Channel 1', parameters: ch1.memberNumbers),
            ParameterPage(name: 'Channel 2', parameters: ch2.memberNumbers),
            ParameterPage(name: 'Channel 3', parameters: ch3.memberNumbers),
            ParameterPage(name: 'Channel 4', parameters: ch4.memberNumbers),
            ParameterPage(name: 'Channel 5', parameters: ch5.memberNumbers),
            ParameterPage(name: 'Channel 6', parameters: ch6.memberNumbers),
            ParameterPage(name: 'Algorithm', parameters: const [0]),
          ],
        );

        final doc = engine.evaluate(
          source: sourceFor(v.stereo),
          slot: slot,
          slotIndex: 0,
          units: const ['dB', '%'],
        );
        final strip = _flatten(doc.root)
            .whereType<AlgorithmControllerMixerStrip>()
            .single;

        expect(strip.channels.map((c) => c.channelNumber).toList(), [
          1,
          2,
          3,
          4,
          5,
          6,
        ]);
        expect(strip.channels.map((c) => c.name).toList(), [
          'Grover',
          'Groove',
          'Grover',
          '2',
          'Channel 5',
          '5',
        ]);

        // Every single channel binds strictly to its own page's parameter numbers.
        final expectedPages = [
          ch1.memberNumbers.toSet(),
          ch2.memberNumbers.toSet(),
          ch3.memberNumbers.toSet(),
          ch4.memberNumbers.toSet(),
          ch5.memberNumbers.toSet(),
          ch6.memberNumbers.toSet(),
        ];
        final allBoundGains = <int>{};
        final allBoundNames = <int>{};
        for (var i = 0; i < 6; i++) {
          final c = strip.channels[i];
          final pageSet = expectedPages[i];
          expect(pageSet, contains(c.gainParameterNumber));
          expect(pageSet, contains(c.muteParameterNumber));
          expect(pageSet, contains(c.soloParameterNumber));
          expect(pageSet, contains(c.nameParameterNumber));
          if (v.stereo) {
            expect(pageSet, contains(c.panParameterNumber));
          } else {
            expect(c.panParameterNumber, isNull);
          }
          for (final s in c.sends) {
            expect(pageSet, contains(s.parameterNumber));
          }
          expect(allBoundGains.add(c.gainParameterNumber!), isTrue);
          expect(allBoundNames.add(c.nameParameterNumber!), isTrue);
        }
      }
    });

    test('colons, spaces, punctuation, and role-word prefixes in user names resolve uniquely within channel pages', () {
      for (final v in variants) {
        final ch1 = _channelParams(
          startNumber: 10,
          prefix: 'A:B',
          stereo: v.stereo,
          displayName: 'A:B Lead',
          sendCount: 2,
        );
        final ch2 = _channelParams(
          startNumber: 30,
          prefix: '1:2',
          stereo: v.stereo,
          displayName: '1:2 Sub',
          sendCount: 2,
          lowercaseRoles: true,
        );
        final ch3 = _channelParams(
          startNumber: 50,
          prefix: 'Gain',
          stereo: v.stereo,
          displayName: 'Gain Stage',
          sendCount: 2,
        );
        final ch4 = _channelParams(
          startNumber: 70,
          prefix: ':',
          stereo: v.stereo,
          displayName: ':Punct!',
          sendCount: 2,
        );

        final slot = _buildSlot(
          guid: v.guid,
          name: v.name,
          specifications: const [4, 2],
          params: [
            _param(number: 0, name: 'Bypass', min: 0, max: 1, powerOfTen: 0),
            ...ch1.params,
            ...ch2.params,
            ...ch3.params,
            ...ch4.params,
          ],
          pages: [
            ParameterPage(name: 'Channel 1', parameters: ch1.memberNumbers),
            ParameterPage(name: 'Channel 2', parameters: ch2.memberNumbers),
            ParameterPage(name: 'Channel 3', parameters: ch3.memberNumbers),
            ParameterPage(name: 'Channel 4', parameters: ch4.memberNumbers),
          ],
        );

        final doc = engine.evaluate(
          source: sourceFor(v.stereo),
          slot: slot,
          slotIndex: 0,
          units: const ['dB', '%'],
        );
        final strip = _flatten(doc.root)
            .whereType<AlgorithmControllerMixerStrip>()
            .single;

        expect(strip.channels.map((c) => c.channelNumber).toList(), [
          1,
          2,
          3,
          4,
        ]);
        expect(strip.channels.map((c) => c.name).toList(), [
          'A:B Lead',
          '1:2 Sub',
          'Gain Stage',
          ':Punct!',
        ]);
        for (var i = 0; i < 4; i++) {
          final c = strip.channels[i];
          expect(c.gainParameterNumber, isNotNull);
          expect(c.muteParameterNumber, isNotNull);
          expect(c.soloParameterNumber, isNotNull);
          expect(c.nameParameterNumber, isNotNull);
          expect(
            c.sends.map((s) => s.parameterNumber),
            everyElement(isNotNull),
          );
        }
      }
    });

    test('numeric channel ordering (1, 2, 10) with out-of-order pages, non-channel pages, and non-contiguous parameter numbers', () {
      for (final v in variants) {
        // Use non-contiguous parameter numbers (list offset != parameterNumber).
        final ch1 = _channelParams(
          startNumber: 100,
          step: 3,
          prefix: 'Grov',
          stereo: v.stereo,
          displayName: 'Grover',
          sendCount: 1,
          lowercaseRoles: true,
        );
        final ch2 = _channelParams(
          startNumber: 200,
          step: 5,
          prefix: '2',
          stereo: v.stereo,
          displayName: '',
          sendCount: 1,
        );
        final ch10 = _channelParams(
          startNumber: 500,
          step: 7,
          prefix: 'Drum',
          stereo: v.stereo,
          displayName: 'Drums 10',
          sendCount: 1,
        );
        final bogus = _channelParams(
          startNumber: 800,
          prefix: '9',
          stereo: v.stereo,
          displayName: 'Bogus',
          sendCount: 1,
        );

        final slot = _buildSlot(
          guid: v.guid,
          name: v.name,
          specifications: const [10, 1],
          params: [
            _param(number: 0, name: 'Bypass', min: 0, max: 1, powerOfTen: 0),
            _param(number: 3, name: 'Output gain'),
            ...ch10.params,
            ...ch2.params,
            ...ch1.params,
            ...bogus.params,
          ],
          // Deliberately out of order with non-channel and malformed pages.
          pages: [
            ParameterPage(name: 'Algorithm', parameters: const [0]),
            ParameterPage(name: 'Channel 10', parameters: ch10.memberNumbers),
            ParameterPage(name: 'Common', parameters: const [3]),
            ParameterPage(name: 'Channel 0', parameters: bogus.memberNumbers),
            ParameterPage(name: 'Channel 01', parameters: bogus.memberNumbers),
            ParameterPage(
              name: 'Channel 1 extra',
              parameters: bogus.memberNumbers,
            ),
            ParameterPage(name: 'Channel 2', parameters: ch2.memberNumbers),
            ParameterPage(name: 'Channel 1', parameters: ch1.memberNumbers),
          ],
        );

        final doc = engine.evaluate(
          source: sourceFor(v.stereo),
          slot: slot,
          slotIndex: 0,
          units: const ['dB', '%'],
        );
        final strip = _flatten(doc.root)
            .whereType<AlgorithmControllerMixerStrip>()
            .single;

        expect(strip.channels.map((c) => c.channelNumber).toList(), [1, 2, 10]);
        expect(strip.channels.map((c) => c.code).toList(), [
          'CH 01',
          'CH 02',
          'CH 10',
        ]);
        expect(strip.channels.map((c) => c.name).toList(), [
          'Grover',
          'Channel 2',
          'Drums 10',
        ]);
        expect(
          strip.channels[0].gainParameterNumber,
          ch1.params.singleWhere((p) => p.name == 'Grov:gain').number,
        );
        expect(
          strip.channels[1].gainParameterNumber,
          ch2.params.singleWhere((p) => p.name == '2:Gain').number,
        );
        expect(
          strip.channels[2].gainParameterNumber,
          ch10.params.singleWhere((p) => p.name == 'Drum:Gain').number,
        );
      }
    });

    test('live pages never supplement missing or ambiguous roles from other pages or globally, and fail closed on duplicate pages / cross-page shared params / I/O params', () {
      for (final v in variants) {
        // Channel 1 page is missing Gain, has duplicate Mute (ambiguous), and
        // an I/O-flagged stray Name. Meanwhile an unpaged/other-page "1:Gain"
        // exists globally and MUST NOT be borrowed.
        final slotMissingAndAmbiguous = _buildSlot(
          guid: v.guid,
          name: v.name,
          params: [
            _param(number: 0, name: 'Bypass', min: 0, max: 1, powerOfTen: 0),
            _param(number: 5, name: '1:Gain'), // NOT in Channel 1 page!
            _param(
              number: 10,
              name: 'Grov:Mute',
              min: 0,
              max: 1,
              powerOfTen: 0,
            ),
            _param(
              number: 11,
              name: 'Grov:mute',
              min: 0,
              max: 1,
              powerOfTen: 0,
            ),
            _param(
              number: 12,
              name: 'Grov:Solo',
              min: 0,
              max: 1,
              powerOfTen: 0,
            ),
            _param(
              number: 13,
              name: 'Grov:Name',
              min: 0,
              max: 0,
              unit: ParameterUnits.modernTextInput,
              powerOfTen: 0,
              ioFlags: 5, // I/O! Must never bind!
              displayValue: 'IoName',
            ),
            if (!v.stereo)
              // Stray Pan on mono must never bind
              _param(
                number: 14,
                name: 'Grov:Pan',
                min: -100,
                max: 100,
                powerOfTen: 0,
              ),
            _param(number: 20, name: '2:Gain'),
            _param(number: 21, name: '2:Mute', min: 0, max: 1, powerOfTen: 0),
            _param(number: 22, name: '2:Solo', min: 0, max: 1, powerOfTen: 0),
            _param(
              number: 23,
              name: '2:Name',
              min: 0,
              max: 0,
              unit: ParameterUnits.modernTextInput,
              powerOfTen: 0,
              displayValue: 'Hat',
            ),
          ],
          pages: [
            ParameterPage(
              name: 'Common',
              parameters: const [5], // 1:Gain placed outside Channel 1!
            ),
            ParameterPage(
              name: 'Channel 1',
              parameters: [10, 11, 12, 13, if (!v.stereo) 14],
            ),
            ParameterPage(
              name: 'Channel 2',
              parameters: const [20, 21, 22, 23],
            ),
          ],
        );

        final doc1 = engine.evaluate(
          source: sourceFor(v.stereo),
          slot: slotMissingAndAmbiguous,
          slotIndex: 0,
          units: const ['dB', '%'],
        );
        final strip1 = _flatten(doc1.root)
            .whereType<AlgorithmControllerMixerStrip>()
            .single;
        expect(strip1.channels.map((c) => c.channelNumber).toList(), [1, 2]);
        final c1 = strip1.channels[0];
        expect(c1.gainParameterNumber, isNull); // Not borrowed from Common!
        expect(c1.muteParameterNumber, isNull); // Duplicate Mute rejected!
        expect(c1.soloParameterNumber, 12); // Unique valid Solo still bound.
        expect(c1.nameParameterNumber, isNull); // I/O Name never bound!
        expect(c1.name, 'Channel 1');
        expect(c1.panParameterNumber, isNull);

        // Duplicate Channel 1 pages -> Channel 1 fails closed, Channel 2 works.
        // Shared parameter 21 listed on both Channel 2 and Channel 3 -> neither binds 21.
        final slotDuplicatePages = _buildSlot(
          guid: v.guid,
          name: v.name,
          params: [
            _param(number: 10, name: '1:Gain'),
            _param(number: 11, name: 'Grov:Gain'),
            _param(number: 20, name: '2:Gain'),
            _param(number: 21, name: '2:Mute', min: 0, max: 1, powerOfTen: 0),
            _param(number: 30, name: '3:Gain'),
          ],
          pages: [
            ParameterPage(name: 'Channel 1', parameters: const [10]),
            ParameterPage(name: 'Channel 1', parameters: const [11]),
            ParameterPage(name: 'Channel 2', parameters: const [20, 21]),
            ParameterPage(name: 'Channel 3', parameters: const [30, 21]),
          ],
        );
        final doc2 = engine.evaluate(
          source: sourceFor(v.stereo),
          slot: slotDuplicatePages,
          slotIndex: 0,
          units: const ['dB', '%'],
        );
        final strip2 = _flatten(doc2.root)
            .whereType<AlgorithmControllerMixerStrip>()
            .single;
        expect(strip2.channels.map((c) => c.channelNumber).toList(), [2, 3]);
        expect(strip2.channels[0].gainParameterNumber, 20);
        expect(strip2.channels[0].muteParameterNumber, isNull); // Shared 21!
        expect(strip2.channels[1].gainParameterNumber, 30);
        expect(strip2.channels[1].muteParameterNumber, isNull); // Shared 21!

        // Duplicate parameterNumber in slot.parameters -> ambiguous, not bound.
        final slotDupParamNumber = _buildSlot(
          guid: v.guid,
          name: v.name,
          params: [
            _param(number: 10, name: 'Grov:Gain'),
            _param(number: 10, name: 'Grov:Gain'),
            _param(
              number: 11,
              name: 'Grov:Mute',
              min: 0,
              max: 1,
              powerOfTen: 0,
            ),
            _param(
              number: 12,
              name: ':Name',
              min: 0,
              max: 0,
              unit: ParameterUnits.modernTextInput,
              powerOfTen: 0,
              displayValue: 'EmptyPrefix',
            ),
            _param(
              number: 13,
              name: 'Name',
              min: 0,
              max: 0,
              unit: ParameterUnits.modernTextInput,
              powerOfTen: 0,
              displayValue: 'NoColon',
            ),
          ],
          pages: [
            ParameterPage(
              name: 'Channel 1',
              parameters: const [10, 11, 12, 13],
            ),
          ],
        );
        final doc3 = engine.evaluate(
          source: sourceFor(v.stereo),
          slot: slotDupParamNumber,
          slotIndex: 0,
          units: const ['dB', '%'],
        );
        final strip3 = _flatten(doc3.root)
            .whereType<AlgorithmControllerMixerStrip>()
            .single;
        expect(strip3.channels.single.gainParameterNumber, isNull);
        expect(strip3.channels.single.muteParameterNumber, 11);
        expect(strip3.channels.single.nameParameterNumber, isNull);

        // Non-empty live pages with zero Channel pages must NOT fall back to
        // global prefix scanning.
        final slotNonChannelPagesOnly = _buildSlot(
          guid: v.guid,
          name: v.name,
          params: [
            _param(number: 0, name: 'Bypass', min: 0, max: 1, powerOfTen: 0),
            _param(number: 3, name: 'Output gain'),
            _param(number: 9, name: '1:Gain'),
            _param(number: 10, name: '1:Mute', min: 0, max: 1, powerOfTen: 0),
          ],
          pages: [
            ParameterPage(name: 'Common', parameters: const [3]),
            ParameterPage(name: 'Algorithm', parameters: const [0]),
          ],
        );
        final doc4 = engine.evaluate(
          source: sourceFor(v.stereo),
          slot: slotNonChannelPagesOnly,
          slotIndex: 0,
          units: const ['dB', '%'],
        );
        expect(
          _flatten(doc4.root).whereType<AlgorithmControllerMixerStrip>(),
          isEmpty,
        );
      }
    });

    test('page-less fallback preserves canonical unambiguous numeric channels (1, 2, 10) and never guesses custom labels or ambiguous duplicates', () {
      for (final v in variants) {
        final slotPageless = _buildSlot(
          guid: v.guid,
          name: v.name,
          params: [
            _param(number: 0, name: 'Bypass', min: 0, max: 1, powerOfTen: 0),
            // Canonical unambiguous numeric channels 10, 2, 1 (out of order)
            _param(number: 100, name: '10:Gain'),
            _param(
              number: 101,
              name: '10:Name',
              min: 0,
              max: 0,
              unit: ParameterUnits.modernTextInput,
              powerOfTen: 0,
              displayValue: 'Ten',
            ),
            _param(number: 20, name: '2:Gain'),
            _param(number: 21, name: '2:1:Send gain'),
            _param(number: 10, name: '1:Gain'),
            _param(number: 11, name: '1:Mute', min: 0, max: 1, powerOfTen: 0),
            // Ambiguous duplicate canonical "3:Gain" -> must NOT guess
            _param(number: 30, name: '3:Gain'),
            _param(number: 31, name: '3:Gain'),
            _param(number: 32, name: '3:Solo', min: 0, max: 1, powerOfTen: 0),
            // Custom labels without pages -> must NEVER guess
            _param(number: 40, name: 'Grov:gain'),
            _param(
              number: 41,
              name: 'Grov:name',
              min: 0,
              max: 0,
              unit: ParameterUnits.modernTextInput,
              powerOfTen: 0,
              displayValue: 'Grover',
            ),
            _param(number: 42, name: '1:2:Gain'), // colon in custom label!
          ],
          pages: const [],
        );

        final doc = engine.evaluate(
          source: sourceFor(v.stereo),
          slot: slotPageless,
          slotIndex: 0,
          units: const ['dB', '%'],
        );
        final strip = _flatten(doc.root)
            .whereType<AlgorithmControllerMixerStrip>()
            .single;

        expect(strip.channels.map((c) => c.channelNumber).toList(), [
          1,
          2,
          3,
          10,
        ]);
        expect(strip.channels[0].gainParameterNumber, 10);
        expect(strip.channels[0].muteParameterNumber, 11);
        expect(strip.channels[1].gainParameterNumber, 20);
        expect(strip.channels[1].sends.single.parameterNumber, 21);
        // Channel 3 had duplicate 3:Gain -> rejected; unique 3:Solo still safe
        expect(strip.channels[2].gainParameterNumber, isNull);
        expect(strip.channels[2].soloParameterNumber, 32);
        // Channel 10 numeric order after 2
        expect(strip.channels[3].gainParameterNumber, 100);
        expect(strip.channels[3].name, 'Ten');
        expect(strip.channels[3].nameParameterNumber, 101);
      }
    });
  });
}
