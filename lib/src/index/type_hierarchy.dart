import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:path/path.dart' as p;

/// 인스턴스 필드 하나 — 선언한 파일([TypeHierarchy.unitKey]), 선언 타입 이름,
/// 필드 이름이다. 타입 이름은 라이브러리 안에서만 유일해 파일을 함께 둔다.
typedef VirtualField = ({String unit, String type, String member});

/// 하위 타입을 가질 수 있는 타입 선언의 이름이다. extension과 extension type은
/// 인스턴스 필드를 선언하지 못하고 가상 호출도 없다.
String? typeDeclarationName(AstNode node) => switch (node) {
  ClassDeclaration() => node.namePart.typeName.lexeme,
  MixinDeclaration() => node.name.lexeme,
  EnumDeclaration() => node.namePart.typeName.lexeme,
  _ => null,
};

/// 스캔한 Dart 파일 전체의 타입 선언을 **선언한 라이브러리와 이름**으로 묶은
/// 계층이다.
///
/// 구문만 보지만 이름만으로 잇지는 않는다. 서로 다른 라이브러리의 같은 이름
/// 선언(`a.dart`의 `Mid`와 `b.dart`의 `Mid`)은 다른 타입이고, 상위 타입 참조는 그
/// 파일의 import·export·part를 따라 이 프로젝트의 선언 하나로 푼다([_targets]).
/// 간선은 두 가지다.
///
/// - 넉넉한 간선: 하위 타입과 그 상위 타입을 **찾을** 때 쓴다. 풀린 참조는 그
///   선언으로, 풀지 못한 참조(다른 패키지·조건부 import·스캔하지 않은 파일)는
///   같은 이름의 프로젝트 선언 전부로 잇는다 — 이 프로젝트의 선언일 수도 있다.
/// - 풀린 간선: 어떤 선언을 "이미 깔린 상위 타입"이라고 **제외**할 때 쓴다.
///   참조가 프로젝트의 선언 하나로 풀린 것만 따른다 — `class A extends ext.B`의
///   `ext.B`는 프로젝트의 `B`가 아니다.
///
/// 그래서 답은 한쪽으로만 틀린다 — 재정의가 없는데 있다고 할 수는 있어도, 스캔한
/// 파일 안의 재정의를 놓치지는 않는다. 스캔 범위 밖(다른 패키지)의 하위 타입은
/// 보지 못한다.
final class TypeHierarchy {
  /// `package:` URI를 풀 패키지 루트와 이름으로 빈 계층을 만든다.
  TypeHierarchy(this._packageRoot, this._packageName);

  /// `package:<이름>/…`을 `lib/` 파일로 풀 때 쓰는 패키지 루트와 이름이다.
  final String _packageRoot;
  final String? _packageName;

  /// 모은 타입 선언 전부다(선언 자리 하나에 하나).
  final _declarations = <_TypeDeclaration>[];

  /// 파일별 이름 해석 정보다(정규화한 절대 경로가 키다).
  final _units = <String, _UnitNames>{};

  _TypeGraph? _graph;
  Map<String, String>? _libraryOfPart;
  Map<String, List<String>>? _packageFiles;
  final _verdicts = <VirtualField, bool>{};
  final _importable = <(String, String?, String), Set<String>>{};

  /// 마지막으로 물은 타입의 하위 타입 정보다. 필드는 타입별로 이어서 묻는다.
  _Descendants? _descendants;

  /// 계층이 파일을 가리키는 키다 — [collect]와 필드를 읽는 쪽이 같은 값을 쓴다.
  static String unitKey(String path) => p.normalize(p.absolute(path));

