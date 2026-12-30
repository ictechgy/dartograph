/// isthmus http 도메인의 `route-call` 생산자다(GRAPH-EXCHANGE "HTTP 경계").
///
/// analyzer가 해석한 프로젝트 유닛에서 package:http·dio·retrofit.dart·chopper
/// 호출과 사용자가 선언한 래퍼(`http-wrappers` v1) 호출을 찾아 (method, 정규
/// 경로 템플릿) 사실로 낸다. 라이브러리 신원은 element의 라이브러리 URI로만
/// 판정하고, 조립 규칙은 [composeRoute](url-compose 벡터)를 쓴다. 증명하지
/// 못한 경로·동사·신원은 dynamic 사실과 호출 측 limitation으로 남긴다 —
/// 추측한 사실은 거짓 `route-call-without-decl` error가 되기 때문이다.
library;

import 'dart:convert';
import 'dart:io';

import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/constant/value.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:path/path.dart' as p;

import 'analyzer_graph_index.dart';
import 'bridge_index.dart'
    show enclosingFactSymbol, rejectFactControlCharacters;
import '../core/generated_files.dart';
import 'http_wrappers.dart';
import 'route_client_models.dart';
import 'route_url_rules.dart';
import 'route_value_resolver.dart';

/// `route-call` 사실과 추출 한계다.
final class RouteCallIndexResult {
  /// 결정적으로 정렬된 사실과 한계를 담는다.
  const RouteCallIndexResult(this.facts, this.limitations);

  /// GRAPH-EXCHANGE `route-call` fact 객체다.
  final List<Map<String, Object?>> facts;

  /// 사실로 만들지 못한 근거의 계수와 유형이다(호출 측·체인 전용 접두사).
  final List<String> limitations;
}

/// [rootPath] 패키지의 HTTP 클라이언트 호출을 `route-call` 사실로 만든다.
///
/// `symbol.usr`는 `dartograph impact [rootPath]`와 같은 그래프 선언 ID다.
/// [projectRootPath]는 교환 문서의 `project`(위치 경로의 기준)이며 `bridges`와
/// 같은 규칙으로 [rootPath]를 포함해야 한다. [wrappers] 중 `dart` 선언만
/// 적용한다. [includeTests]가 거짓이면 `test/`·`integration_test/`의 호출을 내지
/// 않는다.
Future<RouteCallIndexResult> indexRouteCalls(
  String rootPath, {
  String? projectRootPath,
  List<HttpWrapperDeclaration> wrappers = const [],
  bool includeTests = false,
}) async {
  final root = Directory(rootPath).absolute.resolveSymbolicLinksSync();
  final pathBase = projectRootPath == null
      ? root
      : Directory(projectRootPath).absolute.resolveSymbolicLinksSync();
  if (!p.equals(pathBase, root) && !p.isWithin(pathBase, root)) {
    throw ArgumentError.value(
      projectRootPath,
      'projectRootPath',
      'must contain the package root',
    );
  }
  final linkedDirectories = LinkedDirectoryVisits();
  final units = await resolveProjectUnits(
    root,
    linkedDirectories: linkedDirectories,
  );
  final scan = _RouteScan(
    root: root,
    pathBase: pathBase,
    wrappers: [
      for (final wrapper in wrappers)
        if (wrapper.language == 'dart') wrapper,
    ],
    includeTests: includeTests,
  );
  scan.prepare(units);
  for (final unit in units) {
    scan.scanUnit(unit);
  }
  final result = scan.result();
  if (linkedDirectories.skipped.isEmpty &&
      linkedDirectories.unreadable.isEmpty) {
    return result;
  }
  // 건너뛴 링크 경로의 호출은 사실이 아니다(같은 소스가 남은 경로에서 사실이 된다).
  // 읽지 못한 디렉터리 안의 호출은 관측하지 못했다.
  return RouteCallIndexResult(result.facts, [
    ...result.limitations,
    if (linkedDirectories.skipped.isNotEmpty)
      skippedLinkedDirectoriesLimitation(linkedDirectories.skipped.length),
    if (linkedDirectories.unreadable.isNotEmpty)
      unreadableDirectoriesLimitation(linkedDirectories.unreadable.length),
  ]);
}

/// 패키지 해석 실패를 세는 HTTP 클라이언트 패키지다.
const _clientPackages = {'http', 'dio', 'retrofit', 'chopper'};

/// dio 요청을 바꾸는 쓰기 대상 속성이다.
const _rewrittenProperties = {'path', 'baseUrl', 'method'};

/// 한 번의 스캔 상태다.
final class _RouteScan {
  _RouteScan({
    required this.root,
    required this.pathBase,
    required this.wrappers,
    required this.includeTests,
  }) : wrapperHits = List.filled(wrappers.length, 0);

  final String root;
  final String pathBase;
  final List<HttpWrapperDeclaration> wrappers;
  final bool includeTests;
  final List<int> wrapperHits;

  final declarations = ValueDeclarations();
  late final resolver = RouteValueResolver(declarations);
  final facts = <Map<String, Object?>>[];

  /// base·동사 설정이 다시 쓰인 dio·BaseOptions 변수다.
  final dioMutated = <Element>{};

  /// `x.options.baseUrl =`처럼 설정 쓰기가 거쳐 간 dio·BaseOptions 변수다
  /// ([dioMutated]는 변수 자체를 다시 대입한 것도 담는다).
  final dioConfigWritten = <Element>{};

  /// `Dio(options)`에 인자로 넘긴 횟수다. 두 dio가 같은 BaseOptions 객체를 쓰면
  /// 한쪽의 `dio.options` 쓰기가 다른 쪽도 바꾼다.
  final optionsUses = <Element, int>{};

  /// 새 `Dio(…)`·`BaseOptions(…)` 생성식이 아닌 값이 한 번이라도 담긴 dio·
  /// BaseOptions 변수다(별칭·주입받은 필드·매개변수). 이런 변수를 거친 설정
  /// 쓰기는 어느 객체를 바꾸는지 모른다.
  final dioShared = <Element>{};

  /// 새 `Dio(…)`·`BaseOptions(…)` 생성식이 담기는 것을 본 변수다. 여기에 있고
  /// [dioShared]에 없는 변수만 자기 객체를 혼자 가진다고 증명된다 — 값이 어디서
  /// 오는지 보지 못한 변수(새 for-in 변수, 다른 패키지의 필드 등)는 증명되지
  /// 않은 쪽이다.
  final dioOwned = <Element>{};

  /// dio 변수의 설정 객체와 같은 객체일 수 있는 변수다. `Dio(opts)`·
  /// `e.options = opts`의 `opts`(BaseOptions 변수)와 `Dio(d.options)`·
  /// `e.options = d.options`의 `d`(dio 변수)다. dio의 신원(어느 클라이언트인가)과
  /// 그 설정 객체의 공유는 따로 따진다 — 새로 만든 dio도 남의 설정 객체를 들 수
  /// 있다.
  final dioOptionsLinks = <VariableElement, Set<VariableElement>>{};

  /// 설정 객체가 어디서 왔는지 따라갈 수 없는 dio 변수다(`Dio(make())`, 프로젝트
  /// 하위 타입의 생성자).
  final dioOptionsOpaque = <VariableElement>{};

  /// 설정 객체의 내용(`x.options.baseUrl = …`)이 쓰인 dio 변수다. 그 쓰기는
  /// [dioOptionsLinks]로 이어진 변수의 설정도 바꾼다.
  final dioContentWritten = <VariableElement>{};

  /// 누구의 것인지 모르는 dio 설정 쓰기가 있었다 — 모든 리터럴 base를 버린다.
  var dioGlobalUnknown = false;

  /// 수신 객체를 해석하지 못한 대입(`dynamicValue.client = d`)이 쓴 속성 이름이다.
  /// 같은 이름의 필드는 보지 못한 값을 담을 수 있다.
  final dioUnseenWrites = <String>{};

  /// dio RequestOptions의 path·baseUrl·method를 바꾸는 위치 수다.
  final rewrites = <String, int>{};

  /// 생성자 호출이 `baseUrl`을 넘기는 retrofit.dart 서비스 타입이다.
  final retrofitOverridden = <Element>{};

  final coverage = <String, int>{};
  final unresolvedImports = <String, int>{};
  var ambiguousJoins = 0;
  var undeclaredSinks = 0;
  var generatedUnscanned = 0;

  /// 전역 사전 조사: 값 선언, dio 설정 쓰기, 요청 재작성, retrofit base 재정의.
  ///
  /// [includeTests]가 거짓이면 테스트 유닛의 쓰기는 보지 않는다 — 출력에서 뺀
  /// 테스트가 제품 호출의 base·동사를 바꾸면 안 된다. 값 선언은 제품 코드가
  /// 참조할 수 있어 모든 유닛에서 모은다.
  void prepare(List<ResolvedUnitResult> units) {
    for (final unit in units) {
      // 출력에서 뺀 테스트의 Fake 하위 타입이 제품 필드를 재정의한다고 제품
      // 호출의 base를 버리면 안 된다 — 재정의도 쓰기와 같은 범위에서만 모은다.
      declarations.collect(
        unit.unit,
        overrides: includeTests || !_isTestUnit(unit.path),
      );
    }
    for (final unit in units) {
      if (_isGenerated(unit.path)) continue;
      if (!includeTests && _isTestUnit(unit.path)) continue;
      unit.unit.accept(_Prepass(this));
    }
    // 설정 객체의 내용을 쓴 dio와 같은 객체를 들 수 있는 변수도 쓰인 것이다.
    // 출처를 모르는 설정 객체의 쓰기는 누구의 것인지 모른다.
    final pending = [...dioContentWritten];
    final spread = <VariableElement>{};
    while (pending.isNotEmpty) {
      final variable = pending.removeLast();
      if (!spread.add(variable)) continue;
      if (dioOptionsOpaque.contains(variable)) dioGlobalUnknown = true;
      for (final linked in dioOptionsLinks[variable] ?? const {}) {
        markConfigWrite(linked);
        pending.add(linked);
      }
    }
    // 자기 객체를 혼자 가진다고 증명된 변수를 거친 쓰기만 그 변수 하나를
    // 무효화한다. 별칭·주입받은 변수·값의 출처를 보지 못한 변수를 거친 쓰기는
    // 누구의 것인지 모른다 — 모든 리터럴 base를 버린다.
    if (dioConfigWritten.any(
      (variable) =>
          dioShared.contains(variable) ||
          !dioOwned.contains(variable) ||
          dioUnseenWrites.contains(variable.name),
    )) {
      dioGlobalUnknown = true;
    }
  }

