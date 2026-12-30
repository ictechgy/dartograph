import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';

import 'build_dependence.dart';
import 'route_url_rules.dart';

/// 문자열 식을 URL 조각으로 푼 결과다.
final class ResolvedUrl {
  /// 필드를 받는다.
  const ResolvedUrl(this.parts);

  /// 리터럴·보간·query 꼬리 조각이다.
  final List<UrlPart> parts;

  /// 첫 조각이 감싸는 함수의 매개변수(또는 그 속성)에서 온 값인지다. 경로를
  /// 그대로 흘려보내는 선언되지 않은 래퍼 싱크(`http-wrapper-undeclared:`)를
  /// 세는 데 쓴다.
  bool get leadingParameter {
    final merged = mergeUrlLiterals(parts);
    final first = merged.isEmpty ? null : merged.first;
    return first is ValueUrlPart && first.fromParameter;
  }

  /// 모든 조각이 리터럴이면 이어 붙인 값, 아니면 null이다.
  String? get literal {
    final merged = mergeUrlLiterals(parts);
    if (merged.isEmpty) return '';
    if (merged.length != 1) return null;
    final only = merged.first;
    return only is LiteralUrlPart ? only.text : null;
  }
}

/// 프로젝트 전체에서 모은 값 선언이다 — 파일 밖 `final`·`const` 선언을 증명할 수
/// 있을 때 치환하는 데 쓴다.
final class ValueDeclarations {
  /// 빈 색인을 만든다.
  ValueDeclarations();

  final _initializers = <Element, Expression>{};

  /// 분석한 유닛 안의 하위 타입이 getter·필드로 재정의한 인스턴스 필드다.
  final _overridden = <Element>{};

  /// 빌드 설정에 따라 달라지는 값의 판정이다.
  final build = BuildDependence();

  /// [unit]의 최상위 변수·static 필드·초기식이 있는 final 인스턴스 필드를 모은다.
  ///
  /// final·const만 모은다 — 다시 대입될 수 있는 변수는 초기식만으로 값을 증명할
  /// 수 없다. 초기식이 있는 final 필드는 생성자가 다시 대입할 수 없다(컴파일 오류).
  /// 인스턴스 필드는 암묵적 getter라 하위 타입이 재정의할 수 있다 — 분석한 유닛
  /// 안에 같은 이름을 재정의하는 멤버가 있으면 초기식을 믿지 않는다. 모든 유닛을
  /// 모은 뒤에 [initializerOf]를 불러야 한다.
  ///
  /// [overrides]가 거짓이면 이 유닛의 타입이 하는 재정의는 적지 않는다(출력에서
  /// 뺀 테스트 유닛). 값 선언은 제품 코드가 참조할 수 있어 그대로 모은다.
  void collect(CompilationUnit unit, {bool overrides = true}) {
    build.collect(unit);
    unit.accept(_DeclarationCollector(this, overrides: overrides));
  }

  /// 증명된 초기식이다.
  Expression? initializerOf(Element element) =>
      _overridden.contains(element) ? null : _initializers[element];

  /// 분석한 유닛 안의 하위 타입이 [element](인스턴스 필드)를 재정의하는지다.
  /// 재정의된 필드를 읽는 식은 그 getter가 돌려주는 다른 객체를 가리킬 수 있다.
  bool isOverridden(Element element) => _overridden.contains(element);
}

final class _DeclarationCollector extends RecursiveAstVisitor<void> {
  _DeclarationCollector(this.target, {required this.overrides});

  final ValueDeclarations target;

