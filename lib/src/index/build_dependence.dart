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
  bool configured,
  List<Combinator> combinators,
});

/// 이름이 라이브러리에 어떻게 들어오는지다.
enum _Provision { none, fixed, configured }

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

  /// 유닛이 선언한 const 생성자다.
  final _constructors = <Element, ConstructorDeclaration>{};

  final _constants = <VariableElement, bool>{};
  final _configured = <(LibraryElement, Element), bool>{};

  static const _maxDepth = 64;

  /// [unit]의 지시문과 const 생성자를 모은다. 모든 유닛을 모은 뒤에 묻는다.
  void collect(CompilationUnit unit) {
    final library = unit.declaredFragment?.element;
    if (library == null) return;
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
        configured: configured,
        combinators: directive.combinators,
      ));
    }
    unit.accept(_ConstConstructors(_constructors));
  }

  /// [reference]가 조건부 import·export가 고른 선언을 거치는지다.
  bool isConfiguredReference(Expression reference) {
    final library = _libraryOf(reference);
    if (library == null) return false;
    final finder = _References();
    reference.accept(finder);
    return finder.elements.any((element) => _isConfigured(library, element));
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
    final arguments = annotation.arguments;
    final element = annotation.element?.baseElement;
    if (arguments == null) {
      final variable = element is GetterElement ? element.variable : element;
      if (variable is! VariableElement) return false;
      return _isConfigured(library, variable) ||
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
        finder.elements.any(
          (element) =>
              _isConfigured(library, element) ||
              (element is VariableElement &&
                  element.isConst &&
                  _constantDepends(element, depth + 1, visiting)) ||
              (element is ConstructorElement &&
                  _constructorDepends(element, depth + 1, visiting)),
        );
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

  /// 프로젝트의 const 생성자가 초기자·기본값·필드 초기식에서 빌드 설정을 읽는지다.
  bool _constructorDepends(
    Element constructor,
    int depth,
    Set<Element> visiting,
  ) {
    final declaration = _constructors[constructor];
    final library = constructor.library;
    if (declaration == null || library == null || !visiting.add(constructor)) {
      return false;
    }
    try {
      final type = constructor.enclosingElement;
      return [
            declaration.parameters,
            ...declaration.initializers,
          ].any((node) => _depends(node, library, depth, visiting)) ||
          (type is InterfaceElement &&
              type.fields.any((field) {
                final initializer = field.constantInitializer;
                return !field.isStatic &&
                    initializer != null &&
                    _depends(initializer, library, depth, visiting);
              }));
    } finally {
      visiting.remove(constructor);
    }
  }

  /// [library]에서 [element]가 조건부 지시문을 거쳐야만 보이는지다.
  bool _isConfigured(LibraryElement library, Element element) {
    final top = _topLevelOf(element);
    final owner = top?.library;
    if (top == null || owner == null || owner == library) return false;
    return _configured[(library, top)] ??= _configuredIn(library, top, owner);
  }

  bool _configuredIn(
    LibraryElement library,
    Element top,
    LibraryElement owner,
  ) {
    var configured = false;
    for (final directive in _imports[library] ?? const <_Directive>[]) {
      switch (_provision(directive, top, {})) {
        case _Provision.fixed:
          return false;
        case _Provision.configured:
          configured = true;
        case _Provision.none:
      }
    }
    // 이름이 보이지 않는 타입의 멤버(`settings.base`)는 import로 가릴 수 없다.
    return configured || _configuredTargets.contains(owner);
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
  final elements = <Element>{};
  var readsEnvironment = false;

  void _add(Element? element) {
    final base = element?.baseElement;
    if (base == null) return;
    elements.add(base is GetterElement ? base.variable : base);
    final type = base is ConstructorElement ? base.enclosingElement : null;
    if (type != null &&
        type.library.uri.toString() == 'dart:core' &&
        const {'fromEnvironment', 'hasEnvironment'}.contains(base.name)) {
      readsEnvironment = true;
    }
  }

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) => _add(node.element);

  @override
  void visitNamedType(NamedType node) {
    _add(node.element);
    super.visitNamedType(node);
  }

  @override
  void visitConstructorName(ConstructorName node) {
    _add(node.element);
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

  final Map<Element, ConstructorDeclaration> target;

  @override
  void visitConstructorDeclaration(ConstructorDeclaration node) {
    final element = node.declaredFragment?.element;
    if (element != null && node.constKeyword != null) target[element] = node;
  }
}