  /// [variable]을 거친 설정 쓰기를 적는다.
  void markConfigWrite(VariableElement? variable) {
    // Dio 하위 타입 안의 `options` 필드처럼 라이브러리 필드면 어느 인스턴스인지
    // 모른다. 매개변수로 받은 객체도 호출자가 넘긴 어느 인스턴스인지 모른다.
    // 하위 타입이 getter로 재정의한 필드는 그 getter가 돌려주는 다른 객체를
    // 가리킬 수 있다(`Dio get x => shared`).
    if (variable == null ||
        variable is FormalParameterElement ||
        isFromPackage(variable, 'dio') ||
        declarations.isOverridden(variable)) {
      dioGlobalUnknown = true;
    } else {
      dioMutated.add(variable);
      dioConfigWritten.add(variable);
    }
  }

  bool _isTestUnit(String path) {
    final rootRelative = p.posix.joinAll(p.split(p.relative(path, from: root)));
    return rootRelative.startsWith('test/') ||
        rootRelative.startsWith('integration_test/');
  }

  /// 유닛 하나에서 사실을 모은다.
  void scanUnit(ResolvedUnitResult unit) {
    final test = _isTestUnit(unit.path);
    if (test && !includeTests) return;
    _countUnresolvedImports(unit.unit);
    if (_isGenerated(unit.path)) {
      _checkGenerated(unit);
      return;
    }
    final location = p.posix.joinAll(
      p.split(p.relative(unit.path, from: pathBase)),
    );
    rejectFactControlCharacters(location);
    unit.unit.accept(_CallVisitor(this, unit, location, test));
  }

  void _countUnresolvedImports(CompilationUnit unit) {
    for (final directive in unit.directives.whereType<ImportDirective>()) {
      final uri = directive.uri.stringValue;
      if (uri == null || !uri.startsWith('package:')) continue;
      final package = uri.substring('package:'.length).split('/').first;
      if (!_clientPackages.contains(package)) continue;
      if (directive.libraryImport?.importedLibrary == null) {
        unresolvedImports.update(package, (n) => n + 1, ifAbsent: () => 1);
      }
    }
  }

  /// 생성 파일은 사실을 내지 않는다. 서비스 선언(retrofit.dart·chopper)이 없는
  /// 라이브러리의 생성 파일이 HTTP 호출을 담으면 `generated-client-unscanned:`다.
  void _checkGenerated(ResolvedUnitResult unit) {
    final probe = _ClientCallProbe();
    unit.unit.accept(probe);
    if (!probe.found) return;
    final library = unit.libraryElement;
    final modelled = library.classes.any(
      (type) => _serviceAnnotation(type) != null,
    );
    if (!modelled) generatedUnscanned++;
  }

  /// 사실 하나를 추가한다.
  void emit({
    required ResolvedUnitResult unit,
    required String location,
    required AstNode at,
    required ComposedRoute composed,
    required String? method,
    required bool test,
    String? service,
    String? baseRef,
  }) {
    if (composed.limitation == ambiguousBaseJoinPrefix) ambiguousJoins++;
    final usr = enclosingGraphDeclarationId(at, root);
    final symbol = usr == null
        ? enclosingFactSymbol(at)
        : {'qualifiedName': usr.substring(usr.indexOf('::') + 2), 'usr': usr};
    facts.add({
      'kind': 'route-call',
      'method': ?method,
      if (method == null) 'methodDynamic': true,
      'channel': composed.dynamic ? null : composed.template,
      'dynamic': composed.dynamic,
      'pathAnchor': composed.pathAnchor ?? 'base',
      'authority': ?composed.authority,
      'baseRef': ?baseRef,
      'service': ?service,
      if (composed.dynamic) 'channelPrefix': ?composed.channelPrefix,
      if (composed.queryTailStripped) 'queryTailStripped': true,
      if (composed.maskedSegments > 0)
        'maskedSegments': composed.maskedSegments,
      if (test) 'testSource': true,
      'location': _location(unit, location, at.offset),
      'symbol': ?symbol,
    });
  }

  Map<String, Object?> _location(
    ResolvedUnitResult unit,
    String path,
    int offset,
  ) {
    final line = unit.lineInfo.getLocation(offset).lineNumber;
    final start = unit.lineInfo.getOffsetOfLine(line - 1);
    return {
      'path': path,
      'line': line,
      'column': utf8.encode(unit.content.substring(start, offset)).length + 1,
    };
  }

  /// 결정적으로 정렬한 결과다.
  RouteCallIndexResult result() {
    facts.sort(_compareFacts);
    return RouteCallIndexResult(facts, _limitations());
  }

  List<String> _limitations() {
    final missing = facts.where(_withoutUsr).length;
    final unresolvedWrappers = [
      for (var index = 0; index < wrappers.length; index++)
        if (wrapperHits[index] == 0) 'wrappers[${wrappers[index].position}]',
    ];
    final rewriteSites = rewrites.values.fold(0, (sum, n) => sum + n);
    return [
      if (coverage.isNotEmpty)
        'route-call-coverage: ${_sum(coverage)} call site(s) use HTTP client '
            'APIs this producer does not model (${_breakdown(coverage)}); their '
            'requests are not facts',
      if (unresolvedImports.isNotEmpty)
        'route-call-coverage: ${_sum(unresolvedImports)} import(s) of HTTP '
            'client packages could not be resolved '
            '(${_breakdown(unresolvedImports)}); run dart pub get so their '
            'calls can be identified',
      if (ambiguousJoins > 0)
        'ambiguous-base-join: $ambiguousJoins call(s) join a path without a '
            'leading slash to an unknown dio base URL (simple concatenation); '
            'they are dynamic facts',
      if (rewriteSites > 0)
        'url-rewrite-interceptors: $rewriteSites site(s) rewrite dio '
            'RequestOptions ${_breakdown(rewrites)}; dio and retrofit.dart '
            'calls lose literal bases, rewritten paths become dynamic without '
            'a prefix or authority and rewritten methods become methodDynamic',
      if (resolver.budgetExceeded > 0)
        'route-value-budget: ${resolver.budgetExceeded} URL expression(s) '
            'expand past the resolver budget (declarations that interpolate '
            'each other repeatedly); they are dynamic facts',
      if (resolver.buildDependent.isNotEmpty)
        'route-environment-values: ${resolver.buildDependent.length} URL, '
            'verb or client expression(s) read a value that depends on the '
            'build configuration (fromEnvironment, hasEnvironment or a '
            'conditional import); that value is unknown, not its default',
      if (unresolvedWrappers.isNotEmpty)
        'http-wrapper-unresolved: ${unresolvedWrappers.length} declared dart '
            'wrapper(s) matched no call (${unresolvedWrappers.join(', ')}); '
            'check owner and name against dartograph declaration ids',
      if (undeclaredSinks > 0)
        'http-wrapper-undeclared: $undeclaredSinks HTTP call(s) build their URL '
            'from a parameter of the enclosing function; declare that function '
            'in an http-wrappers file so its callers become facts',
      if (generatedUnscanned > 0)
        'generated-client-unscanned: $generatedUnscanned generated Dart '
            'file(s) contain HTTP client calls without a modelled retrofit.dart '
            'or chopper service declaration; their requests are not facts',
      if (missing > 0)
        'missing-route-usrs: $missing route-call fact(s) have no dartograph '
            'declaration identity (the enclosing declaration did not resolve); '
            'trace cannot continue from them',
    ];
  }

  bool _withoutUsr(Map<String, Object?> fact) {
    final symbol = fact['symbol'] as Map<String, Object?>?;
    return symbol?['usr'] == null;
  }

  /// 선언된 래퍼 [element]이면 그 선언 순번이다.
  int? wrapperFor(Element? element) {
    final key = _wrapperKey(element);
    if (key == null) return null;
    for (var index = 0; index < wrappers.length; index++) {
      final wrapper = wrappers[index];
      if (wrapper.kind == key.kind &&
          wrapper.owner == key.owner &&
          wrapper.name == key.name) {
        return index;
      }
    }
    return null;
  }

  ({String kind, String owner, String name})? _wrapperKey(Element? element) {
    if (element is TopLevelFunctionElement) {
      final name = element.name;
      if (name == null) return null;
      final owner = graphLibraryId(element.library.uri, root);
      return (kind: 'function', owner: owner, name: name);
    }
    final owner = element?.enclosingElement;
    final ownerId = owner == null ? null : graphElementId(owner, root);
    if (ownerId == null) return null;
    if (element is MethodElement && element.name != null) {
      return (kind: 'function', owner: ownerId, name: element.name!);
    }
    if (element is ConstructorElement) {
      final name = element.name;
      return (
        kind: 'constructor',
        owner: ownerId,
        name: name == null || name.isEmpty ? 'new' : name,
      );
    }
    return null;
  }