  /// 이 유닛의 타입 선언에서 재정의를 적는지다.
  final bool overrides;

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    final element = node.declaredFragment?.element;
    final initializer = node.initializer;
    final list = node.parent;
    final fixed =
        list is VariableDeclarationList && (list.isFinal || list.isConst);
    if (initializer != null &&
        fixed &&
        (element is TopLevelVariableElement || element is FieldElement)) {
      target._initializers[element!] = initializer;
    }
    super.visitVariableDeclaration(node);
  }

  @override
  void visitClassDeclaration(ClassDeclaration node) {
    _recordOverrides(node.declaredFragment?.element);
    super.visitClassDeclaration(node);
  }

  @override
  void visitMixinDeclaration(MixinDeclaration node) {
    _recordOverrides(node.declaredFragment?.element);
    super.visitMixinDeclaration(node);
  }

  @override
  void visitEnumDeclaration(EnumDeclaration node) {
    _recordOverrides(node.declaredFragment?.element);
    super.visitEnumDeclaration(node);
  }

  /// `class RealApi = BaseApi with Replacement;`도 타입 선언이다.
  @override
  void visitClassTypeAlias(ClassTypeAlias node) {
    _recordOverrides(node.declaredFragment?.element);
    super.visitClassTypeAlias(node);
  }

  /// [type]에서 상위 타입의 인스턴스 필드를 대신하는 getter·필드를 적는다.
  ///
  /// 두 가지를 본다. 하나는 [type]이 직접 선언한 getter·필드가 가리는 상위
  /// 필드다. 다른 하나는 [type]이 본문에 아무것도 선언하지 않아도 물려받은 구현이
  /// 달라지는 경우다 — `class RealApi extends BaseApi with Replacement {}`에서는
  /// mixin의 getter가 `BaseApi`의 필드를 대신하고, `class Actual extends Other
  /// implements Config {}`에서는 `Other`의 getter가 `Config`의 필드 자리를
  /// 채운다. analyzer가 고른 구체 구현([InterfaceElement.inheritedConcreteMembers])
  /// 이 그 필드의 getter가 아니면 필드 초기식은 이 타입의 값이 아니다.
  void _recordOverrides(InterfaceElement? type) {
    if (type == null || !overrides) return;
    final names = <String>{
      for (final getter in type.getters)
        if (!getter.isStatic) ?getter.name,
      for (final field in type.fields)
        if (!field.isStatic) ?field.name,
    };
    Map<Name, ExecutableElement> concrete;
    try {
      concrete = type.inheritedConcreteMembers;
    } on Object {
      // 오류가 있는 계층(순환 상속 등)에서는 물려받은 구현을 알 수 없다.
      concrete = const {};
    }
    for (final supertype in type.allSupertypes) {
      final owner = supertype.element;
      for (final field in owner.fields) {
        final name = field.name;
        if (field.isStatic || name == null) continue;
        // 다른 라이브러리의 private 이름은 재정의가 아니라 별개 멤버다.
        final private = name.startsWith('_');
        if (names.contains(name)) {
          if (!private || owner.library == type.library) {
            target._overridden.add(field);
          }
          continue;
        }
        final inherited = concrete[Name.forLibrary(owner.library, name)];
        final getter = inherited?.baseElement;
        if (getter is GetterElement && getter.variable != field) {
          target._overridden.add(field);
        }
      }
    }
  }
}

/// 문자열 식을 URL 조각으로 푸는 해석기다.
///
/// 문자열 리터럴·인접 문자열·보간·`+` 연결·상수(analyzer 상수 평가)·증명된
/// final 선언과 다시 대입되지 않는 지역 변수를 따라간다. 풀지 못한 식은 값
/// 조각으로 남긴다 — 추측해 리터럴로 만들지 않는다. 빌드 설정에 따라 달라지는
/// 값([BuildDependence])도 값 조각이다.
final class RouteValueResolver {
  /// 프로젝트 [declarations]로 해석기를 만든다.
  RouteValueResolver(this.declarations);

  /// 파일 밖 선언 색인이다.
  final ValueDeclarations declarations;

  static const _maxDepth = 12;

  /// 식 하나를 풀 때 쓰는 조각 수·문자 수·방문 수 상한이다. 정규 템플릿 상한
  /// ([maxRouteTemplateLength])의 몇 배면 실제 URL에는 충분하다. 선언이 서로를
  /// 여러 번 보간하면 펼친 결과가 지수로 커지므로, 상한을 넘으면 식 전체를 값
  /// 조각 하나로 내린다.
  static const _maxParts = 512;
  static const _maxCharacters = 4 * maxRouteTemplateLength;
  static const _maxSteps = 4096;

  /// 상한을 넘어 값 조각으로 내린 식의 수다(`route-value-budget:`).
  var budgetExceeded = 0;

  /// 빌드 설정에 따라 달라지는 값을 읽어 값 조각으로 내린 식과 어노테이션이다
  /// (`route-environment-values:`).
  final buildDependent = <AstNode>{};

