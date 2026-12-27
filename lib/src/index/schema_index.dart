import 'dart:convert';
import 'dart:io';

import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/source/line_info.dart';
import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

import '../core/config_source.dart';
import 'analyzer_graph_index.dart'
    show enclosingGraphDeclarationId, resolveProjectUnitsAt;
import 'bounded_resource_provider.dart' show readAnalysisInputSync;
import 'bridge_index.dart'
    show enclosingFactSymbol, rejectFactControlCharacters;
import 'project_files.dart';
import 'sql_relations.dart';

/// persistence 도메인 `relation-use` 사실과 추출 한계다.
final class SchemaIndexResult {
  /// 결정적으로 정렬된 교환 사실과 한계를 담는다.
  const SchemaIndexResult(this.facts, this.limitations);

  /// GRAPH-EXCHANGE `relation-use` fact 객체다.
  final List<Map<String, Object?>> facts;

  /// 사실로 만들지 못한 근거의 계수와 유형이다.
  final List<String> limitations;
}

/// [rootPath]의 Dart·`.drift` 소스에서 DB 관계 참조를 읽어 `relation-use`
/// 사실을 만든다.
///
/// isthmus persistence 조인의 호출 측 생산자다 — 선언(`relation-decl`)은
/// schemagraph가 낸다. 증거가 있는 표면만 읽는다: sqflite의 SQL·테이블 인자,
/// sqlite3·postgres의 SQL 인자, drift `Table` 클래스·custom 쿼리·`.drift` 파일,
/// floor `@Entity`·`@DatabaseView`·`@Query`, 그리고 게이트 없는 대문자 SQL
/// 리터럴. Isar·Hive 같은 비관계 저장소와 지원 표면 밖 SQL 패키지는 관측
/// 개수로만 남긴다 — 관계가 아닌 이름을 사실로 만들면 없는 선언을 찾는 거짓
/// 진단이 된다.
///
/// Dart 소스의 사실은 `symbol.usr`에 `dartograph impact [rootPath]`와 같은
/// 그래프 선언 ID를 싣는다(`routes --role client`와 같은 헬퍼) — isthmus trace가
/// handler·client 도달을 관계 사용과 잇는 열쇠다. 스캔은 구문으로 하고, 사실이
/// 난 파일만 analyzer로 해석해 감싸는 선언을 찾는다. 신원을 얻지 못한 사실은
/// usr 없이 두고 `missing-relation-usrs:`로 센다 — 신원을 지어내지 않는다.
///
/// [projectRootPath]의 의미와 검증은 `indexBridges`와 같다.
Future<SchemaIndexResult> indexSchema(
  String rootPath, {
  String? projectRootPath,
}) async {
  final root = Directory(
    Directory(rootPath).absolute.resolveSymbolicLinksSync(),
  );
  final pathBase = projectRootPath == null
      ? root.path
      : Directory(projectRootPath).absolute.resolveSymbolicLinksSync();
  if (!p.equals(pathBase, root.path) && !p.isWithin(pathBase, root.path)) {
    throw ArgumentError.value(
      projectRootPath,
      'projectRootPath',
      'must contain the package root',
    );
  }
  final context = _ProjectContext.read(root.path);
  final counts = _SchemaCounts();
  final facts = <Map<String, Object?>>[];
  final linkEscapes = <String>{};
  final linkedDirectories = LinkedDirectoryVisits();
  final dartScanners = <_SchemaFileScanner>[];
  final hierarchy = _TypeHierarchy(root.path, context.packageName);
  final files = indexProjectFiles(
    root,
    boundary: root.path,
    linkEscapes: linkEscapes,
    linkedDirectories: linkedDirectories,
  ).where((file) => _isSchemaSource(file.path));
  for (final file in files) {
    final relative = p.posix.joinAll(
      p.relative(file.path, from: pathBase).split(p.separator),
    );
    rejectFactControlCharacters(relative);
    final String source;
    try {
      // analyzer와 같은 읽기 경계다. 장치·FIFO·상한 초과는 '읽을 수 없는 파일'
      // 한계가 아니라 분석 실패다(종료 코드 2) — 다른 명령과 같은 입력이
      // 여기서만 결과에 한계 한 줄로 묻히지 않게 한다.
      source = readAnalysisInputSync(file);
    } on InputRejectedException {
      rethrow;
    } on FileSystemException {
      counts.unreadableFiles++;
      continue;
    } on FormatException {
      counts.unreadableFiles++;
      continue;
    }
    final scanner = _SchemaFileScanner(relative, source, context);
    if (file.path.endsWith('.drift')) {
      scanner.scanDriftFile();
      counts.add(scanner.counts);
      facts.addAll(scanner.facts);
    } else {
      scanner.scanDartFile(file.path, collectInto: hierarchy);
      dartScanners.add(scanner);
    }
  }
  // 인스턴스 필드의 값은 그 타입을 이어받는 선언이 모두 보인 뒤에야 믿을 수 있다.
  // 하위 타입이 바꿀 수 있는 필드를 읽은 파일만 완성된 계층으로 다시 읽는다.
  for (var i = 0; i < dartScanners.length; i++) {
    final first = dartScanners[i];
    if (first.virtualReads.any(hierarchy.mayBeOverridden)) {
      dartScanners[i] = _SchemaFileScanner(first.path, first.source, context)
        ..scanDartFile(first.absolutePath!, settled: hierarchy);
    }
    counts.add(dartScanners[i].counts);
    facts.addAll(dartScanners[i].facts);
  }
  await _attachDeclarationIds(root.path, dartScanners);
  facts.sort(_compareFacts);
  return SchemaIndexResult(
    facts,
    _limitations(
      facts,
      counts,
      context,
      linkEscapes,
      linkedDirectories.skipped.length,
      linkedDirectories.unreadable.length,
    ),
  );
}

bool _isSchemaSource(String path) =>
    path.endsWith('.dart') || path.endsWith('.drift');

/// Dart 사실에 감싸는 그래프 선언 ID(`symbol.usr`)를 붙인다.
///
/// 사실이 난 파일만 해석한다. 해석한 내용이 스캔한 내용과 다르면(스캔과 해석
/// 사이의 편집) 오프셋이 다른 선언을 가리킬 수 있으므로 그 파일은 신원을 붙이지
/// 않는다. `qualifiedName`은 routes와 같이 ID의 선언 경로로 맞춘다.
Future<void> _attachDeclarationIds(
  String root,
  List<_SchemaFileScanner> scanners,
) async {
  final pending = [
    for (final scanner in scanners)
      if (scanner.identitySites.isNotEmpty) scanner,
  ];
  final units = await resolveProjectUnitsAt(root, {
    for (final scanner in pending) scanner.absolutePath!,
  });
  for (final scanner in pending) {
    final unit = units[p.normalize(scanner.absolutePath!)];
    if (unit == null || unit.content != scanner.source) continue;
    _attachUnitIds(unit, scanner.identitySites, root);
  }
}

void _attachUnitIds(
  ResolvedUnitResult unit,
  List<_IdentitySite> sites,
  String root,
) {
  for (final site in sites) {
    final locator = _NodeAtOffset(site.offset);
    unit.unit.accept(locator);
    final node = locator.found;
    final usr = node == null ? null : enclosingGraphDeclarationId(node, root);
    if (usr == null) continue;
    // 사실의 키 순서(`symbol` 먼저)를 유지한다.
    final rest = Map.of(site.fact)..remove('symbol');
    site.fact
      ..clear()
      ..['symbol'] = {
        'qualifiedName': usr.substring(usr.indexOf('::') + 2),
        'usr': usr,
      }
      ..addAll(rest);
  }
}

/// 신원을 찾을 사실과 그 근거 위치(스캔한 소스의 오프셋)다.
typedef _IdentitySite = ({Map<String, Object?> fact, int offset});

/// [offset]을 담는 가장 안쪽 노드다. 감싸는 선언은 그 조상에서 찾는다.
final class _NodeAtOffset extends GeneralizingAstVisitor<void> {
  _NodeAtOffset(this.offset);

  final int offset;
  AstNode? found;

  @override
  void visitNode(AstNode node) {
    if (offset < node.offset || offset >= node.end) return;
    found = node;
    node.visitChildren(this);
  }
}