  /// [node]를 감싸는 실행 선언이 선언된 래퍼인지다. 래퍼 본문의 dynamic 호출은
  /// 래퍼 호출 사실이 대신하므로 내지 않는다.
  bool insideDeclaredWrapper(AstNode node) {
    for (AstNode? current = node; current != null; current = current.parent) {
      final element = switch (current) {
        MethodDeclaration() => current.declaredFragment?.element,
        FunctionDeclaration() => current.declaredFragment?.element,
        ConstructorDeclaration() => current.declaredFragment?.element,
        _ => null,
      };
      if (element != null && wrapperFor(element) != null) return true;
    }
    return false;
  }
}

/// 새 dio를 만드는 package:dio의 생성자가 속한 타입이다.
const _dioConstructors = {'Dio', 'DioForNative', 'DioForBrowser'};

/// [node]가 package:dio가 선언한 [names] 타입의 생성자 호출인지다.
bool _constructs(InstanceCreationExpression node, Set<String> names) {
  final type = node.constructorName.element?.enclosingElement;
  return type != null &&
      isFromPackage(type, 'dio') &&
      names.contains(type.name);
}

/// [node]가 extension type의 생성자 호출인지다. extension type은 표현 객체에
/// 씌운 정적 타입일 뿐이라 생성자를 불러도 새 객체가 생기지 않는다 —
/// `View(d)`의 값은 `d` 그 객체다.
bool _wrapsRepresentation(InstanceCreationExpression node) =>
    node.constructorName.element?.enclosingElement is ExtensionTypeElement;

/// extension type 생성식을 벗겨 그 값과 같은 객체를 주는 식을 돌려준다.
///
/// 기본 생성자(`extension type View(Dio wrapped)`의 `View(d)`)는 인자를 그대로
/// 표현 객체로 삼는다. 다른 생성자(`View.named(…)`, factory, 리다이렉트)는 본문이
/// 무엇을 표현 객체로 삼는지 모르므로 그 생성식에서 멈춘다 — 돌려준 식은 변수도
/// 새 객체도 아니어서 어느 객체인지 모르는 쪽으로 판정된다.
Expression _seenThrough(Expression expression) {
  var node = expression.unParenthesized;
  while (node is InstanceCreationExpression) {
    final constructor = node.constructorName.element?.baseElement;
    final type = constructor?.enclosingElement;
    if (type is! ExtensionTypeElement) break;
    final arguments = node.argumentList.arguments;
    if (type.primaryConstructor != constructor ||
        arguments.length != 1 ||
        arguments.single is NamedArgument) {
      break;
    }
    node = arguments.single.argumentExpression.unParenthesized;
  }
  return node;
}

/// [type]의 인터페이스다. 타입 매개변수는 상한을 따라간다(`T extends Dio`).
InterfaceElement? _interfaceOf(DartType? type) {
  final element = _boundOf(type)?.element;
  return element is InterfaceElement ? element : null;
}

/// 타입 매개변수면 그 상한이다(상한이 또 타입 매개변수면 끝까지 따라간다).
DartType? _boundOf(DartType? type) {
  var current = type;
  final seen = <Element>{};
  while (current is TypeParameterType && seen.add(current.element)) {
    current = current.bound;
  }
  return current;
}

/// [type]이 package:dio `Dio` 계열인지다.
bool _isDio(DartType? type) =>
    hasPackageSupertype(_interfaceOf(type), 'dio', const {'Dio'});

/// `d.options`처럼 dio의 설정 객체를 읽는 식이면 그 dio 식이다.
Expression? _optionsHolder(Expression node) {
  final holder = switch (node) {
    PropertyAccess(:final propertyName) when propertyName.name == 'options' =>
      node.realTarget,
    PrefixedIdentifier(:final identifier) when identifier.name == 'options' =>
      node.prefix,
    _ => null,
  };
  return holder != null && _isDio(holder.staticType) ? holder : null;
}

/// dio의 설정 객체가 어디서 왔는지다.
final class _OptionsSource {
  /// 방금 만든 객체다 — 다른 누구도 볼 수 없다.
  const _OptionsSource.fresh() : variable = null, opaque = false;

  /// 따라갈 수 없는 식이다.
  const _OptionsSource.opaque() : variable = null, opaque = true;

  /// [variable]이 드는(BaseOptions 변수), 또는 [variable]의 dio가 드는 객체다.
  const _OptionsSource.sharedWith(VariableElement this.variable)
    : opaque = false;

  final VariableElement? variable;
  final bool opaque;
}

/// 생성 파일은 그래프와 같은 목록([generatedDartSuffixes])으로 판정한다.
bool _isGenerated(String path) => isGeneratedDartPath(path);

int _sum(Map<String, int> counts) => counts.values.fold(0, (a, b) => a + b);

String _breakdown(Map<String, int> counts) => (counts.keys.toList()..sort())
    .map((key) => '$key ${counts[key]}')
    .join(', ');

int _compareFacts(Map<String, Object?> a, Map<String, Object?> b) {
  final al = a['location']! as Map<String, Object?>;
  final bl = b['location']! as Map<String, Object?>;
  final byPath = (al['path']! as String).compareTo(bl['path']! as String);
  if (byPath != 0) return byPath;
  final byLine = (al['line']! as int).compareTo(bl['line']! as int);
  if (byLine != 0) return byLine;
  final byColumn = (al['column']! as int).compareTo(bl['column']! as int);
  if (byColumn != 0) return byColumn;
  return '${a['channel']}\u0000${a['method']}'.compareTo(
    '${b['channel']}\u0000${b['method']}',
  );
}

/// 클래스의 retrofit.dart `@RestApi`·chopper `@ChopperApi` 상수다.
({String library, DartObject? value})? _serviceAnnotation(Element type) {
  for (final annotation in type.metadata.annotations) {
    final value = annotation.computeConstantValue();
    if (isPackageConstant(value, 'retrofit', 'RestApi')) {
      return (library: 'retrofit', value: value);
    }
    if (isPackageConstant(value, 'chopper', 'ChopperApi')) {
      return (library: 'chopper', value: value);
    }
  }
  return null;
}

/// 전역 사전 조사 방문자다.
final class _Prepass extends RecursiveAstVisitor<void> {
  _Prepass(this.scan);

  final _RouteScan scan;

  @override
  void visitAssignmentExpression(AssignmentExpression node) {
    final left = node.leftHandSide;
    final (target, name) = switch (left) {
      PropertyAccess() => (left.realTarget, left.propertyName.name),
      PrefixedIdentifier() => (left.prefix, left.identifier.name),
      SimpleIdentifier() => (null, left.name),
      _ => (null, null),
    };
    if (target != null && name != null) {
      _propertyWrite(node, target, name);
      // 수신 객체를 해석하지 못하면 어느 필드에 무엇이 담기는지 모른다.
      if (node.writeElement == null) scan.dioUnseenWrites.add(name);
    } else if (name != null) {
      _implicitWrite(node, name);
    }
    // `box.client = d`처럼 수신 객체가 명시된 필드 대입도 그 필드의 값을 바꾼다.
    _variableWrite(node);
    super.visitAssignmentExpression(node);
  }

  /// 수신 객체가 적힌 `target.name = …`이다.
  ///
  /// 판정은 수신 객체의 정적 타입으로 한다. 타입 매개변수는 상한으로 본다
  /// (`T extends Dio`). 정적 타입이 dio 설정 타입의 상위 타입이면(`OptionsMixin`)
  /// 그 객체가 `BaseOptions`일 수 있다 — 쓰인 setter를 package:dio가 선언했는지로
  /// 가린다.
  void _propertyWrite(
    AssignmentExpression node,
    Expression target,
    String name,
  ) {
    if (!_rewrittenProperties.contains(name) && name != 'options') return;
    final staticType = _boundOf(target.staticType);
    final element = staticType?.element;
    final type = element is InterfaceElement ? element : null;
    if (_rewrittenProperties.contains(name) &&
        hasPackageSupertype(type, 'dio', const {'RequestOptions'})) {
      scan.rewrites.update(name, (n) => n + 1, ifAbsent: () => 1);
      return;
    }
    if (name == 'path') return;
    // dynamic 수신 객체의 `baseUrl`·`method` 쓰기와 `options` 교체는 dio 설정일
    // 수 있다 — 어느 객체인지 모른다.
    if (staticType is DynamicType || staticType is InvalidType) {
      scan.dioGlobalUnknown = true;
      return;
    }
    if (name == 'options') {
      if (hasPackageSupertype(type, 'dio', const {'Dio'})) {
        _replaceOptions(node, target);
      }
    } else if (hasPackageSupertype(type, 'dio', const {'BaseOptions'})) {
      _markOwner(node, target);
    } else {
      _undeclaredReceiver(node, name);
    }
  }

  /// 수신 객체가 없는 `name = …`이다 — Dio·BaseOptions의 하위 타입·mixin·
  /// extension 안에서 `this`의 설정을 쓴다. 어느 인스턴스인지 모른다.
  void _implicitWrite(AssignmentExpression node, String name) {
    if (!_rewrittenProperties.contains(name) && name != 'options') return;
    final written = node.writeElement?.baseElement;
    final owner = written is SetterElement ? written.enclosingElement : null;
    if (owner is! InterfaceElement) return;
    if (_rewrittenProperties.contains(name) &&
        hasPackageSupertype(owner, 'dio', const {'RequestOptions'})) {
      scan.rewrites.update(name, (n) => n + 1, ifAbsent: () => 1);
    } else if (name == 'options') {
      if (hasPackageSupertype(owner, 'dio', const {'Dio'})) {
        scan.dioGlobalUnknown = true;
      }
    } else if (name != 'path') {
      if (hasPackageSupertype(owner, 'dio', const {'BaseOptions'})) {
        scan.dioGlobalUnknown = true;
      } else {
        _undeclaredReceiver(node, name);
      }
    }
  }

