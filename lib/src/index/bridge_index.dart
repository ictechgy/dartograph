import 'dart:convert';
import 'dart:io';

import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/source/line_info.dart';
import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

import '../core/config_source.dart' show InputRejectedException;
import '../core/test_source.dart' show isTestSourceUri;
import 'bounded_resource_provider.dart' show readAnalysisInputSync;
import 'project_files.dart';
import 'type_hierarchy.dart';

part 'bridge_constants.dart';
part 'bridge_project.dart';

/// Flutter 플랫폼 채널 구문 사실과 실제 동적 이름 개수다.
final class BridgeIndexResult {
  /// 결정적으로 정렬된 교환 사실을 만든다.
  const BridgeIndexResult(this.facts, this.limitations);

  /// GRAPH-EXCHANGE fact 객체다.
  final List<Map<String, Object?>> facts;

  /// 추출 중 조인 그만으로는 부족했던 사실의 계수와 유형이다.
  final List<String> limitations;
}

/// [rootPath]의 Dart 파일에서 Flutter 채널 사실을 추출한다.
///
/// [projectRootPath]는 `location.path`의 기준이 되는 공유 프로젝트(모노레포)
/// 루트다(GRAPH-EXCHANGE: location.path는 project 루트 기준 상대 경로). null이면
/// 해석된 [rootPath]를 기준으로 삼아 기존 출력을 보존한다. 스캔 범위는 계속
/// [rootPath] 트리다 — [projectRootPath]가 [rootPath]의 조상임을 확인하는 것은
/// 호출자(CLI) 책임이다.
BridgeIndexResult indexBridges(
  String rootPath, {
  String? projectRootPath,
  bool messages = false,
  bool events = false,
}) {
  if (messages && events) {
    // 문서 하나는 transport 하나다. 보조 채널 유니버스는 opt-in된 transport의
    // 채널만 담으므로 둘을 함께 켜면 어느 종류의 사실인지 섞인다.
    throw ArgumentError('messages and events are separate documents');
  }
  final root = Directory(
    Directory(rootPath).absolute.resolveSymbolicLinksSync(),
  );
  final pathBase = projectRootPath == null
      ? root.path
      : Directory(projectRootPath).absolute.resolveSymbolicLinksSync();
  if (!p.equals(pathBase, root.path) && !p.isWithin(pathBase, root.path)) {
    // location.path가 `../`로 프로젝트를 탈출하면 증거가 다른 트리를 가리킨다
    // (GRAPH-EXCHANGE). CLI는 usage(64)로 먼저 막고,여기는 라이브러리 호출자의
    // 계약 위반을 크게 실패시킨다.
    throw ArgumentError.value(
      projectRootPath,
      'projectRootPath',
      'must contain the package root',
    );
  }
  final facts = <Map<String, Object?>>[];
  var dynamicMethodNames = 0;
  var unresolvedReceiverInvocations = 0;
  var invalidMethodInvocations = 0;
  var emptyBridgeNames = 0;
  var patternVariableScopes = 0;
  var unscannedEventChannels = 0;
  var unscannedBasicMessageChannels = 0;
  var dynamicAuxChannels = 0;
  var unresolvedAuxCalls = 0;
  var conditionalFlutterImports = 0;
  var flutterServicesReexports = 0;
  var parseErrorFiles = 0;
  var ffiInteropFiles = 0;
  var sawFlutterServicesImport = false;
  bool? flutterProvenanceVerified;
  // opt-in transport의 채널 종류다. 보조 유니버스는 BasicMessageChannel 또는
  // EventChannel 둘 중 하나만 담으므로 이 이름 하나면 충분하다.
  final auxChannelType = events ? 'EventChannel' : 'BasicMessageChannel';
  // 루트 밖 대상을 가리키는 링크도 스캔한다(모노레포 공유 소스) — 대신 그 사실을
  // limitation에 남겨 경계 밖 파일 내용이 사실로 흘러든 것이 드러나게 한다.
  final linkEscapes = <String>{};
  final linkedDirectories = LinkedDirectoryVisits();
  final files = _dartFiles(
    root,
    linkEscapes: linkEscapes,
    linkedDirectories: linkedDirectories,
  ).toList();
  final constantResolver = _SourceStringConstants(root, files);
  // 필드·최상위 변수의 값은 그것을 바꿀 수 있는 선언이 모두 보인 뒤에야 믿을 수
  // 있다. 제품 파일은 테스트 소스가 바꾸는 값을 무시한다.
  final packageName = constantResolver._rootPackageName;
  final everyBinding = _ProjectBindings(root.path, packageName);
  final productBinding = _ProjectBindings(root.path, packageName);
  final testSources = _TestSources(root.path);
  final scans =
      <({File file, _FileBindings bindings, _BridgeVisitor visitor})>[];
  // `send`는 흔한 이름이라, 채널 타입을 쓴 파일을 import한 파일에서만 센다.
  final unprovenSends = <String, int>{};
  final messageChannelUnits = <String>{};

  _BridgeVisitor scan(
    File entity,
    String relative,
    String source,
    ParseStringResult parsed,
    Map<String, Set<String?>> flutterPrefixes, {
    _Unsettled? unsettled,
  }) {
    final rootNames = _topLevelNameSummary(parsed.unit);
    final constants = _topLevelStringConstants(
      parsed.unit,
      auxMode: messages || events,
      conflictingNames: rootNames.conflicts,
    );
    constantResolver.register(
      entity.path,
      parsed.unit,
      hasErrors: parsed.errors.isNotEmpty,
    );
    String? importedConstant(String name) =>
        constantResolver.resolve(entity.path, name);
    // 채널 변수의 초기값 신뢰 게이트 — mutable 최상위 변수·필드는 유닛 어디서든
    // 다시 대입될 수 있어 재대입 관측 없이는 초기값을 믿지 못한다.
    final assignedNames = _assignedNamesIn(parsed.unit);
    if (unsettled != null) assignedNames.bare.addAll(unsettled.roots);
    final rootDeclaredNames = rootNames.names;
    final rootChannels = _topLevelChannels(
      parsed.unit,
      constants,
      flutterPrefixes,
      rootDeclaredNames,
      assignedNames,
      importedConstant,
    );
    final visitor = _BridgeVisitor(
      relative,
      source,
      parsed.lineInfo,
      flutterPrefixes,
      rootDeclaredNames,
      rootNames.conflicts,
      constants,
      rootChannels,
      _topLevelAuxChannels(
        parsed.unit,
        constants,
        flutterPrefixes,
        rootDeclaredNames,
        auxChannelType,
        assignedNames,
        importedConstant,
      ),
      assignedNames,
      importedConstant,
      messages: messages,
      events: events,
      unsettled: unsettled,
    );
    parsed.unit.accept(visitor);
    return visitor;
  }

  for (final entity in files) {
    final relative = p.posix.joinAll(
      p.relative(entity.path, from: pathBase).split(p.separator),
    );
    _rejectControlCharacters(relative);
    // analyzer와 같은 읽기 경계다(장치·FIFO·64 MiB 초과는 분석 실패).
    final source = readAnalysisInputSync(entity);
    final parsed = parseString(
      content: source,
      path: entity.path,
      throwIfDiagnostics: false,
    );
    if (parsed.errors.isNotEmpty) parseErrorFiles++;
    // FFI/JNI interop은 채널 조인 범위 밖이므로 fact가 아니라 파일 수준
    // 관측으로만 센다. 채널 import 여부와 무관하게 세어야 하므로 조기
    // continue보다 앞에 둔다.
    if (_hasFfiInteropImport(parsed.unit)) ffiInteropFiles++;
    everyBinding.collect(parsed.unit, entity.path);
    if (!testSources.contains(entity.path)) {
      productBinding.collect(parsed.unit, entity.path);
    }
    if (_hasFlutterServicesReexport(parsed.unit)) {
      flutterServicesReexports++;
    }
    if (_hasConditionalFlutterServicesImport(parsed.unit)) {
      conditionalFlutterImports++;
      continue;
    }
    final flutterPrefixes = _flutterPrefixes(parsed.unit);
    if (flutterPrefixes.values.every((prefixes) => prefixes.isEmpty)) {
      final calls = _UnprovenCalls(
        messages
            ? const {'send'}
            : events
            ? const {'receiveBroadcastStream'}
            : _methodInvocationNames,
      );
      parsed.unit.accept(calls);
      if (messages) {
        if (calls.count > 0) unprovenSends[entity.path] = calls.count;
      } else if (events) {
        unresolvedAuxCalls += calls.count;
      } else {
        unresolvedReceiverInvocations += calls.count;
      }
      continue;
    }
    sawFlutterServicesImport = true;
    if (messages && flutterPrefixes[auxChannelType]!.isNotEmpty) {
      final mention = _TypeMention(auxChannelType);
      parsed.unit.accept(mention);
      if (mention.found) {
        messageChannelUnits.add(TypeHierarchy.unitKey(entity.path));
      }
    }

    scans.add((
      file: entity,
      bindings: _FileBindings(parsed.unit, entity.path),
      visitor: scan(entity, relative, source, parsed, flutterPrefixes),
    ));
  }
  for (final (:file, :bindings, visitor: first) in scans) {
    final project = testSources.contains(file.path)
        ? everyBinding
        : productBinding;
    final unsettled = project.unsettled(bindings);
    var visitor = first;
    if (unsettled != null) {
      final parsed = parseString(
        content: first.source,
        path: file.path,
        throwIfDiagnostics: false,
      );
      visitor = scan(
        file,
        first.path,
        first.source,
        parsed,
        first.flutterPrefixes,
        unsettled: unsettled,
      );
    }
    facts.addAll(visitor.facts);
    dynamicMethodNames += visitor.dynamicMethodNames;
    unresolvedReceiverInvocations += visitor.unresolvedReceiverInvocations;
    invalidMethodInvocations += visitor.invalidMethodInvocations;
    emptyBridgeNames += visitor.emptyBridgeNames;
    patternVariableScopes += visitor.patternVariableScopes;
    unscannedEventChannels += visitor.unscannedEventChannels;
    unscannedBasicMessageChannels += visitor.unscannedBasicMessageChannels;
    dynamicAuxChannels += visitor.dynamicAuxChannels;
    unresolvedAuxCalls += visitor.unresolvedAuxCalls;
  }
  for (final MapEntry(key: path, value: count) in unprovenSends.entries) {
    final visible = everyBinding.types.visibleUnits(
      TypeHierarchy.unitKey(path),
    );
    if (visible.any(messageChannelUnits.contains)) unresolvedAuxCalls += count;
  }
  facts.sort(_compareFacts);
  final dynamicChannels = facts
      .where((fact) => fact['kind'] == 'channel-create')
      .where((fact) => fact['dynamic'] == true)
      .length;
  return BridgeIndexResult(facts, [
    for (final escape in linkEscapes.toList()..sort())
      'symlink-escape: $escape resolves outside the scanned root; its '
          'contents contribute bridge facts',
    if (linkedDirectories.skipped.isNotEmpty)
      skippedLinkedDirectoriesLimitation(linkedDirectories.skipped.length),
    if (linkedDirectories.unreadable.isNotEmpty)
      unreadableDirectoriesLimitation(linkedDirectories.unreadable.length),
    if (facts.any(
      (fact) =>
          (fact['kind'] == 'method-invoke' ||
              fact['kind'] == 'message-send' ||
              fact['kind'] == 'stream-listen') &&
          !fact.containsKey('symbol'),
    ))
      'missing-caller-symbols: some invocations have source locations but no supported enclosing declaration name',
    if (dynamicChannels > 0)
      'dynamic-channel-names: $dynamicChannels '
          '${dynamicChannels == 1 ? 'channel constructor uses' : 'channel constructors use'} '
          'a non-literal name',
    if (dynamicAuxChannels > 0)
      events
          ? 'dynamic-event-channel-names: $dynamicAuxChannels '
                '${dynamicAuxChannels == 1 ? 'EventChannel constructor uses' : 'EventChannel constructors use'} '
                'a non-literal name'
          : 'dynamic-basic-message-channel-names: $dynamicAuxChannels '
                '${dynamicAuxChannels == 1 ? 'BasicMessageChannel constructor uses' : 'BasicMessageChannel constructors use'} '
                'a non-literal name',
    if (dynamicMethodNames > 0)
      'dynamic-method-names: $dynamicMethodNames '
          '${dynamicMethodNames == 1 ? 'method invocation uses' : 'method invocations use'} '
          'a non-literal name',
    if (unresolvedReceiverInvocations > 0)
      'unresolved-receiver-invocations: $unresolvedReceiverInvocations '
          '${unresolvedReceiverInvocations == 1 ? 'invokeMethod call has' : 'invokeMethod calls have'} '
          'an unresolved receiver',
    if (invalidMethodInvocations > 0)
      'invalid-method-invocations: $invalidMethodInvocations '
          '${invalidMethodInvocations == 1 ? 'invocation has' : 'invocations have'} '
          'no method name',
    if (emptyBridgeNames > 0)
      'empty-bridge-names: $emptyBridgeNames bridge fact'
          '${emptyBridgeNames == 1 ? '' : 's'} '
          '${emptyBridgeNames == 1 ? 'was' : 'were'} skipped because a channel or method name was empty',
    if (patternVariableScopes > 0)
      'pattern-variable-scopes: $patternVariableScopes '
          '${patternVariableScopes == 1 ? 'pattern binding was' : 'pattern bindings were'} '
          'resolved conservatively',
    if (unscannedEventChannels > 0)
      'unscanned-event-channels: $unscannedEventChannels '
          'EventChannel ${unscannedEventChannels == 1 ? 'constructor' : 'constructors'}',
    if (unscannedBasicMessageChannels > 0)
      'unscanned-basic-message-channels: $unscannedBasicMessageChannels '
          'BasicMessageChannel ${unscannedBasicMessageChannels == 1 ? 'constructor' : 'constructors'}',
    if (unresolvedAuxCalls > 0)
      events
          ? 'unresolved-stream-listens: $unresolvedAuxCalls '
                '${unresolvedAuxCalls == 1 ? 'receiveBroadcastStream call has' : 'receiveBroadcastStream calls have'} '
                'no proven EventChannel receiver'
          : 'unresolved-basic-message-sends: $unresolvedAuxCalls '
                '${unresolvedAuxCalls == 1 ? 'send call has' : 'send calls have'} '
                'no proven BasicMessageChannel receiver',
    if (sawFlutterServicesImport &&
        !(flutterProvenanceVerified ??= _flutterServicesProvenanceVerified(
          root,
        )))
      'flutter-services-provenance-unverified: channel facts matched '
          'package:flutter/services.dart textually, but the resolved flutter '
          'package could not be verified against .dart_tool/package_config.json '
          '(missing, malformed, or resolving outside the Flutter SDK/'
          'pub-cache layout)',
    if (conditionalFlutterImports > 0)
      'conditional-flutter-services-imports: $conditionalFlutterImports Dart source '
          '${conditionalFlutterImports == 1 ? 'file has' : 'files have'} '
          'configuration-dependent provenance',
    if (ffiInteropFiles > 0)
      'unscanned-ffi-interop: $ffiInteropFiles Dart source '
          '${ffiInteropFiles == 1 ? 'file imports' : 'files import'} '
          'dart:ffi/JNI interop outside channel join coverage',
    if (flutterServicesReexports > 0)
      'flutter-services-reexports: $flutterServicesReexports Dart source '
          '${flutterServicesReexports == 1 ? 'file re-exports' : 'files re-export'} '
          'Flutter services',
    if (parseErrorFiles > 0)
      'parse-errors: $parseErrorFiles Dart source file(s) could not be parsed completely',
    ...constantResolver.limitations,
  ]);
}

