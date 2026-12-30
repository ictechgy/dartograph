/// 값이 빌드 설정에 따라 달라지는지 판정한다.
///
/// 값이 상수라는 것과 모든 빌드에서 같은 값이라는 것은 다르다. analyzer는 `-D`
/// 정의를 몰라 `String.fromEnvironment`를 기본값으로 평가하고, 조건부 import는
/// 여러 라이브러리 가운데 하나만 고른다. 그 결과를 그대로 믿으면 한 빌드의 값을
/// 모든 빌드의 사실로 내게 된다.
library;

import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';

/// import·export 지시문 하나다. [target]은 analyzer가 고른 라이브러리다.
typedef _Directive = ({
  LibraryElement? target,
  String? prefix,
  bool configured,
  List<Combinator> combinators,
});

/// 이름이 라이브러리에 어떻게 들어오는지다.
enum _Provision { none, fixed, configured }

/// 식에 쓰인 선언 하나와 그것을 가리킨 방법이다.
///
/// [byName]이면 최상위 이름을 직접 적은 자리고 [prefix]는 거기 붙인 import
/// 접두사다. 같은 라이브러리를 조건부로도 조건 없이도 import할 수 있어, 이 자리가
/// 실제로 쓴 import는 접두사로만 가려진다. 멤버처럼 이름으로 import를 고르지 않은
/// 자리는 [byName]이 거짓이고, [root]는 그 수신 사슬의 맨 앞에서 최상위 이름을
/// 적은 자리다.
typedef _Reference = ({
  Element element,
  bool byName,
  String? prefix,
  ({Element element, String? prefix})? root,
});

/// 빌드 설정(`-D` 정의, 조건부 import·export)에 따라 달라지는 값을 가려낸다.
///
/// [collect]한 유닛의 지시문만 조건부인지 안다. 다른 패키지가 안에서 쓰는 조건부
/// export는 보지 못한다. 다른 패키지의 상수가 `-D` 정의를 읽는지는
/// (`kReleaseMode`·`kIsWeb`) 상수 초기식으로 본다.
final class BuildDependence {
  final _imports = <LibraryElement, List<_Directive>>{};
  final _exports = <LibraryElement, List<_Directive>>{};

  /// 조건부 지시문이 고른 라이브러리다.
  final _configuredTargets = <LibraryElement>{};

  /// 유닛이 선언한 const 생성자와, 그 생성자가 읽는 식을 담은 노드다.
  final _constructors = <Element, List<AstNode>>{};

  /// 유닛을 모은 라이브러리다.
  final _collected = <LibraryElement>{};

  final _constants = <VariableElement, bool>{};
  final _constructorVerdicts = <Element, bool>{};
  final _imported = <(LibraryElement, Element, String?), _Provision>{};
  final _importedAnyhow = <(LibraryElement, Element), Set<_Provision>>{};

  static const _maxDepth = 64;

  /// [unit]의 지시문과 const 생성자를 모은다. 모든 유닛을 모은 뒤에 묻는다.
  void collect(CompilationUnit unit) {
    final library = unit.declaredFragment?.element;
    if (library == null) return;
    _collected.add(library);
    for (final directive in unit.directives.whereType<NamespaceDirective>()) {
      final target = switch (directive) {
        ImportDirective() => directive.libraryImport?.importedLibrary,
        ExportDirective() => directive.libraryExport?.exportedLibrary,
      };
      final configured = directive.configurations.isNotEmpty;
      if (configured && target != null) _configuredTargets.add(target);
      final directives = directive is ImportDirective ? _imports : _exports;
      directives.putIfAbsent(library, () => []).add((
        target: target,
        prefix: directive is ImportDirective ? directive.prefix?.name : null,
        configured: configured,
        combinators: directive.combinators,
      ));
    }
    unit.accept(_ConstConstructors(_constructors));
  }

  /// [reference]가 조건부 import·export가 고른 선언을 거치는지다.
  bool isConfiguredReference(Expression reference) {
    final library = _libraryOf(reference);
    return library != null && _namesConfigured(reference, library);
  }

  /// [node]에 적힌 이름이 조건부 import·export가 고른 선언인지다.
  bool _namesConfigured(AstNode node, LibraryElement library) {
    final finder = _References();
    node.accept(finder);
    return finder.references.any(
      (reference) => _isConfigured(library, reference),
    );
  }

  /// 상수 [variable]의 값이 빌드 설정에 따라 달라지는지다.
  bool isBuildConstant(VariableElement variable) =>
      _constantDepends(variable, 0, {});