  /// `baseUrl`·`method`를 쓰는데 수신 객체의 타입이 `BaseOptions`도
  /// `RequestOptions`도 아니다. package:dio가 선언한 setter면(`OptionsMixin`의
  /// `baseUrl`) 그 객체는 둘 중 어느 것일 수 있다. 요청마다 주는 `Options`는
  /// 클라이언트 설정이 아니다.
  void _undeclaredReceiver(AssignmentExpression node, String name) {
    final written = node.writeElement?.baseElement;
    if (written is! SetterElement || !isFromPackage(written, 'dio')) return;
    if (written.enclosingElement.name == 'Options') return;
    scan.rewrites.update(name, (n) => n + 1, ifAbsent: () => 1);
    scan.dioGlobalUnknown = true;
  }

  /// BaseOptions 식 [target]의 `baseUrl`·`method` 쓰기다. `x.options.baseUrl =`은
  /// dio x가 드는 설정 객체의 내용을, `options.baseUrl =`(BaseOptions 변수)은 그
  /// 변수의 객체를 쓴다.
  void _markOwner(AssignmentExpression node, Expression target) {
    // `Settings(d.options)..baseUrl = …`의 수신 객체는 `d.options` 그 객체다.
    final dio = _optionsHolder(_seenThrough(target));
    if (dio == null) {
      _writeOptions(node, target);
    } else {
      _writeContent(node, dio);
    }
  }

  /// [node]가 방금 만든 객체 [target]의 cascade 절이면 그 생성식이다.
  ///
  /// extension type 생성식은 만든 객체가 아니다(`View(d)..options = next`는 `d`의
  /// 설정을 바꾼다) — 호출자가 [_seenThrough]로 벗긴 식의 변수를 거친 쓰기로
  /// 적는다.
  InstanceCreationExpression? _cascadeCreation(
    AstNode node,
    Expression target,
  ) {
    final cascade = node.parent;
    final created = target.unParenthesized;
    return cascade is CascadeExpression &&
            identical(cascade.target, target) &&
            created is InstanceCreationExpression &&
            !_wrapsRepresentation(created)
        ? created
        : null;
  }

  /// BaseOptions 식 [target] 자신의 쓰기다.
  void _writeOptions(AssignmentExpression node, Expression target) {
    final created = _cascadeCreation(node, target);
    if (created == null) {
      scan.markConfigWrite(referencedVariable(_seenThrough(target)));
    } else if (!_createsNewOptions(created)) {
      // `BaseOptions()..baseUrl = …`는 방금 만든 객체의 초기 설정이다. factory는
      // 이미 있는 객체를 돌려줄 수 있다.
      scan.dioGlobalUnknown = true;
    }
  }

  /// dio 식 [dio]가 드는 설정 객체의 내용 쓰기다(`dio.options.baseUrl = …`).
  void _writeContent(AssignmentExpression node, Expression dio) {
    final created = _cascadeCreation(node, dio);
    if (created == null) {
      final variable = referencedVariable(_seenThrough(dio));
      scan.markConfigWrite(variable);
      if (variable != null) scan.dioContentWritten.add(variable);
      return;
    }
    // 방금 만든 dio의 cascade다. 이 절에 이르렀을 때 붙어 있는 설정 객체를 쓴다 —
    // `Dio()..options.baseUrl = …`는 새 객체를, `Dio(opts)..`와
    // `Dio()..options = opts..options.baseUrl = …`는 `opts`를 쓴다.
    final source = _cascadeSource(node.parent! as CascadeExpression, node);
    final shared = source.variable;
    if (source.opaque) {
      scan.dioGlobalUnknown = true;
    } else if (shared != null) {
      scan.markConfigWrite(shared);
      scan.dioContentWritten.add(shared);
    }
  }

  /// dio 식 [dio]의 설정 객체를 바꾼다(`dio.options = …`).
  void _replaceOptions(AssignmentExpression node, Expression dio) {
    final created = _cascadeCreation(node, dio);
    if (created != null) {
      // 방금 만든 dio면 그 dio만 바뀐다. 뒤 절의 쓰기는 [_cascadeSource]가 그때
      // 붙어 있는 객체에 적용한다(하위 타입이면 출처를 모른다). 하위 타입이
      // 재정의한 setter의 본문은 그 자리의 쓰기로 따로 센다. factory는 이미 있는
      // dio를 돌려줄 수 있다.
      if (!_createsNewDio(created)) scan.dioGlobalUnknown = true;
      return;
    }
    final variable = referencedVariable(_seenThrough(dio));
    scan.markConfigWrite(variable);
    if (variable == null) return;
    _attach(
      variable,
      node.operator.lexeme == '='
          ? _optionsSource(node.rightHandSide)
          : const _OptionsSource.opaque(),
    );
  }

  /// dio 변수 [variable]이 [source]의 설정 객체를 든다.
  void _attach(VariableElement variable, _OptionsSource source) {
    final shared = source.variable;
    if (source.opaque) {
      scan.dioOptionsOpaque.add(variable);
    } else if (shared != null) {
      scan.dioOptionsLinks.putIfAbsent(variable, () => {}).add(shared);
    }
  }

  /// 설정 객체를 주는 식 [value]의 출처다(`Dio(value)`, `x.options = value`).
  _OptionsSource _optionsSource(Expression? value) {
    // 인자가 없으면 dio가 새 `BaseOptions()`를 만든다.
    if (value == null) return const _OptionsSource.fresh();
    // `Settings(opts)`와 `Settings(opts)..baseUrl = …`의 값은 `opts` 그 객체다.
    var node = _seenThrough(value);
    while (node is CascadeExpression) {
      node = _seenThrough(node.target);
    }
    if (node is NullLiteral) return const _OptionsSource.fresh();
    if (node is InstanceCreationExpression) {
      return _createsNewOptions(node)
          ? const _OptionsSource.fresh()
          : const _OptionsSource.opaque();
    }
    final holder = _optionsHolder(node);
    final variable = referencedVariable(holder ?? node);
    return variable == null || isFromPackage(variable, 'dio')
        ? const _OptionsSource.opaque()
        : _OptionsSource.sharedWith(variable);
  }

  /// cascade [cascade]의 절 [before]에 이르렀을 때(null이면 끝났을 때) 방금 만든
  /// dio에 붙어 있는 설정 객체의 출처다.
  _OptionsSource _cascadeSource(CascadeExpression cascade, [AstNode? before]) {
    final created = cascade.target.unParenthesized;
    // 프로젝트 하위 타입의 생성자는 설정을 누구와 나눠 쓰는지 모른다
    // (`AppDio() : super(shared)`). `options`의 getter·setter도 재정의할 수 있어
    // (`BaseOptions get options => shared`), 앞 절이 `options`를 바꿔도 뒤 절의
    // `..options.baseUrl = …`가 그 새 객체를 쓴다는 보장이 없다 — 끝까지 출처를
    // 모른다. 대입한 객체를 그대로 돌려주는 것은 package:dio의 생성자가 만든
    // dio뿐이다.
    if (created is! InstanceCreationExpression ||
        !_constructs(created, _dioConstructors)) {
      return const _OptionsSource.opaque();
    }
    var source = _optionsSource(_positional(created.argumentList, 0));
    for (final section in cascade.cascadeSections) {
      if (identical(section, before)) break;
      if (section is! AssignmentExpression) continue;
      final left = section.leftHandSide;
      if (left is PropertyAccess &&
          left.isCascaded &&
          left.propertyName.name == 'options') {
        source = section.operator.lexeme == '='
            ? _optionsSource(section.rightHandSide)
            : const _OptionsSource.opaque();
      }
    }
    return source;
  }

  /// [created]가 새 `BaseOptions` 객체를 만드는지다. package:dio의 생성자거나
  /// 하위 클래스의 생성(비 factory) 생성자다. extension type의 생성자는 생성
  /// 생성자여도 객체를 만들지 않는다.
  bool _createsNewOptions(InstanceCreationExpression created) {
    if (_constructs(created, const {'BaseOptions'})) return true;
    final constructor = created.constructorName.element;
    return constructor != null &&
        !constructor.isFactory &&
        !_wrapsRepresentation(created) &&
        hasPackageSupertype(constructor.enclosingElement, 'dio', const {
          'BaseOptions',
        });
  }

  /// [created]가 새 dio 객체를 만드는지다. package:dio의 생성자(`Dio`는
  /// factory지만 늘 새 객체를 만든다)거나 하위 클래스의 생성(비 factory)
  /// 생성자다. extension type의 생성자는 생성 생성자여도 객체를 만들지 않는다.
  bool _createsNewDio(InstanceCreationExpression created) {
    if (_constructs(created, _dioConstructors)) return true;
    final constructor = created.constructorName.element;
    return constructor != null &&
        !constructor.isFactory &&
        !_wrapsRepresentation(created) &&
        hasPackageSupertype(constructor.enclosingElement, 'dio', const {'Dio'});
  }

  /// dio·BaseOptions 타입 변수 [variable]에 [value]가 담긴다. 새 객체를 만드는
  /// 식이 아니면 다른 변수와 같은 객체를 가리킬 수 있다. 새 dio도 설정 객체는
  /// 남의 것을 들 수 있어, 그 출처를 따로 적는다.
  void _define(Element? variable, Expression? value) {
    if (variable is! VariableElement || !_isDioConfigType(variable.type)) {
      return;
    }
    final node = value?.unParenthesized;
    final created = node is CascadeExpression
        ? node.target.unParenthesized
        : node;
    if (created is NullLiteral) {
      scan.dioOwned.add(variable);
    } else if (created is! InstanceCreationExpression) {
      scan.dioShared.add(variable);
    } else if (_createsNewOptions(created)) {
      scan.dioOwned.add(variable);
    } else if (_createsNewDio(created)) {
      scan.dioOwned.add(variable);
      _attach(
        variable,
        node is CascadeExpression
            ? _cascadeSource(node)
            : _constructs(created, _dioConstructors)
            ? _optionsSource(_positional(created.argumentList, 0))
            : const _OptionsSource.opaque(),
      );
    } else {
      scan.dioShared.add(variable);
    }
  }