int _compareFacts(Map<String, Object?> a, Map<String, Object?> b) {
  final al = a['location']! as Map<String, Object?>;
  final bl = b['location']! as Map<String, Object?>;
  final pathOrder = (al['path']! as String).compareTo(bl['path']! as String);
  if (pathOrder != 0) return pathOrder;
  final lineOrder = (al['line']! as int).compareTo(bl['line']! as int);
  if (lineOrder != 0) return lineOrder;
  final columnOrder = (al['column']! as int).compareTo(bl['column']! as int);
  if (columnOrder != 0) return columnOrder;
  final kindOrder = (a['kind']! as String).compareTo(b['kind']! as String);
  if (kindOrder != 0) return kindOrder;
  return '${a['channel']}:${a['method']}'.compareTo(
    '${b['channel']}:${b['method']}',
  );
}

Iterable<File> _dartFiles(
  Directory directory, {
  Set<String>? linkEscapes,
  LinkedDirectoryVisits? linkedDirectories,
}) => indexProjectFiles(
  directory,
  boundary: directory.path,
  linkEscapes: linkEscapes,
  linkedDirectories: linkedDirectories,
).where((file) => file.path.endsWith('.dart'));

final class _BridgeVisitor extends RecursiveAstVisitor<void> {
  _BridgeVisitor(
    this.path,
    this.source,
    this.lineInfo,
    this.flutterPrefixes,
    Set<String> rootDeclaredNames,
    this._rootNameConflicts,
    Map<String, _BridgeName> rootConstants,
    Map<String, _BridgeName> rootChannels,
    Map<String, _BridgeName> rootAuxChannels,
    this._assignedNames,
    this._rootStringConstant, {
    required this.messages,
    required this.events,
    this.unsettled,
  }) : _declaredNameScopes = [rootDeclaredNames],
       _stringConstantScopes = [rootConstants],
       _channelScopes = [rootChannels],
       _auxChannelScopes = [rootAuxChannels];

  final String path;
  final String source;
  final LineInfo lineInfo;
  final Map<String, Set<String?>> flutterPrefixes;
  final bool messages;
  final bool events;

  /// 다른 선언이 바꿀 수 있어 값을 믿지 않는 필드다. 첫 스캔에서는 null이다.
  final _Unsettled? unsettled;

  /// opt-in된 보조 채널 추출이 켜져 있는지. 두 transport 문서는 동시에 만들지
  /// 않으므로(messages/events 동시 설정은 indexBridges가 거부) 하나의 플래그로
  /// 충분하다.
  bool get _auxMode => messages || events;

  /// 보조 채널 유니버스가 담는 생성자 타입 이름이다.
  String get _auxChannelType => events ? 'EventChannel' : 'BasicMessageChannel';

  /// 유닛 어디에서든 재대입되는 이름 관측. aux 채널의 초기값 신뢰를 게이트한다
  /// — 외부 receiver 대입이 보이면 선언 초기값을 믿지 않고 미해석으로 둔다.
  final _AssignedNames _assignedNames;
  final String? Function(String) _rootStringConstant;
  final Set<String> _rootNameConflicts;
  final _invalidatedRootStrings = <String>{};
  final List<Map<String, _BridgeName>> _channelScopes;
  final List<Map<String, _BridgeName>> _auxChannelScopes;
  final List<Map<String, _BridgeName>> _auxFieldScopes = [];

  /// 감싸는 선언들의 MethodChannel 필드 스코프다([_auxFieldScopes]와 짝).
  final List<Map<String, _BridgeName>> _fieldScopes = [];

  /// 가장 바깥 함수(메서드·생성자·최상위 함수)의 첫 지역 스코프 색인이다. 함수
  /// 밖에서는 null이다.
  int? _localBase;

  /// 안쪽 함수(클로저·지역 함수)들의 첫 스코프 색인이다. 이 색인보다 앞의
  /// 스코프에서 찾은 변수는 그 함수가 캡처한 것이다.
  final List<int> _nestedBases = [];

  /// 가장 바깥 함수에 들어올 때의 채널 상태다 — 선언 수준에서 고정된 값이다.
  _ChannelState? _stableChannels;

  /// [_forgetFieldWritesAcrossCall]이 불린 횟수다 — 한 구간에 호출·await가
  /// 있었는지 본다.
  var _forgetCount = 0;

  /// 지금 가장 바깥 함수 본문 어디서든 다시 대입되는 이름이다.
  Set<String> _assignedInFunction = const {};

  /// 그 가운데 안쪽 함수 본문에서 다시 대입되는 이름이다.
  Set<String> _assignedInNested = const {};
  final List<Map<String, _BridgeName>> _stringConstantScopes;
  final List<Set<String>> _declaredNameScopes;

  /// 스코프별로, 값을 따라갈 수 없는 멤버(getter·setter·메서드)의 이름이다.
  /// [_declaredNameScopes]와 같이 쌓이고 빠진다. 이런 이름은 바깥 스코프의 같은
  /// 이름을 가리지만(`name`은 `this.name`이다) 대입한 값을 읽는 값으로 믿지 않는다.
  final List<Set<String>> _opaqueNameScopes = [{}];
  final facts = <Map<String, Object?>>[];
  var dynamicMethodNames = 0;
  var unresolvedReceiverInvocations = 0;
  var invalidMethodInvocations = 0;
  var emptyBridgeNames = 0;
  var patternVariableScopes = 0;
  var unscannedEventChannels = 0;
  var unscannedBasicMessageChannels = 0;
  var dynamicAuxChannels = 0;
  var unresolvedAuxCalls = 0;

  @override
  void visitClassDeclaration(ClassDeclaration node) {
    _visitDeclarationScope(
      () => super.visitClassDeclaration(node),
      () => _prescanFields(
        node.body.members,
        header: node.namePart,
        type: typeDeclarationName(node),
      ),
      ownsAuxFields: true,
    );
  }

  @override
  void visitMixinDeclaration(MixinDeclaration node) {
    _visitDeclarationScope(
      () => super.visitMixinDeclaration(node),
      () => _prescanFields(node.body.members, type: typeDeclarationName(node)),
      ownsAuxFields: true,
    );
  }

  @override
  void visitEnumDeclaration(EnumDeclaration node) {
    _visitDeclarationScope(
      () => super.visitEnumDeclaration(node),
      () => _prescanFields(
        node.body.members,
        header: node.namePart,
        type: typeDeclarationName(node),
      ),
      ownsAuxFields: true,
    );
  }

  @override
  void visitExtensionDeclaration(ExtensionDeclaration node) {
    _visitDeclarationScope(
      () => super.visitExtensionDeclaration(node),
      () => _prescanFields(node.body.members),
      ownsAuxFields: true,
    );
  }

  @override
  void visitExtensionTypeDeclaration(ExtensionTypeDeclaration node) {
    _visitDeclarationScope(
      () => super.visitExtensionTypeDeclaration(node),
      () => _prescanFields(
        node.body.members,
        header: node.namePart,
        type: typeDeclarationName(node),
      ),
      ownsAuxFields: true,
    );
  }

  void _visitDeclarationScope(
    void Function() visitChildren,
    void Function() prescan, {
    bool ownsAuxFields = false,
  }) {
    _pushScope();
    if (ownsAuxFields) {
      _auxFieldScopes.add(_auxChannelScopes.last);
      _fieldScopes.add(_channelScopes.last);
    }
    try {
      // 본문을 방문하기 전에 멤버 필드의 채널·문자열 상수를 먼저 등록한다.
      // analyzer는 선언을 소스 순서로 방문하므로 `static final _c = MethodChannel(...)`이
      // 사용처보다 뒤에 선언되면 사용처에서 _c를 해결하지 못해 method-invoke fact가
      // 통째로 누락되고 unresolved-receiver-invocations로 강등된다. 최상위 스코프는
      // 이미 선-스캔하므로 선언 본문도 같은 방식으로 맞춘다.
      prescan();
      visitChildren();
    } finally {
      if (ownsAuxFields) {
        _auxFieldScopes.removeLast();
        _fieldScopes.removeLast();
      }
      _popScope();
    }
  }

  /// 선언 본문의 필드를 두 패스로 훑어 현재 스코프에 등록한다.
  ///
  /// 1패스에서 이름과 문자열 상수를 먼저 등록하고 2패스에서 채널을 해석한다.
  /// 그래서 클래스 필드 사이에서도 `static final _c = MethodChannel(_name)`이
  /// `static const _name = 'chan'`보다 앞에 있어도 채널명을 정적으로 해석한다
  /// (최상위 스코프의 2패스와 대칭). 본문 방문 중 [visitVariableDeclaration]가
  /// 같은 변수를 다시 방문하지만 등록은 멱등이라 결과가 달라지지 않는다.
  /// 초기화 표현식은 조회만 하므로 부작용이 없다.
  ///
  /// mutable 필드의 선언 초기값은 본문 밖 대입·생성자 초기자·initializing
  /// formal·cascade로도 바뀔 수 있어 그대로는 믿지 못한다. 유닛 전체를 훑어 만든
  /// 재대입 이름 집합에 없는 필드만 초기값으로 등록한다. MethodChannel도 같은
  /// 게이트를 쓴다 — 어느 메서드가 먼저 불리는지 모르므로 소스 순서상 마지막
  /// 대입을 다른 메서드의 값으로 믿지 않는다.
  ///
  /// 초기식 없는 MethodChannel 필드는 선언 안의 쓰기가 채널 생성식 하나뿐이면
  /// 그 값을 등록한다(`late final ch;` + 생성자의 `ch = MethodChannel(…)`,
  /// 생성자 초기자 `: ch = MethodChannel(…)`). 읽을 수 있는 값이 그것뿐이다.
  /// 그 생성식은 쓰기 위치가 아니라 선언 본문 스코프에서 해석하므로, 인자가 본문
  /// 어딘가의 매개변수·지역 변수와 같은 이름을 쓰면 승격하지 않는다 —
  /// `C(String name) : ch = MethodChannel(name)`의 `name`은 최상위 상수가 아니다.
  ///
  /// [header]는 선언의 머리다. 머리의 생성자 매개변수도 본문 범위에 이름을 들인다.
  /// [type]은 하위 타입을 가질 수 있는 선언의 이름이다.
  void _prescanFields(
    List<ClassMember> members, {
    ClassNamePart? header,
    String? type,
  }) {
    // 선언 머리의 생성자가 들이는 이름도 바깥의 같은 이름을 가린다. extension
    // type의 표현 필드(`extension type C(String name)`)와 머리 생성자의 선언
    // 매개변수(`class C(final String name)`)는 그 타입의 인스턴스 getter고, 선언하지
    // 않는 매개변수도 필드 초기식에서는 그 매개변수다. 값은 호출자가 넘긴다.
    if (header is PrimaryConstructorDeclaration) {
      for (final parameter in header.formalParameters.parameters) {
        final name = parameter.name?.lexeme;
        if (name == null) continue;
        _declare(name);
        _opaqueNameScopes.last.add(name);
      }
    }
    // 클래스가 직접 선언한 getter·setter·메서드도 바깥의 같은 이름을 가린다.
    // `const name = 'outer';`가 있어도 `String get name => 'actual';`을 선언한
    // 클래스 안의 `name`은 `this.name`이다. 물려받은 멤버는 가리지 않는다
    // (클래스 범위에는 직접 선언한 멤버만 있다).
    for (final member in members.whereType<MethodDeclaration>()) {
      _declare(member.name.lexeme);
      _opaqueNameScopes.last.add(member.name.lexeme);
    }
    final variables = <VariableDeclaration>[];
    for (final field in members.whereType<FieldDeclaration>()) {
      for (final variable in field.fields.variables) {
        final name = variable.name.lexeme;
        _declare(name);
        // 하위 타입이 재정의한 필드는 getter처럼 값을 따라갈 수 없다.
        if (!field.isStatic &&
            (unsettled?.overridden.contains((type, name)) ?? false)) {
          _opaqueNameScopes.last.add(name);
        } else {
          variables.add(variable);
        }
      }
    }
    for (final variable in variables) {
      _recordStringConstant(variable);
    }
    final enclosing = _EnclosingAssignedNames();
    for (final member in members) {
      member.accept(enclosing);
    }
    for (final variable in variables) {
      final name = variable.name.lexeme;
      final writtenOutside =
          _assignedNames.fields.contains(name) ||
          (unsettled?.written.contains((type, name)) ?? false);
      final written = enclosing.names.contains(name) || writtenOutside;
      if (variable.initializer != null) {
        if (variable.isFinal || variable.isConst || !written) {
          final channel = _channelCreatedBy(variable.initializer);
          if (channel != null) _channelScopes.last[name] = channel;
        }
      } else if (!writtenOutside && !enclosing.shadowed.contains(name)) {
        final writes = enclosing.writes[name];
        final write = writes != null && writes.length == 1
            ? writes.single
            : null;
        final channel = write != null && !_readsNames(write, enclosing.shadowed)
            ? _channelCreatedBy(write)
            : null;
        if (channel != null) _channelScopes.last[name] = channel;
      }
      if (variable.isFinal || variable.isConst || !written) {
        final auxChannel = _auxChannelCreatedBy(variable.initializer);
        if (auxChannel != null) {
          _auxChannelScopes.last[name] = auxChannel;
        }
      }
    }
  }