  /// [annotation]이 만드는 객체의 [field] 값이 빌드 설정에 따라 달라지는지다.
  ///
  /// [package]의 어노테이션 생성자는 매개변수 이름이 곧 필드라 그 인자만 본다 —
  /// 같은 어노테이션의 다른 인자가 달라져도 [field]는 그대로다. 프로젝트가 만든
  /// 하위 타입은 생성자가 무엇을 넘기는지 몰라 전체를 본다.
  bool annotationFieldDepends(
    Annotation annotation,
    String field,
    String package,
  ) {
    final library = _libraryOf(annotation);
    if (library == null) return false;
    // `@cfg.api`·`@cfg.EnvApi()` — 어노테이션 이름 자체가 빌드마다 다른 선언일 수
    // 있다.
    if (_namesConfigured(annotation.name, library)) return true;
    final arguments = annotation.arguments;
    final element = annotation.element?.baseElement;
    if (arguments == null) {
      final variable = element is GetterElement ? element.variable : element;
      return variable is VariableElement &&
          _objectFieldDepends(variable, field, package);
    }
    return _argumentsDepend(arguments, element, library, field, package);
  }

  /// `const api = RestApi(…);`처럼 상수에 담긴 어노테이션 객체의 [field]다.
  bool _objectFieldDepends(
    VariableElement variable,
    String field,
    String package,
  ) {
    final initializer = variable.constantInitializer?.unParenthesized;
    final library = variable.library;
    if (library != null && initializer is InstanceCreationExpression) {
      return _argumentsDepend(
        initializer.argumentList,
        initializer.constructorName.element?.baseElement,
        library,
        field,
        package,
      );
    }
    return isBuildConstant(variable);
  }

  bool _argumentsDepend(
    ArgumentList arguments,
    Element? constructor,
    LibraryElement library,
    String field,
    String package,
  ) {
    final uri = constructor?.library?.uri;
    final direct =
        uri != null &&
        uri.scheme == 'package' &&
        uri.pathSegments.firstOrNull == package;
    if (!direct &&
        constructor != null &&
        _constructorDepends(constructor, 0, {})) {
      return true;
    }
    return arguments.arguments.any(
      (argument) =>
          (!direct || argument.correspondingParameter?.name == field) &&
          _depends(argument.argumentExpression, library, 0, {}),
    );
  }

  LibraryElement? _libraryOf(AstNode node) {
    final root = node.root;
    return root is CompilationUnit ? root.declaredFragment?.element : null;
  }

  bool _depends(
    AstNode node,
    LibraryElement library,
    int depth,
    Set<Element> visiting,
  ) {
    // 끝까지 확인하지 못한 사슬은 모든 빌드에서 같다고 주장하지 않는다.
    if (depth > _maxDepth) return true;
    final finder = _References();
    node.accept(finder);
    return finder.readsEnvironment ||
        finder.references.any((reference) {
          final element = reference.element;
          return _isConfigured(library, reference) ||
              (element is VariableElement &&
                  element.isConst &&
                  _constantDepends(element, depth + 1, visiting)) ||
              (element is ConstructorElement &&
                  _constructorDepends(element, depth + 1, visiting));
        });
  }

  bool _constantDepends(
    VariableElement variable,
    int depth,
    Set<Element> visiting,
  ) {
    final known = _constants[variable];
    if (known != null) return known;
    final initializer = variable.constantInitializer;
    final library = variable.library;
    if (initializer == null || library == null || !visiting.add(variable)) {
      return false;
    }
    try {
      return _constants[variable] = _depends(
        initializer,
        library,
        depth,
        visiting,
      );
    } finally {
      visiting.remove(variable);
    }
  }

  /// 프로젝트의 const 생성자가 초기자·기본값·필드 초기식이나 그것이 부르는
  /// 생성자에서 빌드 설정을 읽는지다.
  bool _constructorDepends(
    Element constructor,
    int depth,
    Set<Element> visiting,
  ) {
    final known = _constructorVerdicts[constructor];
    if (known != null) return known;
    final library = constructor.library;
    if (constructor is! ConstructorElement ||
        library == null ||
        !_collected.contains(library)) {
      return false;
    }
    if (depth > _maxDepth) return true;
    // 자기를 다시 부르는 const 생성자는 유효하지 않은 코드다. 끝까지 확인하지
    // 못했으므로 모든 빌드에서 같다고 주장하지 않는다.
    if (!visiting.add(constructor)) return true;
    try {
      return _constructorVerdicts[constructor] = _constructorReads(
        constructor,
        library,
        depth,
        visiting,
      );
    } finally {
      visiting.remove(constructor);
    }
  }