  bool _isDioConfigType(DartType type) => hasPackageSupertype(
    _interfaceOf(type),
    'dio',
    const {'Dio', 'BaseOptions'},
  );

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    final initializer = node.initializer;
    // 초기식 없는 선언은 뒤의 대입·생성자가 값을 정한다(그쪽에서 판정한다).
    if (initializer != null) {
      _define(node.declaredFragment?.element, initializer);
    }
    super.visitVariableDeclaration(node);
  }

  @override
  void visitFieldFormalParameter(FieldFormalParameter node) {
    final parameter = node.declaredFragment?.element;
    _define(
      parameter is FieldFormalParameterElement ? parameter.field : null,
      null,
    );
    super.visitFieldFormalParameter(node);
  }

  @override
  void visitConstructorFieldInitializer(ConstructorFieldInitializer node) {
    _define(node.fieldName.element, node.expression);
    super.visitConstructorFieldInitializer(node);
  }

  @override
  void visitForEachPartsWithIdentifier(ForEachPartsWithIdentifier node) {
    _define(_variableOf(node.identifier.element), null);
    super.visitForEachPartsWithIdentifier(node);
  }

  /// `for (final e in [dio])`의 새 루프 변수는 컬렉션 원소의 별칭이다.
  @override
  void visitDeclaredIdentifier(DeclaredIdentifier node) {
    _define(node.declaredFragment?.element, null);
    super.visitDeclaredIdentifier(node);
  }

  @override
  void visitAssignedVariablePattern(AssignedVariablePattern node) {
    _define(node.element, null);
    super.visitAssignedVariablePattern(node);
  }

  @override
  void visitDeclaredVariablePattern(DeclaredVariablePattern node) {
    _define(node.declaredFragment?.element, null);
    super.visitDeclaredVariablePattern(node);
  }

  Element? _variableOf(Element? element) {
    final base = element?.baseElement;
    return switch (base) {
      SetterElement() => base.variable,
      GetterElement() => base.variable,
      _ => base,
    };
  }

  void _variableWrite(AssignmentExpression node) {
    final written = node.writeElement?.baseElement;
    final variable = written is SetterElement ? written.variable : written;
    if (variable is! VariableElement || isFromPackage(variable, 'dio')) return;
    if (_isDioConfigType(variable.type)) {
      scan.dioMutated.add(variable);
      // 복합 대입(`??=`)은 예전 값을 남길 수 있다 — 새 객체 하나로 증명되지 않는다.
      _define(
        variable,
        node.operator.lexeme == '=' ? node.rightHandSide : null,
      );
    }
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final target = node.realTarget?.staticType?.element;
    if (node.methodName.name == 'copyWith' &&
        target is InterfaceElement &&
        hasPackageSupertype(target, 'dio', const {'RequestOptions'})) {
      for (final argument
          in node.argumentList.arguments.whereType<NamedArgument>()) {
        final name = argument.name.lexeme;
        if (_rewrittenProperties.contains(name)) {
          scan.rewrites.update(name, (n) => n + 1, ifAbsent: () => 1);
        }
      }
    }
    super.visitMethodInvocation(node);
  }

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    // baseUrl 인자가 있는 생성만 서비스 여부를 계산한다(어노테이션 상수 평가 비용).
    final passesBase = node.argumentList.arguments
        .whereType<NamedArgument>()
        .any(
          (argument) =>
              argument.name.lexeme == 'baseUrl' &&
              argument.argumentExpression is! NullLiteral,
        );
    final type = node.constructorName.element?.enclosingElement;
    final service = passesBase && type != null ? _retrofitService(type) : null;
    if (service != null) scan.retrofitOverridden.add(service);
    // `View(d)`의 인자는 설정 객체가 아니라 dio 자신이다.
    if (hasPackageSupertype(type, 'dio', const {'Dio'}) &&
        !_wrapsRepresentation(node)) {
      final options = _positional(node.argumentList, 0);
      final shared = options == null
          ? null
          : referencedVariable(_seenThrough(options));
      if (shared != null) {
        scan.optionsUses.update(shared, (n) => n + 1, ifAbsent: () => 1);
      }
    }
    super.visitInstanceCreationExpression(node);
  }
}

/// [type]이나 상위 타입 중 `@RestApi` 서비스 타입이다(생성된 `_ApiClient`도
/// 원래 서비스로 돌려준다).
Element? _retrofitService(InterfaceElement type) {
  if (_serviceAnnotation(type)?.library == 'retrofit') return type;
  for (final supertype in type.allSupertypes) {
    if (_serviceAnnotation(supertype.element)?.library == 'retrofit') {
      return supertype.element;
    }
  }
  return null;
}

/// 생성 파일에 HTTP 클라이언트 호출이 있는지 본다.
final class _ClientCallProbe extends RecursiveAstVisitor<void> {
  var found = false;

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final element = node.methodName.element;
    if (httpTopLevelVerb(element) != null ||
        httpClientMethodVerb(element) != null ||
        dioMethodName(element) != null ||
        isChopperClientRequest(element) ||
        isIoHttpClientRequest(element)) {
      found = true;
    }
    super.visitMethodInvocation(node);
  }
}

/// 유닛 하나의 호출 방문자다.
final class _CallVisitor extends RecursiveAstVisitor<void> {
  _CallVisitor(this.scan, this.unit, this.location, this.test);