  /// [node] 안의 식별자 가운데 [names]에 든 이름이 있는지다.
  static bool _readsNames(AstNode node, Set<String> names) {
    if (names.isEmpty) return false;
    final finder = _IdentifierNames();
    node.accept(finder);
    return finder.names.any(names.contains);
  }

  @override
  void visitBlock(Block node) {
    _visitLexicalScope(() {
      _declareLocalFunctions(node.statements);
      super.visitBlock(node);
    });
  }

  /// 선언·문자열 상수·지역 채널의 스코프 하나를 열고 [visit]를 돈 뒤 닫는다.
  void _visitLexicalScope(void Function() visit) {
    _pushScope();
    try {
      visit();
    } finally {
      _popScope();
    }
  }

  /// 지역 함수는 같은 문장 목록의 앞쪽에서도 보인다.
  void _declareLocalFunctions(List<Statement> statements) {
    for (final statement in statements) {
      if (statement is FunctionDeclarationStatement) {
        _declare(statement.functionDeclaration.name.lexeme);
      }
    }
  }

  /// 블록이 아닌 자리의 선언문(`if (flag) const name = 'inner';`)은 그 문장만의
  /// 블록에 든 것과 같다 — 선언한 이름과 상수가 뒤 문장에 남지 않는다. 블록과
  /// case 본문의 선언문은 그 스코프([visitBlock], [visitSwitchStatement])에 든다.
  @override
  void visitVariableDeclarationStatement(VariableDeclarationStatement node) {
    AstNode? container = node.parent;
    while (container is LabeledStatement) {
      container = container.parent;
    }
    if (container is Block || container is SwitchMember) {
      super.visitVariableDeclarationStatement(node);
    } else {
      _visitLexicalScope(() => super.visitVariableDeclarationStatement(node));
    }
  }

  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {
    _declare(node.name.lexeme);
    super.visitFunctionDeclaration(node);
  }

  @override
  void visitCatchClause(CatchClause node) {
    _pushScope();
    try {
      final exceptionName = node.exceptionParameter?.name.lexeme;
      final stackTraceName = node.stackTraceParameter?.name.lexeme;
      if (exceptionName != null) _declare(exceptionName);
      if (stackTraceName != null) _declare(stackTraceName);
      super.visitCatchClause(node);
    } finally {
      _popScope();
    }
  }

  @override
  void visitForStatement(ForStatement node) => _visitFor(
    node,
    node.forLoopParts,
    node.body,
    () => super.visitForStatement(node),
  );

  @override
  void visitForElement(ForElement node) => _visitFor(
    node,
    node.forLoopParts,
    node.body,
    () => super.visitForElement(node),
  );

  /// `for` 하나를 방문한다. `for (init; cond; update)`는 실행 순서대로 본다:
  /// 초기화는 한 번, 그 뒤 조건·본문·갱신식이 반복된다. AST 순서대로 보면 갱신식의
  /// 대입이 첫 반복의 본문보다 먼저 반영된다. 본문은 루프 진입 상태와 갱신식 뒤
  /// 상태 양쪽에서 도달하므로, 반복되는 부분에서 다시 대입되는 이름은 본문 앞에서
  /// 미상으로 내린다([_visitLoop]).
  void _visitFor(
    AstNode loop,
    ForLoopParts parts,
    AstNode body,
    void Function() visitChildren,
  ) {
    _pushScope();
    try {
      if (parts is! ForParts) {
        _visitLoop([loop], () {
          if (parts is ForEachPartsWithDeclaration) {
            _declare(parts.loopVariable.name.lexeme);
          }
          visitChildren();
        });
        return;
      }
      switch (parts) {
        case ForPartsWithDeclarations():
          parts.variables.accept(this);
        case ForPartsWithExpression():
          parts.initialization?.accept(this);
        case ForPartsWithPattern():
          parts.variables.accept(this);
      }
      final condition = parts.condition;
      _visitLoop([?condition, body, ...parts.updaters], () {
        condition?.accept(this);
        body.accept(this);
        // `continue`는 본문 중간의 상태로 갱신식에 닿는다.
        if (_ContinueFinder.isIn(body)) _forgetAssignedIn([body]);
        parts.updaters.accept(this);
      });
    } finally {
      _popScope();
    }
  }

  @override
  void visitWhileStatement(WhileStatement node) {
    _visitLoop([node], () => super.visitWhileStatement(node));
  }

  @override
  void visitDoStatement(DoStatement node) {
    _visitLoop([node], () {
      node.body.accept(this);
      // `continue`는 본문 중간의 상태로 조건식에 닿는다.
      if (_ContinueFinder.isIn(node.body)) _forgetAssignedIn([node.body]);
      node.condition.accept(this);
    });
  }

  /// 라벨 붙은 문장은 `break 라벨`로 중간에서 빠져나올 수 있다 — 그 뒤에는 문장
  /// 안에서 다시 대입되는 이름을 믿지 않는다.
  @override
  void visitLabeledStatement(LabeledStatement node) {
    super.visitLabeledStatement(node);
    final labels = {for (final label in node.labels) label.name.lexeme};
    if (_BreakFinder.targets(node.statement, labels)) {
      _forgetAssignedIn([node.statement]);
    }
  }

  /// 루프 하나를 방문한다. 본문 뒤쪽의 대입은 다음 반복의 앞쪽 사용에 닿으므로,
  /// 반복되는 부분([repeated])에서 다시 대입되는 이름은 본문을 보기 전에 미상으로
  /// 내린다(bare 이름과 `this.x`). 루프 뒤에는 루프가 바꾸지 않은 값만 남긴다
  /// (본문이 한 번도 돌지 않을 수 있다).
  ///
  /// 반복되는 부분에 호출이나 `await`가 있으면 그 효과([_forgetFieldWritesAcrossCall])
  /// 도 다음 반복의 앞쪽에 닿는다 — `ch.invokeMethod(…); update();`의 두 번째
  /// 반복은 `update()`가 다시 쓴 `ch`를 읽는다. 그래서 프로젝트 코드를 부를 수
  /// 있는 호출([_mayRunProjectCode])이 하나라도 있으면 본문 앞에서 먼저 잊는다.
  void _visitLoop(List<AstNode> repeated, void Function() visitChildren) {
    _forgetEffectsOf(repeated);
    final before = _snapshotChannels();
    visitChildren();
    _restoreUnchangedChannels(before);
  }

  /// [nodes]가 이미 실행됐을 수 있는 지점이다 — 그 안의 대입이 쓴 값도, 그 안의
  /// 호출·`await`·`yield` 동안 다른 코드가 쓴 필드도 믿지 않는다.
  void _forgetEffectsOf(List<AstNode> nodes) {
    _forgetAssignedIn(nodes);
    if (_mayRunProjectCode(nodes)) _forgetFieldWritesAcrossCall();
  }

  /// [nodes] 안에 프로젝트 코드를 부를 수 있는 호출이나 `await`가 있는지다.
  ///
  /// 채널 생성자와, 지금 채널로 입증된 수신자의 호출은 [visitMethodInvocation]과
  /// 같은 이유로 뺀다. [nodes]가 다시 대입하는 이름은 이미 미상이고
  /// ([_forgetAssignedIn]), [nodes] 안에서 새로 선언되는 이름은 바깥 값과 다른
  /// 것을 가리킬 수 있어 빼지 않는다.
  bool _mayRunProjectCode(List<AstNode> nodes) {
    final declared = _DeclaredNames();
    for (final node in nodes) {
      node.accept(declared);
    }
    final finder = _CallFinder(
      quietInvocation: (node) => _isQuietInvocation(node, declared.names),
      quietCreation: (node) =>
          !declared.names.contains(node.constructorName.type.name.lexeme) &&
          !declared.names.contains(
            node.constructorName.type.importPrefix?.name.lexeme,
          ) &&
          _isFlutterConstructor(node, node.constructorName.type.name.lexeme),
    );
    for (final node in nodes) {
      node.accept(finder);
    }
    return finder.found;
  }

  bool _isQuietInvocation(MethodInvocation node, Set<String?> redeclared) {
    final type = node.methodName.name;
    final target = node.realTarget;
    final receiver = target is SimpleIdentifier ? target.name : null;
    if (redeclared.contains(type) || redeclared.contains(receiver)) {
      return false;
    }
    if (_isUnresolvedFlutterConstructor(node, type)) return true;
    if (target == null) return false;
    if (!_auxMode && _methodInvocationNames.contains(type)) {
      if (node.argumentList.arguments.isEmpty) return false;
      final channel = receiver != null
          ? _channel(named: receiver)
          : _channelCreatedBy(target);
      return channel != null;
    }
    if (messages && type == 'send' ||
        events && type == 'receiveBroadcastStream') {
      final channel = receiver != null
          ? _auxChannel(named: receiver)
          : _auxChannelCreatedBy(target);
      return channel != null;
    }
    return false;
  }

  /// [nodes] 안에서 다시 대입되는 이름을 미상으로 내린다. bare 이름과 `this.x`,
  /// 그리고 다른 수신자를 거친 필드 쓰기(`same.x`, `this`의 별칭일 수 있다)다.
  void _forgetAssignedIn(Iterable<AstNode?> nodes) {
    final assigned = _FunctionAssignments();
    for (final node in nodes) {
      node?.accept(assigned);
    }
    for (final name in assigned.anywhere) {
      _assignChannel(name, null);
      _assignAuxChannel(name, null);
    }
    for (final name in assigned.fields) {
      _assignField(name, null);
      _assignAuxField(name, null);
    }
  }