/// 사실로 만들지 못한 근거를 한계 문장으로 바꾼다. 접두사는 계약이다.
List<String> _limitations(
  List<Map<String, Object?>> facts,
  _SchemaCounts counts,
  _ProjectContext context,
  Set<String> linkEscapes,
  int skippedLinkedDirectories,
  int unreadableDirectories,
) {
  final missingSymbols = facts.where((f) => !f.containsKey('symbol')).length;
  final missingUsrs = facts.where((fact) {
    final symbol = fact['symbol'] as Map<String, Object?>?;
    return symbol?['usr'] == null;
  }).length;
  return [
    for (final escape in linkEscapes.toList()..sort())
      'symlink-escape: $escape resolves outside the scanned root; its '
          'contents contribute relation facts',
    if (skippedLinkedDirectories > 0)
      skippedLinkedDirectoriesLimitation(skippedLinkedDirectories),
    if (unreadableDirectories > 0)
      unreadableDirectoriesLimitation(unreadableDirectories),
    if (counts.dynamicRelations > 0)
      'dynamic-relation-names: ${counts.dynamicRelations} SQL argument(s) or '
          'relation operand(s) were not statically readable; they are emitted '
          'as dynamic facts',
    if (counts.skippedSqlLiterals > 0)
      'skipped-sql-literals: ${counts.skippedSqlLiterals} ungated literal(s) '
          'contained SQL verbs but not the uppercase form required for '
          'heuristic scanning; not counted',
    if (counts.driftUnverifiedNames > 0)
      'drift-name-derivation-unverified: ${counts.driftUnverifiedNames} drift '
          'table/column name(s) were not derived '
          '(${context.driftNamingReason ?? 'name shape outside the verified snake_case subset'}); '
          'tables are emitted as dynamic facts, columns are omitted',
    if (counts.invalidNames > 0)
      'invalid-relation-names: ${counts.invalidNames} relation or column '
          'name(s) contained control characters and were skipped',
    if (counts.nonRelationalFiles.isNotEmpty)
      'non-relational-stores: ${counts.nonRelationalFileCount} Dart source '
          'file(s) import non-SQL persistence packages outside the relation '
          'join: ${_breakdown(counts.nonRelationalFiles)}',
    if (counts.unsupportedFiles.isNotEmpty)
      'unsupported-db-packages: ${counts.unsupportedFileCount} Dart source '
          'file(s) import SQL packages outside the supported surface: '
          '${_breakdown(counts.unsupportedFiles)}',
    if (missingSymbols > 0)
      'missing-relation-symbols: $missingSymbols relation-use fact(s) have '
          'source locations but no supported enclosing declaration name',
    if (missingUsrs > 0)
      'missing-relation-usrs: $missingUsrs relation-use fact(s) have no '
          'dartograph declaration identity (.drift files, sources outside the '
          'analyzed package directories, or no resolved enclosing graph '
          'declaration); trace cannot continue from them',
    if (counts.unreadableFiles > 0)
      'unreadable-sources: ${counts.unreadableFiles} file(s) could not be read '
          'and were skipped',
    if (counts.parseErrorFiles > 0)
      'parse-errors: ${counts.parseErrorFiles} Dart source file(s) could not '
          'be parsed completely',
  ];
}

String _breakdown(Map<String, int> files) => (files.keys.toList()..sort())
    .map((name) => '$name (${files[name]})')
    .join(', ');

int _compareFacts(Map<String, Object?> a, Map<String, Object?> b) {
  final al = a['location']! as Map<String, Object?>;
  final bl = b['location']! as Map<String, Object?>;
  final pathOrder = (al['path']! as String).compareTo(bl['path']! as String);
  if (pathOrder != 0) return pathOrder;
  final lineOrder = (al['line']! as int).compareTo(bl['line']! as int);
  if (lineOrder != 0) return lineOrder;
  final columnOrder = (al['column']! as int).compareTo(bl['column']! as int);
  if (columnOrder != 0) return columnOrder;
  return '${a['channel']}\u0000${a['method']}'.compareTo(
    '${b['channel']}\u0000${b['method']}',
  );
}

/// 스캔 전체에서 누적하는 계수다 — "없다"와 "못 봤다"를 구분하는 장부다.
final class _SchemaCounts {
  var dynamicRelations = 0;
  var skippedSqlLiterals = 0;
  var driftUnverifiedNames = 0;
  var invalidNames = 0;
  var unreadableFiles = 0;
  var parseErrorFiles = 0;
  var nonRelationalFileCount = 0;
  var unsupportedFileCount = 0;

  /// 비관계 저장소 패키지별 import 파일 수다.
  final nonRelationalFiles = <String, int>{};

  /// 지원 표면 밖 SQL 패키지별 import 파일 수다.
  final unsupportedFiles = <String, int>{};

  /// 한 파일의 계수를 전체 장부에 더한다.
  void add(_SchemaCounts file) {
    dynamicRelations += file.dynamicRelations;
    skippedSqlLiterals += file.skippedSqlLiterals;
    driftUnverifiedNames += file.driftUnverifiedNames;
    invalidNames += file.invalidNames;
    unreadableFiles += file.unreadableFiles;
    parseErrorFiles += file.parseErrorFiles;
    nonRelationalFileCount += file.nonRelationalFileCount;
    unsupportedFileCount += file.unsupportedFileCount;
    for (final MapEntry(:key, :value) in file.nonRelationalFiles.entries) {
      nonRelationalFiles.update(key, (n) => n + value, ifAbsent: () => value);
    }
    for (final MapEntry(:key, :value) in file.unsupportedFiles.entries) {
      unsupportedFiles.update(key, (n) => n + value, ifAbsent: () => value);
    }
  }
}

/// 파일 밖에서 한 번 읽는 프로젝트 설정 — pubspec 의존성과 drift 명명 규칙이다.
final class _ProjectContext {
  _ProjectContext(this.dependencies, this.driftNamingReason, this.packageName);

  /// pubspec이 선언한 의존성 이름 — 구별되는 API 이름의 프로젝트 수준 게이트다.
  final Set<String> dependencies;

  /// pubspec의 `name`이다 — `package:<name>/…` import가 이 프로젝트의 `lib/`
  /// 파일인지 가리는 데 쓴다. 읽지 못하면 null이다.
  final String? packageName;

  /// drift의 기본 snake_case 파생을 믿을 수 없는 이유다. null이면 믿는다.
  final String? driftNamingReason;

  static _ProjectContext read(String root) => _ProjectContext(
    _pubspecDependencies(p.join(root, 'pubspec.yaml')),
    _driftNamingReason(p.join(root, 'build.yaml')),
    _pubspecName(p.join(root, 'pubspec.yaml')),
  );
}

Set<String> _pubspecDependencies(String path) {
  final file = File(path);
  if (!file.existsSync()) return const {};
  try {
    final document = loadYaml(readConfigurationSync(file));
    if (document is! YamlMap) return const {};
    return {
      for (final key in const ['dependencies', 'dev_dependencies'])
        if (document[key] case final YamlMap section)
          ...section.keys.whereType<String>(),
    };
  } on FormatException {
    // 의존성 게이트는 import 게이트의 보조다 — 못 읽으면 import만 믿는다.
    // YamlException도 FormatException이고, 설정 상한 초과도 같은 수습이다.
    return const {};
  } on FileSystemException {
    // UTF-8 디코드·읽기 실패도 같다. graph 색인처럼 분석을 멈추지 않는다.
    return const {};
  }
}

/// pubspec의 패키지 이름이다. 읽지 못하면 null이다(의존성 읽기와 같은 수습).
String? _pubspecName(String path) {
  final file = File(path);
  if (!file.existsSync()) return null;
  try {
    final document = loadYaml(readConfigurationSync(file));
    final name = document is YamlMap ? document['name'] : null;
    return name is String && name.isNotEmpty ? name : null;
  } on FormatException {
    return null;
  } on FileSystemException {
    return null;
  }
}

/// drift는 `case_from_dart_to_sql` 옵션으로 이름 변환을 바꿀 수 있다
/// (기본 snake_case). 다른 값이거나 설정을 읽지 못하면 파생 이름을 싣지 않는다.
///
/// 읽기는 다른 저장소 설정과 같은 상한 경계([readConfigurationSync])를 지난다.
/// YAML 오류·상한 초과·UTF-8 디코드 실패는 graph 색인의 build.yaml 처리처럼
/// 종료 코드 2가 아니라 이 한계 사유로 낮춘다.
String? _driftNamingReason(String path) {
  final file = File(path);
  if (!file.existsSync()) return null;
  try {
    final value = _findYamlKey(
      loadYaml(readConfigurationSync(file)),
      'case_from_dart_to_sql',
      Set.identity(),
    );
    if (value == null || value == 'snake_case') return null;
    return 'build.yaml sets case_from_dart_to_sql to $value';
  } on FormatException {
    // YamlException도 FormatException이다.
    return 'build.yaml could not be parsed';
  } on FileSystemException {
    return 'build.yaml could not be parsed';
  }
}