  bool _constructorReads(
    ConstructorElement constructor,
    LibraryElement library,
    int depth,
    Set<Element> visiting,
  ) {
    final nodes = _constructors[constructor];
    // 선언했는데 찾지 못한 생성자는 무엇을 읽는지 모른다. 소스에 없는 생성자
    // (`class Api = EnvApi with M;`, 생성자 없는 enum)는 상위 생성자와 필드
    // 초기식만 실행한다.
    if (nodes == null && constructor.isOriginDeclaration) return true;
    // `const Inherited();`처럼 적지 않은 `super()`도 상위 생성자를 실행한다.
    final parent = constructor.superConstructor?.baseElement;
    if (parent != null && _constructorDepends(parent, depth + 1, visiting)) {
      return true;
    }
    return (nodes ?? const []).any(
          (node) => _depends(node, library, depth, visiting),
        ) ||
        constructor.enclosingElement.fields.any((field) {
          final initializer = field.constantInitializer;
          return !field.isStatic &&
              initializer != null &&
              _depends(initializer, library, depth, visiting);
        });
  }

  /// [library]에서 [reference]가 조건부 지시문을 거쳐야만 보이는 선언인지다.
  bool _isConfigured(LibraryElement library, _Reference reference) {
    final top = _topLevelOf(reference.element);
    final owner = top?.library;
    if (top == null || owner == null || owner == library) return false;
    if (reference.byName) {
      return switch (_importedAs(library, top, reference.prefix)) {
        _Provision.configured => true,
        _Provision.fixed => false,
        _Provision.none => _configuredTargets.contains(owner),
      };
    }
    final provisions = _importedAnyhow[(library, top)] ??= {
      for (final directive in _imports[library] ?? const <_Directive>[])
        _provision(directive, top, {}),
    };
    if (provisions.contains(_Provision.configured)) {
      if (!provisions.contains(_Provision.fixed)) return true;
      // 두 import가 같은 선언을 낸다. 어느 쪽의 객체인지는 수신 사슬의 맨 앞에
      // 적은 이름이 정하고, 그 이름이 없으면 모른다.
      final root = reference.root;
      final rootTop = root == null ? null : _topLevelOf(root.element);
      return rootTop == null ||
          _importedAs(library, rootTop, root!.prefix) != _Provision.fixed;
    }
    // 이름이 보이지 않는 타입의 멤버(`settings.base`)는 import로 가릴 수 없다.
    return !provisions.contains(_Provision.fixed) &&
        _configuredTargets.contains(owner);
  }

  /// [library]에서 접두사 [prefix]로 적은 [top]이 어떻게 들어오는지다. 한 접두사로
  /// 조건 없이도 들어오면 모든 빌드에서 같은 선언이다.
  _Provision _importedAs(LibraryElement library, Element top, String? prefix) {
    return _imported[(library, top, prefix)] ??= () {
      var result = _Provision.none;
      for (final directive in _imports[library] ?? const <_Directive>[]) {
        if (directive.prefix != prefix) continue;
        final provided = _provision(directive, top, {});
        if (provided == _Provision.fixed) return provided;
        if (provided == _Provision.configured) result = provided;
      }
      return result;
    }();
  }

  _Provision _provision(
    _Directive directive,
    Element top,
    Set<LibraryElement> visited,
  ) {
    final target = directive.target;
    final name = top.name;
    if (target == null ||
        name == null ||
        !_passes(directive.combinators, name) ||
        !_exposes(target, top, name)) {
      return _Provision.none;
    }
    if (directive.configured) return _Provision.configured;
    final exports = _exports[target];
    if (top.library == target || exports == null) return _Provision.fixed;
    if (!visited.add(target)) return _Provision.none;
    var result = _Provision.none;
    for (final export in exports) {
      final provided = _provision(export, top, visited);
      if (provided == _Provision.fixed) return provided;
      if (provided == _Provision.configured) result = provided;
    }
    return result;
  }

  static bool _exposes(LibraryElement library, Element top, String name) {
    final exposed = library.exportNamespace.get2(name)?.baseElement;
    return (exposed is GetterElement ? exposed.variable : exposed) == top;
  }

  static bool _passes(List<Combinator> combinators, String name) =>
      combinators.every(
        (combinator) => switch (combinator) {
          ShowCombinator(:final shownNames) => shownNames.any(
            (shown) => shown.name == name,
          ),
          HideCombinator(:final hiddenNames) => hiddenNames.every(
            (hidden) => hidden.name != name,
          ),
        },
      );