  /// `try` 하나를 방문한다.
  ///
  /// 예외는 본문 어느 지점에서든 날 수 있다 — catch 절은 본문이 쓰지 않은 값만
  /// 믿고 시작한다. 진입과 종료의 값이 같다고 쓰지 않은 것은 아니다
  /// (`ch = b; mightThrow(); ch = a;`는 `b`인 채로 던질 수 있다) — 본문에서 다시
  /// 대입되는 이름은 값과 무관하게 미상이다. `try` 뒤에는 본문이 끝까지 돈 경로와
  /// 각 catch 절이 끝난 경로가 모두 닿으므로 그 상태들이 같은 값만 남긴다(catch
  /// 절의 대입을 버리면 예외 경로의 채널이 사라진다). finally는 본문·catch 어느
  /// 지점에서든 들어오므로 그 모두가 쓰지 않은 값에서 시작한다. finally 뒤에는
  /// finally가 다시 대입하는 이름은 finally의 결과를(값을 모르는 대입이면 미상),
  /// 나머지는 본문·catch가 남긴 값을 따른다.
  @override
  void visitTryStatement(TryStatement node) {
    final before = _snapshotChannels();
    node.body.accept(this);
    final bodyExit = _snapshotChannels();
    _restoreUnchangedChannels(before);
    _forgetAssignedIn([node.body]);
    final catchEntry = _snapshotChannels();
    final exits = [bodyExit];
    // 본문과 모든 catch 절이 쓰지 않은 값이다(finally의 시작 상태).
    var untouched = catchEntry;
    for (final clause in node.catchClauses) {
      _restoreChannels(catchEntry);
      clause.accept(this);
      exits.add(_snapshotChannels());
      _restoreUnchangedChannels(untouched);
      _forgetAssignedIn([clause]);
      untouched = _snapshotChannels();
    }
    _restoreChannels(exits.first);
    for (final exit in exits.skip(1)) {
      _joinChannels(_snapshotChannels(), exit);
    }
    final finallyBlock = node.finallyBlock;
    if (finallyBlock == null) return;
    final joined = _snapshotChannels();
    _restoreChannels(untouched);
    final forgets = _forgetCount;
    finallyBlock.accept(this);
    final finallyExit = _snapshotChannels();
    // finally가 쓰지 않은 이름은 본문·catch가 남긴 값이다.
    _restoreChannels(joined);
    final assigned = _FunctionAssignments();
    finallyBlock.accept(assigned);
    for (final name in assigned.anywhere) {
      _copyChannel(name, from: finallyExit);
    }
    for (final name in assigned.fields) {
      _copyField(name, from: finallyExit);
    }
    // finally 안의 호출·await는 본문이 남긴 필드 값도 잊게 한다.
    if (_forgetCount != forgets) _forgetFieldWritesAcrossCall();
  }

  /// 모든 스코프의 [name]을 [from]의 값으로 바꾼다(없으면 미상).
  void _copyChannel(String name, {required _ChannelState from}) {
    for (var index = 0; index < _channelScopes.length; index++) {
      _setOrRemove(_channelScopes[index], name, from.method[index][name]);
      _setOrRemove(_auxChannelScopes[index], name, from.aux[index][name]);
    }
  }

  /// 가장 안쪽 선언의 필드 [name]을 [from]의 값으로 바꾼다(없으면 미상).
  void _copyField(String name, {required _ChannelState from}) {
    if (_fieldScopes.isEmpty) return;
    final index = _channelScopes.indexWhere(
      (scope) => identical(scope, _fieldScopes.last),
    );
    if (index < 0) return;
    _setOrRemove(_channelScopes[index], name, from.method[index][name]);
    _setOrRemove(_auxChannelScopes[index], name, from.aux[index][name]);
  }

  static void _setOrRemove(
    Map<String, _BridgeName> scope,
    String name,
    _BridgeName? value,
  ) {
    if (value == null) {
      scope.remove(name);
    } else {
      scope[name] = value;
    }
  }

  /// `switch` 식의 각 arm은 하나만 실행된다 — 한 arm의 대입을 다음 arm이나 식
  /// 뒤의 값으로 믿지 않는다.
  @override
  void visitSwitchExpression(SwitchExpression node) {
    node.expression.accept(this);
    // 앞 arm의 guard는 다음 arm을 고르기 전에 실행된다 — 거짓이어도 그 대입과
    // 호출·await의 효과는 다음 arm에 닿는다.
    _forgetEffectsOf([
      for (final member in node.cases) ?member.guardedPattern.whenClause,
    ]);
    // 식은 빠짐없이 arm 하나를 고른다 — 어느 arm도 돌지 않는 경로는 없다. arm의
    // 패턴 변수는 그 arm에서만 보인다.
    _visitAlternatives([
      for (final member in node.cases)
        () => _visitLexicalScope(() => member.accept(this)),
    ], mayRunNone: false);
  }

  /// `{?key: value}`는 키를 먼저 계산하고, 키가 null이면 값 식을 계산하지 않는다
  /// — 값 식의 대입은 실행되지 않았을 수 있다. `{key: ?value}`와 list·set의
  /// `?식`은 식을 늘 계산한다.
  @override
  void visitMapLiteralEntry(MapLiteralEntry node) {
    if (node.keyQuestion == null) {
      super.visitMapLiteralEntry(node);
      return;
    }
    node.key.accept(this);
    _visitAlternatives([() => node.value.accept(this)]);
  }

  /// collection `if`도 문장 `if`와 같이 한쪽만 실행된다.
  @override
  void visitIfElement(IfElement node) {
    node.expression.accept(this);
    node.caseClause?.accept(this);
    _visitAlternatives([
      () => node.thenElement.accept(this),
      () {
        // 패턴이 맞지 않으면 guard는 실행되지 않는다.
        _forgetAssignedIn([node.caseClause]);
        node.elseElement?.accept(this);
      },
    ], mayRunNone: false);
  }

  /// `a && b`·`a || b`·`a ?? b`의 오른쪽은 실행되지 않을 수 있다.
  @override
  void visitBinaryExpression(BinaryExpression node) {
    final operator = node.operator.lexeme;
    if (operator != '&&' && operator != '||' && operator != '??') {
      super.visitBinaryExpression(node);
      return;
    }
    node.leftOperand.accept(this);
    _visitAlternatives([() => node.rightOperand.accept(this)]);
  }

  /// 지금 상태에서 [alternatives] 가운데 하나만 실행되는 갈래를 방문하고, 모든
  /// 갈래가 같은 값만 남긴다. [mayRunNone]이면 어느 갈래도 실행되지 않는 경로
  /// (지금 상태 그대로)도 합친다.
  void _visitAlternatives(
    List<void Function()> alternatives, {
    bool mayRunNone = true,
  }) {
    final entry = _snapshotChannels();
    final exits = [if (mayRunNone) entry];
    for (final visit in alternatives) {
      _restoreChannels(entry);
      visit();
      exits.add(_snapshotChannels());
    }
    // 갈래가 없는 빠짐없는 선택(`switch (never) {}`)은 도달하지 않는다. 합칠
    // 상태가 없으니 지금 상태를 그대로 둔다.
    if (exits.isEmpty) return;
    _restoreChannels(exits.first);
    for (final exit in exits.skip(1)) {
      _joinChannels(_snapshotChannels(), exit);
    }
  }

  /// 호출·`await` 뒤에는 이 함수가 대입해 둔 필드·최상위 변수의 값을 믿지 않는다.
  ///
  /// `ch = a; update(); ch.invokeMethod(…)`에서 `update()`가 `ch`를 다시 쓸 수
  /// 있고, `await` 동안에는 다른 코드가 돈다. 함수에 들어올 때의 값(초기식·단일
  /// 쓰기로 고정된 값, [_stableChannels])은 다른 쓰기가 없다는 것이 이미 입증돼
  /// 그대로 둔다. 지역 변수는 호출이 바꾸지 못한다(안쪽 함수의 캡처 쓰기는
  /// [_trusted]가 막는다).
  void _forgetFieldWritesAcrossCall() {
    _forgetCount++;
    final stable = _stableChannels;
    final base = _localBase;
    if (stable == null || base == null) return;
    for (var index = 0; index < base; index++) {
      final method = stable.method[index];
      _channelScopes[index].removeWhere((name, value) => method[name] != value);
      final aux = stable.aux[index];
      _auxChannelScopes[index].removeWhere((name, value) => aux[name] != value);
    }
  }

  @override
  void visitAwaitExpression(AwaitExpression node) {
    super.visitAwaitExpression(node);
    _forgetFieldWritesAcrossCall();
  }

  @override
  void visitFunctionExpressionInvocation(FunctionExpressionInvocation node) {
    super.visitFunctionExpressionInvocation(node);
    _forgetFieldWritesAcrossCall();
    // `x?.next()(ch = …)`의 인자도 x가 null이면 평가되지 않는다 — `?.`는 뒤따르는
    // 선택자 사슬 전체를 건너뛴다.
    if (_shortCircuits(node.function)) _forgetAssignedIn([node.argumentList]);
  }

  @override
  void visitAssignedVariablePattern(AssignedVariablePattern node) {
    // 패턴 대입(`(ch, _) = …`)은 값을 모르는 다시 쓰기다.
    final name = node.name.lexeme;
    _assignChannel(name, null);
    _assignAuxChannel(name, null);
    _removeStringConstant(name);
    super.visitAssignedVariablePattern(node);
  }

  @override
  void visitForEachPartsWithIdentifier(ForEachPartsWithIdentifier node) {
    // `for (ch in …)`은 반복마다 기존 변수를 다시 쓴다.
    final name = node.identifier.name;
    _assignChannel(name, null);
    _assignAuxChannel(name, null);
    _removeStringConstant(name);
    super.visitForEachPartsWithIdentifier(node);
  }

  @override
  void visitDeclaredVariablePattern(DeclaredVariablePattern node) {
    _declare(node.name.lexeme);
    patternVariableScopes++;
    super.visitDeclaredVariablePattern(node);
  }

  @override
  void visitMethodDeclaration(MethodDeclaration node) {
    _visitFunctionScope(
      node.parameters,
      node.body,
      () => super.visitMethodDeclaration(node),
    );
  }

  @override
  void visitConstructorDeclaration(ConstructorDeclaration node) {
    _visitFunctionScope(
      node.parameters,
      node.body,
      () => super.visitConstructorDeclaration(node),
    );
  }

  @override
  void visitFunctionExpression(FunctionExpression node) {
    _visitFunctionScope(
      node.parameters,
      node.body,
      () => super.visitFunctionExpression(node),
    );
  }

  /// 함수 본문 하나를 방문한다. 본문의 대입은 본문 안에서만 보이고, 밖의 필드·
  /// 최상위·바깥 지역 변수 상태는 본문을 나올 때 되돌린다 — 그 함수가 언제
  /// 불리는지 모르므로 본문의 대입을 뒤따르는 코드의 값으로 믿지 않는다. 안쪽
  /// 함수가 다시 쓰는 바깥 변수는 [_channel]이 미상으로 돌려준다.
  void _visitFunctionScope(
    FormalParameterList? parameters,
    FunctionBody body,
    void Function() visitChildren,
  ) {
    final saved = _snapshotChannels();
    final outermost = _localBase == null;
    final savedAssigned = _assignedInFunction;
    final savedNested = _assignedInNested;
    _pushScope();
    if (outermost) {
      final assignments = _FunctionAssignments();
      body.accept(assignments);
      _localBase = _channelScopes.length - 1;
      _stableChannels = saved;
      _assignedInFunction = assignments.anywhere;
      _assignedInNested = assignments.nested;
    } else {
      _nestedBases.add(_channelScopes.length - 1);
    }
    try {
      for (final parameter in parameters?.parameters ?? const []) {
        final name = parameter.name?.lexeme;
        if (name != null) _declare(name);
      }
      visitChildren();
    } finally {
      if (outermost) {
        _localBase = null;
        _stableChannels = null;
        _assignedInFunction = savedAssigned;
        _assignedInNested = savedNested;
      } else {
        _nestedBases.removeLast();
      }
      _popScope();
      _restoreChannels(saved);
    }
  }

  @override
  void visitIfStatement(IfStatement node) {
    node.expression.accept(this);
    node.caseClause?.accept(this);
    final condition = _snapshotChannels();
    node.thenStatement.accept(this);
    final thenState = _snapshotChannels();
    _restoreChannels(condition);
    // 패턴이 맞지 않으면 guard는 실행되지 않는다 — guard의 대입은 else에서 미상이다.
    _forgetAssignedIn([node.caseClause]);
    node.elseStatement?.accept(this);
    final elseState = _snapshotChannels();
    _joinChannels(thenState, elseState);
  }

  @override
  void visitConditionalExpression(ConditionalExpression node) {
    node.condition.accept(this);
    final condition = _snapshotChannels();
    node.thenExpression.accept(this);
    final thenState = _snapshotChannels();
    _restoreChannels(condition);
    node.elseExpression.accept(this);
    final elseState = _snapshotChannels();
    _joinChannels(thenState, elseState);
  }