/// [node] 아래에서 [key]의 첫 값을 깊이 우선으로 찾는다.
///
/// package:yaml은 별칭(`*a`)을 같은 노드 객체로 공유한다. 파싱은 싸지만 공유
/// 노드를 매번 다시 훑으면 1 KiB 남짓한 별칭 폭탄도 논리 노드 수(단계마다
/// 10배)만큼 방문해 끝나지 않는다. [visited]는 이미 훑은 맵·리스트의 identity다.
/// 다시 만난 노드는 앞에서 이미 null을 돌려준 노드이므로(찾았다면 그때 멈췄다)
/// 건너뛰어도 첫 발견 결과가 같고, 방문은 고유 노드 수에 비례한다.
Object? _findYamlKey(Object? node, String key, Set<Object> visited) {
  if (node is YamlMap) {
    if (!visited.add(node)) return null;
    if (node.containsKey(key)) return node[key];
    for (final value in node.values) {
      final found = _findYamlKey(value, key, visited);
      if (found != null) return found;
    }
  } else if (node is YamlList) {
    if (!visited.add(node)) return null;
    for (final value in node) {
      final found = _findYamlKey(value, key, visited);
      if (found != null) return found;
    }
  }
  return null;
}

/// 파일 하나가 import한 persistence 패키지 — 이름이 흔한 API의 파일 수준 게이트다.
final class _Surfaces {
  _Surfaces(this.imported, this.dependencies);

  /// 이 파일이 import한 `package:` 이름들이다.
  final Set<String> imported;
  final Set<String> dependencies;

  bool _has(Set<String> packages) => packages.any(imported.contains);
  bool _declared(Set<String> packages) => packages.any(dependencies.contains);

  bool get sqflite => _has(_sqflitePackages);
  bool get sqfliteProject => sqflite || _declared(_sqflitePackages);
  bool get sqlite3 => imported.contains('sqlite3');
  bool get drift => imported.contains('drift');
  bool get driftProject => drift || dependencies.contains('drift');
  bool get floor => _has(_floorPackages);
  bool get postgres => imported.contains('postgres');
}

const _sqflitePackages = {
  'sqflite',
  'sqflite_common',
  'sqflite_common_ffi',
  'sqflite_common_ffi_web',
  'sqflite_sqlcipher',
};
const _floorPackages = {'floor', 'floor_annotation', 'floor_common'};
const _nonRelationalPackages = {
  'isar',
  'hive',
  'hive_ce',
  'hive_flutter',
  'objectbox',
  'realm',
  'sembast',
  'cloud_firestore',
  'firebase_database',
};
const _unsupportedSqlPackages = {
  'mysql1',
  'mysql_client',
  'sqlite_async',
  'powersync',
  'supabase',
  'supabase_flutter',
  'postgrest',
};

/// sqflite에서 첫 번째 위치 인자가 SQL인 구별되는 이름이다 — pubspec 게이트도 인정한다.
const _sqfliteRawMethods = {
  'rawQuery',
  'rawInsert',
  'rawUpdate',
  'rawDelete',
  'rawQueryCursor',
};

/// sqflite에서 첫 번째 위치 인자가 테이블 이름인 흔한 이름이다 — import 게이트만 인정한다.
const _sqfliteTableMethods = {
  'query',
  'queryCursor',
  'insert',
  'update',
  'delete',
};

/// drift 데이터베이스의 SQL 텍스트를 받는 메서드다.
const _driftCustomMethods = {
  'customSelect',
  'customStatement',
  'customUpdate',
  'customInsert',
  'customWriteReturning',
};
const _sqlite3SqlMethods = {'execute', 'select', 'prepare', 'prepareMultiple'};
const _postgresSqlMethods = {
  'execute',
  'query',
  'mappedResultsQuery',
  'prepare',
};

/// drift 컬럼 빌더 — `late final x = integer()();` 필드 초기화 사슬의 뿌리다.
const _driftColumnBuilders = {
  'integer',
  'int64',
  'text',
  'boolean',
  'dateTime',
  'real',
  'blob',
  'intEnum',
  'textEnum',
  'customType',
};

final _tableNameShape = RegExp(
  r'^[A-Za-z_][A-Za-z0-9_$]*(\.[A-Za-z_][A-Za-z0-9_$]*)?$',
);
final _columnNameShape = RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$');

/// drift snake_case 파생을 검증된 형태로만 허용한다 — 글자만 쓰고 대문자
/// 뒤에 소문자가 이어지는 이름. 연속 대문자·숫자는 변환 규칙이 구현마다
/// 달라질 수 있어 추측하지 않는다.
final _driftSafeShape = RegExp(r'^[A-Za-z][a-z]*([A-Z][a-z]+)*$');

String _snakeCase(String name) => name
    .replaceAllMapped(RegExp('[A-Z]'), (match) => '_${match[0]!.toLowerCase()}')
    .replaceFirst(RegExp('^_'), '');

final _whitespace = RegExp(r'\s+');
final _controlCharacters = RegExp(r'[\x00-\x1F\x7F-\x9F  ]');

/// 동적 사실의 channel에 실을 원문 요약 — 공백을 접고 160자로 자른다.
String _dynamicChannel(String source) {
  final folded = source.replaceAll(_whitespace, ' ').trim();
  final clean = folded.replaceAll(_controlCharacters, '');
  var end = clean.length > 160 ? 160 : clean.length;
  // UTF-16 절단이 서로게이트 쌍을 쪼개면 짝 없는 서로게이트가 JSON에 남는다.
  if (end < clean.length && _isHighSurrogate(clean.codeUnitAt(end - 1))) {
    end--;
  }
  final text = clean.substring(0, end);
  return text.isEmpty ? '<dynamic>' : text;
}

bool _isHighSurrogate(int unit) => unit >= 0xD800 && unit <= 0xDBFF;

/// 한 파일의 스캔 상태 — 사실 방출과 위치 계산을 맡는다.
final class _SchemaFileScanner {
  _SchemaFileScanner(this.path, this.source, this.context)
    : lineInfo = LineInfo.fromContent(source);

  final String path;
  final String source;
  final _ProjectContext context;

  /// 이 파일 하나의 계수다 — 파일을 다시 읽으면 통째로 바꿔 끼운다.
  final counts = _SchemaCounts();

  /// 값을 믿고 읽은 인스턴스 필드(선언 타입 이름과 필드 이름)다.
  final virtualReads = <_VirtualField>{};
  final LineInfo lineInfo;
  final facts = <Map<String, Object?>>[];

  /// Dart 파일의 절대 경로다. `.drift` 파일은 null이다(해석할 선언이 없다).
  String? absolutePath;

  /// 그래프 선언 ID를 찾을 Dart 사실들이다.
  final identitySites = <_IdentitySite>[];

  /// `.drift` 파일은 SQL이다 — 파일 전체를 관계 추출기에 넣는다.
  void scanDriftFile() {
    final result = sqlRelations(source);
    for (final relation in result.relations) {
      emit(relation.name, offset: relation.keyword);
    }
    if (result.unresolved > 0) {
      counts.dynamicRelations += result.unresolved;
      emit('<drift file>', offset: 0, dynamic: true);
    }
  }

  /// [collectInto]는 첫 패스가 타입 계층을 모으는 곳이고, [settled]는 모든 파일을
  /// 본 뒤의 계층이다 — 주어지면 하위 타입이 바꿀 수 있는 인스턴스 필드를 믿지 않는다.
  void scanDartFile(
    String absolutePath, {
    _TypeHierarchy? collectInto,
    _TypeHierarchy? settled,
  }) {
    this.absolutePath = absolutePath;
    final parsed = parseString(
      content: source,
      path: absolutePath,
      throwIfDiagnostics: false,
    );
    if (parsed.errors.isNotEmpty) counts.parseErrorFiles++;
    final imported = _importedPackages(parsed.unit);
    _countObservedPackages(imported);
    collectInto?.collect(parsed.unit, absolutePath);
    final bindings = _StringBindings(
      virtualReads,
      settled,
      _TypeHierarchy.unitKey(absolutePath),
    );
    final gated = _GatedVisitor(
      this,
      _Surfaces(imported, context.dependencies),
      bindings,
    );
    parsed.unit.accept(gated);
    parsed.unit.accept(_LiteralVisitor(this, gated.consumed));
  }