  /// [path]의 [unit]이 선언한 타입과 import·export·part를 모은다.
  void collect(CompilationUnit unit, String path) {
    final unitPath = unitKey(path);
    final names = _UnitNames(
      isPart: unit.directives.any((directive) => directive is PartOfDirective),
    );
    _units[unitPath] = names;
    // 선언과 import·export·part가 바뀌면 참조가 풀리는 선언도 바뀐다.
    _libraryOfPart = null;
    _packageFiles = null;
    _graph = null;
    _descendants = null;
    _verdicts.clear();
    _importable.clear();
    for (final directive in unit.directives) {
      switch (directive) {
        case ImportDirective():
          names.imports.add((
            target: _projectFile(unitPath, directive),
            uris: _uris(directive),
            prefix: directive.prefix?.name,
            shown: _shown(directive),
            hidden: _hidden(directive),
          ));
        case ExportDirective():
          names.exports.add((
            target: _projectFile(unitPath, directive),
            uris: _uris(directive),
            prefix: null,
            shown: _shown(directive),
            hidden: _hidden(directive),
          ));
        case PartDirective():
          final part = _projectFile(unitPath, directive);
          if (part != null) names.parts.add(part);
        default:
      }
    }
    for (final declaration in unit.declarations) {
      switch (declaration) {
        case ClassDeclaration():
          _add(
            names,
            unitPath,
            declaration.namePart.typeName.lexeme,
            supers: [
              ?declaration.extendsClause?.superclass,
              ...?declaration.implementsClause?.interfaces,
            ],
            mixins: declaration.withClause?.mixinTypes,
            body: declaration,
          );
        case MixinDeclaration():
          _add(
            names,
            unitPath,
            declaration.name.lexeme,
            supers: [
              ...?declaration.onClause?.superclassConstraints,
              ...?declaration.implementsClause?.interfaces,
            ],
            body: declaration,
          );
        case EnumDeclaration():
          _add(
            names,
            unitPath,
            declaration.namePart.typeName.lexeme,
            supers: [...?declaration.implementsClause?.interfaces],
            mixins: declaration.withClause?.mixinTypes,
            body: declaration,
          );
        case ClassTypeAlias():
          _add(
            names,
            unitPath,
            declaration.name.lexeme,
            supers: [
              declaration.superclass,
              ...?declaration.implementsClause?.interfaces,
            ],
            mixins: declaration.withClause.mixinTypes,
          );
        case GenericTypeAlias(:final NamedType type):
          // `typedef Alias = A;` — 별칭을 거친 상속도 같은 타입으로 닿는다.
          // 대상이 프로젝트 밖 타입이면(`typedef Renamed = ext.External;`) 별칭을
          // mixin으로 쓴 자리도 프로젝트 밖 mixin을 쓴 것이다.
          _add(
            names,
            unitPath,
            declaration.name.lexeme,
            supers: const [],
            mixins: [type],
          );
        case GenericTypeAlias():
          // 함수·레코드 타입의 별칭은 mixin이 될 수 없다. 이름만 선언으로 적는다.
          names.declared.add(declaration.name.lexeme);
        default:
      }
    }
  }

  /// [directive]의 URI가 가리키는 이 프로젝트의 파일이다. 다른 패키지·`dart:`·
  /// 조건부 import처럼 대상을 정하지 못하면 null이다.
  String? _projectFile(String unitPath, UriBasedDirective directive) {
    if (directive is NamespaceDirective &&
        directive.configurations.isNotEmpty) {
      return null;
    }
    return _fileOf(unitPath, directive.uri.stringValue);
  }

  /// [unitPath] 파일에 적힌 URI [value]가 가리키는 이 패키지의 파일이다.
  ///
  /// URI는 퍼센트로 인코딩한 경로고 계층의 키는 실제 파일 경로다. URI로 해석한 뒤
  /// 경로로 바꿔야 한글·공백이 든 파일 이름이 같은 키가 된다.
  String? _fileOf(String unitPath, String? value) {
    final uri = value == null ? null : Uri.tryParse(value);
    if (uri == null || uri.path.isEmpty || uri.hasAuthority) return null;
    try {
      if (uri.scheme.isEmpty) {
        return p.normalize(
          p.fromUri(p.toUri(unitPath).resolveUri(Uri(path: uri.path))),
        );
      }
      final segments = uri.pathSegments;
      if (uri.scheme != 'package' ||
          segments.length < 2 ||
          segments.first != _packageName) {
        return null;
      }
      return p.normalize(p.joinAll([_packageRoot, 'lib', ...segments.skip(1)]));
    } on FormatException {
      return null; // UTF-8이 아닌 퍼센트 인코딩(`%FF.dart`)이다.
    } on ArgumentError {
      return null;
    }
  }

  /// 지시문이 어느 빌드에서든 고를 수 있는 URI 전부다.
  static List<String> _uris(NamespaceDirective directive) => [
    ?directive.uri.stringValue,
    for (final configuration in directive.configurations)
      ?configuration.uri.stringValue,
  ];