  final _RouteScan scan;
  final ResolvedUnitResult unit;
  final String location;
  final bool test;

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final element = node.methodName.element;
    final wrapper = scan.wrapperFor(element);
    if (wrapper != null) {
      _wrapperCall(node, node.argumentList, wrapper);
    } else {
      _libraryCall(node, element);
    }
    super.visitMethodInvocation(node);
  }

  void _libraryCall(MethodInvocation node, Element? element) {
    if (_reachesOverride(node, element)) {
      _count('overridden client');
      return;
    }
    final verb = httpTopLevelVerb(element) ?? httpClientMethodVerb(element);
    if (verb != null) {
      _httpCall(node, verb, _positional(node.argumentList, 0));
      return;
    }
    final dio = dioMethodName(element);
    if (dio != null) {
      _dioCall(node, dio);
    } else if (isIoHttpClientRequest(element)) {
      _count('dart:io HttpClient');
    } else if (isChopperClientRequest(element)) {
      _count('chopper ChopperClient');
    } else if (isOverriddenClientRequest(element)) {
      _count('overridden client');
    }
  }

  /// 정적 타입으로는 라이브러리의 요청 메서드지만 수신자의 생성식으로 보면 그것을
  /// 재정의한 구현이 도는 호출인지다(`final http.Client c = Rewrite(); c.get(…)`).
  bool _reachesOverride(MethodInvocation node, Element? element) {
    final target = node.realTarget;
    return target != null &&
        element is MethodElement &&
        (httpClientMethodVerb(element) != null ||
            dioMethodName(element) != null) &&
        _mayOverride(target, element, {});
  }

  /// [receiver]가 [method]를 재정의한 타입의 객체일 수 있다고 소스가 보여 주는지다.
  /// 생성식을 찾지 못한 수신자(매개변수 등)는 선언한 타입을 따른다.
  bool _mayOverride(
    Expression receiver,
    MethodElement method,
    Set<Element> visited,
  ) {
    final node = receiver.unParenthesized;
    // `super.get`은 이 타입의 재정의가 아니라 상위 구현을 부른다.
    if (node is SuperExpression) return false;
    final name = method.name;
    final type = node.staticType;
    if (name != null && type is InterfaceType) {
      final selected =
          type.lookUpMethod(name, method.library, concrete: true) ??
          type.lookUpMethod(name, method.library);
      if (isOverriddenClientRequest(selected?.baseElement)) return true;
    }
    final sources = switch (node) {
      CascadeExpression(:final target) => [target],
      AsExpression(:final expression) => [expression],
      PostfixExpression(:final operand) => [operand],
      ConditionalExpression(:final thenExpression, :final elseExpression) => [
        thenExpression,
        elseExpression,
      ],
      BinaryExpression(:final leftOperand, :final rightOperand)
          when node.operator.lexeme == '??' =>
        [leftOperand, rightOperand],
      _ => const <Expression>[],
    };
    if (sources.isNotEmpty) {
      return sources.any((source) => _mayOverride(source, method, visited));
    }
    final variable = referencedVariable(node);
    if (variable == null || !visited.add(variable)) return false;
    final initializer = scan.resolver.selectedInitializerOf(node, variable);
    return initializer != null && _mayOverride(initializer, method, visited);
  }

  /// 호출하지 않고 요청 함수를 값으로 넘기면(`final f = http.get;`,
  /// `paths.forEach(dio.get)`) 그 요청의 URL을 볼 수 없다.
  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    final parent = node.parent;
    final invoked = parent is MethodInvocation && parent.methodName == node;
    final element = node.element?.baseElement;
    if (!invoked &&
        (isLibraryRequest(element) || isOverriddenClientRequest(element))) {
      _countTearOff(node, element);
    }
    super.visitSimpleIdentifier(node);
  }

  @override
  void visitConstructorReference(ConstructorReference node) {
    final element = node.constructorName.element?.baseElement;
    if (isHttpRequestConstructor(element)) _countTearOff(node, element);
    super.visitConstructorReference(node);
  }

  void _countTearOff(AstNode node, Element? element) {
    if (scan.wrapperFor(element) == null && !scan.insideDeclaredWrapper(node)) {
      _count('tear-off');
    }
  }

  /// 문서 주석의 `[http.get]`은 사용이 아니다.
  @override
  void visitComment(Comment node) {}

  /// `show get`의 이름도 사용이 아니다.
  @override
  void visitShowCombinator(ShowCombinator node) {}

  void _count(String reason) =>
      scan.coverage.update(reason, (n) => n + 1, ifAbsent: () => 1);

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    final element = node.constructorName.element;
    final wrapper = scan.wrapperFor(element);
    if (wrapper != null) {
      _wrapperCall(node, node.argumentList, wrapper);
    } else if (isHttpRequestConstructor(element)) {
      final method = _positional(node.argumentList, 0);
      final literal = method == null
          ? null
          : scan.resolver.resolve(method).literal;
      _httpCall(
        node,
        routeCallVerbs.contains(literal) ? literal : null,
        _positional(node.argumentList, 1),
      );
    }
    super.visitInstanceCreationExpression(node);
  }

  @override
  void visitClassDeclaration(ClassDeclaration node) {
    final element = node.declaredFragment?.element;
    final service = element == null ? null : _serviceAnnotation(element);
    if (service != null && element != null) {
      final buildBase = node.metadata.any(
        (annotation) =>
            isPackageConstant(
              annotation.elementAnnotation?.computeConstantValue(),
              service.library,
              service.library == 'retrofit' ? 'RestApi' : 'ChopperApi',
            ) &&
            _dependsOnBuild(annotation, 'baseUrl', service.library),
      );
      final members = node.body is BlockClassBody
          ? (node.body as BlockClassBody).members
          : const <ClassMember>[];
      for (final method in members.whereType<MethodDeclaration>()) {
        if (service.library == 'retrofit') {
          _retrofitMethod(method, element, service.value, buildBase);
        } else {
          _chopperMethod(method, service.value, buildBase);
        }
      }
    }
    super.visitClassDeclaration(node);
  }

  /// [annotation] 객체의 [field] 값이 빌드 설정에 따라 달라지는지다. 달라지면
  /// 한계로 세고, 호출자는 평가한 값을 쓰지 않는다.
  bool _dependsOnBuild(Annotation annotation, String field, String package) {
    final depends = scan.declarations.build.annotationFieldDepends(
      annotation,
      field,
      package,
    );
    if (depends) scan.resolver.buildDependent.add(annotation);
    return depends;
  }

  // package:http ---------------------------------------------------------

  void _httpCall(AstNode node, String? verb, Expression? url) {
    final resolved = url == null ? null : _uriRoute(url);
    final composed = resolved?.$1 ?? const ComposedRoute.dynamicRoute();
    if (composed.dynamic && scan.insideDeclaredWrapper(node)) return;
    if (composed.dynamic && (resolved?.$2 ?? false)) scan.undeclaredSinks++;
    _emit(node, composed, verb);
  }

  /// `Uri` 식을 조립한다. 두 번째 값은 매개변수에서 온 값이 섞였는지다.
  (ComposedRoute, bool)? _uriRoute(Expression expression) {
    final node = _followUri(expression.unParenthesized, 0);
    if (node is MethodInvocation && _isUriStatic(node, {'parse', 'tryParse'})) {
      final source = _wholeUriSource(node);
      if (source == null) return null;
      final resolved = scan.resolver.resolve(source);
      return (
        composeRoute(resolved.parts, const UriStringJoin()),
        resolved.leadingParameter,
      );
    }
    if (node is InstanceCreationExpression && _isUriFactory(node)) {
      return _uriComponents(node);
    }
    return (
      const ComposedRoute.dynamicRoute(),
      referencedVariable(node) is FormalParameterElement,
    );
  }

  /// `Uri` 값을 담은 증명된 변수를 초기식으로 따라간다.
  Expression _followUri(Expression expression, int depth) {
    final node = expression is PostfixExpression
        ? expression.operand.unParenthesized
        : expression;
    if (depth > 4) return node;
    final variable = referencedVariable(node);
    if (variable == null) return node;
    final initializer = scan.resolver.initializerOf(node, variable);
    return initializer == null
        ? node
        : _followUri(initializer.unParenthesized, depth + 1);
  }

  /// `Uri.parse(source)`의 문자열 인자다. `start`·`end` 구간 인자가 있으면
  /// 문자열의 일부만 읽으므로 전체를 URL로 주장하지 않는다(null).
  Expression? _wholeUriSource(MethodInvocation node) =>
      node.argumentList.arguments.length == 1
      ? _positional(node.argumentList, 0)
      : null;

  bool _isUriStatic(MethodInvocation node, Set<String> names) {
    final element = node.methodName.element;
    final owner = element?.enclosingElement;
    return names.contains(node.methodName.name) &&
        owner is InterfaceElement &&
        owner.name == 'Uri' &&
        element?.library?.uri.toString() == 'dart:core';
  }

  bool _isUriFactory(InstanceCreationExpression node) {
    final element = node.constructorName.element;
    final owner = element?.enclosingElement;
    return owner is InterfaceElement &&
        owner.name == 'Uri' &&
        element?.library.uri.toString() == 'dart:core' &&
        (element?.name == 'https' || element?.name == 'http');
  }

  /// `Uri.https(authority, unencodedPath, query)`다. authority는 경로를 담을 수
  /// 없어(`/`가 있으면 `FormatException`) host가 동적이어도 경로는 root다.
  (ComposedRoute, bool) _uriComponents(InstanceCreationExpression node) {
    final authority = _positional(node.argumentList, 0);
    final path = _positional(node.argumentList, 1);
    final host = authority == null
        ? null
        : scan.resolver.resolve(authority).literal?.toLowerCase();
    final resolved = path == null
        ? const ResolvedUrl([LiteralUrlPart('/')])
        : scan.resolver.resolve(path);
    final encoded = [
      for (final part in resolved.parts)
        part is LiteralUrlPart
            ? LiteralUrlPart(encodeUnencodedPath(part.text))
            : part is QueryTailUrlPart
            ? const ValueUrlPart()
            : part,
    ];
    final first = mergeUrlLiterals(encoded).firstOrNull;
    // 경로 인자 전체가 값이면 여러 세그먼트일 수 있어 `/{}`로 보지 않는다.
    if (first != null && first is! LiteralUrlPart) {
      return (
        const ComposedRoute.dynamicRoute(pathAnchor: 'root'),
        resolved.leadingParameter,
      );
    }
    final rooted = first is LiteralUrlPart && first.text.startsWith('/')
        ? encoded
        : [const LiteralUrlPart('/'), ...encoded];
    final composed = composeRoute(rooted, const UriPathJoin());
    return (
      _withAuthority(
        composed,
        host != null && isRouteAuthority(host) ? host : null,
      ),
      resolved.leadingParameter,
    );
  }

  ComposedRoute _withAuthority(ComposedRoute route, String? authority) =>
      authority == null
      ? route
      : ComposedRoute(
          template: route.template,
          dynamic: route.dynamic,
          channelPrefix: route.channelPrefix,
          pathAnchor: route.pathAnchor,
          authority: authority,
          queryTailStripped: route.queryTailStripped,
          maskedSegments: route.template == null
              ? 0
              : maskRouteTemplate(route.template!, authority).$2,
          limitation: route.limitation,
        );

  // dio ------------------------------------------------------------------

  void _dioCall(MethodInvocation node, String name) {
    if (dioUnmodelledMethods.contains(name)) {
      _count('dio fetch/download');
      return;
    }
    final fixed = dioFixedVerbs[name];
    if (fixed == null && !dioRequestMethods.contains(name)) return;
    final receiver = _dioReceiver(node);
    final argument = _positional(node.argumentList, 0);
    final resolved = argument == null ? null : _dioPath(argument, name);
    final composed = _dioCompose(resolved?.parts, receiver.base);
    if (composed.dynamic && scan.insideDeclaredWrapper(node)) return;
    if (composed.dynamic && (resolved?.leadingParameter ?? false)) {
      scan.undeclaredSinks++;
    }
    final method = fixed ?? _dioRequestVerb(node, receiver);
    _emit(
      node,
      composed,
      scan.rewrites.containsKey('method') ? null : method,
      baseRef: receiver.baseRef,
    );
  }

  /// `*Uri` 변형은 `uri.toString()`을 경로로 쓴다(dio `requestUri`).
  ResolvedUrl? _dioPath(Expression argument, String name) {
    if (!name.endsWith('Uri')) return scan.resolver.resolve(argument);
    final node = _followUri(argument.unParenthesized, 0);
    if (node is MethodInvocation && _isUriStatic(node, {'parse', 'tryParse'})) {
      final source = _wholeUriSource(node);
      return source == null ? null : scan.resolver.resolve(source);
    }
    return null;
  }

  ComposedRoute _dioCompose(List<UrlPart>? parts, DioBase? base) {
    if (parts == null) return const ComposedRoute.dynamicRoute();
    final effective = scan.rewrites.containsKey('baseUrl') ? null : base;
    final composed = composeRoute(parts, DioJoin(effective));
    if (!scan.rewrites.containsKey('path')) return composed;
    // 다시 쓴 경로는 절대 URL일 수도 있다 — 원래 경로·host가 공통 접두사라는
    // 근거가 없으므로 접두사와 authority를 싣지 않는다.
    return ComposedRoute.dynamicRoute(limitation: composed.limitation);
  }

  /// `request`의 동사다. `Options(method:)` 리터럴을 대문자로 바꾼 값(dio
  /// `Options.compose`)이나, 없으면 알려진 dio의 base 동사(기본 GET)다.
  String? _dioRequestVerb(MethodInvocation node, _DioReceiver receiver) {
    final options = _named(node.argumentList, 'options')?.unParenthesized;
    if (options == null) return receiver.method;
    if (options is! InstanceCreationExpression ||
        !_constructs(options, const {'Options'})) {
      return null;
    }
    final method = _named(options.argumentList, 'method');
    if (method == null) return receiver.method;
    final literal = scan.resolver.resolve(method).literal?.toUpperCase();
    return routeCallVerbs.contains(literal) ? literal : null;
  }

  /// dio 수신 객체의 base·동사·신원이다. 증명하지 못하면 미상이다.
  _DioReceiver _dioReceiver(MethodInvocation node) {
    final receiver = node.realTarget;
    if (receiver == null) return const _DioReceiver();
    // `View(d).request(…)`의 수신 객체는 `d` 그 객체다.
    final target = _seenThrough(receiver);
    final variable = referencedVariable(target);
    final baseRef = variable == null
        ? null
        : graphElementId(variable, scan.root);
    final creation = _dioCreation(target, variable);
    if (creation == null) return _DioReceiver(baseRef: baseRef);
    // `Dio(old)..request('/early')..options = next..request('/orders')`의 호출은
    // 수신 객체가 cascade 대상(`Dio(old)`)이다 — 호출보다 앞선 절이 바꾼 설정을
    // 함께 읽는다.
    final before = node.isCascaded
        ? _sectionsBefore(node)
        : const <Expression>[];
    if (before == null) return _DioReceiver(baseRef: baseRef);
    final config = _dioConfig(creation, before);
    return _DioReceiver(
      base: config.base,
      method: config.method,
      baseRef: baseRef,
    );
  }

  /// 수신 식이 가리키는 `Dio(…)` 생성식(또는 그 cascade)이다.
  Expression? _dioCreation(Expression target, VariableElement? variable) {
    if (scan.dioGlobalUnknown) return null;
    if (variable == null) {
      final fresh =
          target is InstanceCreationExpression || target is CascadeExpression;
      return fresh ? target : null;
    }
    if (scan.dioMutated.contains(variable)) return null;
    return scan.resolver.initializerOf(target, variable)?.unParenthesized;
  }

  /// cascade 절 안의 호출 [node]보다 앞서 실행되는 그 cascade의 절이다. 절을
  /// 찾지 못하면 null이다.
  List<Expression>? _sectionsBefore(MethodInvocation node) {
    // `..request('/a').then(…)`처럼 호출이 절의 앞부분이면 절은 그 조상이다.
    AstNode section = node;
    for (var parent = node.parent; parent != null; parent = parent.parent) {
      if (parent is CascadeExpression) {
        final index = parent.cascadeSections.indexWhere(
          (candidate) => identical(candidate, section),
        );
        return index < 0 ? null : parent.cascadeSections.sublist(0, index);
      }
      section = parent;
    }
    return null;
  }

  /// `Dio(BaseOptions(baseUrl:, method:))`와 `Dio()..options.baseUrl = …`를
  /// 읽는다. [before]는 그 뒤에 순서대로 실행된 cascade 절이다.
  ({DioBase? base, String? method}) _dioConfig(
    Expression creation,
    List<Expression> before,
  ) {
    final options = _applyCascades(_createdOptions(creation), before);
    if (options == _OptionsValue.unknown) return (base: null, method: null);
    return (
      base: options.baseUrl == null
          ? null
          : DioBase.parseLiteral(options.baseUrl!),
      method: options.method,
    );
  }

  /// 생성식(또는 그 cascade) [creation]의 값인 dio가 드는 설정이다.
  _OptionsValue _createdOptions(Expression creation) {
    final node = _seenThrough(creation);
    if (node is CascadeExpression) {
      return _applyCascades(_createdOptions(node.target), node.cascadeSections);
    }
    // 프로젝트의 하위 타입 생성자는 인자를 그대로 넘긴다는 보장이 없다 —
    // package:dio가 선언한 생성자만 읽는다.
    if (node is! InstanceCreationExpression ||
        !_constructs(node, _dioConstructors)) {
      return _OptionsValue.unknown;
    }
    return _baseOptions(_positional(node.argumentList, 0));
  }

  _OptionsValue _applyCascades(
    _OptionsValue options,
    List<Expression> sections,
  ) {
    var current = options;
    for (final section in sections) {
      if (current == _OptionsValue.unknown) break;
      current = _applyCascade(current, section);
    }
    return current;
  }

  _OptionsValue _applyCascade(_OptionsValue options, Expression section) {
    if (section is! AssignmentExpression) return options;
    final left = section.leftHandSide;
    if (left is! PropertyAccess) return options;
    final name = left.propertyName.name;
    final target = left.target;
    // 이 dio의 설정만 본다 — `..transformer.options = …`는 다른 객체다.
    final onOptions =
        target is PropertyAccess &&
        target.isCascaded &&
        target.propertyName.name == 'options';
    final replaces = name == 'options' && left.isCascaded;
    final writes = onOptions && (name == 'baseUrl' || name == 'method');
    if (!replaces && !writes) return options;
    // 복합 대입(`??=`, `+=`)은 예전 값에 달려 있다.
    if (section.operator.lexeme != '=') return _OptionsValue.unknown;
    if (replaces) return _baseOptions(section.rightHandSide);
    final literal = scan.resolver.resolve(section.rightHandSide).literal;
    if (literal == null) return _OptionsValue.unknown;
    return name == 'baseUrl'
        ? _OptionsValue(literal, options.method)
        : _OptionsValue(options.baseUrl, _verb(literal));
  }

  /// `BaseOptions(…)` 인자를 읽는다. 없으면 dio 기본값(`''`, GET)이다.
  _OptionsValue _baseOptions(Expression? argument) {
    if (argument == null) return const _OptionsValue(null, 'GET');
    var node = _seenThrough(argument);
    // `Dio(d.options)`의 설정은 d를 거친 쓰기로도 바뀐다 — 초기식으로 읽지 않는다.
    if (_optionsHolder(node) != null) return _OptionsValue.unknown;
    final variable = referencedVariable(node);
    if (variable != null) {
      if (scan.dioMutated.contains(variable)) return _OptionsValue.unknown;
      // 여러 dio가 나눠 쓰는 options는 어느 dio의 설정 쓰기로도 바뀐다.
      if ((scan.optionsUses[variable] ?? 0) > 1 &&
          scan.dioConfigWritten.isNotEmpty) {
        return _OptionsValue.unknown;
      }
      final initializer = scan.resolver.initializerOf(node, variable);
      if (initializer == null) return _OptionsValue.unknown;
      node = initializer.unParenthesized;
    }
    if (node is! InstanceCreationExpression ||
        !_constructs(node, const {'BaseOptions'})) {
      return _OptionsValue.unknown;
    }
    final base = _named(node.argumentList, 'baseUrl');
    final method = _named(node.argumentList, 'method');
    final methodLiteral = method == null
        ? 'GET'
        : scan.resolver.resolve(method).literal;
    return _OptionsValue(
      base == null ? null : scan.resolver.resolve(base).literal,
      methodLiteral == null ? null : _verb(methodLiteral),
    );
  }

  String? _verb(String literal) {
    final upper = literal.toUpperCase();
    return routeCallVerbs.contains(upper) ? upper : null;
  }

  // retrofit.dart --------------------------------------------------------

  /// `@GET('/path')` 같은 메서드 하나다. 경로는 retrofit_generator의 `@Path`
  /// 치환(`replaceAll`) 후 dio 연결을 거친다 — base 결합은 두 단계다(아래
  /// [_retrofitBase]).
  void _retrofitMethod(
    MethodDeclaration method,
    ClassElement service,
    DartObject? serviceValue,
    bool buildBase,
  ) {
    for (final annotation in method.metadata) {
      final value = annotation.elementAnnotation?.computeConstantValue();
      if (!isPackageConstant(value, 'retrofit', 'Method')) continue;
      final verb = _annotationString(annotation, value, 'method', 'retrofit');
      final path = _annotationString(annotation, value, 'path', 'retrofit');
      final names = _pathParameters(method, 'retrofit', 'value');
      final base = buildBase
          ? (base: null)
          : _retrofitBase(service, serviceValue);
      final composed = path == null || base == null || names == null
          ? const ComposedRoute.dynamicRoute()
          : _dioCompose(
              _placeholderParts(path, names, replaceAll: true),
              base.base,
            );
      // dio `Options.compose`가 동사를 대문자로 바꾼다.
      final upper = verb?.toUpperCase();
      final verbValue =
          scan.rewrites.containsKey('method') || !routeCallVerbs.contains(upper)
          ? null
          : upper;
      _emit(annotation, composed, verbValue);
    }
  }

  /// retrofit.dart의 첫 단계: `_combineBaseUrls(dio.options.baseUrl,
  /// baseUrl)`이다(retrofit_generator 10.2.11). 절대 URL이면 그대로, 상대면 dio
  /// base에 RFC 3986으로 해석하고, 비었으면 dio base다. 생성자 호출이 baseUrl을
  /// 넘기면 어노테이션 값을 믿지 않는다. null은 어노테이션을 읽지 못한 것이다.
  ({DioBase? base})? _retrofitBase(ClassElement service, DartObject? value) {
    if (value == null) return null;
    if (scan.retrofitOverridden.contains(service)) return (base: null);
    final raw = constantField(value, 'baseUrl')?.toStringValue();
    if (raw == null || raw.trim().isEmpty) return (base: null);
    final uri = Uri.tryParse(raw);
    if (uri == null) return null;
    if (uri.isAbsolute) return (base: DioBase.parseLiteral(uri.toString()));
    if (raw.startsWith('/')) {
      final path = Uri.parse('http://base.invalid').resolveUri(uri).path;
      return (base: DioBase(path: path, anchor: 'root'));
    }
    final merged = removeDotSegments('/${uri.path}', 'base');
    if (merged == null) return null;
    return (base: DioBase(path: merged, anchor: 'base'));
  }

  // chopper --------------------------------------------------------------

  /// `@Get(path: …)` 같은 메서드 하나다. chopper_generator 8.7.0이 생성 시점에
  /// `@ChopperApi(baseUrl)`과 경로를 문자열로 합치고(`@Path`는 `replaceFirst`),
  /// 실행 시 `Request.buildUri`가 `ChopperClient.baseUrl`과 슬래시 결합한다.
  ///
  /// [buildBase]면 서비스 base가 빌드마다 다르다. 실행 시 base와 마찬가지로
  /// 모르는 앞부분이라, 경로만 base 앵커로 낸다.
  void _chopperMethod(
    MethodDeclaration method,
    DartObject? serviceValue,
    bool buildBase,
  ) {
    for (final annotation in method.metadata) {
      final value = annotation.elementAnnotation?.computeConstantValue();
      if (!isPackageConstant(value, 'chopper', 'Method')) continue;
      final verb = _annotationString(annotation, value, 'method', 'chopper');
      final path = _annotationString(annotation, value, 'path', 'chopper');
      final base = serviceValue == null || (buildBase && path == '')
          ? null
          : buildBase
          ? ''
          : constantField(serviceValue, 'baseUrl')?.toStringValue() ?? '';
      final names = _pathParameters(method, 'chopper', 'name');
      final composed = path == null || base == null || names == null
          ? const ComposedRoute.dynamicRoute()
          : _chopperCompose(base, _substitute(path, names, replaceAll: false));
      _emit(annotation, composed, routeCallVerbs.contains(verb) ? verb : null);
    }
  }

  ComposedRoute _chopperCompose(String base, String path) {
    final combined = chopperGeneratedUrl(base, path);
    if (RegExp('^https?://', caseSensitive: false).hasMatch(combined)) {
      return composeRoute(_markerParts(combined), const UriStringJoin());
    }
    final relative = combined.split(RegExp('[?#]')).first;
    final stripped = relative.trimLeft().startsWith('/')
        ? relative.trimLeft().substring(1)
        : relative.trimLeft();
    final dots = stripped.split('/').any((s) => s == '.' || s == '..');
    if (dots || stripped.startsWith('/')) {
      return const ComposedRoute.dynamicRoute(pathAnchor: 'base');
    }
    return composeRoute(
      _markerParts('/$stripped${combined.substring(relative.length)}'),
      const SlashJoin(),
    );
  }

  // 래퍼 --------------------------------------------------------------------

  void _wrapperCall(AstNode node, ArgumentList arguments, int index) {
    final wrapper = scan.wrappers[index];
    scan.wrapperHits[index]++;
    final values = <WrapperCallArgument>[
      for (final argument in arguments.arguments)
        (
          label: argument is NamedArgument ? argument.name.lexeme : null,
          value: _argumentValue(argument.argumentExpression, wrapper),
        ),
    ];
    final method = bindWrapperMethod(
      wrapper.methodArg,
      wrapper.defaultMethod,
      wrapper.methodEnum,
      values,
    );
    final pathIndex = findWrapperArgument(wrapper.pathArg, [
      for (final value in values) value.label,
    ]);
    final path = pathIndex == null
        ? null
        : arguments.arguments[pathIndex].argumentExpression;
    final composed = path == null
        ? const ComposedRoute.dynamicRoute()
        : composeRoute(
            scan.resolver.resolve(path).parts,
            DeclaredJoin(wrapper.pathAnchor),
          );
    _emit(node, composed, method, service: wrapper.service);
  }

  /// 동사 인자 값의 모양이다. enum 상수는 case 이름, 선언의 methodEnum에 이름이
  /// 있는 static 상수도 이름, 그 밖의 상수 문자열은 값이다.
  WrapperArgumentValue _argumentValue(
    Expression expression,
    HttpWrapperDeclaration wrapper,
  ) {
    final element = _referencedElement(expression);
    if (element is FieldElement && element.isEnumConstant) {
      return EnumCaseArgumentValue(element.name ?? '');
    }
    // 다시 대입할 수 있는 static 필드는 이름이 같아도 값이 그 case라는 보장이
    // 없다 — const·final만 case 이름으로 읽는다.
    if (element is FieldElement &&
        element.isStatic &&
        (element.isConst || (element.isFinal && !element.isLate)) &&
        wrapper.methodEnum.containsKey(element.name)) {
      return EnumCaseArgumentValue(element.name!);
    }
    final literal = scan.resolver.resolve(expression).literal;
    return literal == null
        ? const OpaqueArgumentValue()
        : LiteralArgumentValue(literal);
  }

  Element? _referencedElement(Expression expression) {
    final node = expression.unParenthesized;
    if (node is DotShorthandPropertyAccess) {
      final base = node.propertyName.element?.baseElement;
      return base is GetterElement ? base.variable : base;
    }
    return referencedVariable(node);
  }

  // 공통 ---------------------------------------------------------------------

  void _emit(
    AstNode node,
    ComposedRoute composed,
    String? method, {
    String? service,
    String? baseRef,
  }) => scan.emit(
    unit: unit,
    location: location,
    at: node,
    composed: composed,
    method: method,
    test: test,
    service: service,
    baseRef: baseRef,
  );

  /// 어노테이션 객체 [value]의 문자열 [field]다. 빌드마다 다르면 null이다.
  String? _annotationString(
    Annotation annotation,
    DartObject? value,
    String field,
    String package,
  ) => _dependsOnBuild(annotation, field, package)
      ? null
      : constantField(value, field)?.toStringValue();

  /// `@Path` 어노테이션이 붙은 매개변수의 자리표시자 이름이다. 이름이 빌드마다
  /// 다르면 어느 자리를 채우는지 몰라 null이다.
  List<String>? _pathParameters(
    MethodDeclaration method,
    String package,
    String field,
  ) {
    final names = <String>[];
    for (final parameter in method.parameters?.parameters ?? const []) {
      for (final annotation in parameter.metadata) {
        final value = annotation.elementAnnotation?.computeConstantValue();
        if (!isPackageConstant(value, package, 'Path')) continue;
        if (_dependsOnBuild(annotation, field, package)) return null;
        final declared = constantField(value, field)?.toStringValue();
        final name = declared ?? parameter.name?.lexeme;
        if (name != null) names.add(name);
      }
    }
    return names;
  }

  List<UrlPart> _placeholderParts(
    String path,
    List<String> names, {
    required bool replaceAll,
  }) => _markerParts(_substitute(path, names, replaceAll: replaceAll));
}