  @override
  void visitSwitchStatement(SwitchStatement node) {
    node.expression.accept(this);
    // guard는 arm이 맞는지 정하기 전에 실행된다 — 거짓이면 그 대입이 다음 arm에
    // 닿는다. guard에서 다시 대입되는 이름은 모든 arm 앞에서 미상이다. guard가
    // 부른 코드(`case _ when replace():`)가 다시 쓴 필드도 같다.
    final guards = <AstNode>[
      for (final member in node.members)
        if (member is SwitchPatternCase) ?member.guardedPattern.whenClause,
    ];
    _forgetEffectsOf(guards);
    // case마다 스코프가 따로다. 본문에서 선언한 이름·상수와 패턴 변수는 그
    // case에서만 보인다 — `case 1: const name = 'inner'; continue target;` 뒤의
    // `target: case 2:`에서 `name`은 바깥 선언이다. 스코프를 닫으면 case 안에서
    // 선언한 변수의 값은 버려지고, switch 밖에서 선언한 변수의 쓰기만 다음
    // case와 switch 뒤로 합쳐진다.
    void visitMembers() => _visitAlternatives([
      for (final (index, member) in node.members.indexed)
        () => _visitLexicalScope(() {
          switch (member) {
            case SwitchPatternCase():
              member.guardedPattern.accept(this);
            case SwitchCase():
              member.expression.accept(this);
            default:
          }
          _declareLocalFunctions(member.statements);
          // 여기가 본문의 시작이다. 이 case의 guard가 참이어서 오는 길 말고도
          // 들어오는 길이 있으면 그 길들의 상태를 여기서 합친다 — guard 앞이
          // 아니다. `continue 라벨`은 패턴도 guard도 거치지 않고 본문으로 뛰고,
          // 본문을 나눠 쓰는 앞 case(`case 1 when a: case 2 when b: 본문`)는 자기
          // guard만 거친다. 두 길 모두 이 case의 guard가 쓴 값을 들고 오지 않는다.
          if (member.labels.isNotEmpty) {
            _forgetEffectsOf(node.members);
          } else if (index > 0 && node.members[index - 1].statements.isEmpty) {
            _forgetEffectsOf(guards);
          }
          member.statements.accept(this);
        }),
    ]);
    if (node.members.any((member) => member.labels.isNotEmpty)) {
      // `continue 라벨`은 한 case가 남긴 상태를 들고 라벨 붙은 case로 들어간다 —
      // 앞으로도 뒤로도 갈 수 있어 루프와 같다. 어느 case에서든 다시 대입되는
      // 이름과 호출이 바꿀 수 있는 필드는 모든 case 앞에서 미상이다.
      _visitLoop(node.members, visitMembers);
    } else {
      visitMembers();
    }
    // 문장 중간의 `break`는 arm의 끝이 아닌 상태로 switch를 나온다.
    if (node.members.any(_BreakFinder.leavesEarly)) {
      _forgetAssignedIn(node.members);
    }
  }

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    _declare(node.name.lexeme);
    final isField = _isFieldVariable(node);
    if (isField && _opaqueNameScopes.last.contains(node.name.lexeme)) {
      super.visitVariableDeclaration(node);
      return;
    }
    _recordStringConstant(node);
    // mutable 필드는 _prescanFields의 재대입 게이트가 판정하므로 여기서는
    // final/const만 통과시킨다. 최상위 mutable 변수는 prescan과 같은 게이트를
    // 다시 적용한다 — live 방문이 게이트를 우회해 재등록하는 것을 막는다.
    // 지역 변수는 _assignAuxChannel이 같은 스코프를 갱신하므로 게이트가 없어도
    // 초기값이 stale로 남지 않는다.
    final isReassignedTopLevel =
        !isField &&
        _isTopLevelVariable(node) &&
        !node.isFinal &&
        !node.isConst &&
        _assignedNames.bare.contains(node.name.lexeme);
    if ((!isField || node.isFinal || node.isConst) && !isReassignedTopLevel) {
      final channel = _channelCreatedBy(node.initializer);
      if (channel != null) _channelScopes.last[node.name.lexeme] = channel;
      final basicChannel = _auxChannelCreatedBy(node.initializer);
      if (basicChannel != null) {
        _auxChannelScopes.last[node.name.lexeme] = basicChannel;
      }
    }
    super.visitVariableDeclaration(node);
  }

  bool _isFieldVariable(VariableDeclaration node) {
    final parent = node.parent;
    return parent is VariableDeclarationList &&
        parent.parent is FieldDeclaration;
  }

  bool _isTopLevelVariable(VariableDeclaration node) {
    final parent = node.parent;
    return parent is VariableDeclarationList &&
        parent.parent is TopLevelVariableDeclaration;
  }

  @override
  void visitAssignmentExpression(AssignmentExpression node) {
    // 우변(안의 호출 포함)이 먼저 실행되고 그 뒤에 쓴다.
    super.visitAssignmentExpression(node);
    final left = node.leftHandSide;
    if (node.operator.lexeme == '=') {
      if (left is SimpleIdentifier) {
        final name = left.name;
        _assignChannel(name, _channelCreatedBy(node.rightHandSide));
        _assignAuxChannel(name, _auxChannelCreatedBy(node.rightHandSide));
        _removeStringConstant(name);
      } else if (left is PropertyAccess &&
          _EnclosingAssignedNames._bindsEnclosing(left, node)) {
        // `this.ch = …`와 `this..ch = …`다.
        _assignField(
          left.propertyName.name,
          _channelCreatedBy(node.rightHandSide),
        );
        if (_auxMode) {
          _assignAuxField(
            left.propertyName.name,
            _auxChannelCreatedBy(node.rightHandSide),
          );
        }
      }
    }
    // `slot ??= (ch = …)`와 `x?.y = (ch = …)`의 우변은 평가되지 않을 수 있다.
    if (node.operator.lexeme == '??=' || _shortCircuits(left)) {
      _forgetAssignedIn([node.rightHandSide]);
    }
    // 다른 수신자를 거친 쓰기(`other.ch = …`, `other..ch = …`)는 `this`의 필드를
    // 쓸 수도 있다(`other`가 `this`의 별칭). 이 함수가 대입해 둔 값을 믿지 않는다.
    final foreign = switch (left) {
      PropertyAccess()
          when !_EnclosingAssignedNames._bindsEnclosing(left, node) =>
        left.propertyName.name,
      PrefixedIdentifier() => left.identifier.name,
      _ => null,
    };
    if (foreign != null) {
      _assignField(foreign, null);
      _assignAuxField(foreign, null);
    }
    // import prefix를 통한 const 쓰기도 parse-only 입력에서는 관측될 수 있다.
    // 의미 오류를 컴파일러가 거부할 것이라고 가정해 예전 리터럴을 복원하지 않는다.
    final assignedConstant = _constantReference(left);
    if (assignedConstant != null) {
      final head = assignedConstant.split('.').first;
      final owner = _declaredNameScopes.lastIndexWhere(
        (scope) => scope.contains(head),
      );
      if (owner <= 0) _invalidatedRootStrings.add(assignedConstant);
    }
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final type = node.methodName.name;
    // 채널 생성자와, 채널로 입증된 수신자의 호출(`ch.invokeMethod`·`send`·
    // `receiveBroadcastStream`)은 Flutter의 코드다 — 동기적으로 프로젝트 코드를
    // 불러 필드를 다시 쓰지 않는다.
    var flutterCall = _isUnresolvedFlutterConstructor(node, type);
    if (flutterCall) {
      _recordChannelConstruction(node, type, node.argumentList);
    } else if (!_auxMode && _methodInvocationNames.contains(type)) {
      flutterCall = _recordMethodInvocation(node);
    } else if (messages && type == 'send') {
      flutterCall = _recordMessageSend(node);
    } else if (events && type == 'receiveBroadcastStream') {
      flutterCall = _recordStreamListen(node);
    }
    super.visitMethodInvocation(node);
    if (!flutterCall) _forgetFieldWritesAcrossCall();
    // `x?.m(ch = …)`의 인자는 x가 null이면 평가되지 않는다.
    if (_shortCircuits(node)) _forgetAssignedIn([node.argumentList]);
  }

  @override
  void visitIndexExpression(IndexExpression node) {
    super.visitIndexExpression(node);
    if (_shortCircuits(node)) _forgetAssignedIn([node.index]);
  }

  @override
  void visitCascadeExpression(CascadeExpression node) {
    super.visitCascadeExpression(node);
    if (node.isNullAware) _forgetAssignedIn(node.cascadeSections);
  }

  /// [node]의 선택자 사슬에 `?.`·`?[`가 있어 그 뒤(인자·색인·우변)가 평가되지
  /// 않을 수 있는지다. 사슬은 멤버 접근·색인·호출(`f()(…)`)·`!`로 이어지고,
  /// 괄호는 그 안에서 사슬을 끝낸다.
  static bool _shortCircuits(Expression? node) {
    var current = node;
    while (true) {
      switch (current) {
        case FunctionExpressionInvocation(:final function):
          current = function;
        case PostfixExpression(:final operand, :final operator)
            when operator.lexeme == '!':
          current = operand;
        case MethodInvocation(:final isNullAware, :final target):
          if (isNullAware) return true;
          current = target;
        case PropertyAccess(:final isNullAware, :final target):
          if (isNullAware) return true;
          current = target;
        case IndexExpression(:final isNullAware, :final target):
          if (isNullAware) return true;
          current = target;
        default:
          return false;
      }
    }
  }

  /// 제너레이터는 `yield`에서 멈추고, 다시 돌 때까지 다른 코드가 돈다.
  @override
  void visitYieldStatement(YieldStatement node) {
    super.visitYieldStatement(node);
    _forgetFieldWritesAcrossCall();
  }

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    final type = node.constructorName.type.name.lexeme;
    final constructs = _isFlutterConstructor(node, type);
    if (constructs) {
      _recordChannelConstruction(node, type, node.argumentList);
    }
    super.visitInstanceCreationExpression(node);
    if (!constructs) _forgetFieldWritesAcrossCall();
  }

  void _recordStringConstant(VariableDeclaration declaration) {
    if (_isTopLevelVariable(declaration) &&
        _rootNameConflicts.contains(declaration.name.lexeme)) {
      return;
    }
    final initializer = declaration.initializer;
    if (initializer == null ||
        !(declaration.isConst ||
            (_auxMode &&
                declaration.isFinal &&
                initializer is SingleStringLiteral))) {
      return;
    }
    _stringConstantScopes.last[declaration.name.lexeme] = _bridgeName(
      initializer,
    );
  }

  void _recordChannelConstruction(
    AstNode node,
    String type,
    ArgumentList arguments,
  ) {
    if (type == 'EventChannel') {
      if (events) {
        final channel = _firstBridgeName(arguments);
        if (channel?.dynamic == true) dynamicAuxChannels++;
      } else {
        unscannedEventChannels++;
      }
      return;
    }
    if (type == 'BasicMessageChannel') {
      if (messages) {
        final channel = _firstBridgeName(arguments);
        if (channel?.dynamic == true) dynamicAuxChannels++;
      } else {
        unscannedBasicMessageChannels++;
      }
      return;
    }
    if (_auxMode || type != 'MethodChannel' || arguments.arguments.isEmpty) {
      return;
    }
    final channel = _bridgeName(arguments.arguments.first);
    final fact = _fact(
      node,
      node.offset,
      'channel-create',
      channel.value,
      dynamic: channel.dynamic,
    );
    if (fact != null) facts.add(fact);
  }

  /// 수신자가 채널로 입증됐는지를 돌려준다.
  bool _recordMethodInvocation(MethodInvocation node) {
    final target = node.realTarget;
    final arguments = node.argumentList.arguments;
    if (arguments.isEmpty) {
      invalidMethodInvocations++;
      return false;
    }
    if (target == null) {
      unresolvedReceiverInvocations++;
      return false;
    }
    final channel = target is SimpleIdentifier
        ? _channel(named: target.name)
        : _channelCreatedBy(target);
    if (channel == null) {
      unresolvedReceiverInvocations++;
      return false;
    }
    final method = _bridgeName(arguments.first);
    if (method.dynamic) dynamicMethodNames++;
    final fact = _fact(
      node,
      node.methodName.offset,
      'method-invoke',
      channel.value,
      method: method.value,
      dynamic: channel.dynamic || method.dynamic,
    );
    if (fact != null) facts.add(fact);
    return true;
  }

  /// 수신자가 채널로 입증됐는지를 돌려준다.
  bool _recordMessageSend(MethodInvocation node) {
    final target = node.realTarget;
    if (target == null) {
      unresolvedAuxCalls++;
      return false;
    }
    final channel = target is SimpleIdentifier
        ? _auxChannel(named: target.name)
        : _auxChannelCreatedBy(target);
    if (channel == null) {
      unresolvedAuxCalls++;
      return false;
    }
    final fact = _fact(
      node,
      node.methodName.offset,
      'message-send',
      channel.value,
      dynamic: channel.dynamic,
      channelPrefix: channel.channelPrefix,
    );
    if (fact != null) facts.add(fact);
    return true;
  }

  /// `channel.receiveBroadcastStream(…)` 호출을 `stream-listen` 사실로 남긴다.
  /// 수신자가 EventChannel로 입증되지 않으면 사실 대신 한계 계수만 센다.
  bool _recordStreamListen(MethodInvocation node) {
    final target = node.realTarget;
    if (target == null) {
      unresolvedAuxCalls++;
      return false;
    }
    final channel = target is SimpleIdentifier
        ? _auxChannel(named: target.name)
        : _auxChannelCreatedBy(target);
    if (channel == null) {
      unresolvedAuxCalls++;
      return false;
    }
    final fact = _fact(
      node,
      node.methodName.offset,
      'stream-listen',
      channel.value,
      dynamic: channel.dynamic,
      channelPrefix: channel.channelPrefix,
    );
    if (fact != null) facts.add(fact);
    return true;
  }

  _BridgeName? _channelCreatedBy(AstNode? expression) {
    if (expression is MethodInvocation &&
        _isUnresolvedFlutterConstructor(
          expression,
          expression.methodName.name,
        ) &&
        expression.methodName.name == 'MethodChannel') {
      return _firstBridgeName(expression.argumentList);
    }
    if (expression is InstanceCreationExpression &&
        expression.constructorName.type.name.lexeme == 'MethodChannel' &&
        _isFlutterConstructor(expression, 'MethodChannel')) {
      return _firstBridgeName(expression.argumentList);
    }
    return null;
  }

  _BridgeName? _auxChannelCreatedBy(AstNode? expression) {
    if (expression is MethodInvocation &&
        _isUnresolvedFlutterConstructor(
          expression,
          expression.methodName.name,
        ) &&
        expression.methodName.name == _auxChannelType) {
      return _firstBridgeName(expression.argumentList);
    }
    if (expression is InstanceCreationExpression &&
        expression.constructorName.type.name.lexeme == _auxChannelType &&
        _isFlutterConstructor(expression, _auxChannelType)) {
      return _firstBridgeName(expression.argumentList);
    }
    return null;
  }

  _BridgeName? _firstBridgeName(ArgumentList arguments) =>
      arguments.arguments.isEmpty
      ? null
      : _bridgeName(arguments.arguments.first);

  bool _isFlutterConstructor(InstanceCreationExpression node, String type) =>
      _isFlutterPrefix(
        type,
        node.constructorName.type.importPrefix?.name.lexeme,
      );

  bool _isUnresolvedFlutterConstructor(MethodInvocation node, String type) =>
      node.target == null && _isFlutterPrefix(type, null) ||
      node.target is SimpleIdentifier &&
          _isFlutterPrefix(type, (node.target! as SimpleIdentifier).name);

  bool _isFlutterPrefix(String type, String? prefix) =>
      flutterPrefixes[type]?.contains(prefix) == true &&
      (prefix == null ? !_isDeclared(type) : !_isDeclared(prefix));

  _BridgeName _bridgeName(AstNode node) {
    if (node is SimpleStringLiteral) {
      return (value: node.value, dynamic: false, channelPrefix: null);
    }
    final name = _constantReference(node);
    if (name != null) {
      final value = _stringConstant(named: name);
      if (value != null) {
        return value.dynamic
            ? (
                value: node.toSource(),
                dynamic: true,
                channelPrefix: value.channelPrefix,
              )
            : value;
      }
    }
    return (
      value: node.toSource(),
      dynamic: true,
      channelPrefix:
          node is StringInterpolation && node.firstString.value.isNotEmpty
          ? node.firstString.value
          : null,
    );
  }

  Map<String, Object?>? _fact(
    AstNode node,
    int offset,
    String kind,
    String channel, {
    String? method,
    required bool dynamic,
    String? channelPrefix,
  }) {
    _rejectControlCharacters(path);
    // 빈 채널·메서드 이름은 그 fact만 건너뛰고 empty-bridge-names로 집계한다.
    // 한 줄의 빈 이름이 전체 bridges 출력을 실패시키지 않게 한다.
    // 제어 문자는 아래에서 계속 전면 거부한다.
    if (channel.trim().isEmpty || (method != null && method.trim().isEmpty)) {
      emptyBridgeNames++;
      return null;
    }
    _rejectControlCharacters(channel);
    if (method != null) _rejectControlCharacters(method);
    if (channelPrefix != null) _rejectControlCharacters(channelPrefix);
    final location = lineInfo.getLocation(offset);
    final lineOffset = lineInfo.getOffsetOfLine(location.lineNumber - 1);
    final utf8Column =
        utf8.encode(source.substring(lineOffset, offset)).length + 1;
    final symbol = _enclosingSymbol(node);
    return {
      'symbol': ?symbol,
      'kind': kind,
      'channel': channel,
      'method': ?method,
      'dynamic': dynamic,
      if (dynamic && channelPrefix != null && channelPrefix.isNotEmpty)
        'channelPrefix': channelPrefix,
      'location': {
        'path': path,
        'line': location.lineNumber,
        'column': utf8Column,
      },
    };
  }

  void _pushScope() {
    _channelScopes.add({});
    _auxChannelScopes.add({});
    _stringConstantScopes.add({});
    _declaredNameScopes.add({});
    _opaqueNameScopes.add({});
  }

  void _popScope() {
    _channelScopes.removeLast();
    _auxChannelScopes.removeLast();
    _stringConstantScopes.removeLast();
    _declaredNameScopes.removeLast();
    _opaqueNameScopes.removeLast();
  }

  void _declare(String name) => _declaredNameScopes.last.add(name);

  bool _isDeclared(String name) =>
      _declaredNameScopes.reversed.any((scope) => scope.contains(name));

  void _assignChannel(String name, _BridgeName? channel) {
    for (var index = _channelScopes.length - 1; index >= 0; index--) {
      if (!_declaredNameScopes[index].contains(name)) continue;
      if (channel == null || _opaqueNameScopes[index].contains(name)) {
        _channelScopes[index].remove(name);
      } else {
        _channelScopes[index][name] = channel;
      }
      return;
    }
  }

  void _assignAuxChannel(String name, _BridgeName? channel) {
    for (var index = _auxChannelScopes.length - 1; index >= 0; index--) {
      if (!_declaredNameScopes[index].contains(name)) continue;
      if (channel == null || _opaqueNameScopes[index].contains(name)) {
        _auxChannelScopes[index].remove(name);
      } else {
        _auxChannelScopes[index][name] = channel;
      }
      return;
    }
  }

  void _assignAuxField(String name, _BridgeName? channel) {
    if (_auxFieldScopes.isEmpty) return;
    final fields = _auxFieldScopes.last;
    if (channel == null || _isOpaqueField(name)) {
      fields.remove(name);
    } else {
      fields[name] = channel;
    }
  }

  /// 가장 안쪽 선언의 [name]이 getter·setter·메서드인지다.
  bool _isOpaqueField(String name) {
    final index = _channelScopes.indexWhere(
      (scope) => identical(scope, _fieldScopes.last),
    );
    return index >= 0 && _opaqueNameScopes[index].contains(name);
  }

  void _assignField(String name, _BridgeName? channel) {
    if (_fieldScopes.isEmpty) return;
    final fields = _fieldScopes.last;
    if (channel == null || _isOpaqueField(name)) {
      fields.remove(name);
    } else {
      fields[name] = channel;
    }
  }

  /// MethodChannel·보조 채널 스코프 전체의 사본이다. 두 스코프 목록은 같이
  /// 쌓이고 빠지므로, 찍은 지점과 같은 깊이에서만 되돌리거나 합친다.
  _ChannelState _snapshotChannels() => (
    aux: [for (final channels in _auxChannelScopes) Map.of(channels)],
    method: [for (final channels in _channelScopes) Map.of(channels)],
  );

  void _restoreChannels(_ChannelState saved) {
    _replaceScopes(_auxChannelScopes, saved.aux);
    _replaceScopes(_channelScopes, saved.method);
  }

  /// [before] 이후 값이 바뀌지 않은 이름만 남긴다.
  void _restoreUnchangedChannels(_ChannelState before) {
    _replaceScopes(_auxChannelScopes, [
      for (var index = 0; index < before.aux.length; index++)
        _agreed(before.aux[index], _auxChannelScopes[index]),
    ]);
    _replaceScopes(_channelScopes, [
      for (var index = 0; index < before.method.length; index++)
        _agreed(before.method[index], _channelScopes[index]),
    ]);
  }

  /// 두 경로의 값이 같은 이름만 남긴다.
  void _joinChannels(_ChannelState thenState, _ChannelState elseState) {
    _replaceScopes(_auxChannelScopes, [
      for (var index = 0; index < thenState.aux.length; index++)
        _agreed(thenState.aux[index], elseState.aux[index]),
    ]);
    _replaceScopes(_channelScopes, [
      for (var index = 0; index < thenState.method.length; index++)
        _agreed(thenState.method[index], elseState.method[index]),
    ]);
  }

  static Map<String, _BridgeName> _agreed(
    Map<String, _BridgeName> left,
    Map<String, _BridgeName> right,
  ) => {
    for (final entry in left.entries)
      if (right[entry.key] == entry.value) entry.key: entry.value,
  };

  /// 스코프 맵의 내용만 바꾼다 — 필드 스코프 목록이 같은 맵 객체를 가리킨다.
  static void _replaceScopes(
    List<Map<String, _BridgeName>> scopes,
    List<Map<String, _BridgeName>> saved,
  ) {
    for (var index = 0; index < saved.length; index++) {
      final copy = Map.of(saved[index]);
      scopes[index]
        ..clear()
        ..addAll(copy);
    }
  }

  /// [index] 스코프에서 찾은 [name]의 값을 지금 위치에서 믿을 수 있는지다.
  ///
  /// 안쪽 함수가 다시 쓰는 이름은 그 함수가 언제 불리는지 몰라 어디서도 믿지
  /// 않는다. 안쪽 함수 안에서 읽는 바깥 변수는 호출 시점의 값을 읽으므로, 바깥
  /// 함수가 어디서든 다시 쓰는 이름이면 믿지 않는다.
  bool _trusted(String name, int index) {
    if (_localBase == null) return true;
    if (_assignedInNested.contains(name)) return false;
    final captured = _nestedBases.isNotEmpty && index < _nestedBases.last;
    return !(captured && _assignedInFunction.contains(name));
  }

  _BridgeName? _channel({required String named}) {
    for (var index = _channelScopes.length - 1; index >= 0; index--) {
      if (index == 0 && _rootNameConflicts.contains(named)) return null;
      final value = _channelScopes[index][named];
      if (value != null) return _trusted(named, index) ? value : null;
      if (_declaredNameScopes[index].contains(named)) return null;
    }
    return null;
  }

  _BridgeName? _auxChannel({required String named}) {
    for (var index = _auxChannelScopes.length - 1; index >= 0; index--) {
      if (index == 0 && _rootNameConflicts.contains(named)) return null;
      final value = _auxChannelScopes[index][named];
      if (value != null) return _trusted(named, index) ? value : null;
      if (_declaredNameScopes[index].contains(named)) return null;
    }
    return null;
  }

  _BridgeName? _stringConstant({required String named}) {
    final prefix = named.contains('.') ? named.split('.').first : null;
    for (var index = _stringConstantScopes.length - 1; index >= 0; index--) {
      if (index == 0 && _rootNameConflicts.contains(named)) return null;
      if (prefix != null && _declaredNameScopes[index].contains(prefix)) {
        return null;
      }
      final value = _stringConstantScopes[index][named];
      if (value != null) return value;
      if (_declaredNameScopes[index].contains(named)) {
        if (index != 0) return null;
        break;
      }
    }
    final value = _invalidatedRootStrings.contains(named)
        ? null
        : _rootStringConstant(named);
    return value == null
        ? null
        : (value: value, dynamic: false, channelPrefix: null);
  }

  void _removeStringConstant(String name) {
    for (var index = _stringConstantScopes.length - 1; index >= 0; index--) {
      if (!_declaredNameScopes[index].contains(name)) continue;
      _stringConstantScopes[index].remove(name);
      return;
    }
  }
}