  void _add(
    _UnitNames names,
    String unitPath,
    String name, {
    required List<NamedType> supers,
    List<NamedType>? mixins,
    AstNode? body,
  }) {
    names.declared.add(name);
    _TypeReference reference(NamedType type) => (
      unit: unitPath,
      prefix: type.importPrefix?.name.lexeme,
      name: type.name.lexeme,
    );
    final mixedIn = [...?mixins?.map(reference)];
    final members = _InstanceMemberNames();
    body?.visitChildren(members);
    _declarations.add((
      unit: unitPath,
      name: name,
      supers: [...supers.map(reference), ...mixedIn],
      mixins: mixedIn,
      members: members.names,
    ));
  }

  /// [field]를 선언한 타입의 인스턴스가 아닌 객체에서 그 타입의 메서드가 돌 때
  /// [field]가 다른 선언으로 읽힐 수 있는지 본다.
  bool mayBeOverridden(VirtualField field) =>
      _verdicts[field] ??= _overridden(field);

  bool _overridden(VirtualField field) {
    final graph = _graph ??= _build();
    final type = keyOf(field.unit, field.type);
    final member = field.member;
    final private = member.startsWith('_');
    // 한 라이브러리에 같은 이름의 선언이 여럿이면(유효하지 않은 코드) 하위 타입이
    // 어느 쪽을 잇는지 모른다. 모으지 못한 선언도 계층을 모른다. 하위 타입이
    // 없다는 판정보다 먼저 본다.
    if (graph.count[type] != 1) return true;
    final below = _descendantsOf(type);
    if (below.subtypes.isEmpty) return false;
    final declared = graph.declaring[member]?.any(
      // `_x`는 라이브러리마다 다른 이름이라 다른 라이브러리의 `_x`는 재정의가
      // 아니다.
      (site) =>
          below.sites.contains(site) &&
          (!private || _mayShareLibrary(site.library, type.library)),
    );
    return (declared ?? false) || (!private && below.appliesForeignMixin);
  }

  /// [type]의 하위 타입과, 그 하위 타입이 필드 위에 놓을 수 있는 선언이다.
  ///
  /// 어느 하위 타입이 어느 선언을 놓는지는 판정에 쓰지 않으므로 하위 타입마다
  /// 따로 거슬러 올라가지 않고 한 번에 모은다. 필드마다 하위 타입 × 상위 타입을
  /// 훑으면 깊은 상속에서 3차 시간이 된다.
  _Descendants _descendantsOf(TypeKey type) {
    final known = _descendants;
    if (known != null && known.type == type) return known;
    final graph = _graph ??= _build();
    final subtypes = _reach([type], graph.subtypes)..remove(type);
    final sites = {...subtypes, ..._reach(subtypes, graph.supers)}
      ..remove(type);
    // 풀지 못한 참조를 잇는 이름 정점은 선언이 아니다.
    subtypes.removeWhere(_isNameHub);
    sites.removeWhere(_isNameHub);
    return _descendants = _Descendants(
      type,
      subtypes,
      sites,
      appliesForeignMixin: _appliesForeignMixin(graph, type, sites),
    );
  }

  /// [type]의 필드 위에 놓이는 [sites]가 프로젝트 밖 mixin을 적용하는지다.
  ///
  /// 프로젝트 밖 mixin은 어떤 이름이든 선언할 수 있다. 따질 것은 mixin의 이름이
  /// 아니라 **적용한 자리**다. [type]의 상위 타입이 적용한 mixin은 [type]의
  /// 필드보다 아래라 제외하지만, 하위 타입 쪽 선언이 적용한 mixin은 [type]이
  /// 같은 이름을 이미 깔고 있어도 필드 위에 다시 놓인다 —
  /// `class B extends A with ext.External`의 `ext.External`은 `A`가 상속한
  /// 프로젝트의 `External`도, `A`가 먼저 적용한 같은 mixin도 아니다.
  static bool _appliesForeignMixin(
    _TypeGraph graph,
    TypeKey type,
    Set<TypeKey> sites,
  ) {
    // [type]이 이미 깔고 있는 프로젝트의 선언이다. 풀린 간선만 따른다 — 이름만으로
    // 이으면 `class A extends ext.B`와 `class B extends A`가 `A → B → A`로 돌아,
    // 하위 타입 `B`가 `A`의 상위 타입으로 보인다.
    final below = _reach([type], graph.resolved);
    final pending = [
      for (final site in sites)
        if (!below.contains(site) || graph.count[site] != 1) site,
    ];
    final seen = <TypeKey>{};
    while (pending.isNotEmpty) {
      final site = pending.removeLast();
      if (!seen.add(site)) continue;
      for (final target in graph.mixins[site] ?? const <TypeKey?>[]) {
        // 참조가 프로젝트의 선언 하나로 풀리지 않으면(`with ext.External` — 다른
        // 패키지의 타입일 수 있다) 그 mixin이 무엇을 선언하는지 모른다.
        if (target == null) return true;
        // 프로젝트의 별칭이면 이 자리에 그 대상이 적용된다. 별칭이 [type]
        // 아래에도 쓰였더라도(`typedef T = ext.External`) 여기서는 위에 놓인다.
        pending.add(target);
      }
    }
    return false;
  }

