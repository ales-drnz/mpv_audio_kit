// Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
// All rights reserved.
// Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.

import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';

/// The Future.delayed calls of [unit], with type arguments or without.
///
/// A fixed wait in a test guesses how long the core takes: too short and
/// the test flakes on a slow runner, too long and the suite slows down.
/// The ratchet counts them in test/ so that their number does not grow:
/// a wait for the core is barrier() of test/_helpers/wait_until.dart, a window
/// where nothing must happen expectStays().
int fixedWaits(CompilationUnit unit) {
  final visitor = _FixedWaits();
  unit.accept(visitor);
  return visitor.count;
}

class _FixedWaits extends RecursiveAstVisitor<void> {
  int count = 0;

  // Future.delayed(...): parsed unresolved, a call of delayed on Future.
  @override
  void visitMethodInvocation(MethodInvocation node) {
    final target = node.target;
    if (node.methodName.name == 'delayed' &&
        target is SimpleIdentifier &&
        target.name == 'Future') {
      count++;
    }
    super.visitMethodInvocation(node);
  }

  // Future<T>.delayed(...): the type arguments make it a constructor.
  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    final ctor = node.constructorName;
    if (ctor.type.name.lexeme == 'Future' && ctor.name?.name == 'delayed') {
      count++;
    }
    super.visitInstanceCreationExpression(node);
  }
}