/// 클래스 본문 안에서 enclosing 선언의 필드를 묶는 대입·주입 위치를 모은다.
/// bare `x =`, `this.x =`, 생성자 필드 초기자(`: x = …`), initializing
/// formal(`this.x`), 패턴 대입, `for (x in …)`을 포함한다. 지역 변수에 가려진
/// bare 이름도 보수적으로 포함한다 — 미해석으로 떨어지는 방향이라 사실을 억제할
/// 뿐 잘못된 사실을 만들지는 않는다.
class _EnclosingAssignedNames extends RecursiveAstVisitor<void> {
  final Set<String> names = {};

  /// 이름별로 쓰인 값이다. 값을 모르는 쓰기(복합 대입·주입·패턴)는 null이다.
  final Map<String, List<AstNode?>> writes = {};

  /// 본문 안에서 지역 변수·매개변수로도 선언된 이름이다 — bare 대입이 필드가
  /// 아니라 그 지역 변수를 쓸 수 있다.
  final Set<String> shadowed = {};

  void _write(String name, AstNode? value) {
    names.add(name);
    (writes[name] ??= []).add(value);
  }

  @override
  void visitAssignmentExpression(AssignmentExpression node) {
    final left = node.leftHandSide;
    final value = node.operator.lexeme == '=' ? node.rightHandSide : null;
    if (left is SimpleIdentifier) {
      _write(left.name, value);
    } else if (left is PropertyAccess && _bindsEnclosing(left, node)) {
      _write(left.propertyName.name, value);
    }
    super.visitAssignmentExpression(node);
  }

  /// `this.x =`와 `this`를 대상으로 한 cascade 절(`this..x =`)의 LHS만
  /// enclosing 필드를 묶는다 — `obj..x =`처럼 다른 객체의 cascade는 외부 쓰기다.
  static bool _bindsEnclosing(PropertyAccess left, AssignmentExpression node) {
    if (left.target is ThisExpression) return true;
    final parent = node.parent;
    return left.target == null &&
        parent is CascadeExpression &&
        parent.target is ThisExpression;
  }

  @override
  void visitConstructorFieldInitializer(ConstructorFieldInitializer node) {
    _write(node.fieldName.name, node.expression);
    super.visitConstructorFieldInitializer(node);
  }

  @override
  void visitFieldFormalParameter(FieldFormalParameter node) {
    _write(node.name.lexeme, null);
    super.visitFieldFormalParameter(node);
  }

  @override
  void visitAssignedVariablePattern(AssignedVariablePattern node) {
    _write(node.name.lexeme, null);
    super.visitAssignedVariablePattern(node);
  }