  /// [unit]의 [type]을 이어받을 수 있는 선언들이다([type] 자신은 뺀다).
  Set<TypeKey> subtypesOf(String unit, String type) =>
      _descendantsOf(keyOf(unit, type)).subtypes;

  /// [unit]이 선언한 [type]의 신원이다.
  TypeKey keyOf(String unit, String type) =>
      (library: libraryOf(unit), name: type);

  /// [unit]의 라이브러리와, 그 import에서 export를 따라 어느 빌드에서든 닿을 수
  /// 있는 프로젝트 파일이다. `show`·`hide`는 보지 않는다.
  Set<String> visibleUnits(String unit) {
    final library = libraryOf(unit);
    final seen = <String>{library, ...?_units[library]?.parts};
    final pending = [
      for (final link in _units[library]?.imports ?? const <_NamespaceLink>[])
        ..._filesOf(library, link),
    ];
    while (pending.isNotEmpty) {
      final target = pending.removeLast();
      if (!seen.add(target)) continue;
      final names = _units[target];
      if (names == null) continue;
      seen.addAll(names.parts);
      for (final link in names.exports) {
        pending.addAll(_filesOf(target, link));
      }
    }
    return seen;
  }

  /// [from] 파일이 [prefix]를 붙여(null이면 붙이지 않고) 쓴 [name]이 [unit]의
  /// 최상위 선언일 수 있는지다. import·export의 `show`·`hide`를 따르고, 조건부
  /// 지시문은 고를 수 있는 파일을 모두 따른다. 스캔하지 않은 패키지가 이 파일을
  /// 다시 export하는 경우는 보지 못한다.
  bool mayImport(String from, String? prefix, String name, String unit) {
    // 호스트를 모르는 part는 무엇을 import했는지, 어느 이름으로 보이는지 모른다.
    if (_isOrphanPart(from) || _isOrphanPart(unit)) return true;
    final library = libraryOf(from);
    final reached = _importable[(library, prefix, name)] ??= {
      ..._importableLibraries(library, prefix, name),
    };
    return reached.contains(libraryOf(unit));
  }

  Set<String> _importableLibraries(
    String library,
    String? prefix,
    String name,
  ) {
    final seen = <String>{};
    final pending = [
      for (final link in _units[library]?.imports ?? const <_NamespaceLink>[])
        if (link.prefix == prefix && _passes(link, name))
          ..._filesOf(library, link),
    ];
    while (pending.isNotEmpty) {
      final target = pending.removeLast();
      if (!seen.add(target)) continue;
      for (final link in _units[target]?.exports ?? const <_NamespaceLink>[]) {
        if (_passes(link, name)) pending.addAll(_filesOf(target, link));
      }
    }
    return seen;
  }

  /// [unitPath]의 지시문 [link]가 어느 빌드에서든 가리킬 수 있는 스캔한 파일이다.
  ///
  /// 스캔 루트의 패키지가 아닌 `package:` URI는 그 패키지도 스캔 범위 안에 있을 수
  /// 있어(모노레포), `lib/` 아래 경로가 같은 파일을 모두 후보로 본다.
  Iterable<String> _filesOf(String unitPath, _NamespaceLink link) sync* {
    for (final value in link.uris) {
      final file = _fileOf(unitPath, value);
      if (file != null) {
        yield file;
        continue;
      }
      final uri = Uri.tryParse(value);
      if (uri == null || uri.scheme != 'package') continue;
      final slash = uri.path.indexOf('/');
      if (slash < 0) continue;
      final files = _packageFiles ??= _filesByPackagePath();
      yield* files[uri.path.substring(slash + 1)] ?? const <String>[];
    }
  }

