part of 'bridge_index.dart';

/// 파일 하나만 봐서는 값을 믿을 수 없는 이름들이다. 필드는 (선언 타입, 이름)이다.
typedef _Unsettled = ({
  Set<(String, String)> overridden,
  Set<(String, String)> written,
  Set<String> roots,
});

/// 스캔한 모든 파일의 타입 계층과 대입이다. 다른 파일이 바꿀 수 있는 필드·최상위
/// 변수를 가려낸다. AST는 보관하지 않는다.
///
/// 필드 대입은 이름으로만 본다 — `obj.ch = …`의 `obj`가 어느 타입인지 구문으로는 알
/// 수 없다. 최상위 변수 대입은 그 파일의 import로 보이는 변수만 쓴 것으로 본다. 어느
/// 쪽이든 다시 쓰지 않는 이름을 썼다고 할 수는 있어도 반대로 틀리지는 않는다.
final class _ProjectBindings {
  _ProjectBindings(String root, String? packageName)
    : types = TypeHierarchy(root, packageName);

  final TypeHierarchy types;

  /// 이름별로, `obj.이름 = …`을 쓴 파일이다.
  final _fieldWriters = <String, Set<String>>{};

  /// 이름별로, 접두사 없이 써서 어느 지역 선언·감싸는 타입의 멤버에도 묶이지 않은
  /// 파일이다. 같은 라이브러리나 import한 라이브러리의 최상위 변수일 수 있다.
  final _bareWriters = <String, Set<String>>{};

  /// 이름별로, `접두사.이름 = …`을 쓴 파일과 그 접두사다.
  final _prefixedWriters = <String, Set<({String unit, String prefix})>>{};

  /// 이름별로, 본문에서 그 이름을 쓴 타입이다. 물려받은 필드일 수 있다.
  final _typeWriters = <String, Set<VirtualField>>{};

  /// 파일별로 선언한 최상위 이름이다. import한 같은 이름을 가린다.
  final _topLevelNames = <String, Set<String>>{};

  void collect(CompilationUnit unit, String path) {
    types.collect(unit, path);
    final key = TypeHierarchy.unitKey(path);
    for (final name in _assignedNamesIn(unit).fields) {
      (_fieldWriters[name] ??= {}).add(key);
    }
    _topLevelNames[key] = _topLevelNameSummary(unit).names;
    final writes = _OutwardWrites();
    unit.accept(writes);
    for (final name in writes.bare) {
      (_bareWriters[name] ??= {}).add(key);
    }
    for (final (prefix, name) in writes.prefixed) {
      (_prefixedWriters[name] ??= {}).add((unit: key, prefix: prefix));
    }
    for (final (declaration, name) in writes.members) {
      final type = typeDeclarationName(declaration);
      if (type != null) {
        (_typeWriters[name] ??= {}).add((unit: key, type: type, member: name));
      } else if (declaration is ExtensionDeclaration) {
        // extension 안의 `ch = …`·`this.ch = …`는 대상 타입의 필드를 쓴다.
        (_fieldWriters[name] ??= {}).add(key);
      }
    }
  }

  /// [bindings]의 이름 가운데 다른 선언이 바꿀 수 있는 것이다. 없으면 null이다.
  ///
  /// [readNames]는 첫 스캔이 값을 읽은 이름이다. 읽지 않은 필드의 값은 결과에 들지
  /// 않으므로 묻지 않는다 — 모든 필드를 물으면 채널과 무관한 상속 사슬까지 훑는다.
  _Unsettled? unsettled(_FileBindings bindings, Set<String> readNames) {
    final overridden = {
      for (final field in bindings.instanceFields)
        if (readNames.contains(field.member) && types.mayBeOverridden(field))
          (field.type, field.member),
    };
    final written = {
      for (final field in bindings.mutableFields)
        if (readNames.contains(field.member) && _isWrittenElsewhere(field))
          (field.type, field.member),
    };
    final roots = {
      for (final name in bindings.mutableRoots)
        if (readNames.contains(name) && _isRootWritten(bindings.unit, name))
          name,
    };
    return overridden.isEmpty && written.isEmpty && roots.isEmpty
        ? null
        : (overridden: overridden, written: written, roots: roots);
  }