  @override
  void visitForEachPartsWithIdentifier(ForEachPartsWithIdentifier node) {
    _write(node.identifier.name, null);
    super.visitForEachPartsWithIdentifier(node);
  }

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    final list = node.parent;
    if (list is VariableDeclarationList && list.parent is! FieldDeclaration) {
      shadowed.add(node.name.lexeme);
    }
    super.visitVariableDeclaration(node);
  }

  @override
  void visitDeclaredIdentifier(DeclaredIdentifier node) {
    shadowed.add(node.name.lexeme);
    super.visitDeclaredIdentifier(node);
  }

  @override
  void visitDeclaredVariablePattern(DeclaredVariablePattern node) {
    shadowed.add(node.name.lexeme);
    super.visitDeclaredVariablePattern(node);
  }

  @override
  void visitFormalParameterList(FormalParameterList node) {
    for (final parameter in node.parameters) {
      final name = parameter.name?.lexeme;
      if (name != null) shadowed.add(name);
    }
    super.visitFormalParameterList(node);
  }

  @override
  void visitCatchClause(CatchClause node) {
    final exception = node.exceptionParameter?.name.lexeme;
    final stackTrace = node.stackTraceParameter?.name.lexeme;
    if (exception != null) shadowed.add(exception);
    if (stackTrace != null) shadowed.add(stackTrace);
    super.visitCatchClause(node);
  }
}

/// 함수 본문 하나에서 bare 이름으로 다시 대입되는 변수를 모은다. 안쪽 함수
/// (클로저·지역 함수) 본문의 대입은 따로도 모은다.
class _FunctionAssignments extends RecursiveAstVisitor<void> {
  /// 본문 어디서든 다시 대입되는 이름이다.
  final Set<String> anywhere = {};

  /// 안쪽 함수 본문에서 다시 대입되는 이름이다.
  final Set<String> nested = {};

  /// 다시 대입되는 필드 이름이다. `this.x =`·`this..x =`([anywhere]에도 든다)와,
  /// 다른 수신자를 거친 `same.x =`·`same..x =`다 — 그 수신자가 `this`의 별칭이면
  /// (`final same = this;`) 같은 필드를 쓴다.
  final Set<String> fields = {};

  var _depth = 0;

  void _write(String name) {
    anywhere.add(name);
    if (_depth > 0) nested.add(name);
  }

  @override
  void visitFunctionExpression(FunctionExpression node) {
    _depth++;
    super.visitFunctionExpression(node);
    _depth--;
  }

  @override
  void visitAssignmentExpression(AssignmentExpression node) {
    final left = node.leftHandSide;
    if (left is SimpleIdentifier) {
      _write(left.name);
    } else if (left is PropertyAccess &&
        _EnclosingAssignedNames._bindsEnclosing(left, node)) {
      _write(left.propertyName.name);
      fields.add(left.propertyName.name);
    } else if (left is PropertyAccess) {
      fields.add(left.propertyName.name);
    } else if (left is PrefixedIdentifier) {
      fields.add(left.identifier.name);
    }
    super.visitAssignmentExpression(node);
  }

  @override
  void visitAssignedVariablePattern(AssignedVariablePattern node) {
    _write(node.name.lexeme);
    super.visitAssignedVariablePattern(node);
  }

  @override
  void visitForEachPartsWithIdentifier(ForEachPartsWithIdentifier node) {
    _write(node.identifier.name);
    super.visitForEachPartsWithIdentifier(node);
  }
}

/// 노드 아래에 `continue`가 있는지 본다. 안쪽 함수의 것은 그 함수의 루프에 속한다.
class _ContinueFinder extends RecursiveAstVisitor<void> {
  var found = false;

  static bool isIn(AstNode node) {
    final finder = _ContinueFinder();
    node.accept(finder);
    return finder.found;
  }

  @override
  void visitContinueStatement(ContinueStatement node) => found = true;

  @override
  void visitFunctionExpression(FunctionExpression node) {}
}

/// 문장을 중간에서 빠져나가는 `break`를 찾는다.
class _BreakFinder extends RecursiveAstVisitor<void> {
  _BreakFinder(this._labels);

  /// 찾는 라벨이다. null이면 라벨 없는 `break`를 찾는다.
  final Set<String>? _labels;
  var found = false;

  /// [statement] 안에 [labels] 가운데 하나로 나가는 `break`가 있는지다.
  static bool targets(AstNode statement, Set<String> labels) {
    final finder = _BreakFinder(labels);
    statement.accept(finder);
    return finder.found;
  }

  /// switch [member]가 마지막 문장이 아닌 자리의 `break`로 끝날 수 있는지다.
  /// 안쪽 루프·switch의 라벨 없는 `break`는 그 문장을 나갈 뿐이다.
  static bool leavesEarly(SwitchMember member) {
    final finder = _BreakFinder(null);
    for (final statement in member.statements) {
      if (statement is BreakStatement) continue;
      statement.accept(finder);
    }
    return finder.found;
  }

  @override
  void visitBreakStatement(BreakStatement node) {
    final label = node.label?.name.lexeme;
    final labels = _labels;
    if (labels == null ? label == null : labels.contains(label)) found = true;
  }

  @override
  void visitFunctionExpression(FunctionExpression node) {}

  @override
  void visitSwitchStatement(SwitchStatement node) {
    if (_labels != null) super.visitSwitchStatement(node);
  }

  @override
  void visitForStatement(ForStatement node) {
    if (_labels != null) super.visitForStatement(node);
  }

  @override
  void visitWhileStatement(WhileStatement node) {
    if (_labels != null) super.visitWhileStatement(node);
  }

  @override
  void visitDoStatement(DoStatement node) {
    if (_labels != null) super.visitDoStatement(node);
  }
}

/// 노드 아래에 프로젝트 코드를 부를 수 있는 호출·객체 생성·`await`가 있는지
/// 본다. 조용하다고 판정된 호출도 인자는 계속 본다.
class _CallFinder extends RecursiveAstVisitor<void> {
  _CallFinder({required this.quietInvocation, required this.quietCreation});

  final bool Function(MethodInvocation node) quietInvocation;
  final bool Function(InstanceCreationExpression node) quietCreation;
  var found = false;

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (!quietInvocation(node)) found = true;
    super.visitMethodInvocation(node);
  }

  @override
  void visitFunctionExpressionInvocation(FunctionExpressionInvocation node) =>
      found = true;

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    if (!quietCreation(node)) found = true;
    super.visitInstanceCreationExpression(node);
  }

  @override
  void visitAwaitExpression(AwaitExpression node) => found = true;

  @override
  void visitYieldStatement(YieldStatement node) => found = true;

  @override
  void visitForStatement(ForStatement node) {
    if (node.awaitKeyword != null) found = true;
    super.visitForStatement(node);
  }

  @override
  void visitForElement(ForElement node) {
    if (node.awaitKeyword != null) found = true;
    super.visitForElement(node);
  }
}

/// 노드 아래에서 새로 선언되는 이름(지역 변수·매개변수·패턴 변수·지역 함수)을
/// 모은다.
class _DeclaredNames extends RecursiveAstVisitor<void> {
  final names = <String?>{};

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

  @override
  void visitFormalParameterList(FormalParameterList node) {
    for (final parameter in node.parameters) {
      names.add(parameter.name?.lexeme);
    }
    super.visitFormalParameterList(node);
  }

  @override
  void visitCatchClause(CatchClause node) {
    names.add(node.exceptionParameter?.name.lexeme);
    names.add(node.stackTraceParameter?.name.lexeme);
    super.visitCatchClause(node);
  }

  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {
    names.add(node.name.lexeme);
    super.visitFunctionDeclaration(node);
  }
}

/// 식 안의 식별자 이름을 모은다.
class _IdentifierNames extends RecursiveAstVisitor<void> {
  final Set<String> names = {};

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    names.add(node.name);
    super.visitSimpleIdentifier(node);
  }
}

/// 유닛 전체의 대입 LHS를 훑어 재대입 후보 이름을 모은다. 최상위 변수는 어느
/// 함수 본문에서든 재대입될 수 있고, 필드는 다른 객체를 통해 클래스 밖에서도
/// 쓰일 수 있으므로 둘을 구분해 수집한다.
class _AssignedNames extends RecursiveAstVisitor<void> {
  /// bare `x =` 대입 이름 — 최상위 변수 게이트에 쓴다. enclosing 필드나 지역
  /// 변수를 묶는 대입도 보수적으로 포함한다. 패턴 대입과 `for (x in …)`도 같은
  /// 변수를 다시 쓴다.
  final Set<String> bare = {};

  /// `obj.x =`·`..x =`·`a.b =`처럼 `this`가 아닌 receiver를 가진 멤버 대입
  /// 이름 — 어느 클래스의 필드인지 구분할 수 없으므로 같은 이름의 모든 필드
  /// 초기값 신뢰를 막는다. `this.x =`는 enclosing 귀속이라 여기에 넣지 않는다.
  final Set<String> fields = {};

  /// `p.x =`의 이름이다 — `p`가 import prefix면 다른 라이브러리의 최상위 변수다.
  final Set<String> prefixed = {};

  @override
  void visitAssignmentExpression(AssignmentExpression node) {
    final left = node.leftHandSide;
    if (left is SimpleIdentifier) {
      bare.add(left.name);
    } else if (left is PropertyAccess) {
      // `this.x =`·`this..x =`는 enclosing 필드를 묶어 _EnclosingAssignedNames가
      // 담당한다 — 유닛 전체로 올리면 같은 이름의 다른 클래스 필드까지 억제된다.
      // `obj..x =`처럼 다른 객체를 대상으로 한 cascade는 외부 쓰기다.
      if (!_EnclosingAssignedNames._bindsEnclosing(left, node)) {
        fields.add(left.propertyName.name);
      }
    } else if (left is PrefixedIdentifier) {
      fields.add(left.identifier.name);
      if (_mayBeImportPrefix(left)) prefixed.add(left.identifier.name);
    }
    super.visitAssignmentExpression(node);
  }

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

  @override
  void visitAssignedVariablePattern(AssignedVariablePattern node) {
    bare.add(node.name.lexeme);
    super.visitAssignedVariablePattern(node);
  }

  @override
  void visitForEachPartsWithIdentifier(ForEachPartsWithIdentifier node) {
    bare.add(node.identifier.name);
    super.visitForEachPartsWithIdentifier(node);
  }
}

/// 유닛의 모든 대입 위치를 훑어 재대입 이름 집합을 만든다.
_AssignedNames _assignedNamesIn(CompilationUnit unit) {
  final collector = _AssignedNames();
  unit.accept(collector);
  return collector;
}

Map<String, Object?>? _enclosingSymbol(AstNode node) {
  final names = <String>[];
  for (
    AstNode? current = node.parent;
    current != null;
    current = current.parent
  ) {
    final name = switch (current) {
      MethodDeclaration() => current.name.lexeme,
      FunctionDeclaration() => current.name.lexeme,
      ClassDeclaration() => current.namePart.typeName.lexeme,
      MixinDeclaration() => current.name.lexeme,
      EnumDeclaration() => current.namePart.typeName.lexeme,
      _ => null,
    };
    if (name != null) names.add(name);
    if (current is ExtensionDeclaration ||
        current is ExtensionTypeDeclaration ||
        current is ConstructorDeclaration) {
      return null;
    }
  }
  if (names.isEmpty) return null;
  return {'qualifiedName': names.reversed.join('.')};
}

Map<String, _BridgeName> _topLevelChannels(
  CompilationUnit unit,
  Map<String, _BridgeName> strings,
  Map<String, Set<String?>> flutterPrefixes,
  Set<String> declaredNames,
  _AssignedNames assignedNames,
  String? Function(String) constantLookup,
) {
  final channels = <String, _BridgeName>{};
  for (final declaration
      in unit.declarations.whereType<TopLevelVariableDeclaration>()) {
    for (final variable in declaration.variables.variables) {
      // 다시 대입되는 mutable 최상위 변수는 호출 순서에 따라 값이 달라진다.
      if (!variable.isFinal &&
          !variable.isConst &&
          assignedNames.bare.contains(variable.name.lexeme)) {
        continue;
      }
      final initializer = variable.initializer;
      final ArgumentList? arguments;
      if (initializer is MethodInvocation &&
          initializer.methodName.name == 'MethodChannel' &&
          _matchesPrefix(
            initializer.target,
            'MethodChannel',
            flutterPrefixes,
            declaredNames,
          )) {
        arguments = initializer.argumentList;
      } else if (initializer is InstanceCreationExpression &&
          initializer.constructorName.type.name.lexeme == 'MethodChannel' &&
          _matchesPrefix(
            initializer.constructorName.type.importPrefix,
            'MethodChannel',
            flutterPrefixes,
            declaredNames,
          )) {
        arguments = initializer.argumentList;
      } else {
        arguments = null;
      }
      final first = arguments?.arguments.firstOrNull;
      if (first != null) {
        channels[variable.name.lexeme] = _bridgeName(
          first,
          strings,
          constantLookup,
        );
      }
    }
  }
  return channels;
}