  void _countObservedPackages(Set<String> imported) {
    final nonRelational = imported.intersection(_nonRelationalPackages);
    final unsupported = imported.intersection(_unsupportedSqlPackages);
    if (nonRelational.isNotEmpty) counts.nonRelationalFileCount++;
    if (unsupported.isNotEmpty) counts.unsupportedFileCount++;
    for (final name in nonRelational) {
      counts.nonRelationalFiles.update(name, (n) => n + 1, ifAbsent: () => 1);
    }
    for (final name in unsupported) {
      counts.unsupportedFiles.update(name, (n) => n + 1, ifAbsent: () => 1);
    }
  }

  /// SQL 텍스트의 관계들을 사실로 낸다 — 미해석 피연산자는 동적 사실 하나로 남긴다.
  void emitSql(String sql, AstNode at, {bool strict = false}) {
    final result = sqlRelations(sql, strict: strict);
    // 한 SQL 텍스트의 사실은 모두 같은 위치에 찍힌다 — self-join처럼 같은 이름이
    // 여러 번 나와도 같은 위치·채널의 동일 사실은 한 번만 낸다.
    for (final name in {
      for (final relation in result.relations) relation.name,
    }) {
      emit(name, offset: at.offset, node: at);
    }
    if (result.unresolved > 0) {
      counts.dynamicRelations += result.unresolved;
      emit(_dynamicChannel(sql), offset: at.offset, node: at, dynamic: true);
    }
  }

  /// 읽을 수 없는 관계 자리를 동적 사실로 남긴다.
  void emitDynamic(AstNode at, {String? channelPrefix}) {
    counts.dynamicRelations++;
    emit(
      _dynamicChannel(at.toSource()),
      offset: at.offset,
      node: at,
      dynamic: true,
      channelPrefix: channelPrefix,
    );
  }

  /// `relation-use` 사실 하나를 만든다. [symbol]이 없으면 [node]를 감싸는 선언에 귀속한다.
  void emit(
    String channel, {
    required int offset,
    AstNode? node,
    String? method,
    bool dynamic = false,
    String? channelPrefix,
    String? symbol,
  }) {
    final values = [channel, ?method, ?channelPrefix];
    if (values.any((v) => v.trim().isEmpty || _controlCharacters.hasMatch(v))) {
      counts.invalidNames++;
      return;
    }
    final resolvedSymbol = symbol != null
        ? {'qualifiedName': symbol}
        : (node == null ? null : enclosingFactSymbol(node));
    final fact = <String, Object?>{
      'symbol': ?resolvedSymbol,
      'kind': 'relation-use',
      'channel': channel,
      'method': ?method,
      'dynamic': dynamic,
      if (dynamic && channelPrefix != null) 'channelPrefix': channelPrefix,
      'location': _location(offset),
    };
    facts.add(fact);
    // [offset]은 사용 지점 노드이거나 선언 사실(drift·floor)의 선언 이름·
    // annotation 위치다 — 어느 쪽이든 감싸는 그래프 선언이 사실의 주인이다.
    if (absolutePath != null) identitySites.add((fact: fact, offset: offset));
  }

  Map<String, Object?> _location(int offset) {
    final location = lineInfo.getLocation(offset);
    final lineOffset = lineInfo.getOffsetOfLine(location.lineNumber - 1);
    return {
      'path': path,
      'line': location.lineNumber,
      'column': utf8.encode(source.substring(lineOffset, offset)).length + 1,
    };
  }
}

Set<String> _importedPackages(CompilationUnit unit) => {
  for (final directive in unit.directives.whereType<ImportDirective>())
    if (_packageName(directive.uri.stringValue) case final String name) name,
};

String? _packageName(String? uri) {
  if (uri == null || !uri.startsWith('package:')) return null;
  final slash = uri.indexOf('/');
  return slash < 0 ? null : uri.substring('package:'.length, slash);
}

/// `const sql = '…'`·`final table = 'users'` — 한 단계 상수 해석이다.
///
/// 이름을 파일 전역 표로 찾지 않고 사용 지점의 어휘 범위를 안쪽부터 따라가며
/// 찾는다. 가장 가까운 선언이 `const`·`final` 문자열 리터럴 변수일 때만 값을
/// 돌려준다 — 매개변수·catch 변수·패턴 변수·getter·메서드·다른 초기식이 그 이름을
/// 가리면 값을 모른다. 다른 클래스의 필드나 다른 함수의 지역 상수는 범위 밖이라
/// 보이지 않는다. 파일에 선언이 없는 이름(import·상속)은 풀지 않는다 — 잘못된
/// 관계명을 싣는 오귀속보다 사용 지점의 동적 근거가 낫다.
///
/// 이 순서는 Dart의 식별자 찾기와 같다. 클래스 범위에는 그 클래스가 직접 선언한
/// 멤버만 있어서, 물려받은 멤버보다 같은 파일의 최상위 선언이 먼저 잡힌다
/// (`const table = 'users'`가 있으면 상위 클래스의 `table` getter를 물려받은
/// 클래스의 `table`도 최상위 상수다). 어휘 범위에서 못 찾은 이름만 `this.이름`이
/// 된다.
///
/// 인스턴스 필드는 가상이다 — 메서드 안의 `table`은 `this.table`이고, 그
/// 메서드를 물려받은 하위 타입이 `table`을 재정의하면 다른 값을 읽는다. 그래서
/// 인스턴스 필드의 초기값은 [_TypeHierarchy]가 재정의 가능성을 부정할 때만 믿는다.
/// static 필드와 최상위·지역 상수는 재정의되지 않는다.
final class _StringBindings {
  _StringBindings(this._virtualReads, this._settled, this._unit);

  /// 값을 믿고 읽은 인스턴스 필드를 적는 곳이다.
  final Set<_VirtualField> _virtualReads;

  /// 모든 파일을 본 뒤의 계층이다. null이면 첫 패스라 읽은 필드를 적기만 한다.
  final _TypeHierarchy? _settled;

  /// 읽고 있는 파일이다 — 필드를 선언한 타입을 계층에서 찾는 키다.
  final String _unit;

  /// 범위 노드별 선언표다. 값이 null인 이름은 값을 모르는 선언이다.
  final _scopes = Map<AstNode, Map<String, StringLiteral?>>.identity();

  /// [use]가 가리키는 상수의 값과 선언 리터럴이다.
  ({String value, StringLiteral literal})? resolve(SimpleIdentifier use) {
    final name = use.name;
    for (AstNode? scope = use.parent; scope != null; scope = scope.parent) {
      final declared = _scopes[scope] ??= _declarations(scope);
      if (!declared.containsKey(name)) continue;
      final literal = declared[name];
      final value = literal?.stringValue;
      if (literal == null || value == null) return null;
      // 지역 변수는 선언 뒤에서만 읽을 수 있다.
      final local = scope is! CompilationUnit && !_isTypeDeclaration(scope);
      if (local && literal.offset > use.offset) return null;
      final field = _instanceField(scope, literal, name);
      if (field != null) {
        if (_settled?.mayBeOverridden(field) ?? false) return null;
        _virtualReads.add(field);
      }
      return (value: value, literal: literal);
    }
    return null;
  }

  /// [literal]이 [scope] 타입의 인스턴스 필드 초기값이면 그 필드다.
  _VirtualField? _instanceField(
    AstNode scope,
    StringLiteral literal,
    String name,
  ) {
    final owner = _typeDeclarationName(scope);
    final declaration = literal.parent?.parent?.parent;
    if (owner == null ||
        declaration is! FieldDeclaration ||
        declaration.isStatic) {
      return null;
    }
    return (unit: _unit, type: owner, member: name);
  }

  static bool _isTypeDeclaration(AstNode node) =>
      node is ClassDeclaration ||
      node is MixinDeclaration ||
      node is EnumDeclaration ||
      node is ExtensionDeclaration ||
      node is ExtensionTypeDeclaration;