  /// 프로젝트 선언(최상위·필드)의 풀이 결과와, 그 풀이가 빌드 설정에 달린 값을
  /// 만났는지다. 문맥과 무관해 한 번만 푼다.
  final _declarationParts =
      <Element, ({List<UrlPart> parts, bool buildDependent})>{};

  /// 함수 본문마다 한 번 훑은 지역 변수 표다.
  final _localTables = <FunctionBody, _LocalTable>{};

  var _partCount = 0;
  var _characters = 0;
  var _steps = 0;

  /// 깊이·순환 때문에 값 조각으로 끊은 횟수다. 끊긴 결과는 문맥에 따라 달라져
  /// 메모하지 않는다.
  var _cuts = 0;

  /// 지금 푸는 식이 빌드 설정에 따라 달라지는 값을 만났는지다.
  var _buildDependent = false;

  /// [expression]을 조각으로 푼다.
  ResolvedUrl resolve(Expression expression) {
    _partCount = 0;
    _characters = 0;
    _steps = 0;
    _buildDependent = false;
    try {
      final parts = _parts(expression, 0, <Element>{});
      if (_buildDependent) buildDependent.add(expression);
      return ResolvedUrl(parts);
    } on _BudgetExceeded {
      budgetExceeded++;
      return ResolvedUrl([
        ValueUrlPart(fromParameter: _parameterDerived(expression)),
      ]);
    }
  }

  /// 만든 조각을 예산에 올린다.
  List<UrlPart> _charge(List<UrlPart> parts) {
    _partCount += parts.length;
    for (final part in parts) {
      if (part is LiteralUrlPart) _characters += part.text.length;
    }
    if (_partCount > _maxParts || _characters > _maxCharacters) {
      throw const _BudgetExceeded();
    }
    return parts;
  }

  List<UrlPart> _parts(
    Expression expression,
    int depth,
    Set<Element> visiting,
  ) {
    if (++_steps > _maxSteps) throw const _BudgetExceeded();
    if (depth > _maxDepth) {
      _cuts++;
      return _charge([const ValueUrlPart()]);
    }
    final node = expression.unParenthesized;
    return switch (node) {
      SimpleStringLiteral(:final value) => _charge([LiteralUrlPart(value)]),
      AdjacentStrings(:final strings) => [
        for (final string in strings) ..._parts(string, depth + 1, visiting),
      ],
      StringInterpolation() => _interpolation(node, depth, visiting),
      BinaryExpression() when node.operator.lexeme == '+' => _concatenation(
        node,
        depth,
        visiting,
      ),
      _ => _reference(node, depth, visiting),
    };
  }

  List<UrlPart> _interpolation(
    StringInterpolation node,
    int depth,
    Set<Element> visiting,
  ) => [
    for (final element in node.elements)
      if (element is InterpolationString)
        ..._charge([LiteralUrlPart(element.value)])
      else if (element is InterpolationExpression)
        ..._interpolated(element.expression, depth, visiting),
  ];

  /// 보간식 하나다. 증명된 query 꼬리 지역 변수는 꼬리 조각이 된다.
  List<UrlPart> _interpolated(
    Expression expression,
    int depth,
    Set<Element> visiting,
  ) {
    final local = _localVariable(expression);
    if (local != null && _isQueryTailLocal(expression, local)) {
      return _charge([const QueryTailUrlPart()]);
    }
    return _parts(expression, depth + 1, visiting);
  }

  List<UrlPart> _concatenation(
    BinaryExpression node,
    int depth,
    Set<Element> visiting,
  ) {
    final type = node.staticType;
    if (type == null || !type.isDartCoreString) {
      return _charge([const ValueUrlPart()]);
    }
    return [
      ..._parts(node.leftOperand, depth + 1, visiting),
      ..._interpolated(node.rightOperand, depth, visiting),
    ];
  }