  bool _isWrittenElsewhere(VirtualField field) {
    final writers = _fieldWriters[field.member] ?? const <String>{};
    if (writers.any((from) => _canName(from, field.unit, field.member))) {
      return true;
    }
    final inside = _typeWriters[field.member];
    if (inside == null) return false;
    final subtypes = types.subtypesOf(field.unit, field.type);
    return subtypes.isNotEmpty &&
        inside.any(
          (writer) =>
              subtypes.contains(types.keyOf(writer.unit, writer.type)) &&
              _canName(writer.unit, field.unit, field.member),
        );
  }

  /// [unit]의 최상위 변수 [name]을 다른 파일이 쓸 수 있는지다.
  bool _isRootWritten(String unit, String name) {
    final bare = _bareWriters[name] ?? const <String>{};
    if (bare.any((from) => _bareReaches(from, unit, name))) return true;
    final prefixed = _prefixedWriters[name];
    return prefixed != null &&
        !name.startsWith('_') &&
        prefixed.any(
          (writer) => types.mayImport(writer.unit, writer.prefix, name, unit),
        );
  }

  bool _bareReaches(String from, String unit, String name) {
    // 선언한 파일 안의 쓰기는 그 파일의 재대입 게이트가 본다.
    if (from == unit) return false;
    if (types.mayShareLibrary(from, unit)) return true;
    if (name.startsWith('_')) return false;
    // 자기 라이브러리가 선언한 이름이 import한 이름을 가린다.
    final shadowed = types
        .unitsOfLibrary(from)
        .any((own) => _topLevelNames[own]?.contains(name) ?? false);
    return !shadowed && types.mayImport(from, null, name, unit);
  }

  /// [from] 파일이 [unit]의 [name]을 쓸 수 있는지다. `_x`는 라이브러리 안에서만
  /// 보인다.
  bool _canName(String from, String unit, String name) =>
      !name.startsWith('_') || types.mayShareLibrary(from, unit);
}

/// 파일 하나의 대입 가운데 지역 선언에 묶이지 않는 것이다 — 필드나 다른 파일의
/// 변수를 바꿀 수 있다.
final class _OutwardWrites extends RecursiveAstVisitor<void> {
  /// 접두사 없이 쓴, 지역 선언에도 감싸는 타입의 멤버에도 묶이지 않은 이름이다.
  final bare = <String>{};

  /// `접두사.이름 = …`의 접두사와 이름이다.
  final prefixed = <(String, String)>{};

  /// 타입·extension 선언과, 그 본문에서 `x = …`·`this.x = …`로 쓴 이름이다.
  final members = <(CompilationUnitMember, String)>{};

  /// 범위 노드별로 선언한 이름이다.
  final _declared = Map<AstNode, Set<String>>.identity();

  @override
  void visitAssignmentExpression(AssignmentExpression node) {
    final left = node.leftHandSide;
    if (left is SimpleIdentifier) {
      _write(node, left.name);
    } else if (left is PrefixedIdentifier) {
      if (_mayBeImportPrefix(left)) {
        prefixed.add((left.prefix.name, left.identifier.name));
      }
    } else if (left is PropertyAccess &&
        _EnclosingAssignedNames._bindsEnclosing(left, node)) {
      final owner = node.thisOrAncestorMatching(_isUnitMember);
      if (owner is CompilationUnitMember) {
        members.add((owner, left.propertyName.name));
      }
    }
    super.visitAssignmentExpression(node);
  }

  @override
  void visitAssignedVariablePattern(AssignedVariablePattern node) {
    _write(node, node.name.lexeme);
    super.visitAssignedVariablePattern(node);
  }

  @override
  void visitForEachPartsWithIdentifier(ForEachPartsWithIdentifier node) {
    _write(node, node.identifier.name);
    super.visitForEachPartsWithIdentifier(node);
  }

  static bool _isUnitMember(AstNode node) => node.parent is CompilationUnit;

  /// part 파일의 prefix는 호스트가 선언하므로 모두 후보다.
  static bool _mayBeImportPrefix(PrefixedIdentifier node) {
    final directives = node.thisOrAncestorOfType<CompilationUnit>()!.directives;
    return directives.any(
      (directive) =>
          directive is PartOfDirective ||
          directive is ImportDirective &&
              directive.prefix?.name == node.prefix.name,
    );
  }