  /// [scope]가 직접 선언하는 이름이다. 범위를 만들지 않는 노드는 빈 표다.
  Map<String, StringLiteral?> _declarations(AstNode scope) {
    final names = <String, StringLiteral?>{};
    void opaque(String? name) {
      if (name != null) names[name] = null;
    }

    void variables(VariableDeclarationList list) {
      for (final variable in list.variables) {
        final name = variable.name.lexeme;
        final initializer = variable.initializer;
        final fixed = list.isConst || list.isFinal;
        // 같은 범위의 두 번째 선언은 오류다 — 어느 쪽도 믿지 않는다.
        names[name] =
            fixed && initializer is StringLiteral && !names.containsKey(name)
            ? initializer
            : null;
      }
    }

    void statements(List<Statement> body) {
      for (final statement in body) {
        if (statement is VariableDeclarationStatement) {
          variables(statement.variables);
        } else if (statement is FunctionDeclarationStatement) {
          opaque(statement.functionDeclaration.name.lexeme);
        } else if (statement is PatternVariableDeclarationStatement) {
          _DeclaredNames.under(statement).forEach(opaque);
        }
      }
    }

    void parameters(FormalParameterList? list) {
      for (final parameter in list?.parameters ?? const <FormalParameter>[]) {
        opaque(parameter.name?.lexeme);
      }
    }

    switch (scope) {
      case CompilationUnit():
        for (final declaration in scope.declarations) {
          if (declaration is TopLevelVariableDeclaration) {
            variables(declaration.variables);
          } else if (declaration is FunctionDeclaration) {
            // 최상위 함수와 getter·setter다.
            opaque(declaration.name.lexeme);
          }
        }
      case Block():
        statements(scope.statements);
      case SwitchPatternCase():
        _DeclaredNames.under(scope.guardedPattern).forEach(opaque);
        statements(scope.statements);
      case SwitchMember():
        statements(scope.statements);
      case SwitchExpressionCase():
        _DeclaredNames.under(scope.guardedPattern).forEach(opaque);
      case IfStatement():
        final clause = scope.caseClause;
        if (clause != null) _DeclaredNames.under(clause).forEach(opaque);
      case IfElement():
        final clause = scope.caseClause;
        if (clause != null) _DeclaredNames.under(clause).forEach(opaque);
      case ForStatement():
        _DeclaredNames.under(scope.forLoopParts).forEach(opaque);
      case ForElement():
        _DeclaredNames.under(scope.forLoopParts).forEach(opaque);
      case CatchClause():
        opaque(scope.exceptionParameter?.name.lexeme);
        opaque(scope.stackTraceParameter?.name.lexeme);
      case FunctionExpression():
        parameters(scope.parameters);
      case MethodDeclaration():
        parameters(scope.parameters);
      case ConstructorDeclaration():
        parameters(scope.parameters);
      default:
        if (_isTypeDeclaration(scope)) {
          final members = _MemberNames();
          scope.visitChildren(members);
          members.opaque.forEach(opaque);
          members.fields.forEach(variables);
        }
    }
    return names;
  }
}

/// 노드 아래에서 선언되는 변수 이름(지역 변수·루프 변수·패턴 변수)이다.
final class _DeclaredNames extends RecursiveAstVisitor<void> {
  final names = <String>{};

  static Set<String> under(AstNode node) {
    final collector = _DeclaredNames();
    node.accept(collector);
    return collector.names;
  }

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    names.add(node.name.lexeme);
    super.visitVariableDeclaration(node);
  }

  @override
  void visitDeclaredIdentifier(DeclaredIdentifier node) {
    names.add(node.name.lexeme);
    super.visitDeclaredIdentifier(node);
  }

  @override
  void visitDeclaredVariablePattern(DeclaredVariablePattern node) {
    names.add(node.name.lexeme);
    super.visitDeclaredVariablePattern(node);
  }
}

/// 인스턴스 필드 하나 — 선언한 파일([_TypeHierarchy.unitKey]), 선언 타입 이름,
/// 필드 이름이다. 타입 이름은 라이브러리 안에서만 유일해 파일을 함께 둔다.
typedef _VirtualField = ({String unit, String type, String member});