  /// 식별자·속성 참조를 상수 값·증명된 초기식으로 푼다.
  List<UrlPart> _reference(Expression node, int depth, Set<Element> visiting) {
    final element = referencedVariable(node);
    final opaque = ValueUrlPart(fromParameter: _parameterDerived(node));
    if (element == null) return _charge([opaque]);
    if (declarations.build.isConfiguredReference(node)) {
      if (element.isConst || declarations.initializerOf(element) != null) {
        _buildDependent = true;
      }
      return _charge([opaque]);
    }
    if (element.isConst) {
      // 빌드마다 다른 상수는 평가한 값 대신 초기식을 따라가, 달라지는 조각만
      // 값으로 남긴다(`'$apiBase/v1'`의 `/v1`은 그대로다).
      if (declarations.build.isBuildConstant(element)) {
        _buildDependent = true;
      } else {
        final constant = element.computeConstantValue()?.toStringValue();
        if (constant != null) return _charge([LiteralUrlPart(constant)]);
      }
    }
    final known = _declarationParts[element];
    if (known != null) {
      if (known.buildDependent) _buildDependent = true;
      return _charge(known.parts);
    }
    if (!visiting.add(element)) {
      _cuts++;
      return _charge([opaque]);
    }
    try {
      final declared = declarations.initializerOf(element);
      final initializer = declared ?? _localInitializer(node, element);
      if (initializer == null) return _charge([opaque]);
      final cuts = _cuts;
      final outer = _buildDependent;
      _buildDependent = false;
      final parts = _parts(initializer, depth + 1, visiting);
      if (declared != null && cuts == _cuts) {
        _declarationParts[element] = (
          parts: mergeUrlLiterals(parts),
          buildDependent: _buildDependent,
        );
      }
      _buildDependent = _buildDependent || outer;
      return parts;
    } finally {
      visiting.remove(element);
    }
  }

  /// 증명된 [element]의 초기식이다. 파일 밖 final·const 선언과, [usage]를
  /// 감싸는 함수에서 다시 대입되지 않는 지역 변수만 돌려준다. 조건부 import가
  /// 고른 선언은 다른 빌드에서 다른 선언이라 초기식을 돌려주지 않는다.
  Expression? initializerOf(Expression usage, VariableElement element) {
    final initializer = selectedInitializerOf(usage, element);
    if (initializer != null &&
        declarations.build.isConfiguredReference(usage)) {
      buildDependent.add(usage);
      return null;
    }
    return initializer;
  }

  /// 분석기가 고른 선언의 초기식이다. 조건부 import가 고른 선언도 그대로 돌려주고
  /// 한계로 세지 않는다 — 값을 확정하는 데 쓰지 않는다.
  Expression? selectedInitializerOf(
    Expression usage,
    VariableElement element,
  ) => declarations.initializerOf(element) ?? _localInitializer(usage, element);

  /// 다시 대입되지 않는 지역 변수의 초기식이다.
  Expression? _localInitializer(Expression usage, VariableElement element) {
    if (element is! LocalVariableElement) return null;
    final scope = _outermostBody(usage);
    if (scope == null) return null;
    final table = _localTables[scope] ??= _LocalTable.of(scope);
    return table.assigned.contains(element)
        ? null
        : table.initializers[element];
  }

  LocalVariableElement? _localVariable(Expression expression) {
    final element = referencedVariable(expression);
    return element is LocalVariableElement ? element : null;
  }

  /// 초기식의 비어 있지 않은 값이 모두 `?`로 시작하고 나머지가 빈 문자열인
  /// 지역 변수인지다(`compose.suffix`).
  bool _isQueryTailLocal(Expression usage, LocalVariableElement element) {
    final initializer = _localInitializer(usage, element);
    return initializer != null && _queryTail(initializer) != _Tail.no;
  }

  _Tail _queryTail(Expression expression) {
    final node = expression.unParenthesized;
    if (node is ConditionalExpression) {
      final left = _queryTail(node.thenExpression);
      final right = _queryTail(node.elseExpression);
      if (left == _Tail.no || right == _Tail.no) return _Tail.no;
      return left == _Tail.query || right == _Tail.query
          ? _Tail.query
          : _Tail.empty;
    }
    if (node is BinaryExpression && node.operator.lexeme == '+') {
      return _queryTail(node.leftOperand) == _Tail.query
          ? _Tail.query
          : _Tail.no;
    }
    final first = _firstLiteral(node);
    if (first == null) return _Tail.no;
    if (first.isEmpty && node is SimpleStringLiteral) return _Tail.empty;
    return first.startsWith('?') ? _Tail.query : _Tail.no;
  }