  /// [use] 자리에서 접두사 없이 쓴 [name]을 가장 안쪽 선언부터 찾는다. 확인하지
  /// 못하면 바깥 이름을 쓴 것으로 둔다.
  void _write(AstNode use, String name) {
    var child = use;
    for (
      var scope = use.parent;
      scope != null && scope is! CompilationUnit;
      child = scope, scope = scope.parent
    ) {
      if (scope.parent is CompilationUnit && _membersOf(scope) != null) {
        members.add((scope as CompilationUnitMember, name));
        if (!_namesIn(scope).contains(name)) bare.add(name);
        return;
      }
      if (_covers(scope, child) && _namesIn(scope).contains(name)) return;
    }
    bare.add(name);
  }

  /// [scope]가 선언한 이름이 그 자식 [child] 안에서 보이는지다.
  static bool _covers(AstNode scope, AstNode child) => switch (scope) {
    // `if (x case var ch)`의 이름은 guard와 then 쪽에서만 보인다.
    IfStatement() => child == scope.thenStatement || child == scope.caseClause,
    IfElement() => child == scope.thenElement || child == scope.caseClause,
    // 순회할 값은 루프 변수의 범위 밖이다.
    ForStatement(:final forLoopParts) || ForElement(:final forLoopParts) =>
      child != forLoopParts || forLoopParts is ForParts,
    _ => true,
  };

  Set<String> _namesIn(AstNode scope) =>
      _declared[scope] ??= _declaredBy(scope);

  static Set<String> _declaredBy(AstNode scope) => switch (scope) {
    Block(:final statements) => _statementNames(statements),
    SwitchPatternCase(:final statements, :final guardedPattern) => {
      ..._statementNames(statements),
      ..._patternNames(guardedPattern),
    },
    SwitchMember(:final statements) => _statementNames(statements),
    SwitchExpressionCase(:final guardedPattern) => _patternNames(
      guardedPattern,
    ),
    IfStatement(:final caseClause?) ||
    IfElement(:final caseClause?) => _patternNames(caseClause.guardedPattern),
    ForStatement(:final forLoopParts) ||
    ForElement(:final forLoopParts) => switch (forLoopParts) {
      ForPartsWithDeclarations(:final variables) => {
        for (final variable in variables.variables) variable.name.lexeme,
      },
      ForPartsWithPattern(:final variables) => _patternNames(variables.pattern),
      ForEachPartsWithDeclaration(:final loopVariable) => {
        loopVariable.name.lexeme,
      },
      ForEachPartsWithPattern(:final pattern) => _patternNames(pattern),
      _ => const {},
    },
    CatchClause(:final exceptionParameter, :final stackTraceParameter) => {
      ?exceptionParameter?.name.lexeme,
      ?stackTraceParameter?.name.lexeme,
    },
    FunctionExpression(:final parameters) ||
    MethodDeclaration(:final parameters) => _parameterNames(parameters),
    ConstructorDeclaration(:final parameters) => {
      // `this.x`·`super.x`는 본문에 이름을 들이지 않는다 — 본문의 `x = …`는 필드다.
      for (final parameter in parameters.parameters)
        if (parameter is! FieldFormalParameter &&
            parameter is! SuperFormalParameter)
          ?parameter.name?.lexeme,
    },
    _ => {
      for (final member in _membersOf(scope) ?? const <ClassMember>[])
        ...switch (member) {
          FieldDeclaration(:final fields) => [
            for (final variable in fields.variables) variable.name.lexeme,
          ],
          MethodDeclaration(:final name) => [name.lexeme],
          _ => const <String>[],
        },
    },
  };

  static Set<String> _statementNames(List<Statement> statements) => {
    for (var statement in statements) ..._statementName(statement),
  };

  static Iterable<String> _statementName(Statement statement) {
    var node = statement;
    while (node is LabeledStatement) {
      node = node.statement;
    }
    return switch (node) {
      VariableDeclarationStatement(:final variables) => [
        for (final variable in variables.variables) variable.name.lexeme,
      ],
      PatternVariableDeclarationStatement(:final declaration) => _patternNames(
        declaration.pattern,
      ),
      FunctionDeclarationStatement(:final functionDeclaration) => [
        functionDeclaration.name.lexeme,
      ],
      _ => const [],
    };
  }

  static Set<String> _parameterNames(FormalParameterList? parameters) => {
    for (final parameter in parameters?.parameters ?? const <FormalParameter>[])
      ?parameter.name?.lexeme,
  };