  /// [element]를 담은 최상위 선언이다. 지역 선언은 null이다.
  static Element? _topLevelOf(Element element) {
    Element? current = element;
    while (current != null) {
      final enclosing = current.enclosingElement;
      if (enclosing is LibraryElement) return current;
      current = enclosing;
    }
    return null;
  }
}

/// 식이 가리키는 선언과 `-D` 정의 읽기를 모은다.
final class _References extends RecursiveAstVisitor<void> {
  final references = <_Reference>{};
  var readsEnvironment = false;

  void _add(
    Element? element, {
    bool byName = false,
    String? prefix,
    ({Element element, String? prefix})? root,
  }) {
    final base = element?.baseElement;
    if (base == null) return;
    references.add((
      element: base is GetterElement ? base.variable : base,
      byName: byName,
      prefix: prefix,
      root: root,
    ));
    final type = base is ConstructorElement ? base.enclosingElement : null;
    if (type != null &&
        type.library.uri.toString() == 'dart:core' &&
        const {'fromEnvironment', 'hasEnvironment'}.contains(base.name)) {
      readsEnvironment = true;
    }
  }

  static bool _isTopLevel(Element? element) =>
      element?.baseElement.enclosingElement is LibraryElement;

  /// [node] 바로 앞에 붙은 수신자다.
  static Expression? _targetOf(SimpleIdentifier node) => switch (node.parent) {
    PrefixedIdentifier(:final prefix, :final identifier)
        when identifier == node =>
      prefix,
    PropertyAccess(:final realTarget, :final propertyName)
        when propertyName == node =>
      realTarget,
    MethodInvocation(:final realTarget, :final methodName)
        when methodName == node =>
      realTarget,
    _ => null,
  };

  static String? _prefixOf(SimpleIdentifier node) {
    final target = _targetOf(node);
    return target is SimpleIdentifier && target.element is PrefixElement
        ? target.name
        : null;
  }

  /// [target]의 수신 사슬 맨 앞에서 최상위 이름을 적은 자리다.
  static ({Element element, String? prefix})? _rootOf(Expression? target) {
    var node = target?.unParenthesized;
    while (node != null) {
      final name = switch (node) {
        SimpleIdentifier() => node,
        PrefixedIdentifier(:final identifier) => identifier,
        PropertyAccess(:final propertyName) => propertyName,
        MethodInvocation(:final methodName) => methodName,
        _ => null,
      };
      if (name == null) return null;
      final element = name.element?.baseElement;
      if (element != null && _isTopLevel(element)) {
        return (
          element: element is GetterElement ? element.variable : element,
          prefix: _prefixOf(name),
        );
      }
      node = _targetOf(name)?.unParenthesized;
    }
    return null;
  }

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    final element = node.element;
    if (_isTopLevel(element)) {
      _add(element, byName: true, prefix: _prefixOf(node));
    } else {
      _add(element, root: _rootOf(_targetOf(node)));
    }
  }

  @override
  void visitNamedType(NamedType node) {
    _add(node.element, byName: true, prefix: node.importPrefix?.name.lexeme);
    super.visitNamedType(node);
  }

  @override
  void visitConstructorName(ConstructorName node) {
    final type = node.type.element;
    _add(
      node.element,
      root: type == null
          ? null
          : (element: type, prefix: node.type.importPrefix?.name.lexeme),
    );
    super.visitConstructorName(node);
  }

  @override
  void visitDotShorthandConstructorInvocation(
    DotShorthandConstructorInvocation node,
  ) {
    _add(node.constructorName.element);
    super.visitDotShorthandConstructorInvocation(node);
  }

  @override
  void visitSuperConstructorInvocation(SuperConstructorInvocation node) {
    _add(node.element);
    super.visitSuperConstructorInvocation(node);
  }

  @override
  void visitRedirectingConstructorInvocation(
    RedirectingConstructorInvocation node,
  ) {
    _add(node.element);
    super.visitRedirectingConstructorInvocation(node);
  }
}

/// const 생성자 선언을 모은다.
final class _ConstConstructors extends RecursiveAstVisitor<void> {
  _ConstConstructors(this.target);

  final Map<Element, List<AstNode>> target;

  @override
  void visitConstructorDeclaration(ConstructorDeclaration node) {
    final element = node.declaredFragment?.element;
    if (element != null && node.constKeyword != null) {
      target[element] = [
        node.parameters,
        ...node.initializers,
        ?node.redirectedConstructor,
      ];
    }
  }

  @override
  void visitPrimaryConstructorDeclaration(PrimaryConstructorDeclaration node) {
    final element = node.declaredFragment?.element;
    if (element != null && node.constKeyword != null) {
      target[element] = [node.formalParameters, ...?node.body?.initializers];
    }
  }
}