/// dio 수신 객체에서 증명한 값이다.
final class _DioReceiver {
  const _DioReceiver({this.base, this.method, this.baseRef});

  final DioBase? base;
  final String? method;
  final String? baseRef;
}

/// `BaseOptions`에서 읽은 값이다. [unknown]은 증명하지 못한 설정이다.
final class _OptionsValue {
  const _OptionsValue(this.baseUrl, this.method);

  static const unknown = _OptionsValue('\u0000unknown', null);

  final String? baseUrl;
  final String? method;
}

Expression? _positional(ArgumentList arguments, int index) {
  final positional = arguments.arguments
      .where((argument) => argument is! NamedArgument)
      .toList();
  return index < positional.length
      ? positional[index].argumentExpression
      : null;
}

Expression? _named(ArgumentList arguments, String name) {
  for (final argument in arguments.arguments.whereType<NamedArgument>()) {
    if (argument.name.lexeme == name) return argument.argumentExpression;
  }
  return null;
}

/// 자리표시자 표식이다. 경로 문법 문자(`/`·`.`·`:`·`?`)를 담지 않아 생성기의
/// 문자열 처리 결과를 바꾸지 않는다.
const _markerStart = '\u{E000}';
const _markerEnd = '\u{E001}';

/// `{name}` 자리를 표식으로 바꾼다. retrofit_generator는 `replaceAll`,
/// chopper_generator는 `replaceFirst`다.
String _substitute(
  String path,
  List<String> names, {
  required bool replaceAll,
}) {
  var result = path;
  for (var index = 0; index < names.length; index++) {
    final marker = '$_markerStart$index$_markerEnd';
    result = replaceAll
        ? result.replaceAll('{${names[index]}}', marker)
        : result.replaceFirst('{${names[index]}}', marker);
  }
  return result;
}