  /// 스캔 루트의 패키지가 아닌 파일을 `lib/` 뒤의 경로(URI 표기)로 묶는다.
  Map<String, List<String>> _filesByPackagePath() {
    final own = p.join(_packageRoot, 'lib');
    final files = <String, List<String>>{};
    for (final unit in _units.keys) {
      if (_packageName != null && p.isWithin(own, unit)) continue;
      final segments = p.split(unit);
      for (var index = 0; index < segments.length - 1; index++) {
        if (segments[index] != 'lib') continue;
        final path = Uri(pathSegments: segments.skip(index + 1)).path;
        (files[path] ??= []).add(unit);
      }
    }
    return files;
  }

  /// 모은 선언을 라이브러리와 이름으로 묶고 간선을 잇는다.
  _TypeGraph _build() {
    final graph = _TypeGraph();
    final byName = <String, Set<TypeKey>>{};
    final keyed = <(TypeKey, _TypeDeclaration)>[];
    for (final declaration in _declarations) {
      final key = (
        library: libraryOf(declaration.unit),
        name: declaration.name,
      );
      keyed.add((key, declaration));
      graph.count.update(key, (n) => n + 1, ifAbsent: () => 1);
      (byName[declaration.name] ??= {}).add(key);
      for (final member in declaration.members) {
        (graph.declaring[member] ??= {}).add(key);
      }
    }
    for (final (key, declaration) in keyed) {
      final supers = graph.supers[key] ??= {};
      final resolved = graph.resolved[key] ??= {};
      for (final reference in declaration.supers) {
        final targets = _targets(reference);
        if (targets.length == 1) resolved.add(targets.single);
        // 풀지 못한 참조는 같은 이름의 프로젝트 선언 어느 것일 수도 있다. 선언마다
        // 간선을 두면 같은 이름이 많을 때 간선이 제곱으로 늘어, 이름 정점 하나를
        // 거쳐 잇는다.
        final hub = (library: _nameHub, name: reference.name);
        if (targets.isEmpty && !graph.supers.containsKey(hub)) {
          final named = byName[reference.name] ?? const <TypeKey>{};
          graph.supers[hub] = named;
          for (final parent in named) {
            (graph.subtypes[parent] ??= {}).add(hub);
          }
        }
        final reached = targets.isEmpty ? {hub} : targets;
        supers.addAll(reached);
        for (final parent in reached) {
          (graph.subtypes[parent] ??= {}).add(key);
        }
      }
      for (final reference in declaration.mixins) {
        final targets = _targets(reference);
        (graph.mixins[key] ??= []).add(
          targets.length == 1 ? targets.single : null,
        );
      }
    }
    return graph;
  }

  /// [unitPath] 파일이 속한 라이브러리의 호스트 파일이다. 호스트를 찾지 못한
  /// part는 자기 자신이 라이브러리다.
  String libraryOf(String unitPath) {
    final unit = _units[unitPath];
    if (unit == null || !unit.isPart) return unitPath;
    final libraries = _libraryOfPart ??= {
      for (final MapEntry(:key, :value) in _units.entries)
        for (final part in value.parts) part: key,
    };
    return libraries[unitPath] ?? unitPath;
  }

  /// [unitPath]가 호스트를 찾지 못한 part인지다.
  bool _isOrphanPart(String unitPath) =>
      (_units[unitPath]?.isPart ?? false) && libraryOf(unitPath) == unitPath;

  /// 두 라이브러리가 `_x`를 같은 이름으로 볼 수 있는지다. 호스트를 찾지 못한
  /// part는 어느 라이브러리에도 속할 수 있다.
  bool _mayShareLibrary(String a, String b) =>
      a == b || _isOrphanPart(a) || _isOrphanPart(b);

  /// [a]와 [b] 파일이 같은 라이브러리에 속할 수 있는지다.
  bool mayShareLibrary(String a, String b) =>
      _mayShareLibrary(libraryOf(a), libraryOf(b));

  /// [unit]의 라이브러리를 이루는 파일(호스트와 part)이다.
  Iterable<String> unitsOfLibrary(String unit) {
    final library = libraryOf(unit);
    return [library, ...?_units[library]?.parts];
  }

