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
/// 대입은 이름으로만 본다 — `obj.ch = …`의 `obj`가 어느 타입인지 구문으로는 알 수
/// 없다. 그래서 다시 쓰지 않는 필드를 썼다고 할 수는 있어도 반대로 틀리지는 않는다.
final class _ProjectBindings {
  _ProjectBindings(String root, String? packageName)
    : types = TypeHierarchy(root, packageName);

  final TypeHierarchy types;

  /// 이름별로, `obj.이름 = …`을 쓴 파일이다.
  final _fieldWriters = <String, Set<String>>{};

  /// 이름별로, 다른 라이브러리의 최상위 변수일 수 있는 이름을 쓴 파일이다.
  final _rootWriters = <String, Set<String>>{};

  /// 이름별로, 본문에서 그 이름을 쓴 타입이다. 물려받은 필드일 수 있다.
  final _typeWriters = <String, Set<VirtualField>>{};

  void collect(CompilationUnit unit, String path) {
    types.collect(unit, path);
    final key = TypeHierarchy.unitKey(path);
    void add(Map<String, Set<String>> writers, String name) =>
        (writers[name] ??= {}).add(key);

    final assigned = _assignedNamesIn(unit);
    for (final name in assigned.fields) {
      add(_fieldWriters, name);
    }
    final declared = _topLevelNameSummary(unit).names;
    for (final name in assigned.bare.followedBy(assigned.prefixed)) {
      if (!declared.contains(name)) add(_rootWriters, name);
    }
    for (final declaration in unit.declarations) {
      final type = typeDeclarationName(declaration);
      if (type == null && declaration is! ExtensionDeclaration) continue;
      final enclosing = _EnclosingAssignedNames();
      declaration.accept(enclosing);
      for (final name in enclosing.names) {
        if (type == null) {
          // extension 안의 `ch = …`·`this.ch = …`는 대상 타입의 필드를 쓴다.
          add(_fieldWriters, name);
        } else {
          (_typeWriters[name] ??= {}).add((
            unit: key,
            type: type,
            member: name,
          ));
        }
      }
    }
  }

  /// [bindings]의 이름 가운데 다른 선언이 바꿀 수 있는 것이다. 없으면 null이다.
  _Unsettled? unsettled(_FileBindings bindings) {
    final overridden = {
      for (final field in bindings.instanceFields)
        if (types.mayBeOverridden(field)) (field.type, field.member),
    };
    final written = {
      for (final field in bindings.mutableFields)
        if (_isWrittenElsewhere(field)) (field.type, field.member),
    };
    final roots = {
      for (final name in bindings.mutableRoots)
        if (_writes(_rootWriters, bindings.unit, name)) name,
    };
    return overridden.isEmpty && written.isEmpty && roots.isEmpty
        ? null
        : (overridden: overridden, written: written, roots: roots);
  }

  bool _isWrittenElsewhere(VirtualField field) {
    if (_writes(_fieldWriters, field.unit, field.member)) return true;
    final writers = _typeWriters[field.member];
    if (writers == null) return false;
    final subtypes = types.subtypesOf(field.unit, field.type);
    return subtypes.isNotEmpty &&
        writers.any(
          (writer) =>
              subtypes.contains(types.keyOf(writer.unit, writer.type)) &&
              _canName(writer.unit, field.unit, field.member),
        );
  }

  bool _writes(Map<String, Set<String>> writers, String unit, String name) =>
      writers[name]?.any((writer) => _canName(writer, unit, name)) ?? false;

  /// [from] 파일이 [unit]의 [name]을 쓸 수 있는지다. `_x`는 라이브러리 안에서만
  /// 보인다.
  bool _canName(String from, String unit, String name) =>
      !name.startsWith('_') || types.libraryOf(from) == types.libraryOf(unit);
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