List<UrlPart> _markerParts(String text) {
  final parts = <UrlPart>[];
  final pattern = RegExp('$_markerStart[0-9]+$_markerEnd');
  var cursor = 0;
  for (final match in pattern.allMatches(text)) {
    parts.add(LiteralUrlPart(text.substring(cursor, match.start)));
    parts.add(const ValueUrlPart());
    cursor = match.end;
  }
  parts.add(LiteralUrlPart(text.substring(cursor)));
  return parts;
}

/// chopper_generator 8.7.0 `_generateUrl`의 base·경로 문자열 결합이다.
String chopperGeneratedUrl(String baseUrl, String path) {
  if (path.startsWith('http://') || path.startsWith('https://')) return path;
  if (path.isEmpty && baseUrl.isEmpty) return '';
  if (path.isNotEmpty && baseUrl.isNotEmpty) {
    final pathSlash = path.startsWith('/');
    final baseSlash = baseUrl.endsWith('/');
    if (!baseSlash && !pathSlash) return '$baseUrl/$path';
    if (baseSlash && pathSlash) return '$baseUrl${path.replaceFirst('/', '')}';
  }
  if (baseUrl.startsWith('http://') || baseUrl.startsWith('https://')) {
    final uri = Uri.tryParse(baseUrl);
    if (uri != null) {
      final rest = '${uri.authority}${uri.path}$path'.replaceAll('//', '/');
      return '${uri.scheme}://$rest';
    }
  }
  return '$baseUrl$path'.replaceAll('//', '/');
}