  String? _firstLiteral(Expression node) => switch (node) {
    SimpleStringLiteral(:final value) => value,
    StringInterpolation(:final elements) =>
      elements.firstOrNull is InterpolationString
          ? (elements.first as InterpolationString).value
          : null,
    AdjacentStrings(:final strings) => _firstLiteral(strings.first),
    _ => null,
  };
}

enum _Tail { no, empty, query }

/// 식 하나의 풀이가 예산을 넘었다는 신호다.
final class _BudgetExceeded implements Exception {
  const _BudgetExceeded();
}

/// 식이 매개변수나 매개변수의 속성(`endpoint.path`)인지다.
bool _parameterDerived(Expression expression) {
  final node = expression.unParenthesized;
  if (referencedVariable(node) is FormalParameterElement) return true;
  final target = switch (node) {
    PrefixedIdentifier(:final prefix) => prefix,
    PropertyAccess() => node.realTarget,
    _ => null,
  };
  return target != null && referencedVariable(target) is FormalParameterElement;
}

/// 식이 가리키는 변수 element다(getter는 그 변수로 바꾼다).
VariableElement? referencedVariable(Expression expression) {
  final element = switch (expression.unParenthesized) {
    SimpleIdentifier(:final element) => element,
    PrefixedIdentifier(:final element) => element,
    PropertyAccess(:final propertyName) => propertyName.element,
    _ => null,
  };
  final base = element?.baseElement;
  return switch (base) {
    GetterElement() => base.variable,
    VariableElement() => base,
    _ => null,
  };
}

/// [node]를 감싸는 가장 바깥 함수 본문이다 — 지역 변수 선언과 대입을 찾는 범위다.
FunctionBody? _outermostBody(AstNode node) {
  FunctionBody? found;
  for (AstNode? current = node; current != null; current = current.parent) {
    if (current is FunctionBody) found = current;
    final member =
        current is ClassMember ||
        (current is CompilationUnitMember && current.parent is CompilationUnit);
    if (member) break;
  }
  return found;
}

/// 함수 본문 하나의 지역 변수 초기식과 쓰기다. 변수마다 본문을 다시 훑으면 지역
/// 변수가 많은 함수에서 시간이 2차로 늘므로 한 번만 훑는다.
///
/// 쓰기는 문법 노드를 열거하지 않고 쓰기 문맥으로 판정한다 — 대입·복합 대입·
/// 증감뿐 아니라 `for (x in …)`의 루프 대상과 패턴 대입(`(x, _) = …`)도 같은
/// 변수를 다시 쓴다.
final class _LocalTable extends RecursiveAstVisitor<void> {
  _LocalTable._();

  /// [body]를 훑어 표를 만든다.
  factory _LocalTable.of(FunctionBody body) {
    final table = _LocalTable._();
    body.accept(table);
    return table;
  }

  /// 초기식이 있는 선언의 초기식이다.
  final initializers = <Element, Expression>{};

  /// 다시 쓰이는 변수다(지역 변수가 아닌 쓰기 대상도 든다).
  final assigned = <Element>{};

  void _write(Element? element) {
    if (element != null) assigned.add(element);
  }

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    final element = node.declaredFragment?.element;
    final initializer = node.initializer;
    if (element != null && initializer != null) {
      initializers[element] = initializer;
    }
    super.visitVariableDeclaration(node);
  }

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    if (node.inSetterContext()) _write(node.element);
    super.visitSimpleIdentifier(node);
  }

  @override
  void visitAssignmentExpression(AssignmentExpression node) {
    _write(node.writeElement?.baseElement);
    super.visitAssignmentExpression(node);
  }

  @override
  void visitPostfixExpression(PostfixExpression node) {
    _write(node.writeElement?.baseElement);
    super.visitPostfixExpression(node);
  }

  @override
  void visitPrefixExpression(PrefixExpression node) {
    _write(node.writeElement?.baseElement);
    super.visitPrefixExpression(node);
  }

  @override
  void visitForEachPartsWithIdentifier(ForEachPartsWithIdentifier node) {
    _write(node.identifier.element);
    super.visitForEachPartsWithIdentifier(node);
  }

  @override
  void visitAssignedVariablePattern(AssignedVariablePattern node) {
    _write(node.element);
    super.visitAssignedVariablePattern(node);
  }
}
