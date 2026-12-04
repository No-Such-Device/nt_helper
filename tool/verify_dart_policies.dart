import 'dart:convert';
import 'dart:io';

import 'package:analyzer/dart/analysis/analysis_context_collection.dart';
import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';

class PolicyReferences extends RecursiveAstVisitor<void> {
  PolicyReferences(this.path, {required this.isTest});

  final String path;
  final bool isTest;
  final Map<String, int> feedback = {};
  final List<String> violations = [];

  String _uri(Element? element) => element?.library?.uri.toString() ?? '';

  void _feedback(AstNode node, String symbol) {
    if (isTest) return;
    final owners = <String>[];
    for (
      AstNode? parent = node.parent;
      parent != null;
      parent = parent.parent
    ) {
      if (parent is MethodDeclaration) owners.add(parent.name.lexeme);
      if (parent is FunctionDeclaration) owners.add(parent.name.lexeme);
      if (parent is ClassDeclaration) {
        owners.add(parent.namePart.typeName.lexeme);
      }
    }
    final key = '$path|${owners.reversed.join('.')}|$symbol';
    feedback.update(key, (count) => count + 1, ifAbsent: () => 1);
  }

  bool _fakeTime(AstNode node) {
    for (
      AstNode? parent = node.parent;
      parent != null;
      parent = parent.parent
    ) {
      if (parent is MethodInvocation) {
        final element = parent.methodName.element;
        final uri = _uri(element);
        if (element?.name == 'runAsync' &&
            uri.startsWith('package:flutter_test/')) {
          return false;
        }
        if ((element?.name == 'fakeAsync' &&
                uri.startsWith('package:fake_async/')) ||
            (element?.name == 'testWidgets' &&
                uri.startsWith('package:flutter_test/'))) {
          return true;
        }
      }
    }
    return false;
  }

  bool _zero(Expression expression) {
    if (expression is ParenthesizedExpression) {
      return _zero(expression.expression);
    }
    Element? element;
    if (expression is SimpleIdentifier) element = expression.element;
    if (expression is PrefixedIdentifier) {
      element = expression.identifier.element;
    }
    if (expression is PropertyAccess) element = expression.propertyName.element;
    if (element is PropertyAccessorElement) element = element.variable;
    if (element is VariableElement && element.isConst) {
      final value = element.computeConstantValue();
      final type = value?.type?.element;
      return type?.name == 'Duration' &&
          _uri(type) == 'dart:core' &&
          value?.getField('inMicroseconds')?.toIntValue() == 0;
    }
    if (expression is InstanceCreationExpression &&
        expression.constructorName.element?.enclosingElement.name ==
            'Duration' &&
        _uri(expression.constructorName.element) == 'dart:core') {
      return expression.argumentList.arguments.every(
        (arg) =>
            arg is NamedArgument &&
            arg.argumentExpression is IntegerLiteral &&
            (arg.argumentExpression as IntegerLiteral).value == 0,
      );
    }
    return false;
  }

  @override
  void visitNamedType(NamedType node) {
    if (node.element?.name == 'SnackBar' &&
        {
          'package:flutter/src/material/snack_bar.dart',
          'package:material_ui/src/snack_bar.dart',
        }.contains(_uri(node.element))) {
      _feedback(node, '${_uri(node.element)}::SnackBar');
    }
    super.visitNamedType(node);
  }

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    final element = node.element;
    if (element?.name == 'showSnackBar' &&
        element?.enclosingElement?.name == 'ScaffoldMessengerState' &&
        {
          'package:flutter/src/material/scaffold.dart',
          'package:material_ui/src/scaffold.dart',
        }.contains(_uri(element))) {
      _feedback(node, '${_uri(element)}::showSnackBar');
    }
    if (isTest && element?.name == 'sleep' && _uri(element) == 'dart:io') {
      violations.add('$path: blocking dart:io.sleep at ${node.offset}');
    }
    super.visitSimpleIdentifier(node);
  }

  @override
  void visitImportDirective(ImportDirective node) {
    const toastPackages = {
      'fluttertoast',
      'toastification',
      'bot_toast',
      'oktoast',
    };
    final uri = Uri.tryParse(node.uri.stringValue ?? '');
    if (!isTest &&
        uri?.scheme == 'package' &&
        toastPackages.contains(uri?.pathSegments.firstOrNull)) {
      violations.add(
        '$path: toast notification import ${node.uri.stringValue}',
      );
    }
    super.visitImportDirective(node);
  }

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    final element = node.constructorName.element;
    AstNode parent = node;
    while (parent.parent is ParenthesizedExpression) {
      parent = parent.parent!;
    }
    if (isTest &&
        element?.name == 'delayed' &&
        element?.enclosingElement.name == 'Future' &&
        _uri(element) == 'dart:async' &&
        parent.parent is AwaitExpression &&
        !_fakeTime(node) &&
        (node.argumentList.arguments.isEmpty ||
            !_zero(node.argumentList.arguments.first.argumentExpression))) {
      violations.add('$path: awaited real Future.delayed at ${node.offset}');
    }
    super.visitInstanceCreationExpression(node);
  }

  @override
  void visitConstructorReference(ConstructorReference node) {
    final element = node.constructorName.element;
    if (isTest &&
        element?.name == 'delayed' &&
        element?.enclosingElement.name == 'Future' &&
        _uri(element) == 'dart:async' &&
        !_fakeTime(node)) {
      violations.add('$path: real Future.delayed tear-off at ${node.offset}');
    }
    super.visitConstructorReference(node);
  }
}

List<String> compareFeedback(
  Map<String, int> actual,
  Map<String, int> baseline,
) {
  return [
    for (final entry in actual.entries)
      if (entry.value > (baseline[entry.key] ?? 0))
        'New untyped notification reference: ${entry.key}. '
            'Use showExceptionalNotice with an ExceptionalNotice.',
  ];
}

Future<void> main(List<String> arguments) async {
  final root = Directory.current.absolute.path;
  final collection = AnalysisContextCollection(
    includedPaths: ['$root/lib', '$root/test'],
  );
  final actual = <String, int>{};
  final violations = <String>[];
  try {
    for (final directory in ['lib', 'test']) {
      final files = Directory(directory)
          .listSync(recursive: true)
          .whereType<File>()
          .where((file) => file.path.endsWith('.dart'));
      for (final file in files) {
        final resolved = await collection
            .contextFor(file.absolute.path)
            .currentSession
            .getResolvedUnit(file.absolute.path);
        if (resolved is! ResolvedUnitResult) {
          throw StateError('Could not resolve ${file.path}: $resolved');
        }
        final visitor = PolicyReferences(
          file.path,
          isTest: directory == 'test',
        );
        resolved.unit.accept(visitor);
        actual.addAll(visitor.feedback);
        violations.addAll(visitor.violations);
      }
    }
  } finally {
    await collection.dispose();
  }
  final baseline = (jsonDecode(
    File('test/policies/legacy_feedback_references.json').readAsStringSync(),
  ) as Map<String, dynamic>).cast<String, int>();
  violations.addAll(compareFeedback(actual, baseline));
  if (violations.isNotEmpty) {
    stderr.writeln(violations.join('\n'));
    exitCode = 1;
  } else {
    stdout.writeln('Dart policy checks passed.');
  }
}