  /// [reference]가 가리키는 이 프로젝트의 선언이다.
  ///
  /// 같은 라이브러리(호스트와 part)가 선언했으면 그 선언이다(import보다 먼저다).
  /// 아니면 그 라이브러리가 import한 프로젝트 파일이 선언·재수출하는 선언이다.
  /// 유효한 Dart에서 같은 이름을 두 import가 내면 모호한 참조라 컴파일되지
  /// 않으므로, 프로젝트 쪽이 내는 이름은 그 선언이다. 접두사가 있으면 그 접두사의
  /// import만 본다. 비어 있으면 풀지 못한 참조(다른 패키지·조건부 import·스캔하지
  /// 않은 파일)이고, 둘 이상이면 어느 선언인지 모른다.
  Set<TypeKey> _targets(_TypeReference reference) {
    final libraryPath = libraryOf(reference.unit);
    final prefix = reference.prefix;
    final name = reference.name;
    if (prefix == null && _declares(libraryPath, name)) {
      return {(library: libraryPath, name: name)};
    }
    final found = <TypeKey>{};
    for (final import
        in _units[libraryPath]?.imports ?? const <_NamespaceLink>[]) {
      if (import.prefix == prefix && _passes(import, name)) {
        _collectProviders(import.target, name, <String>{}, found);
      }
    }
    return found;
  }

  /// [libraryPath]의 라이브러리(호스트와 part)가 [name]을 선언하는지다.
  bool _declares(String libraryPath, String name) {
    final library = _units[libraryPath];
    if (library == null) return false;
    return library.declared.contains(name) ||
        library.parts.any(
          (part) => _units[part]?.declared.contains(name) ?? false,
        );
  }

  /// 프로젝트 파일 [target]의 라이브러리가 내놓는 [name]의 선언을 [found]에
  /// 모은다 — 직접 선언했거나 프로젝트 파일에서 재수출한 것이다. 라이브러리가
  /// 직접 선언한 이름은 재수출한 같은 이름을 가린다.
  void _collectProviders(
    String? target,
    String name,
    Set<String> seen,
    Set<TypeKey> found,
  ) {
    if (target == null || !seen.add(target)) return;
    if (_declares(target, name)) {
      found.add((library: target, name: name));
      return;
    }
    for (final export in _units[target]?.exports ?? const <_NamespaceLink>[]) {
      if (_passes(export, name)) {
        _collectProviders(export.target, name, seen, found);
      }
    }
  }

  /// `show` 절마다의 이름이다. AST를 붙들지 않도록 이름만 남긴다.
  static List<Set<String>> _shown(NamespaceDirective directive) => [
    for (final combinator in directive.combinators.whereType<ShowCombinator>())
      {for (final shown in combinator.shownNames) shown.name},
  ];

  static Set<String> _hidden(NamespaceDirective directive) => {
    for (final combinator in directive.combinators.whereType<HideCombinator>())
      for (final hidden in combinator.hiddenNames) hidden.name,
  };

  /// `show`·`hide`를 지나 [name]이 보이는지다.
  static bool _passes(_NamespaceLink link, String name) =>
      !link.hidden.contains(name) &&
      link.shown.every((names) => names.contains(name));

  /// [starts]에서 [edges]를 따라 닿는 선언들이다. 출발점은 순환일 때만 든다.
  static Set<TypeKey> _reach(
    Iterable<TypeKey> starts,
    Map<TypeKey, Set<TypeKey>> edges,
  ) {
    final seen = <TypeKey>{};
    final pending = [
      for (final start in starts) ...edges[start] ?? const <TypeKey>{},
    ];
    while (pending.isNotEmpty) {
      final key = pending.removeLast();
      if (seen.add(key)) pending.addAll(edges[key] ?? const {});
    }
    return seen;
  }

  /// 이름만 아는 상위 타입 참조를 잇는 정점의 라이브러리 자리다.
  static const _nameHub = '';

  static bool _isNameHub(TypeKey key) => key.library == _nameHub;
}

/// 타입 하나의 하위 타입 정보다.
final class _Descendants {
  _Descendants(
    this.type,
    this.subtypes,
    this.sites, {
    required this.appliesForeignMixin,
  });

  final TypeKey type;