  static Set<String> _patternNames(AstNode pattern) {
    final names = _PatternVariableNames();
    pattern.accept(names);
    return names.names;
  }

  /// 멤버를 갖는 선언 [node]의 멤버다. 그런 선언이 아니면 null이다.
  static List<ClassMember>? _membersOf(AstNode node) => switch (node) {
    ClassDeclaration(:final body) => body.members,
    MixinDeclaration(:final body) => body.members,
    EnumDeclaration(:final body) => body.members,
    ExtensionDeclaration(:final body) => body.members,
    ExtensionTypeDeclaration(:final body) => body.members,
    _ => null,
  };
}

/// 패턴이 선언하는 변수 이름이다.
final class _PatternVariableNames extends RecursiveAstVisitor<void> {
  final names = <String>{};

  @override
  void visitDeclaredVariablePattern(DeclaredVariablePattern node) {
    names.add(node.name.lexeme);
    super.visitDeclaredVariablePattern(node);
  }

  @override
  void visitFunctionExpression(FunctionExpression node) {}
}

/// 파일 하나가 선언한, 다른 파일이 바꿀 수 있는 이름이다.
final class _FileBindings {
  _FileBindings(CompilationUnit parsed, String path)
    : unit = TypeHierarchy.unitKey(path) {
    for (final declaration in parsed.declarations) {
      if (declaration is TopLevelVariableDeclaration) {
        for (final variable in declaration.variables.variables) {
          if (_isMutable(variable)) mutableRoots.add(variable.name.lexeme);
        }
        continue;
      }
      final type = typeDeclarationName(declaration);
      if (type == null) continue;
      final members = switch (declaration) {
        ClassDeclaration(:final body) => body.members,
        MixinDeclaration(:final body) => body.members,
        EnumDeclaration(:final body) => body.members,
        _ => const <ClassMember>[],
      };
      for (final field in members.whereType<FieldDeclaration>()) {
        for (final variable in field.fields.variables) {
          final key = (unit: unit, type: type, member: variable.name.lexeme);
          if (!field.isStatic) instanceFields.add(key);
          if (_isMutable(variable)) mutableFields.add(key);
        }
      }
    }
  }

  final String unit;
  final instanceFields = <VirtualField>[];
  final mutableFields = <VirtualField>[];
  final mutableRoots = <String>[];

  static bool _isMutable(VariableDeclaration variable) =>
      !variable.isConst &&
      (!variable.isFinal || variable.isLate && variable.initializer == null);
}

/// services를 직접 import하지 않아 사실을 만들지 않는 파일의 채널 호출 후보다.
/// 수신자가 다른 파일의 채널일 수 있어, 버리지 않고 미해석 호출로 센다.
final class _UnprovenCalls extends RecursiveAstVisitor<void> {
  _UnprovenCalls(this.names);

  final Set<String> names;
  var count = 0;

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (names.contains(node.methodName.name) &&
        node.realTarget != null &&
        (node.argumentList.arguments.isNotEmpty ||
            node.methodName.name == 'receiveBroadcastStream')) {
      count++;
    }
    super.visitMethodInvocation(node);
  }
}

/// 파일이 [type]을 타입이나 생성자로 쓰는지 본다.
final class _TypeMention extends RecursiveAstVisitor<void> {
  _TypeMention(this.type);

  final String type;
  var found = false;

  @override
  void visitNamedType(NamedType node) {
    found = found || node.name.lexeme == type;
    super.visitNamedType(node);
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    found = found || node.methodName.name == type;
    super.visitMethodInvocation(node);
  }
}

/// 파일을 소유한 패키지 기준으로 테스트 소스인지 본다. 테스트의 대입·재정의는
/// 제품 코드의 값을 바꾸지 않는다.
final class _TestSources {
  _TestSources(this.root);

  final String root;
  final _owners = <String, String>{};

  bool contains(String path) => isTestSourceUri(
    'project:${p.posix.joinAll(p.split(p.relative(path, from: _owner(p.dirname(path)))))}',
  );

  String _owner(String directory) => _owners[directory] ??=
      !p.isWithin(root, directory) ||
          File(p.join(directory, 'pubspec.yaml')).existsSync()
      ? (p.isWithin(root, directory) ? directory : root)
      : _owner(p.dirname(directory));
}