/// 하위 타입을 가질 수 있는 타입 선언의 이름이다. extension과 extension type은
/// 인스턴스 필드를 선언하지 못하고 가상 호출도 없다.
String? _typeDeclarationName(AstNode node) => switch (node) {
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
final class _TypeHierarchy {
  _TypeHierarchy(this._packageRoot, this._packageName);

  /// `package:<이름>/…`을 `lib/` 파일로 풀 때 쓰는 패키지 루트와 이름이다.
  final String _packageRoot;
  final String? _packageName;

  /// 모은 타입 선언 전부다(선언 자리 하나에 하나).
  final _declarations = <_TypeDeclaration>[];

  /// 파일별 이름 해석 정보다(정규화한 절대 경로가 키다).
  final _units = <String, _UnitNames>{};

  _TypeGraph? _graph;
  Map<String, String>? _libraryOfPart;
  final _verdicts = <_VirtualField, bool>{};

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
    _graph = null;
    _verdicts.clear();
    for (final directive in unit.directives) {
      switch (directive) {
        case ImportDirective():
          names.imports.add((
            target: _projectFile(unitPath, directive),
            prefix: directive.prefix?.name,
            combinators: directive.combinators,
          ));
        case ExportDirective():
          names.exports.add((
            target: _projectFile(unitPath, directive),
            prefix: null,
            combinators: directive.combinators,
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
    final value = directive.uri.stringValue;
    final uri = value == null ? null : Uri.tryParse(value);
    if (uri == null || uri.path.isEmpty) return null;
    if (uri.scheme.isEmpty) {
      return p.normalize(
        p.joinAll([p.dirname(unitPath), ...uri.path.split('/')]),
      );
    }
    final segments = uri.pathSegments;
    if (uri.scheme != 'package' ||
        segments.length < 2 ||
        segments.first != _packageName) {
      return null;
    }
    return p.normalize(p.joinAll([_packageRoot, 'lib', ...segments.skip(1)]));
  }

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
  bool mayBeOverridden(_VirtualField field) =>
      _verdicts[field] ??= _overridden(field);

  bool _overridden(_VirtualField field) {
    final graph = _graph ??= _build();
    final type = (library: _libraryOf(field.unit), name: field.type);
    final member = field.member;
    // 한 라이브러리에 같은 이름의 선언이 여럿이면(유효하지 않은 코드) 하위 타입이
    // 어느 쪽을 잇는지 모른다. 모으지 못한 선언도 계층을 모른다. 하위 타입이
    // 없다는 판정보다 먼저 본다.
    if (graph.count[type] != 1) return true;
    final subtypes = _reach(type, graph.subtypes)..remove(type);
    if (subtypes.isEmpty) return false;
    // [type]이 이미 깔고 있는 프로젝트의 선언이다. 풀린 간선만 따른다 — 이름만으로
    // 이으면 `class A extends ext.B`와 `class B extends A`가 `A → B → A`로 돌아,
    // 하위 타입 `B`가 `A`의 상위 타입으로 보인다.
    final below = _reach(type, graph.resolved);
    for (final subtype in subtypes) {
      final sites = {subtype, ..._reach(subtype, graph.supers)}..remove(type);
      for (final site in sites) {
        if (graph.members[site]?.contains(member) ?? false) return true;
      }
      // 프로젝트 밖 mixin은 그 이름을 선언할 수 있다. 따질 것은 mixin의 이름이
      // 아니라 **적용한 자리**다. [type]의 상위 타입이 적용한 mixin은 [type]의
      // 필드보다 아래라 제외하지만, 하위 타입 쪽 선언이 적용한 mixin은 [type]이
      // 같은 이름을 이미 깔고 있어도 필드 위에 다시 놓인다 —
      // `class B extends A with ext.External`의 `ext.External`은 `A`가 상속한
      // 프로젝트의 `External`도, `A`가 먼저 적용한 같은 mixin도 아니다.
      final pending = [
        for (final site in sites)
          if (!below.contains(site) || graph.count[site] != 1) site,
      ];
      final seen = <_TypeKey>{};
      while (pending.isNotEmpty) {
        final site = pending.removeLast();
        if (!seen.add(site)) continue;
        for (final reference
            in graph.mixins[site] ?? const <_TypeReference>[]) {
          // 참조가 프로젝트의 선언 하나로 풀리는지 확인한다. 풀리지 않거나
          // (`with ext.External` — 다른 패키지의 타입일 수 있다) 여러 선언에
          // 걸리면 그 mixin이 무엇을 선언하는지 모른다.
          final targets = _targets(reference);
          if (targets.length != 1) return true;
          // 프로젝트의 별칭이면 이 자리에 그 대상이 적용된다. 별칭이 [type]
          // 아래에도 쓰였더라도(`typedef T = ext.External`) 여기서는 위에 놓인다.
          pending.add(targets.single);
        }
      }
    }
    return false;
  }

  /// 모은 선언을 라이브러리와 이름으로 묶고 간선을 잇는다.
  _TypeGraph _build() {
    final graph = _TypeGraph();
    final byName = <String, Set<_TypeKey>>{};
    final keyed = <(_TypeKey, _TypeDeclaration)>[];
    for (final declaration in _declarations) {
      final key = (
        library: _libraryOf(declaration.unit),
        name: declaration.name,
      );
      keyed.add((key, declaration));
      graph.count.update(key, (n) => n + 1, ifAbsent: () => 1);
      (byName[declaration.name] ??= {}).add(key);
      (graph.members[key] ??= {}).addAll(declaration.members);
      (graph.mixins[key] ??= []).addAll(declaration.mixins);
    }
    for (final (key, declaration) in keyed) {
      final supers = graph.supers[key] ??= {};
      final resolved = graph.resolved[key] ??= {};
      for (final reference in declaration.supers) {
        final targets = _targets(reference);
        if (targets.length == 1) resolved.add(targets.single);
        // 풀지 못한 참조는 같은 이름의 프로젝트 선언 어느 것일 수도 있다.
        final reached = targets.isEmpty
            ? byName[reference.name] ?? const <_TypeKey>{}
            : targets;
        supers.addAll(reached);
        for (final parent in reached) {
          (graph.subtypes[parent] ??= {}).add(key);
        }
      }
    }
    return graph;
  }

  /// [unitPath] 파일이 속한 라이브러리의 호스트 파일이다. 호스트를 찾지 못한
  /// part는 자기 자신이 라이브러리다.
  String _libraryOf(String unitPath) {
    final unit = _units[unitPath];
    if (unit == null || !unit.isPart) return unitPath;
    final libraries = _libraryOfPart ??= {
      for (final MapEntry(:key, :value) in _units.entries)
        for (final part in value.parts) part: key,
    };
    return libraries[unitPath] ?? unitPath;
  }

  /// [reference]가 가리키는 이 프로젝트의 선언이다.
  ///
  /// 같은 라이브러리(호스트와 part)가 선언했으면 그 선언이다(import보다 먼저다).
  /// 아니면 그 라이브러리가 import한 프로젝트 파일이 선언·재수출하는 선언이다.
  /// 유효한 Dart에서 같은 이름을 두 import가 내면 모호한 참조라 컴파일되지
  /// 않으므로, 프로젝트 쪽이 내는 이름은 그 선언이다. 접두사가 있으면 그 접두사의
  /// import만 본다. 비어 있으면 풀지 못한 참조(다른 패키지·조건부 import·스캔하지
  /// 않은 파일)이고, 둘 이상이면 어느 선언인지 모른다.
  Set<_TypeKey> _targets(_TypeReference reference) {
    final libraryPath = _libraryOf(reference.unit);
    final prefix = reference.prefix;
    final name = reference.name;
    if (prefix == null && _declares(libraryPath, name)) {
      return {(library: libraryPath, name: name)};
    }
    final found = <_TypeKey>{};
    for (final import in _units[libraryPath]?.imports ?? const []) {
      if (import.prefix == prefix && _passes(import.combinators, name)) {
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
    Set<_TypeKey> found,
  ) {
    if (target == null || !seen.add(target)) return;
    if (_declares(target, name)) {
      found.add((library: target, name: name));
      return;
    }
    for (final export in _units[target]?.exports ?? const <_NamespaceLink>[]) {
      if (_passes(export.combinators, name)) {
        _collectProviders(export.target, name, seen, found);
      }
    }
  }

  /// `show`·`hide`를 지나 [name]이 보이는지다.
  static bool _passes(List<Combinator> combinators, String name) {
    for (final combinator in combinators) {
      switch (combinator) {
        case ShowCombinator(:final shownNames):
          if (!shownNames.any((shown) => shown.name == name)) return false;
        case HideCombinator(:final hiddenNames):
          if (hiddenNames.any((hidden) => hidden.name == name)) return false;
      }
    }
    return true;
  }

  /// [start]에서 [edges]를 따라 닿는 선언들이다. [start]는 순환일 때만 든다.
  static Set<_TypeKey> _reach(
    _TypeKey start,
    Map<_TypeKey, Set<_TypeKey>> edges,
  ) {
    final seen = <_TypeKey>{};
    final pending = [...?edges[start]];
    while (pending.isNotEmpty) {
      final key = pending.removeLast();
      if (seen.add(key)) pending.addAll(edges[key] ?? const {});
    }
    return seen;
  }
}

/// 타입 선언 하나의 신원이다 — 선언한 라이브러리(호스트 파일의 정규화한 절대
/// 경로)와 이름이다. 이름은 라이브러리 안에서만 유일하다.
typedef _TypeKey = ({String library, String name});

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

/// [_TypeHierarchy]가 모은 선언을 [_TypeKey]로 묶어 이은 그래프다.
final class _TypeGraph {
  /// 키별 선언 수다.
  final count = <_TypeKey, int>{};

  /// 넉넉한 상위 타입 간선과 그 역방향이다.
  final supers = <_TypeKey, Set<_TypeKey>>{};
  final subtypes = <_TypeKey, Set<_TypeKey>>{};

  /// 참조가 프로젝트의 선언 하나로 풀린 상위 타입 간선이다.
  final resolved = <_TypeKey, Set<_TypeKey>>{};

  final members = <_TypeKey, Set<String>>{};
  final mixins = <_TypeKey, List<_TypeReference>>{};
}

/// 상위 타입 절이나 별칭 대상에 쓰인 타입 참조다.
typedef _TypeReference = ({String unit, String? prefix, String name});

/// import·export 지시문 하나다. [target]은 이 프로젝트의 파일이고, 다른 패키지나
/// 정하지 못한 대상은 null이다.
typedef _NamespaceLink = ({
  String? target,
  String? prefix,
  List<Combinator> combinators,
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

/// 타입 선언이 직접 선언하는 멤버 이름이다. 멤버 본문으로는 내려가지 않는다.
final class _MemberNames extends RecursiveAstVisitor<void> {
  /// 값을 모르는 멤버(메서드·getter·setter·enum 상수·대표 필드)다.
  final opaque = <String>{};

  /// 필드 선언이다.
  final fields = <VariableDeclarationList>[];

  @override
  void visitFieldDeclaration(FieldDeclaration node) => fields.add(node.fields);

  @override
  void visitMethodDeclaration(MethodDeclaration node) =>
      opaque.add(node.name.lexeme);

  @override
  void visitConstructorDeclaration(ConstructorDeclaration node) {}

  @override
  void visitEnumConstantDeclaration(EnumConstantDeclaration node) =>
      opaque.add(node.name.lexeme);

  @override
  void visitFormalParameterList(FormalParameterList node) {
    // extension type의 대표 필드 같은 선언 머리의 매개변수다.
    for (final parameter in node.parameters) {
      final name = parameter.name?.lexeme;
      if (name != null) opaque.add(name);
    }
  }
}

/// 라이브러리 표면이 확정한 인자·선언을 읽는 패스다.
final class _GatedVisitor extends RecursiveAstVisitor<void> {
  _GatedVisitor(this.scanner, this.surfaces, this.bindings);

  final _SchemaFileScanner scanner;
  final _Surfaces surfaces;
  final _StringBindings bindings;

  /// 게이트 인자로 이미 읽은 리터럴 — 원시 리터럴 패스가 다시 읽지 않게 한다.
  final consumed = Set<AstNode>.identity();

  @override
  void visitMethodInvocation(MethodInvocation node) {
    _visitInvocation(node);
    super.visitMethodInvocation(node);
  }

  void _visitInvocation(MethodInvocation node) {
    final name = node.methodName.name;
    final positional = node.argumentList.arguments
        .whereType<Expression>()
        .toList();
    if (positional.isEmpty) return;
    final hasTarget = node.target != null || node.isCascaded;
    // sqflite 테이블 인자 모양이 먼저다 — postgres도 import한 파일에서 같은 이름
    // `query`가 SQL 경로로 새어 테이블 사실이 사라지지 않게 한다.
    if (surfaces.sqflite &&
        hasTarget &&
        _sqfliteTableMethods.contains(name) &&
        _isSqfliteTableArgument(name, positional.first)) {
      _visitSqfliteTableCall(node, name, positional);
    } else if (_isSqlCall(name, hasTarget)) {
      _emitSqlArgument(_unwrapPostgresSql(positional.first));
    }
  }

  /// 첫 인자가 sqflite 테이블 인자로 읽힐 수 있는지 본다. 비리터럴은 같은 이름의
  /// postgres SQL 호출일 수도 있어, 그 파일이 postgres를 import했으면 SQL로 둔다.
  bool _isSqfliteTableArgument(String name, Expression first) {
    final literal = _literalValue(first);
    if (literal != null) return _tableNameShape.hasMatch(literal);
    return !(surfaces.postgres && _postgresSqlMethods.contains(name));
  }

  /// SQL 텍스트를 첫 위치 인자로 받는 호출인지 본다.
  bool _isSqlCall(String name, bool hasTarget) {
    if (_sqfliteRawMethods.contains(name)) return surfaces.sqfliteProject;
    if (_driftCustomMethods.contains(name)) return surfaces.driftProject;
    if (!hasTarget) return false;
    return (surfaces.sqflite && name == 'execute') ||
        (surfaces.sqlite3 && _sqlite3SqlMethods.contains(name)) ||
        (surfaces.postgres && _postgresSqlMethods.contains(name));
  }

  /// postgres `Sql.named('…')`·`Sql('…')`는 SQL을 감싼 값이다 — 안쪽 인자를 읽는다.
  Expression _unwrapPostgresSql(Expression argument) {
    if (!surfaces.postgres || argument is! MethodInvocation) return argument;
    final target = argument.target;
    final isSql =
        (argument.methodName.name == 'Sql' && target == null) ||
        (argument.methodName.name == 'named' &&
            target is SimpleIdentifier &&
            target.name == 'Sql');
    final inner = argument.argumentList.arguments.whereType<Expression>();
    return isSql && inner.isNotEmpty ? inner.first : argument;
  }

  /// sqflite `db.query('users', columns: […])`·`insert('users', {…})` 계열이다.
  void _visitSqfliteTableCall(
    MethodInvocation node,
    String name,
    List<Expression> positional,
  ) {
    final first = positional.first;
    final literal = _literalValue(first);
    // 이름이 흔한 API라 테이블 이름 모양이 아닌 리터럴은 다른 라이브러리 호출이다.
    if (literal != null && !_tableNameShape.hasMatch(literal)) return;
    if ((name == 'insert' || name == 'update') && positional.length < 2) return;
    final table = _emitNameArgument(first);
    if (table == null) return;
    _emitColumnList(node, table);
    if (positional.length > 1 && (name == 'insert' || name == 'update')) {
      _emitMapKeys(positional[1], table);
    }
  }

  /// 리터럴 값 또는 바인딩된 상수 값이다.
  String? _literalValue(Expression expression) {
    if (expression is StringLiteral) return expression.stringValue;
    return expression is SimpleIdentifier
        ? bindings.resolve(expression)?.value
        : null;
  }

  /// 요약한 인자 식 안의 모든 문자열 리터럴을 소비한다 — 원시 리터럴 패스가
  /// `'SELECT * FROM ' + t`의 조각을 다시 읽어 같은 호출의 근거를 부풀리지 않게 한다.
  void _consumeSubtree(AstNode node) =>
      node.accept(_LiteralCollector(consumed));

  /// SQL 인자 하나 — 리터럴·바인딩 상수면 관계를 읽고, 아니면 동적 근거다.
  void _emitSqlArgument(Expression expression) {
    _consumeSubtree(expression);
    if (expression is StringLiteral) {
      consumed.add(expression);
      final value = expression.stringValue;
      if (value != null) return scanner.emitSql(value, expression);
      return scanner.emitDynamic(
        expression,
        channelPrefix: _interpolationPrefix(expression),
      );
    }
    if (expression is SimpleIdentifier) {
      final bound = bindings.resolve(expression);
      if (bound != null) {
        consumed.add(bound.literal);
        return scanner.emitSql(bound.value, expression);
      }
    }
    scanner.emitDynamic(expression);
  }

  /// 관계명 인자 하나 — 채널을 돌려주고 비리터럴이면 동적 근거를 남기고 null이다.
  String? _emitNameArgument(Expression expression) {
    _consumeSubtree(expression);
    final value = _literalValue(expression);
    if (value == null) {
      scanner.emitDynamic(
        expression,
        channelPrefix: expression is StringLiteral
            ? _interpolationPrefix(expression)
            : null,
      );
      return null;
    }
    if (expression is SimpleIdentifier) {
      final bound = bindings.resolve(expression);
      if (bound != null) consumed.add(bound.literal);
    }
    final channel = escapeQualified(value);
    scanner.emit(channel, offset: expression.offset, node: expression);
    return channel;
  }

  /// `columns: ['id', 'name']` — 식별자 모양의 리터럴만 그 테이블의 컬럼이다.
  void _emitColumnList(MethodInvocation node, String table) {
    for (final argument
        in node.argumentList.arguments.whereType<NamedArgument>()) {
      final list = argument.argumentExpression;
      if (argument.name.lexeme != 'columns' || list is! ListLiteral) continue;
      for (final element in list.elements.whereType<SimpleStringLiteral>()) {
        _emitColumn(table, element);
      }
    }
  }

  /// `insert('users', {'name': …})`의 맵 리터럴 키가 컬럼 이름이다.
  void _emitMapKeys(Expression values, String table) {
    if (values is! SetOrMapLiteral) return;
    for (final entry in values.elements.whereType<MapLiteralEntry>()) {
      final key = entry.key;
      if (key is SimpleStringLiteral) _emitColumn(table, key);
    }
  }

  void _emitColumn(String table, SimpleStringLiteral literal) {
    consumed.add(literal);
    if (!_columnNameShape.hasMatch(literal.value)) return;
    scanner.emit(
      table,
      method: literal.value,
      offset: literal.offset,
      node: literal,
    );
  }

  @override
  void visitAnnotation(Annotation node) {
    if (surfaces.floor && _annotationName(node) == 'Query') {
      final positional = node.arguments?.arguments.whereType<Expression>();
      if (positional != null && positional.isNotEmpty) {
        _emitSqlArgument(positional.first);
      }
    }
    super.visitAnnotation(node);
  }

  @override
  void visitClassDeclaration(ClassDeclaration node) {
    if (surfaces.drift && _extendsType(node, 'Table')) {
      _DriftTable(this, node).emit();
    }
    if (surfaces.floor) {
      for (final annotation in node.metadata) {
        final name = _annotationName(annotation);
        if (name == 'Entity' || name == 'entity') {
          _emitFloorEntity(node, annotation);
        } else if (name == 'DatabaseView') {
          _emitFloorView(node, annotation);
        }
      }
    }
    super.visitClassDeclaration(node);
  }

  /// floor `@Entity(tableName: …)` — 이름이 없으면 클래스 이름이 테이블 이름이다.
  void _emitFloorEntity(ClassDeclaration node, Annotation annotation) {
    final className = node.namePart.typeName.lexeme;
    final table = _floorName(annotation, 'tableName', className);
    if (table == null) return;
    for (final field in node.body.members.whereType<FieldDeclaration>()) {
      if (field.isStatic || _hasAnnotation(field, const {'ignore', 'Ignore'})) {
        continue;
      }
      for (final variable in field.fields.variables) {
        _emitFloorColumn(className, table, field, variable);
      }
    }
  }

  void _emitFloorColumn(
    String className,
    String table,
    FieldDeclaration field,
    VariableDeclaration variable,
  ) {
    final columnInfo = field.metadata.where(
      (annotation) => _annotationName(annotation) == 'ColumnInfo',
    );
    final named = columnInfo.isEmpty
        ? null
        : _namedArgument(columnInfo.first, 'name');
    if (named != null && _literalValue(named) == null) {
      return scanner.emitDynamic(named);
    }
    final column = named == null ? variable.name.lexeme : _literalValue(named)!;
    scanner.emit(
      table,
      method: column,
      offset: variable.name.offset,
      symbol: '$className.${variable.name.lexeme}',
    );
  }

  /// floor `@DatabaseView('SELECT …', viewName: …)` — 뷰 자신과 질의가 읽는 관계다.
  void _emitFloorView(ClassDeclaration node, Annotation annotation) {
    final positional = annotation.arguments?.arguments.whereType<Expression>();
    if (positional != null && positional.isNotEmpty) {
      _emitSqlArgument(positional.first);
    }
    _floorName(annotation, 'viewName', node.namePart.typeName.lexeme);
  }

  /// floor 이름 인자 또는 클래스 이름으로 관계 사실을 내고 채널을 돌려준다.
  String? _floorName(Annotation annotation, String key, String className) {
    final named = _namedArgument(annotation, key);
    if (named != null) {
      final value = _literalValue(named);
      if (named is StringLiteral) consumed.add(named);
      if (value == null) {
        scanner.emitDynamic(named);
        return null;
      }
      return _emitDeclared(escapeName(value), annotation, className);
    }
    return _emitDeclared(escapeName(className), annotation, className);
  }

  String _emitDeclared(String channel, AstNode at, String className) {
    scanner.emit(channel, offset: at.offset, symbol: className);
    return channel;
  }
}

/// drift `class Users extends Table` — 테이블 이름과 컬럼 getter를 읽는다.
final class _DriftTable {
  _DriftTable(this.visitor, this.node)
    : className = node.namePart.typeName.lexeme;

  final _GatedVisitor visitor;
  final ClassDeclaration node;
  final String className;

  _SchemaFileScanner get scanner => visitor.scanner;

  void emit() {
    final table = _tableChannel();
    if (table == null) return;
    for (final member in node.body.members) {
      if (member is MethodDeclaration && _isColumnGetter(member)) {
        _emitColumn(table, member.name, member.body);
      } else if (member is FieldDeclaration && !member.isStatic) {
        for (final variable in member.fields.variables) {
          final initializer = variable.initializer;
          if (initializer != null && _isColumnBuilder(initializer)) {
            _emitColumn(table, variable.name, initializer);
          }
        }
      }
    }
  }

  /// `String get tableName => 'x'` 재정의 또는 검증된 snake_case 파생이다.
  String? _tableChannel() {
    final getter = node.body.members.whereType<MethodDeclaration>().where(
      (m) => m.isGetter && m.name.lexeme == 'tableName',
    );
    if (getter.isNotEmpty) {
      final expression = _returnedExpression(getter.first.body);
      final value = expression is StringLiteral ? expression.stringValue : null;
      if (value == null) {
        scanner.emitDynamic(getter.first);
        return null;
      }
      if (expression != null) visitor.consumed.add(expression);
      return _emitTable(escapeName(value));
    }
    final derived = _derive(className);
    if (derived == null) {
      scanner.counts.dynamicRelations++;
      scanner.emit(
        className,
        offset: node.namePart.typeName.offset,
        dynamic: true,
        symbol: className,
      );
      return null;
    }
    return _emitTable(derived);
  }

  String _emitTable(String channel) {
    scanner.emit(
      channel,
      offset: node.namePart.typeName.offset,
      symbol: className,
    );
    return channel;
  }

  /// 검증된 형태·설정일 때만 snake_case로 파생한다. 아니면 계수하고 null이다.
  String? _derive(String name) {
    if (scanner.context.driftNamingReason == null &&
        _driftSafeShape.hasMatch(name)) {
      return _snakeCase(name);
    }
    scanner.counts.driftUnverifiedNames++;
    return null;
  }

  void _emitColumn(String table, Token name, AstNode definition) {
    final named = _namedCall(definition);
    final column = named ?? _derive(name.lexeme);
    if (column == null) return;
    scanner.emit(
      table,
      method: column,
      offset: name.offset,
      symbol: '$className.${name.lexeme}',
    );
  }

  /// 컬럼 정의 안의 `.named('x')` 리터럴이다.
  String? _namedCall(AstNode definition) {
    final finder = _NamedCallFinder();
    definition.accept(finder);
    if (finder.literal != null) visitor.consumed.add(finder.literal!);
    return finder.literal?.stringValue;
  }
}

bool _isColumnGetter(MethodDeclaration member) {
  final type = member.returnType;
  return member.isGetter &&
      !member.isStatic &&
      type is NamedType &&
      type.name.lexeme.endsWith('Column');
}

/// `integer().named('x')()` 같은 drift 빌더 사슬인지 뿌리 호출 이름으로 본다.
bool _isColumnBuilder(Expression expression) {
  Expression? current = expression;
  while (current != null) {
    if (current is FunctionExpressionInvocation) {
      current = current.function;
    } else if (current is MethodInvocation) {
      if (current.target == null) {
        return _driftColumnBuilders.contains(current.methodName.name);
      }
      current = current.target;
    } else {
      return false;
    }
  }
  return false;
}

final class _NamedCallFinder extends RecursiveAstVisitor<void> {
  StringLiteral? literal;

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final arguments = node.argumentList.arguments.whereType<Expression>();
    if (node.methodName.name == 'named' &&
        arguments.isNotEmpty &&
        arguments.first is StringLiteral &&
        (arguments.first as StringLiteral).stringValue != null) {
      literal ??= arguments.first as StringLiteral;
    }
    super.visitMethodInvocation(node);
  }
}

/// `=> expr` 또는 단일 `return expr;` 본문의 식이다.
Expression? _returnedExpression(FunctionBody body) {
  if (body is ExpressionFunctionBody) return body.expression;
  if (body is BlockFunctionBody) {
    final statements = body.block.statements;
    if (statements.length == 1 && statements.first is ReturnStatement) {
      return (statements.first as ReturnStatement).expression;
    }
  }
  return null;
}

bool _extendsType(ClassDeclaration node, String type) =>
    node.extendsClause?.superclass.name.lexeme == type;

String _annotationName(Annotation annotation) => switch (annotation.name) {
  PrefixedIdentifier(:final identifier) => identifier.name,
  final Identifier name => name.name,
};

bool _hasAnnotation(AnnotatedNode node, Set<String> names) => node.metadata.any(
  (annotation) => names.contains(_annotationName(annotation)),
);

Expression? _namedArgument(Annotation annotation, String name) {
  for (final argument
      in annotation.arguments?.arguments.whereType<NamedArgument>() ??
          const <NamedArgument>[]) {
    if (argument.name.lexeme == name) return argument.argumentExpression;
  }
  return null;
}

/// 보간 문자열의 첫 리터럴 조각이다 — 비어 있으면 null.
String? _interpolationPrefix(StringLiteral literal) {
  final first = switch (literal) {
    StringInterpolation(:final firstString) => firstString.value,
    AdjacentStrings(:final strings) when strings.isNotEmpty =>
      strings.first is SimpleStringLiteral
          ? (strings.first as SimpleStringLiteral).value
          : (strings.first is StringInterpolation
                ? (strings.first as StringInterpolation).firstString.value
                : ''),
    _ => '',
  };
  return first.isEmpty ? null : first;
}

/// 부분 트리의 문자열 리터럴 노드를 모은다.
final class _LiteralCollector extends RecursiveAstVisitor<void> {
  _LiteralCollector(this.into);

  final Set<AstNode> into;

  @override
  void visitSimpleStringLiteral(SimpleStringLiteral node) => into.add(node);

  @override
  void visitAdjacentStrings(AdjacentStrings node) {
    into.add(node);
    super.visitAdjacentStrings(node);
  }

  @override
  void visitStringInterpolation(StringInterpolation node) {
    into.add(node);
    super.visitStringInterpolation(node);
  }
}

/// 어느 게이트로도 소비되지 않은 리터럴 — strict 모드(대문자 SQL)로만 발화한다.
final class _LiteralVisitor extends RecursiveAstVisitor<void> {
  _LiteralVisitor(this.scanner, this.consumed);

  final _SchemaFileScanner scanner;
  final Set<AstNode> consumed;

  @override
  void visitImportDirective(ImportDirective node) {}

  @override
  void visitExportDirective(ExportDirective node) {}

  @override
  void visitPartDirective(PartDirective node) {}

  @override
  void visitPartOfDirective(PartOfDirective node) {}

  @override
  void visitSimpleStringLiteral(SimpleStringLiteral node) => _visit(node);

  @override
  void visitAdjacentStrings(AdjacentStrings node) => _visit(node);

  @override
  void visitStringInterpolation(StringInterpolation node) {
    // 보간 전체를 이미 읽었거나 동적 사실로 냈으면 안쪽 조각을 다시 읽지 않는다.
    if (!_visit(node)) super.visitStringInterpolation(node);
  }

  /// 리터럴을 읽고, 소비됐거나 사실을 냈으면 true를 돌려준다.
  bool _visit(StringLiteral node) {
    if (consumed.contains(node)) return true;
    final value = node.stringValue;
    if (value != null) {
      if (looksLikeSql(value, strict: true)) {
        scanner.emitSql(value, node, strict: true);
        return true;
      }
      if (looksLikeSql(value)) scanner.counts.skippedSqlLiterals++;
      return false;
    }
    final prefix = _interpolationPrefix(node);
    if (prefix == null) return false;
    if (looksLikeSql(prefix, strict: true)) {
      scanner.emitDynamic(node, channelPrefix: prefix);
      return true;
    }
    if (looksLikeSql(prefix)) scanner.counts.skippedSqlLiterals++;
    return false;
  }
}