Map<String, _BridgeName> _topLevelAuxChannels(
  CompilationUnit unit,
  Map<String, _BridgeName> strings,
  Map<String, Set<String?>> flutterPrefixes,
  Set<String> declaredNames,
  String channelType,
  _AssignedNames assignedNames,
  String? Function(String) constantLookup,
) {
  final channels = <String, _BridgeName>{};
  for (final declaration
      in unit.declarations.whereType<TopLevelVariableDeclaration>()) {
    for (final variable in declaration.variables.variables) {
      // 최상위 mutable 변수도 어느 함수 본문에서든 재대입될 수 있으므로
      // 클래스 필드와 같은 재대입 게이트를 적용한다.
      if (!variable.isFinal &&
          !variable.isConst &&
          assignedNames.bare.contains(variable.name.lexeme)) {
        continue;
      }
      final initializer = variable.initializer;
      final ArgumentList? arguments;
      if (initializer is MethodInvocation &&
          initializer.methodName.name == channelType &&
          _matchesPrefix(
            initializer.target,
            channelType,
            flutterPrefixes,
            declaredNames,
          )) {
        arguments = initializer.argumentList;
      } else if (initializer is InstanceCreationExpression &&
          initializer.constructorName.type.name.lexeme == channelType &&
          _matchesPrefix(
            initializer.constructorName.type.importPrefix,
            channelType,
            flutterPrefixes,
            declaredNames,
          )) {
        arguments = initializer.argumentList;
      } else {
        arguments = null;
      }
      final first = arguments?.arguments.firstOrNull;
      if (first != null) {
        channels[variable.name.lexeme] = _bridgeName(
          first,
          strings,
          constantLookup,
        );
      }
    }
  }
  return channels;
}

bool _matchesPrefix(
  AstNode? target,
  String type,
  Map<String, Set<String?>> flutterPrefixes,
  Set<String> declaredNames,
) {
  final prefix = target is SimpleIdentifier ? target.name : null;
  return flutterPrefixes[type]?.contains(prefix) == true &&
      (prefix == null
          ? !declaredNames.contains(type)
          : !declaredNames.contains(prefix));
}

_BridgeName _bridgeName(
  AstNode node,
  Map<String, _BridgeName> strings,
  String? Function(String) constantLookup,
) {
  if (node is SimpleStringLiteral) {
    return (value: node.value, dynamic: false, channelPrefix: null);
  }
  final name = _constantReference(node);
  final known = name == null ? null : strings[name];
  if (known != null) {
    final value = known;
    return value.dynamic
        ? (
            value: node.toSource(),
            dynamic: true,
            channelPrefix: value.channelPrefix,
          )
        : value;
  }
  final constant = name == null ? null : constantLookup(name);
  if (constant != null) {
    return (value: constant, dynamic: false, channelPrefix: null);
  }
  return (
    value: node.toSource(),
    dynamic: true,
    channelPrefix:
        node is StringInterpolation && node.firstString.value.isNotEmpty
        ? node.firstString.value
        : null,
  );
}

({Set<String> names, Set<String> conflicts, int declarations})
_topLevelNameSummary(CompilationUnit unit) {
  final counts = <String, ({int plain, int getters, int setters})>{};
  var declarations = 0;
  void add(String name, {bool getter = false, bool setter = false}) {
    declarations++;
    final before = counts[name] ?? (plain: 0, getters: 0, setters: 0);
    counts[name] = (
      plain: before.plain + (getter || setter ? 0 : 1),
      getters: before.getters + (getter ? 1 : 0),
      setters: before.setters + (setter ? 1 : 0),
    );
  }

  for (final declaration in unit.declarations) {
    if (declaration is FunctionDeclaration) {
      add(
        declaration.name.lexeme,
        getter: declaration.isGetter,
        setter: declaration.isSetter,
      );
    } else if (declaration is ClassDeclaration) {
      add(declaration.namePart.typeName.lexeme);
    } else if (declaration is MixinDeclaration) {
      add(declaration.name.lexeme);
    } else if (declaration is EnumDeclaration) {
      add(declaration.namePart.typeName.lexeme);
    } else if (declaration is ExtensionDeclaration) {
      final name = declaration.name?.lexeme;
      if (name != null) add(name);
    } else if (declaration is ExtensionTypeDeclaration) {
      add(declaration.namePart.typeName.lexeme);
    } else if (declaration is TypeAlias) {
      add(declaration.name.lexeme);
    } else if (declaration is TopLevelVariableDeclaration) {
      for (final variable in declaration.variables.variables) {
        add(variable.name.lexeme);
      }
    }
  }
  return (
    names: counts.keys.toSet(),
    conflicts: {
      for (final entry in counts.entries)
        if (entry.value.plain > 1 ||
            (entry.value.plain > 0 &&
                entry.value.getters + entry.value.setters > 0) ||
            entry.value.getters > 1 ||
            entry.value.setters > 1)
          entry.key,
    },
    declarations: declarations,
  );
}

Map<String, _BridgeName> _topLevelStringConstants(
  CompilationUnit unit, {
  required bool auxMode,
  required Set<String> conflictingNames,
}) {
  final strings = <String, _BridgeName>{};
  for (final declaration
      in unit.declarations.whereType<TopLevelVariableDeclaration>()) {
    for (final variable in declaration.variables.variables) {
      if (conflictingNames.contains(variable.name.lexeme)) continue;
      final value = variable.initializer;
      if (value is SingleStringLiteral &&
          (variable.isConst || (auxMode && variable.isFinal)) &&
          (auxMode || value is SimpleStringLiteral)) {
        // 이 패스는 단일 리터럴만 보므로 import 조회는 필요 없다.
        strings[variable.name.lexeme] = _bridgeName(
          value,
          strings,
          (_) => null,
        );
      }
    }
  }
  return strings;
}

/// `package:flutter/services.dart`가 실제 Flutter 패키지를 가리키는지
/// `.dart_tool/package_config.json`으로 확인한다.
///
/// 이 스캐너는 구문만 보므로 import URI 문자열 그 자체는 출처 증거가 못 된다 —
/// dependency_overrides로 같은 URI를 로컬 코드로 끼워 넣으면 URI는 그대로다.
/// pub 워크스페이스에서는 package_config가 워크스페이스 루트에만 생기므로
/// [root]에서 조상으로 올라가며 가장 가까운 설정 파일을 찾는다. 확인이
/// 불가능하거나 해석된 루트가 Flutter SDK(`…/packages/flutter`)·pub cache
/// 레이아웃 밖이면 false다.
///
/// 이 검사는 레이아웃·내용 앵커(`lib/services.dart` 존재)를 보는 휴리스틱이다 —
/// 저장소가 자기 package_config와 디렉터리를 함께 위조하면 통과할 수 있다.
/// 우발적 잘못 연결을 걸러 한계를 표면화하는 것이 목적이다.
bool _flutterServicesProvenanceVerified(Directory root) {
  for (var dir = root; ; dir = dir.parent) {
    final configFile = File(
      p.join(dir.path, '.dart_tool', 'package_config.json'),
    );
    if (configFile.existsSync()) {
      return _verifiedFlutterPackageEntry(configFile);
    }
    if (p.equals(dir.parent.path, dir.path)) return false;
  }
}

/// [configFile]의 `flutter` 엔트리가 Flutter SDK·pub cache 레이아웃의 실제
/// 패키지를 가리키는지 확인한다. 어떤 이유로든 확인이 안 되면 false다 —
/// 호출자는 사실을 버리지 않고 limitation으로 남긴다.
///
/// 예외는 읽기 경계의 거부([InputRejectedException])다. 장치·FIFO를 가리키는
/// package_config는 확인 실패가 아니라 분석 실패다(종료 코드 2). 상한 없이 읽으면
/// `/dev/zero`는 메모리를 채우고 쓰는 쪽이 없는 FIFO는 영구 대기한다.
bool _verifiedFlutterPackageEntry(File configFile) {
  try {
    final decoded = jsonDecode(readAnalysisInputSync(configFile));
    if (decoded is! Map) return false;
    final packages = decoded['packages'];
    if (packages is! List) return false;
    for (final entry in packages) {
      if (entry is! Map || entry['name'] != 'flutter') continue;
      final rootUri = entry['rootUri'];
      if (rootUri is! String) continue;
      // package_config의 rootUri는 package_config.json이 있는 .dart_tool/
      // 디렉터리 기준 상대 URI다.
      final resolved = configFile.absolute.uri.resolveUri(Uri.parse(rootUri));
      if (!resolved.isScheme('file')) continue;
      final segments = resolved.path
          .split('/')
          .where((segment) => segment.isNotEmpty)
          .toList();
      var layoutMatches =
          segments.length >= 2 &&
          segments[segments.length - 2] == 'packages' &&
          segments.last == 'flutter';
      for (var i = 0; !layoutMatches && i < segments.length - 1; i++) {
        layoutMatches =
            segments[i] == '.pub-cache' ||
            (segments[i] == 'Pub' && segments[i + 1] == 'Cache');
      }
      if (!layoutMatches) continue;
      // 레이아웃 문자열은 흉내 낼 수 있으므로 실제 패키지 내용 앵커를 요구한다.
      if (File(
        p.join(resolved.toFilePath(), 'lib', 'services.dart'),
      ).existsSync()) {
        return true;
      }
    }
    return false;
  } on InputRejectedException {
    rethrow;
  } on Object {
    return false;
  }
}

Set<String?> _flutterServicesPrefixes(CompilationUnit unit, String type) => unit
    .directives
    .whereType<ImportDirective>()
    .where(
      (directive) =>
          directive.uri.stringValue == 'package:flutter/services.dart' &&
          _exposesName(directive.combinators, type),
    )
    .map((directive) => directive.prefix?.name)
    .toSet();

Map<String, Set<String?>> _flutterPrefixes(CompilationUnit unit) => {
  for (final type in _flutterChannelTypes)
    type: _flutterServicesPrefixes(unit, type),
};

bool _exposesName(NodeList<Combinator> combinators, String name) {
  final hidden = combinators.whereType<HideCombinator>().any(
    (combinator) =>
        combinator.hiddenNames.any((hiddenName) => hiddenName.name == name),
  );
  if (hidden) return false;
  final shown = combinators.whereType<ShowCombinator>();
  return shown.isEmpty ||
      shown.any(
        (combinator) =>
            combinator.shownNames.any((shownName) => shownName.name == name),
      );
}

bool _hasConditionalFlutterServicesImport(CompilationUnit unit) =>
    unit.directives.whereType<ImportDirective>().any(
      (directive) =>
          directive.configurations.isNotEmpty &&
          (directive.uri.stringValue == _flutterServicesUri ||
              directive.configurations.any(
                (configuration) =>
                    configuration.uri.stringValue == _flutterServicesUri,
              )),
    );

bool _hasFlutterServicesReexport(CompilationUnit unit) =>
    unit.directives.whereType<ExportDirective>().any(
      (directive) =>
          directive.uri.stringValue == _flutterServicesUri ||
          directive.configurations.any(
            (configuration) =>
                configuration.uri.stringValue == _flutterServicesUri,
          ),
    );

/// 채널 계약이 덮지 못하는 dart:ffi/JNIgen 계열 import를 관측한다. import URI는
/// analyzer가 확정한 문자열이므로 타입 추정 없이 파일 수준 근거로 쓸 수 있다.
bool _hasFfiInteropImport(CompilationUnit unit) =>
    unit.directives.whereType<ImportDirective>().any(
      (directive) =>
          directive.uri.stringValue?.startsWith('dart:ffi') == true ||
          directive.uri.stringValue?.startsWith('package:ffi/') == true ||
          directive.uri.stringValue?.startsWith('package:jni/') == true ||
          directive.uri.stringValue?.startsWith('package:jnigen/') == true,
    );

const _flutterChannelTypes = {
  'MethodChannel',
  'EventChannel',
  'BasicMessageChannel',
};
const _methodInvocationNames = {
  'invokeMethod',
  'invokeListMethod',
  'invokeMapMethod',
};
const _flutterServicesUri = 'package:flutter/services.dart';

/// bridge fact 값이 거부하는 제어 문자 패턴이다. 값마다 컴파일하지 않게
/// 상단에서 한 번 만든다.
final _controlCharacterPattern = RegExp(r'[\x00-\x1F\x7F-\x9F\u2028\u2029]');

void _rejectControlCharacters(String value) {
  if (value.trim().isEmpty || _controlCharacterPattern.hasMatch(value)) {
    throw const FormatException(
      'bridge facts cannot contain empty values or control characters',
    );
  }
}

typedef _BridgeName = ({String value, bool dynamic, String? channelPrefix});

/// 한 지점의 채널 변수 상태다(보조 채널과 MethodChannel 스코프의 사본).
typedef _ChannelState = ({
  List<Map<String, _BridgeName>> aux,
  List<Map<String, _BridgeName>> method,
});

/// persistence(`schema`) 사실도 bridge 사실과 같은 귀속 규칙을 쓰도록 공개한
/// 진입점이다 — 두 생산 표면의 `symbol.qualifiedName` 의미가 갈라지지 않게 한다.
Map<String, Object?>? enclosingFactSymbol(AstNode node) =>
    _enclosingSymbol(node);

/// 교환 문서 값의 제어 문자·빈 값 거부 규칙을 schema 추출과 공유한다.
void rejectFactControlCharacters(String value) =>
    _rejectControlCharacters(value);