  /// [type]을 이어받을 수 있는 선언이다.
  final Set<TypeKey> subtypes;

  /// [subtypes]와 그 상위 타입이다. 여기서 선언한 멤버는 [type]의 필드를 대신할 수
  /// 있다.
  final Set<TypeKey> sites;

  /// [sites] 가운데 [type]의 필드 위에 프로젝트 밖 mixin을 놓는 것이 있는지다.
  final bool appliesForeignMixin;
}

/// 타입 선언 하나의 신원이다 — 선언한 라이브러리(호스트 파일의 정규화한 절대
/// 경로)와 이름이다. 이름은 라이브러리 안에서만 유일하다.
typedef TypeKey = ({String library, String name});

/// 선언 자리 하나다. [supers]는 extends·with·implements·on·별칭 대상의 참조
/// 전부고, [mixins]는 그 가운데 `with` 절과 별칭 대상이다 — 프로젝트 밖 타입은
/// 멤버를 볼 수 없어, 그 참조가 프로젝트의 선언으로 풀리는지 따로 확인한다.
/// [members]는 직접 선언한 인스턴스 멤버(필드·getter·메서드) 이름이다.
typedef _TypeDeclaration = ({
  String unit,
  String name,
  List<_TypeReference> supers,
  List<_TypeReference> mixins,
  Set<String> members,
});

/// [TypeHierarchy]가 모은 선언을 [TypeKey]로 묶어 이은 그래프다.
final class _TypeGraph {
  /// 키별 선언 수다.
  final count = <TypeKey, int>{};

  /// 넉넉한 상위 타입 간선과 그 역방향이다. 풀지 못한 참조는 이름 정점을 거친다.
  final supers = <TypeKey, Set<TypeKey>>{};
  final subtypes = <TypeKey, Set<TypeKey>>{};

  /// 참조가 프로젝트의 선언 하나로 풀린 상위 타입 간선이다.
  final resolved = <TypeKey, Set<TypeKey>>{};

  /// 인스턴스 멤버 이름별로 그것을 직접 선언한 타입이다.
  final declaring = <String, Set<TypeKey>>{};

  /// `with` 절과 별칭 대상이 가리키는 프로젝트의 선언이다. 하나로 풀리지 않으면
  /// null이다.
  final mixins = <TypeKey, List<TypeKey?>>{};
}

/// 상위 타입 절이나 별칭 대상에 쓰인 타입 참조다.
typedef _TypeReference = ({String unit, String? prefix, String name});

/// import·export 지시문 하나다. [target]은 이 프로젝트의 파일이고, 다른 패키지나
/// 정하지 못한 대상은 null이다. [uris]는 조건부 지시문이 고를 수 있는 URI를 모두 담는다.
typedef _NamespaceLink = ({
  String? target,
  List<String> uris,
  String? prefix,
  List<Set<String>> shown,
  Set<String> hidden,
});

/// 파일 하나의 이름 해석 정보다.
final class _UnitNames {
  _UnitNames({required this.isPart});

  /// `part of` 파일인지다 — import는 호스트 라이브러리의 것을 쓴다.
  final bool isPart;

  /// 이 파일이 선언한 타입·별칭 이름이다.
  final declared = <String>{};

  final imports = <_NamespaceLink>[];
  final exports = <_NamespaceLink>[];

  /// 이 파일의 part 파일 경로다.
  final parts = <String>[];
}

/// 타입 선언이 직접 선언하는 인스턴스 멤버 이름이다. setter는 getter를 바꾸지
/// 못해 뺀다. 선언 머리의 매개변수(선언 생성자의 필드)는 넣는다.
final class _InstanceMemberNames extends RecursiveAstVisitor<void> {
  final names = <String>{};

  @override
  void visitFieldDeclaration(FieldDeclaration node) {
    if (node.isStatic) return;
    for (final variable in node.fields.variables) {
      names.add(variable.name.lexeme);
    }
  }

  @override
  void visitMethodDeclaration(MethodDeclaration node) {
    if (!node.isStatic && !node.isSetter) names.add(node.name.lexeme);
  }

  @override
  void visitConstructorDeclaration(ConstructorDeclaration node) {}

  @override
  void visitFormalParameterList(FormalParameterList node) {
    for (final parameter in node.parameters) {
      final name = parameter.name?.lexeme;
      if (name != null) names.add(name);
    }
  }
}
