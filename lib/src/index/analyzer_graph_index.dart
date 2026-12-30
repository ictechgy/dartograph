import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:analyzer/dart/analysis/analysis_context.dart';
import 'package:analyzer/dart/analysis/analysis_context_collection.dart';
import 'package:analyzer/dart/analysis/context_root.dart';
import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:path/path.dart' as p;
import 'package:crypto/crypto.dart';
import 'package:yaml/yaml.dart';

import '../core/config_source.dart';
import '../core/code_graph.dart';
import '../core/fact_cache.dart';
import '../core/graph_edge.dart';
import '../core/graph_node.dart';
import '../core/path_glob.dart';
import '../core/retention_reason.dart';
import '../core/test_source.dart';
import '../core/token_segment.dart';
import '../core/tool_info.dart';
import 'analysis_options_includes.dart';
import 'analyzer_identity.dart';
import 'bounded_resource_provider.dart';
import '../core/generated_files.dart';
import 'dart_sdk_locator.dart';
import 'incremental_cache.dart';
import 'project_configuration.dart';
import 'project_files.dart';

export 'dart_sdk_locator.dart' show DartSdkNotFoundException;
export 'project_configuration.dart' show ProjectConfigurationException;
export 'project_files.dart'
    show
        LinkedDirectoryVisits,
        PackageRootNotFoundException,
        canonicalPackageRoot,
        isPathWithinRoot,
        skippedLinkedDirectoriesLimitation,
        unreadableDirectoriesLimitation;

/// 공개 analyzer가 한 실행에서 조건부 구성 하나만 해석한다는 한계다.
enum AnalyzerLimitation {
  /// 조건부 import/export의 선택된 구성만 그래프에 들어간다.
  conditionalConfiguration,

  /// 생성 선언을 보수적으로 모두 보존 루트로 사용한다.
  generatedCodeRetention,

  /// 테스트와 `visibleForTesting` 선언을 보수적으로 보존한다.
  testCodeRetention,

  /// 플러그인 클래스 이름이 여러 선언과 일치해 모두 보존했다.
  ambiguousPluginEntryPoint,

  /// pubspec의 플러그인 클래스와 일치하는 선언을 찾지 못했다.
  unresolvedPluginEntryPoint,
}

/// analyzer 타입을 노출하지 않는 index 결과다.
final class AnalyzerGraphResult {
  /// 완성된 그래프와 적용된 분석 한계를 보존한다.
  const AnalyzerGraphResult({
    required this.graph,
    required this.limitations,
    this.limitationDetails = const [],
    this.retentionRoots = const {},
    this.configuredRoots = const {},
    this.packageName,
    this.declaredDependencies = const [],
    this.declaredDevDependencies = const [],
    this.declaredDependencyOverrides = const [],
    this.packageImports = const {},
    this.complexity = const {},
    this.tokenSegments = const [],
    this.includeGlobs = const [],
    this.excludeGlobs = const [],
    this.metricsDistanceThreshold,
    this.metricsComplexityThreshold,
    this.workspacePackages = const [],
    this.packageLimitationDetails = const {},
  });

  /// resolved unit에서 얻은 선언과 관계다.
  final CodeGraph graph;

  /// 결과 해석 시 항상 알려야 하는 analyzer 한계다.
  final List<AnalyzerLimitation> limitations;

  /// 프로젝트에서 실제로 센, 에이전트 응답용 분석 한계다.
  final List<String> limitationDetails;

  /// analyzer와 manifest에서 확인한 명시적 보존 루트다.
  final Map<String, RetentionReason> retentionRoots;

  /// [retentionRoots] 가운데 `dartograph.yaml`의 `retained_names`·`retained_files`가
  /// 보존하는 것이다.
  ///
  /// 재정의·`toJson()`처럼 조건부로 켜는 사유가 먼저 있던 루트도 든다. 그 사유는
  /// 다른 한계(`json-protocol-callers:`)의 근거라 덮지 않고, 설정이 보존을
  /// 명시했다는 사실을 여기에 따로 남긴다.
  final Set<String> configuredRoots;

  /// pubspec의 패키지 이름이다. pubspec 부재·파싱 불가면 null이다.
  final String? packageName;

  /// pubspec `dependencies` 섹션의 선언 패키지 이름이다(정렬).
  final List<String> declaredDependencies;

  /// pubspec `dev_dependencies` 섹션의 선언 패키지 이름이다(정렬).
  final List<String> declaredDevDependencies;

  /// pubspec `dependency_overrides` 섹션의 선언 패키지 이름이다(정렬).
  final List<String> declaredDependencyOverrides;

  /// 분석 대상 소스가 import/export 지시문으로 참조한 `package:` 이름 → 그
  /// 이름을 참조하는 소스 ID(`project:…`) 목록(각 목록 정렬). 미해결 지시문도
  /// 선언된 URI 기준으로 센다 — 미해결을 건너뛰면 미선언 의존 신호가 사라진다.
  final Map<String, List<String>> packageImports;

  /// 본문이 있는 실행 선언의 순환 복잡도다(선언 ID → 점수).
  ///
  /// 점수 의미는 `_ComplexityVisitor` 문서를 따른다. 본문 없는 선언
  /// (abstract·external·시그니처)은 키가 없다.
  final Map<String, int> complexity;

  /// `dup` 중복 탐지의 입력이 되는 정규화 토큰 세그먼트다.
  ///
  /// 생성 파일([generatedDartSuffixes])의 세그먼트는 비교 대상에서 빠진다 —
  /// 기계 산출물의 반복은 검토 신호가 아니다. 색인기가
  /// `includeTokenSegments: true`로 만들어졌을 때만 채워지고, 아니면 비어 있다.
  final List<TokenSegment> tokenSegments;

  /// `dartograph.yaml`의 `include` glob이다. 비어 있으면 모든 소스가 범위다.
  ///
  /// 발견 보고 범위만 좁힌다 — 그래프·의존 관측은 그대로다. 매칭은 소스 ID의
  /// 스킴(`project:`·`package:`)을 뗀 경로에 [PathGlob] 문법을 적용한다.
  final List<String> includeGlobs;

  /// `dartograph.yaml`의 `exclude` glob이다. [includeGlobs]보다 뒤에 적용한다.
  final List<String> excludeGlobs;

  /// `dartograph.yaml` `thresholds.distance`다 — `metrics --strict`의
  /// |D'| 허용치를 바꾼다(기본 0.3). 미설정이면 null이다.
  final double? metricsDistanceThreshold;

  /// `dartograph.yaml` `thresholds.complexity`다 — `metrics --strict`가
  /// 실패로 바꾸는 최대 순환 복잡도다. 미설정이면 null이다.
  final int? metricsComplexityThreshold;

  /// `--workspace` 집계로 함께 분석된 워크스페이스 멤버의 매니페스트 사실
  /// 목록이다(경로 정렬). 집계하지 않은 분석에서는 비어 있다.
  final List<WorkspacePackage> workspacePackages;

  /// 패키지에 매인 [limitationDetails] 문장(`public-libraries:`)을 dead finding에
  /// 붙일 범위다.
  ///
  /// 키는 스캔 루트 기준 패키지 경로(스캔 루트 패키지는 '', `--workspace` 멤버는
  /// `pkgs/a`)이고 분석한 패키지가 모두 있다. 값은 source가 그 패키지에 든 finding에
  /// 붙일 문장이다(없으면 빈 목록). 한 멤버의 문장은 그 멤버와, 그 멤버가 닿는
  /// 패키지(선언한 `dependencies` 또는 그 멤버 `lib/` 파일의 `package:`
  /// import·export를 따라 전이적으로)의 목록에 든다. 그 멤버의 공개 라이브러리가
  /// 쓰는 코드는 그 패키지들에 있을 수 있어서다. 스캔 루트 패키지의 문장은 모든
  /// 목록에 든다(`origin/main`처럼 모든 finding에 붙는다). 전체 문장은
  /// [limitationDetails]에도 그대로 있다.
  final Map<String, List<String>> packageLimitationDetails;

  /// [limitationDetails] 끝에 [detail] 하나만 더하고 나머지 필드는 그대로 둔
  /// 복사본이다.
  ///
  /// 결과를 호출부에서 손으로 복사하면 필드가 추가될 때 한 곳이 빠져 결과가
  /// 조용히 바뀐다 — 증분 캐시 쓰기 실패 분기가 [workspacePackages]를 잃어
  /// `deps --workspace`가 거짓 발견을 낸 사례다. 복사를 필드 선언 옆에 두어
  /// 필드 목록과 함께 고치게 한다([_copy]).
  AnalyzerGraphResult withAddedLimitationDetail(String detail) =>
      _copy(limitationDetails: [...limitationDetails, detail]);

  /// [tokenSegments]만 비운 복사본이다.
  ///
  /// 토큰을 요청하지 않은 색인이 돌려준다. 해석하며 뽑은 토큰은 캐시에만 두고
  /// 결과에는 싣지 않아, 캐시를 읽은 실행과 해석한 실행의 결과가 같다.
  AnalyzerGraphResult _withoutTokenSegments() => _copy(tokenSegments: const []);

  /// 준 필드만 바꾼 복사본이다. 필드를 더하면 여기도 함께 고친다.
  AnalyzerGraphResult _copy({
    List<String>? limitationDetails,
    List<TokenSegment>? tokenSegments,
  }) => AnalyzerGraphResult(
    graph: graph,
    limitations: limitations,
    limitationDetails: limitationDetails ?? this.limitationDetails,
    retentionRoots: retentionRoots,
    configuredRoots: configuredRoots,
    packageName: packageName,
    declaredDependencies: declaredDependencies,
    declaredDevDependencies: declaredDevDependencies,
    declaredDependencyOverrides: declaredDependencyOverrides,
    packageImports: packageImports,
    complexity: complexity,
    tokenSegments: tokenSegments ?? this.tokenSegments,
    includeGlobs: includeGlobs,
    excludeGlobs: excludeGlobs,
    metricsDistanceThreshold: metricsDistanceThreshold,
    metricsComplexityThreshold: metricsComplexityThreshold,
    workspacePackages: workspacePackages,
    packageLimitationDetails: packageLimitationDetails,
  );
}

/// 색인 전후 내용 비교와 준비된 두 checkout의 변경 파일 귀속에 쓰는 입력 캡처다.
/// 해시 범위는 기존 캐시 입력 열거와 같으며 런타임·외부 시스템의 신선도는 보장하지 않는다.
final class AnalysisInputCapture {
  /// 내용 지문과 프로젝트 파일별 지문을 보존한다.
  const AnalysisInputCapture({
    required this.contentHash,
    required this.projectFiles,
    this.projectLinks = const {},
    this.externalHash = '',
  });

  /// SDK·해석 입력 파일 경로/내용과, 열거가 따라간 경로 대응(심볼릭 링크와
  /// package config의 패키지 루트가 실제로 가리키는 곳)을 포함하는 지문이다
  /// (mtime 라벨이 아니다).
  final String contentHash;

  /// 프로젝트 안 Dart·설정 파일의 상대 경로와 내용 지문이다.
  final Map<String, String> projectFiles;

  /// 프로젝트 안에서 다른 곳을 가리키는 경로(심볼릭 링크, package config가 패키지
  /// 루트로 쓰는 링크 경로)의 상대 경로와 대상 지문이다. 대상만 바뀐 링크는 파일
  /// 목록과 내용이 같아도 `package:`·상대 import가 묶이는 선언을 바꾼다.
  final Map<String, String> projectLinks;

  /// 프로젝트 밖 분석 입력(로컬 경로 의존의 파일, 프로젝트 밖 경로의 대응)의
  /// 지문이다. 두 캡처에서 다르면 그 차이는 [projectFiles]·[projectLinks]에 없다.
  /// 실행마다 바뀌는 package config(생성 시각)는 넣지 않는다.
  final String externalHash;
}

/// 캐시와 같은 정규 파일·크기 경계를 적용하여 분석 입력 내용을 캡처한다.
///
/// 루트가 없거나 디렉터리가 아니면 [PackageRootNotFoundException]이다(`impact`는
/// 색인보다 이 캡처를 먼저 한다).
Future<AnalysisInputCapture> captureAnalysisInputs(String rootPath) async {
  final root = canonicalPackageRoot(rootPath);
  final mappings = <_PathMapping>[];
  final files = await _analysisInputFiles(root, pathMappings: mappings);
  final values = <String>[];
  final external = <String>[];
  final projectFiles = <String, String>{};
  for (final file in files) {
    final relative = p.posix.joinAll(
      p.relative(file.path, from: root).split(p.separator),
    );
    final hash = fileContentHash(file);
    values.add('$relative\u0000$hash');
    if (!isPathWithinRoot(file.path, root)) {
      if (p.basename(file.path) != 'package_config.json') {
        external.add('$relative\u0000$hash');
      }
    } else if (!relative.startsWith('.dart_tool/')) {
      projectFiles[relative] = hash;
    }
  }
  // 경로 대응도 입력이다. 프로젝트 안 경로의 대응은 경로별로, 밖은 한 지문으로
  // 남긴다. `.dart_tool/` 아래 경로의 대응도 경로별로 남긴다 — 위에서 뺀 것은
  // 실행마다 바뀌는 생성 파일의 **바이트**고, `dep: {path: .dart_tool/dep}`의
  // 링크가 어디를 가리키는지는 `package:dep/…`가 묶이는 파일을 정하는 입력이다.
  final lines = _mappingLines(root, mappings);
  values
    ..add('\u0000path-mappings')
    ..addAll(lines.map((line) => line.text));
  final linkTargets = <String, List<String>>{};
  for (final line in lines) {
    if (line.inside) {
      (linkTargets[line.path] ??= []).add(line.text);
    } else {
      external.add(line.text);
    }
  }
  String digest(Iterable<String> parts) =>
      'sha256:${sha256.convert(utf8.encode(parts.join('\u0000')))}';
  return AnalysisInputCapture(
    contentHash: digest([Platform.version, ...values]),
    projectFiles: Map.unmodifiable(projectFiles),
    projectLinks: Map.unmodifiable({
      for (final MapEntry(:key, :value) in linkTargets.entries)
        key: digest(value),
    }),
    externalHash: digest(external),
  );
}

/// `--workspace` 집계에서 분석된 워크스페이스 멤버 패키지의 매니페스트 사실이다.
final class WorkspacePackage {
  /// 멤버 매니페스트 사실을 보존한다.
  const WorkspacePackage({
    required this.path,
    required this.name,
    this.dependencies = const [],
    this.devDependencies = const [],
    this.dependencyOverrides = const [],
  });

  /// 스캔 루트 기준 posix 상대 경로다(예: `pkgs/pkg_a`).
  final String path;

  /// 멤버 pubspec의 패키지 이름이다.
  final String name;

  /// 멤버 pubspec `dependencies` 섹션의 선언 패키지 이름이다(정렬).
  final List<String> dependencies;

  /// 멤버 pubspec `dev_dependencies` 섹션의 선언 패키지 이름이다(정렬).
  final List<String> devDependencies;

  /// 멤버 pubspec `dependency_overrides` 섹션의 선언 패키지 이름이다(정렬).
  final List<String> dependencyOverrides;
}

/// analyzer 14.3.0 resolved unit을 안정적인 core 그래프로 바꾼다.
final class AnalyzerGraphIndex {
  /// 기본 프로젝트 캐시 또는 테스트가 주입한 [cache]를 사용한다.
  ///
  /// [incremental]이 주어지면 파일 단위 사실 캐시를 쓰는 증분 경로를 탄다. 이때는
  /// 전체 결과 캐시를 읽지도 쓰지도 않는다 — 입력 해시를 두 번 계산하지 않고,
  /// 사실 캐시가 같은 역할을 더 좁은 단위로 한다.
  ///
  /// [incrementalInUserCache]가 true이면 같은 증분 경로를 타되, 사실 캐시
  /// 디렉터리를 색인하는 canonical root마다 분석 대상 밖 사용자 캐시에서 고른다
  /// ([defaultIncrementalCacheDirectory]). 위치를 정하지 못하면 캐시 없이 전체
  /// 해석하고 그 사실을 limitation으로 남긴다. [incremental]과 함께 주면
  /// [ArgumentError]다 — 두 값은 서로 다른 캐시 위치를 고른다.
  ///
  /// [userCacheEnvironment]는 사용자 캐시 위치(전체 결과 캐시와 위의 사실 캐시)를
  /// 고를 때 읽는 환경 변수다. null이면 프로세스 환경이다. 테스트가 실제 사용자
  /// 캐시를 건드리지 않게 주입한다.
  ///
  /// [aggregateWorkspace]가 true이면 스캔 루트의 pubspec `workspace:` 멤버를
  /// 하나의 그래프로 함께 색인한다. 멤버의 표준 소스 디렉터리가 분석 대상에
  /// 포함되고, 각 멤버의 `lib/<name>.dart`가 대표 라이브러리로 공개 API 보존
  /// 근거를 제공한다. 루트가 pub workspace를 선언하지 않으면
  /// [FormatException]이다.
  ///
  /// [includeTokenSegments]가 true일 때만 결과의
  /// [AnalyzerGraphResult.tokenSegments]를 채운다. 그 토큰은 `dup`만 쓰고 사실
  /// 캐시 크기의 약 30%라, 두 캐시 모두 토큰을 따로 저장하고 이 값이 true인
  /// 색인만 읽는다. false여도 해석한 파일의 토큰은 뽑아 캐시에 둔다 — 다음 `dup`이
  /// 그 파일을 다시 해석하지 않게 한다.
  ///
  /// [analyzerIdentity]는 캐시 키에 섞는 analyzer 패키지 신원이다. null이면 이
  /// 프로세스가 링크한 analyzer에서 읽는다([analyzerPackageIdentity]). 다른 analyzer로
  /// 만든 캐시를 재사용하지 않는지 확인하는 테스트 주입점이다.
  AnalyzerGraphIndex({
    FactCache? cache,
    IncrementalCache? incremental,
    bool incrementalInUserCache = false,
    Map<String, String>? userCacheEnvironment,
    bool aggregateWorkspace = false,
    bool includeTokenSegments = false,
    String? analyzerIdentity,
  }) : _cache = cache,
       _incremental = incremental,
       _incrementalInUserCache = incrementalInUserCache,
       _userCacheEnvironment = userCacheEnvironment,
       _aggregateWorkspace = aggregateWorkspace,
       _includeTokenSegments = includeTokenSegments,
       _analyzerIdentity = analyzerIdentity {
    if (incremental != null && incrementalInUserCache) {
      throw ArgumentError(
        'incremental and incrementalInUserCache choose different fact cache '
        'locations; pass only one',
      );
    }
  }

  final FactCache? _cache;
  final IncrementalCache? _incremental;
  final bool _incrementalInUserCache;
  final Map<String, String>? _userCacheEnvironment;
  final bool _aggregateWorkspace;
  final bool _includeTokenSegments;
  final String? _analyzerIdentity;

  /// [rootPath] 아래 분석 대상과 제외된 생성 파일을 함께 색인한다.
  ///
  /// 루트가 없거나 디렉터리가 아니면 [PackageRootNotFoundException]이다.
  Future<AnalyzerGraphResult> index(String rootPath) async {
    final root = canonicalPackageRoot(rootPath);
    // SDK는 캐시보다 먼저 찾는다. 찾지 못하면 캐시 유무와 상관없이 같은 실패다 —
    // 데워진 캐시가 SDK 부재를 가리면 같은 입력이 실행마다 다르게 끝난다(#160).
    final sdk = _analyzerSdk(_analyzerIdentity ?? _processAnalyzerIdentity);
    final sourcePackages = _readSourcePackages(root);
    // 사용자 캐시의 사실 디렉터리는 canonical root마다 고른다. compare처럼 한
    // 색인기로 두 루트를 색인해도 서로의 사실 파일을 덮어쓰지 않는다.
    final incremental =
        _incremental ??
        (_incrementalInUserCache ? _userIncrementalCache(root) : null);
    final cache = _incremental != null || _incrementalInUserCache
        ? null
        : _cache ?? _defaultFactCache(root, _userCacheEnvironment);
    // 루트 밖을 가리키는 링크도 분석 입력으로 따라간다 — 그 사실을 결과
    // limitation에 남겨 저장소가 경계 밖 파일을 읽게 한 것이 출력에 드러난다.
    final linkEscapes = <String>{};
    final initialCacheKey = cache == null
        ? null
        : await _tryAnalysisCacheKey(
            root,
            sdk.identity,
            linkEscapes,
            _aggregateWorkspace,
          );
    if (cache == null) {
      // 캐시 키를 계산하지 않는 경로(무캐시·증분)는 키 열거가 analyzer보다 먼저
      // 돌지 않는다. 여기서 열거해 탈출 링크를 기록하고 비정규 입력을 거부한다.
      await _scanAnalysisInputs(root, linkEscapes);
    }
    if (cache != null && initialCacheKey != null) {
      final cached = await _readCachedAnalysis(
        cache,
        initialCacheKey,
        includeTokenSegments: _includeTokenSegments,
      );
      if (cached != null &&
          await _tryAnalysisCacheKey(
                root,
                sdk.identity,
                null,
                _aggregateWorkspace,
              ) ==
              initialCacheKey) {
        return cached;
      }
    }
    final collection = await _openCollection(root, sdk.path);
    try {
      final result = await _analyze(
        root,
        collection,
        sourcePackages,
        incremental: incremental,
        linkEscapes: linkEscapes,
        sdkIdentity: sdk.identity,
        sdkVersion: sdk.version,
      );
      // 키가 열거하지 않는 파일을 읽은 결과는 쓰지 않는다 — 그 파일이 바뀌어도
      // 같은 키라 낡은 판정이 한계 없이 재사용된다.
      final cacheable = !result.limitationDetails.any(
        (detail) => detail.startsWith(uncachedInputsLimitationPrefix),
      );
      if (cache != null &&
          cacheable &&
          initialCacheKey != null &&
          await _tryAnalysisCacheKey(
                root,
                sdk.identity,
                null,
                _aggregateWorkspace,
              ) ==
              initialCacheKey) {
        await _writeCachedAnalysis(cache, initialCacheKey, result);
      }
      return _includeTokenSegments ? result : result._withoutTokenSegments();
    } finally {
      await collection.dispose();
    }
  }

  /// [root]의 사용자 캐시 사실 캐시다. 위치를 정하지 못하면 null이다.
  IncrementalCache? _userIncrementalCache(String root) {
    final directory = defaultIncrementalCacheDirectory(
      root,
      aggregateWorkspace: _aggregateWorkspace,
      environment: _userCacheEnvironment,
    );
    return directory == null ? null : IncrementalCache(directory.path);
  }

  /// 분석 대상 파일의 사실을 모아 그래프를 조립한다.
  ///
  /// 증분 캐시([incremental])가 없으면 모든 대상을 해석한다(기존 경로). 있으면
  /// 파일 키를 비교해 바뀐 파일과 역방향 import 폐쇄만 다시 해석하고 나머지는
  /// 캐시된 사실을 쓴다. 두 경로가 같은 조립 함수를 지나므로 같은 사실에서 같은
  /// 산출물이 나온다.
  Future<AnalyzerGraphResult> _analyze(
    String root,
    AnalysisContextCollection collection,
    List<Directory> sourcePackages, {
    required IncrementalCache? incremental,
    required String sdkIdentity,
    required String sdkVersion,
    Set<String>? linkEscapes,
  }) async {
    final pubspecContent = _readPubspec(root);
    final workspace = _aggregateWorkspace
        ? _resolveWorkspace(root, pubspecContent)
        : null;
    final memberAbsPaths = [
      for (final member in workspace?.members ?? const <_WorkspaceMember>[])
        member.absPath,
    ];
    // 보존 판정의 멤버 접두사 매칭은 긴 경로 먼저다 — 중첩 멤버
    // (pkgs/a 안의 pkgs/a/b)에서 짧은 접두사가 먼저 잡히면 안쪽 멤버의
    // 소스가 바깥 멤버 기준 상대 경로로 잘못 정규화된다.
    final memberRelPaths = [
      for (final member in workspace?.members ?? const <_WorkspaceMember>[])
        member.relPath,
    ]..sort((a, b) => b.length - a.length);
    final linkedDirectories = LinkedDirectoryVisits();
    final optionsExcluded = <String>{};
    final unitPaths = _dartFilesUnder(
      root,
      collection,
      sourcePackages,
      memberAbsPaths,
      workspace?.skippedAbsPaths ?? const [],
      linkedDirectories,
      optionsExcluded: optionsExcluded,
    );
    final optionsExcludedFiles = [
      for (final path in optionsExcluded)
        p.posix.joinAll(p.relative(path, from: root).split(p.separator)),
    ]..sort();
    final skippedLinkedDirectories = linkedDirectories.skipped.length;
    final unreadableDirectories = linkedDirectories.unreadable.length;
    final entryPoints = _readEntryPoints(root);
    final scope = _readScopeConfig(root);
    // pubspec 이름 검증은 두 경로가 같은 시점에 실패하도록 해석 전에 한다
    // (잘못된 이름은 조립 단계의 FormatException, 종료 코드 2다).
    final entryLibraryPaths = _entryLibraryPaths(
      root,
      pubspecContent,
      workspace?.members ?? const [],
    );
    final keyCoverage = await _keyCoverage(root);
    if (incremental == null) {
      final unitPathSet = {for (final path in unitPaths) p.normalize(path)};
      final facts = <String, _UnitFacts>{};
      final sources = <String>[];
      for (final path in unitPaths) {
        final extracted = await _resolveUnitFacts(
          root: root,
          collection: collection,
          path: path,
          entryPoints: entryPoints,
          entryLibraryPaths: entryLibraryPaths,
          memberRelPaths: memberRelPaths,
          unitPaths: unitPathSet,
          keyCoverage: keyCoverage,
        );
        if (extracted == null) continue;
        facts[extracted.source] = extracted;
        sources.add(extracted.source);
      }
      final result = _assembleResult(
        root: root,
        sources: sources,
        facts: facts,
        entryPoints: entryPoints,
        pubspecContent: pubspecContent,
        scope: scope,
        linkEscapes: linkEscapes,
        skippedLinkedDirectories: skippedLinkedDirectories,
        unreadableDirectories: unreadableDirectories,
        workspace: workspace,
        sdkVersion: sdkVersion,
        optionsExcludedFiles: optionsExcludedFiles,
        unresolvedFiles: _unresolvedFiles(unitPaths, root, facts),
      );
      // 사용자 캐시 증분을 요청했는데 위치를 정하지 못한 경우다. 결과는 완전하지만
      // 사실 캐시를 쓰지 못했다는 점을 조용히 넘기지 않는다.
      return _incrementalInUserCache
          ? result.withAddedLimitationDetail(_userCacheUnavailableDetail)
          : result;
    }
    return _analyzeIncrementally(
      root: root,
      collection: collection,
      unitPaths: unitPaths,
      keyCoverage: keyCoverage,
      entryPoints: entryPoints,
      pubspecContent: pubspecContent,
      entryLibraryPaths: entryLibraryPaths,
      memberRelPaths: memberRelPaths,
      incremental: incremental,
      scope: scope,
      linkEscapes: linkEscapes,
      skippedLinkedDirectories: skippedLinkedDirectories,
      unreadableDirectories: unreadableDirectories,
      sdkIdentity: sdkIdentity,
      sdkVersion: sdkVersion,
      optionsExcludedFiles: optionsExcludedFiles,
      workspace: workspace,
    );
  }

  /// 바뀐 파일과 그 역방향 import 폐쇄만 다시 해석하는 경로다.
  ///
  /// 캐시는 최적화지 계약이 아니다 — 손상·부재·스키마 불일치·쓰기 실패는 전체
  /// 해석으로 폴백하고 분석은 정상 수행한다(`doc/DECISION-incremental.md` 5절).
  Future<AnalyzerGraphResult> _analyzeIncrementally({
    required String root,
    required AnalysisContextCollection collection,
    required List<String> unitPaths,
    required _KeyCoverage keyCoverage,
    required Set<String>? entryPoints,
    required String? pubspecContent,
    required Set<String> entryLibraryPaths,
    required List<String> memberRelPaths,
    required IncrementalCache incremental,
    required _ScopeConfig scope,
    required _WorkspaceSpec? workspace,
    required int skippedLinkedDirectories,
    required int unreadableDirectories,
    required String sdkIdentity,
    required String sdkVersion,
    required List<String> optionsExcludedFiles,
    Set<String>? linkEscapes,
  }) async {
    final sourcesOf = <String, String>{
      for (final path in unitPaths) path: ?_relativeSourcePath(path, root),
    };
    final unitPathSet = {for (final path in unitPaths) p.normalize(path)};
    final inputs = await _incrementalInputs(
      root,
      sourcesOf.values.toSet(),
      linkEscapes: linkEscapes,
      aggregateWorkspace: _aggregateWorkspace,
    );
    final resolutionKey = IncrementalCache.resolutionKey(
      toolVersion: toolVersion,
      sdkVersion: sdkIdentity,
      configFingerprint: inputs.configFingerprint,
    );
    final currentKeys = <String, String>{
      for (final entry in inputs.unitHashes.entries)
        entry.key: IncrementalCache.keyFor(
          resolutionKey: resolutionKey,
          contentHash: entry.value,
        ),
    };
    final cached = await incremental.load();
    // dup 전용 토큰 사실은 그것을 쓰는 색인만 읽는다. 다른 명령은 토큰 파일을
    // 열지도 디코드하지도 않는다.
    final cachedTokens = _includeTokenSegments
        ? await incremental.loadTokens()
        : const <String, CachedFacts>{};
    // 이전 실행의 의존 표로 역방향 폐쇄를 만든다. 캐시에만 있는 파일(삭제)도
    // 그 파일에 의존하던 라이브러리를 무효화해야 하므로 캐시 전체를 본다.
    // 사실 본문 파싱은 폐쇄가 정해진 뒤 재사용할 파일에만 한다 — 폐쇄에 걸려
    // 다시 해석될 파일의 사실을 미리 파싱하던 낭비를 없앤다.
    final reverseImports = <String, Set<String>>{};
    final cachedLibraries = <String, String>{};
    // 링크 별칭으로 읽힌 라이브러리의 실제 경로다(논리 경로 → 실제 경로).
    final realLibraries = <String, String>{};
    for (final entry in cached.entries) {
      final library = entry.value.facts['librarySource'];
      if (library is! String) continue;
      cachedLibraries[entry.key] = library;
      final real = entry.value.facts['libraryRealSource'];
      if (real is String) realLibraries[library] = real;
      final dependencies = entry.value.facts['dependencies'];
      if (dependencies is! List) continue;
      for (final dependency in dependencies) {
        if (dependency is String) {
          reverseImports.putIfAbsent(dependency, () => <String>{}).add(library);
        }
      }
    }
    // 같은 파일을 다른 링크 별칭으로 import한 쪽은 그 파일의 실제 경로로 의존을
    // 적는다([_libraryDependencies]). 별칭 경로로 열거된 라이브러리가 낡으면 실제
    // 경로로 의존한 쪽도 낡는다.
    for (final MapEntry(key: library, value: real) in realLibraries.entries) {
      final dependents = reverseImports[real];
      if (dependents != null) {
        reverseImports
            .putIfAbsent(library, () => <String>{})
            .addAll(dependents);
      }
    }
    // 1단계 — 캐시 키가 어긋난 파일(변경·신규)을 고른다. 재사용 후보의 사실
    // 파싱은 폐쇄를 아는 3단계까지 미룬다.
    final facts = <String, _UnitFacts>{};
    final resolved = <String>{};
    final reusedCandidates = <String>{};
    for (final path in unitPaths) {
      final source = sourcesOf[path];
      if (source == null) continue;
      final entry = cached[source];
      // 키가 열거하지 않는 파일을 읽은 유닛은 그 파일이 바뀌어도 키가 같다.
      // 매번 다시 해석하고, 역방향 폐쇄가 그 유닛에 의존하는 쪽도 무효화한다.
      final uncached = entry?.facts['uncachedInputs'];
      if (entry == null ||
          entry.key != currentKeys[source] ||
          (uncached is List && uncached.isNotEmpty)) {
        resolved.add(source);
      } else {
        reusedCandidates.add(source);
      }
    }
    // 2단계 — 바뀐 파일을 해석한다. 신규 파일의 라이브러리 소스도 이때 확보된다.
    for (final path in unitPaths) {
      final source = sourcesOf[path];
      if (source == null || !resolved.contains(source)) continue;
      final extracted = await _resolveUnitFacts(
        root: root,
        collection: collection,
        path: path,
        entryPoints: entryPoints,
        entryLibraryPaths: entryLibraryPaths,
        memberRelPaths: memberRelPaths,
        unitPaths: unitPathSet,
        keyCoverage: keyCoverage,
      );
      if (extracted != null) facts[extracted.source] = extracted;
    }
    final currentSources = sourcesOf.values.toSet();
    // 바뀐 라이브러리는 논리 경로와 실제 경로 둘 다로 찾는다 — `zz/base.dart`로
    // import한 쪽은 `a/base.dart`가 바뀐 것을 실제 경로로만 알아본다.
    final seeds = <String>{
      for (final source in resolved) ...[
        ?facts[source]?.librarySource,
        ?facts[source]?.libraryRealSource,
      ],
    };
    final removed = <String>[
      for (final entry in cachedLibraries.entries)
        if (!currentSources.contains(entry.key)) ...[
          entry.value,
          ?realLibraries[entry.value],
        ],
    ];
    final staleLibraries = IncrementalCache.reverseClosure([
      ...seeds,
      // 캐시에만 있는 파일이 사라진 경우다. 그 파일의 라이브러리를 다시 해석해야
      // 한다 — part 하나가 지워지면 라이브러리 전체의 선언 집합이 바뀐다.
      ...removed,
    ], reverseImports);
    // 3단계 — 폐쇄에 걸린 후보는 다시 해석하고, 남은 후보만 캐시 사실을
    // 파싱한다. 파싱이 실패한 항목은 그 파일만 다시 해석한다(손상 복구).
    for (final path in unitPaths) {
      final source = sourcesOf[path];
      if (source == null || resolved.contains(source)) continue;
      final library = cachedLibraries[source];
      if (library != null && staleLibraries.contains(library)) {
        final extracted = await _resolveUnitFacts(
          root: root,
          collection: collection,
          path: path,
          entryPoints: entryPoints,
          entryLibraryPaths: entryLibraryPaths,
          memberRelPaths: memberRelPaths,
          unitPaths: unitPathSet,
          keyCoverage: keyCoverage,
        );
        if (extracted == null) continue;
        facts[extracted.source] = extracted;
        resolved.add(source);
        continue;
      }
      // 토큰을 쓰는 색인은 토큰도 재사용할 수 있어야 사실을 재사용한다. 토큰
      // 항목이 없거나 낡았거나 망가졌으면 아래에서 그 파일만 다시 해석한다 —
      // 토큰은 그 파일 내용만의 함수라 폐쇄까지 넓히지 않는다.
      final tokens = _includeTokenSegments
          ? _reusableUnitTokens(
              cachedTokens[source],
              currentKeys[source]!,
              source,
            )
          : const <TokenSegment>[];
      final parsed = tokens == null
          ? null
          : _UnitFacts.fromJson(cached[source]!.facts, tokenSegments: tokens);
      if (parsed != null) {
        facts[source] = parsed;
        continue;
      }
      final extracted = await _resolveUnitFacts(
        root: root,
        collection: collection,
        path: path,
        entryPoints: entryPoints,
        entryLibraryPaths: entryLibraryPaths,
        memberRelPaths: memberRelPaths,
        unitPaths: unitPathSet,
        keyCoverage: keyCoverage,
      );
      if (extracted != null) {
        facts[extracted.source] = extracted;
        resolved.add(source);
      }
    }
    final sources = <String>[
      for (final path in unitPaths) ?facts[sourcesOf[path]]?.source,
    ];
    var result = _assembleResult(
      root: root,
      sources: sources,
      facts: facts,
      entryPoints: entryPoints,
      pubspecContent: pubspecContent,
      scope: scope,
      linkEscapes: linkEscapes,
      skippedLinkedDirectories: skippedLinkedDirectories,
      unreadableDirectories: unreadableDirectories,
      workspace: workspace,
      sdkVersion: sdkVersion,
      optionsExcludedFiles: optionsExcludedFiles,
      unresolvedFiles: _unresolvedFiles(unitPaths, root, facts),
    );
    // 아래의 이른 반환(캐시 갱신 생략)보다 먼저 붙인다 — 버린 캐시 파일은
    // 갱신 여부와 무관하게 출력에 드러나야 한다.
    if (incremental.stats.cacheNotRead) {
      result = result.withAddedLimitationDetail(
        _cacheNotReadDetail('fact cache file', incremental.readLimit),
      );
    }
    if (incremental.stats.tokenCacheNotRead) {
      result = result.withAddedLimitationDetail(
        _cacheNotReadDetail('dup token cache file', incremental.readLimit),
      );
    }
    incremental.stats
      ..resolvedFiles = resolved.length
      ..reusedFiles = sources.length - resolved.length;
    // 캐시가 이미 현재 입력과 정확히 일치하면(전부 재사용, 추가·삭제 없음)
    // 다시 쓰지 않는다. 디스크의 캐시가 곧 이번 실행이 쓸 내용이다. 다시 쓰면
    // 3.5MB 인코딩·원자적 교체를 매 실행 지불한다(600파일 기준 41ms).
    final writeFacts = !_entriesAreCurrent(cached, resolved, currentSources);
    // 토큰 파일은 토큰을 읽은 색인이면 같은 기준으로 쓴다. 다른 색인은 이번 실행이
    // 모든 파일을 해석해 토큰을 다 가졌을 때만 쓴다 — 재사용한 파일의 토큰은 읽지
    // 않았으므로 일부만 쓰면 그 파일들의 토큰 항목을 잃는다. 남겨 둔 낡은 항목은
    // 다음 dup이 파일 키로 가려 그 파일만 다시 해석한다.
    final writeTokens = _includeTokenSegments
        ? !_entriesAreCurrent(cachedTokens, resolved, currentSources)
        : resolved.isNotEmpty && sources.every(resolved.contains);
    if (!writeFacts && !writeTokens) return result;
    final inputsUnchanged = await _incrementalInputsUnchanged(
      root,
      resolved,
      inputs,
    );
    if (!inputsUnchanged) {
      // 해석 중 입력이 바뀌었으면 낡은 키로 사실을 저장하지 않는다(기존 전체
      // 결과 캐시가 쓰기 전에 키를 다시 확인하는 것과 같은 이유).
      incremental.stats.cacheNotUpdated = true;
      return result;
    }
    final factsWritten =
        !writeFacts ||
        await incremental.store({
          for (final source in sources)
            source: CachedFacts(
              key: currentKeys[source]!,
              facts: facts[source]!.toJson(),
            ),
        });
    final tokensWritten =
        !writeTokens ||
        await incremental.storeTokens({
          for (final source in sources)
            source: CachedFacts(
              key: currentKeys[source]!,
              facts: _unitTokensJson(facts[source]!.tokenSegments),
            ),
        });
    final written = factsWritten && tokensWritten;
    if (!written) {
      incremental.stats.cacheNotUpdated = true;
      result = result.withAddedLimitationDetail(_cacheWriteFailureDetail);
    }
    return result;
  }
}

/// 캐시 키가 열거하지 않는 파일을 읽었다는 limitation의 접두사다.
///
/// 루트 밖 상대 import·part나 키가 가지치기하는 디렉터리(숨김·루트 `build`) 안의
/// 파일을 분석이 읽은 경우다. 그 결과는 전체 캐시에 쓰지 않고, 증분 실행은 그
/// 파일을 읽는 유닛을 매번 다시 해석한다. 경로는 싣지 않는다(루트 밖 경로를
/// 출력에 반향하지 않는다).
const uncachedInputsLimitationPrefix = 'cache-external-imports:';

/// 사실 캐시를 갱신하지 못했다는 limitation의 접두사다.
///
/// 디렉터리 경로를 넣지 않는다 — 출력에 사용자 경로를 반향하지 않는다는 기존
/// 경계를 따른다. MCP 세션 캐시처럼 limitation 접두사로 쓰기 실패를 감지하는
/// 소비자와 공유하므로 바꾸면 그쪽 감지도 함께 바뀐다. 분석 결과 자체는 완전하다.
const incrementalCacheWriteFailurePrefix = 'incremental-cache-write-failed:';

const _cacheWriteFailureDetail =
    '$incrementalCacheWriteFailurePrefix analysis is complete but the fact '
    'cache was not updated';

/// 사용자 캐시 증분이 사실 캐시 위치를 정하지 못했다는 limitation이다.
///
/// 사실 캐시를 갱신하지 못한 같은 상황이라 쓰기 실패와 접두사를 공유한다 —
/// 접두사로 쓰기 실패를 감지하는 소비자가 함께 다룬다. 원인과 해결 방향을 싣는다.
const _userCacheUnavailableDetail =
    '$incrementalCacheWriteFailurePrefix no per-user cache directory is '
    'available (HOME, or XDG_CACHE_HOME on Linux and LOCALAPPDATA on Windows, '
    'is unset or not absolute); analysis is complete but the fact cache was '
    'not updated';

/// 사실 캐시 파일을 열지 않고 버렸다는 limitation이다.
///
/// 쓰기 실패와 같이 경로를 넣지 않는다. 분석 결과는 전체 해석과 같다 — 버린
/// 캐시 대신 모든 파일을 다시 해석했다. 접두사는 MCP 세션 캐시의 쓰기 실패
/// 감지([incrementalCacheWriteFailurePrefix])와 겹치지 않는다. 상한 표기는
/// 분석 입력 상한 진단과 같은 형식이다. [cacheFile]은 버린 파일의 이름이다
/// (`fact cache file`, 또는 dup만 읽는 `dup token cache file`).
String _cacheNotReadDetail(String cacheFile, int readLimit) {
  const mebibyte = 1024 * 1024;
  final limit = readLimit % mebibyte == 0
      ? '${readLimit ~/ mebibyte} MiB'
      : '$readLimit-byte';
  return 'incremental-cache-not-read: the $cacheFile is a symbolic link, '
      'is not a regular file, or exceeds the $limit read limit; it was ignored '
      'and every file was resolved again';
}

/// 캐시 파일 하나가 이번 실행이 쓸 내용과 이미 같은지다.
///
/// 아무 파일도 다시 해석하지 않았고 항목 집합이 현재 분석 대상과 같으면 디스크의
/// 내용이 곧 쓸 내용이다(재사용한 항목은 모두 현재 파일 키와 맞았다).
bool _entriesAreCurrent(
  Map<String, CachedFacts> entries,
  Set<String> resolved,
  Set<String> currentSources,
) =>
    resolved.isEmpty &&
    entries.length == currentSources.length &&
    currentSources.every(entries.containsKey);

/// 유닛 하나의 토큰 사실 저장 형식이다(증분 캐시 토큰 파일의 항목).
Map<String, Object?> _unitTokensJson(List<TokenSegment> segments) => {
  'tokens': [
    for (final segment in segments) {'c': segment.codes, 'l': segment.lines},
  ],
};

/// 토큰 파일 항목 [entry]에서 재사용할 수 있는 [source] 파일의 토큰이다.
///
/// 항목이 없거나 파일 키가 [key]와 다르거나(내용·해석 입력이 바뀜) 형식이
/// 어긋나면 null이고, 호출자는 그 파일을 다시 해석한다. 항목은 source를 따로
/// 담지 않는다 — 토큰 파일의 키가 곧 루트 기준 경로다.
List<TokenSegment>? _reusableUnitTokens(
  CachedFacts? entry,
  String key,
  String source,
) {
  if (entry == null || entry.key != key) return null;
  return _tokenSegmentsFromJson(
    entry.facts['tokens'],
    (_) => 'project:$source',
  );
}

/// 토큰 세그먼트 목록을 복원한다. 형식이 어긋나면 null이다.
///
/// 코드와 행은 정수 목록이고 길이가 같아야 한다 — `dup`은 토큰 위치로 행을
/// 찾으므로 어긋난 항목을 그대로 쓰면 범위 밖 접근으로 실패한다. [sourceOf]는
/// 세그먼트 항목에서 `project:` source ID를 정하고, 정하지 못하면 null이다.
List<TokenSegment>? _tokenSegmentsFromJson(
  Object? value,
  String? Function(Map<Object?, Object?> segment) sourceOf,
) {
  if (value is! List) return null;
  final segments = <TokenSegment>[];
  for (final segment in value) {
    if (segment is! Map) return null;
    final source = sourceOf(segment);
    final codes = _intList(segment['c']);
    final lines = _intList(segment['l']);
    if (source == null ||
        codes == null ||
        lines == null ||
        codes.length != lines.length) {
      return null;
    }
    segments.add(TokenSegment(source: source, codes: codes, lines: lines));
  }
  return segments;
}

/// 정수만 담은 JSON 목록의 사본이다. 목록이 아니거나 정수 아닌 값이 있으면 null이다.
List<int>? _intList(Object? value) {
  if (value is! List) return null;
  final integers = <int>[];
  for (final item in value) {
    if (item is! int) return null;
    integers.add(item);
  }
  return integers;
}

/// [path]를 루트 기준 posix 상대 경로로 바꾼다. 루트 밖이면 null이다.
String? _relativeSourcePath(String path, String root) {
  final absolute = p.normalize(p.absolute(path));
  final base = p.normalize(p.absolute(root));
  if (!isPathWithinRoot(absolute, base)) return null;
  return p.posix.joinAll(p.relative(absolute, from: base).split(p.separator));
}

/// 루트의 pubspec 내용이다. 없으면 null이다(공개 API·플러그인 루트 없음).
///
/// 상한 초과·UTF-8 디코드 실패는 그 pubspec을 짚는 [ProjectConfigurationException]이다.
String? _readPubspec(String root) {
  final file = File(p.join(root, 'pubspec.yaml'));
  return file.existsSync()
      ? readProjectConfiguration(
          'pubspec.yaml',
          () => readConfigurationSync(file),
        )
      : null;
}

/// 루트와 집계된 워크스페이스 멤버의 대표 라이브러리(`lib/<패키지 이름>.dart`)
/// 루트 기준 상대 경로 집합이다.
///
/// pubspec이 없으면 그 패키지의 항목만 비어 있다. 이름이 없거나 패키지 이름
/// 규칙을 어기거나 YAML이 아니면 그 pubspec을 짚는
/// [ProjectConfigurationException]이다 — 기존 `_addPublicApiRoots`와 같은
/// 계약(종료 코드 2)을 유지해야 하고, 증분 경로도 해석 전에 같은 시점에
/// 실패해야 캐시가 그 실패를 가리지 않는다. 멤버의 `lib/<name>.dart`도 대표
/// 라이브러리로 공개 API 보존 근거를 제공해야 워크스페이스 안에서 쓰이지 않는
/// 멤버 공개 API가 미도달로 오인되지 않는다.
Set<String> _entryLibraryPaths(
  String root,
  String? pubspecContent,
  List<_WorkspaceMember> members,
) {
  final paths = <String>{};
  // [pubspecName]은 오류가 짚을 루트 상대 pubspec 이름이다.
  void addEntry(
    String packageRoot,
    String? packagePubspec,
    String pubspecName,
  ) {
    if (packagePubspec == null) return;
    final packageName = readProjectConfiguration(pubspecName, () {
      final document = loadYaml(packagePubspec);
      final name = document is YamlMap ? document['name'] : null;
      if (name is! String ||
          !RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$').hasMatch(name)) {
        throw const FormatException('name must be a valid package name');
      }
      return name;
    });
    final relative = _relativeSourcePath(
      p.join(packageRoot, 'lib', '$packageName.dart'),
      root,
    );
    if (relative != null) paths.add(relative);
  }

  addEntry(root, pubspecContent, 'pubspec.yaml');
  for (final member in members) {
    addEntry(
      member.absPath,
      member.pubspecContent,
      p.posix.join(member.relPath, 'pubspec.yaml'),
    );
  }
  return paths;
}

/// resolved unit 하나에서 그 파일에 국한된 사실을 뽑는다.
///
/// 사실 하나하나가 그 파일의 내용과 그 파일이 의존하는 입력(import/export/part
/// 대상·SDK·설정·도구 버전)의 함수다. 그래서 키가 바뀐 파일과 그 파일을
/// import/export하는 폐쇄만 다시 해석하면 나머지는 재사용할 수 있다
/// (`doc/DECISION-incremental.md` 2·4절).
///
/// 해석되지 않은 대상은 null이다(기존 경로와 같이 그 파일을 그래프에서 뺀다).
Future<_UnitFacts?> _resolveUnitFacts({
  required String root,
  required AnalysisContextCollection collection,
  required String path,
  required Set<String>? entryPoints,
  required Set<String> entryLibraryPaths,
  required List<String> memberRelPaths,
  required Set<String> unitPaths,
  required _KeyCoverage keyCoverage,
}) async {
  final resolved = await _resolvedUnit(collection, path);
  if (resolved is! ResolvedUnitResult) return null;
  final source = _relativeSourcePath(path, root);
  if (source == null) return null;
  final library = resolved.libraryElement;
  final nodes = CodeGraph();
  final roots = <String, RetentionReason>{};
  final mainEntrySources = <String>{};
  final complexity = <String, int>{};
  final declared = _DeclarationCollector(
    nodes,
    root,
    roots,
    entryPoints,
    mainEntrySources,
    complexity,
    memberRelPaths,
  );
  resolved.unit.accept(declared);
  final edges = <GraphEdge>[];
  final inheritedRoots = <String>{};
  resolved.unit.accept(
    _RelationshipCollector(edges, root, inheritedRoots: inheritedRoots),
  );
  final routeTables = <String>{};
  final routeUses = <String>[];
  resolved.unit.accept(_RouteCollector(routeTables, routeUses));
  final unresolved = _UnresolvedInvocationVisitor();
  resolved.unit.accept(unresolved);
  final dependencies = _libraryDependencies(
    root,
    library,
    resolved,
    unitPaths,
    keyCoverage,
  );
  return _UnitFacts(
    source: source,
    libraryId: _libraryId(library.uri, root),
    nodes: nodes.snapshot().nodes,
    edges: edges,
    roots: roots,
    inheritedRoots: inheritedRoots.toList()..sort(),
    classes: declared.classes.toList()..sort(),
    mainEntry: mainEntrySources.isNotEmpty,
    hasErrors: resolved.diagnostics.any(
      (error) => error.diagnosticCode.severity.name == 'ERROR',
    ),
    hasUnresolvedInvocations: unresolved.found,
    conditionalDirectives: resolved.unit.directives
        .where(
          (directive) => switch (directive) {
            ImportDirective() => directive.configurations.isNotEmpty,
            ExportDirective() => directive.configurations.isNotEmpty,
            _ => false,
          },
        )
        .length,
    conditionalSources: _unselectedConditionalSources(root, resolved),
    routeTables: routeTables.toList(),
    routeUses: routeUses,
    dependencies: dependencies.dependencies.toList()..sort(),
    uncachedInputs: dependencies.uncachedInputs.toList()..sort(),
    packageReferences: _packageReferences(resolved.unit),
    complexity: complexity,
    tokenSegments: _tokenSegments(
      resolved.unit,
      source,
      generated: _isGenerated(resolved.path),
    ),
    libraryFacts: _libraryFacts(root, library, entryLibraryPaths),
    librarySource: _relativeSourcePath(
      library.firstFragment.source.fullName,
      root,
    ),
    libraryRealSource: _realSourcePath(
      library.firstFragment.source.fullName,
      root,
      keyCoverage,
    ),
  );
}

/// [fullName]의 디렉터리 링크를 모두 푼 실제 자리의 루트 기준 상대 경로다.
///
/// 같은 디렉터리를 가리키는 링크가 둘이면(`lib/src/aa -> a`, `lib/src/zz -> a`)
/// 같은 파일이 여러 논리 경로로 읽힌다. 증분 무효화는 바뀐 파일과 그 파일을 읽은
/// 쪽을 경로로 잇기 때문에, 한쪽은 `a/base.dart`로 열거되고 다른 쪽은
/// `zz/base.dart`로 import하면 이어지지 않는다 — 실제 경로를 함께 적어 잇는다.
/// 파일 이름(마지막 구성 요소)은 풀지 않는다: 파일 링크는 그 경로로 열거되고 그
/// 경로로 내용이 해시된다.
///
/// 논리 경로와 같거나, 디렉터리를 풀 수 없거나(없는 디렉터리), 실제 자리가 루트
/// 밖이면 null이다. 링크의 대상이 바뀌면 경로 대응이 든 설정 지문이 바뀌어 모든
/// 유닛을 다시 해석하므로, 적어 둔 실제 경로가 낡은 채 쓰이지 않는다.
String? _realSourcePath(
  String fullName,
  String root,
  _KeyCoverage keyCoverage,
) {
  final path = p.normalize(p.absolute(fullName));
  final directory = keyCoverage.canonicalDirectory(p.dirname(path));
  final base = keyCoverage.canonicalDirectory(p.normalize(p.absolute(root)));
  if (directory == null || base == null) return null;
  final real = _relativeSourcePath(p.join(directory, p.basename(path)), base);
  return real == _relativeSourcePath(fullName, root) ? null : real;
}

/// 라이브러리가 의존하는 라이브러리의 **소스 경로** 집합이다.
///
/// 노드 ID는 package URI일 수 있어(패키지 설정 아래 해석된 라이브러리) 무효화
/// 단위로 쓰기에 부적합하다. 여기서는 `lib/` 기준 상대 경로로 통일해, 파일이
/// 바뀌었다는 사실과 라이브러리 의존 관계를 같은 이름 공간에서 비교한다.
///
/// 해석에 성공한 import/export와, 파일이 **선언한** 상대 경로 지시문(미해결
/// 포함), 라이브러리의 part를 함께 센다. 미해결 지시문을 세지 않으면 대상이
/// 나중에 생기거나 고쳐질 때 그 파일을 참조하는 쪽이 낡은 사실을 재사용한다 —
/// 지시문 문자열을 같은 규칙으로 정규화해 두면 파일이 나타나는 순간 역방향
/// 폐쇄가 참조하는 쪽을 무효화한다.
///
/// 루트 밖 대상(의존 패키지)은 의존으로 세지 않는다. 그 내용은 설정 지문이 덮는다 —
/// 덮지 못하는 파일은 키 밖 입력으로 센다([_KeyCoverage]).
({Set<String> dependencies, Set<String> uncachedInputs}) _libraryDependencies(
  String root,
  LibraryElement library,
  ResolvedUnitResult unit,
  Set<String> unitPaths,
  _KeyCoverage keyCoverage,
) {
  final dependencies = <String>{};
  final uncachedInputs = <String>{};
  // 분석 단위가 아닌 루트 안 라이브러리(`tool/barrel.dart`, analysis options가
  // 제외한 barrel)는 자기 사실이 없어 역방향 폐쇄가 그 파일에서 끊긴다. 그런
  // 라이브러리는 그 import·export를 이 유닛의 의존으로 펼친다 — leaf가 바뀌면
  // barrel을 거쳐 쓰는 유닛도 다시 해석된다.
  final visited = <LibraryElement>{library};
  final pending = <LibraryElement>[];
  void addFile(String fullName, {required bool fileScheme}) {
    final path = _relativeSourcePath(fullName, root);
    // 링크 별칭으로 읽은 파일은 실제 경로로도 의존을 적는다 — 그 파일이 다른
    // 경로로 열거돼 바뀌었을 때 역방향 폐쇄가 이 유닛에 닿는다.
    final real = _realSourcePath(fullName, root, keyCoverage);
    if (real != null) dependencies.add(real);
    if (path == null) {
      // 루트 밖 `file:` 파일은 캐시 키가 열거하지 않는다. package config가 가리키는
      // 의존 패키지의 `package:` 파일은 키가 그 라이브러리 디렉터리를 순회해 덮지만,
      // 순회가 건너뛰는 자리(`package:dep/.dart_tool/m.g.dart`)의 파일은 키에 없다 —
      // 루트 안 파일과 같이 열거 결과와 대조한다.
      if (fileScheme || !keyCoverage.covers(fullName, fileScheme: false)) {
        uncachedInputs.add(_inputIdentity(fullName));
      }
      return;
    }
    dependencies.add(path);
    // 루트 안 파일은 키가 실제로 열거한 파일과 대조한다. 경로 모양으로 추정하면
    // (`tool/lib/build/.generated/`, `lib/.dart_tool/`) 열거가 건너뛴 파일을 덮였다고
    // 잘못 본다.
    if (!keyCoverage.covers(fullName, fileScheme: fileScheme)) {
      uncachedInputs.add(_inputIdentity(fullName));
    }
  }

  void addLibrary(LibraryElement? target) {
    if (target == null || target.uri.scheme == 'dart') return;
    final fullName = target.firstFragment.source.fullName;
    final fileScheme = target.uri.scheme == 'file';
    addFile(fullName, fileScheme: fileScheme);
    if (_relativeSourcePath(fullName, root) == null) {
      // 루트 밖 라이브러리(로컬 의존의 배럴 등)는 다시 루트 밖 `file:` 파일을
      // import·export·part할 수 있다. 키는 의존 패키지의 라이브러리 디렉터리만
      // 덮으므로, 그 너머의 파일을 읽은 유닛도 키 밖 입력을 읽은 것이다.
      if (!visited.add(target)) return;
      final reach = _externalReach(target, root, keyCoverage);
      uncachedInputs.addAll(reach.uncachedInputs);
      // 루트 밖 라이브러리가 되돌아와 읽는 루트 안 라이브러리도 이 유닛의 의존이다.
      reach.rootLibraries.forEach(addLibrary);
      return;
    }
    if (unitPaths.contains(p.normalize(fullName))) return;
    if (visited.add(target)) pending.add(target);
  }

  void addDirectives(LibraryElement from) {
    for (final import in from.firstFragment.libraryImports) {
      addLibrary(import.importedLibrary);
    }
    for (final export in from.firstFragment.libraryExports) {
      addLibrary(export.exportedLibrary);
    }
  }

  addDirectives(library);
  while (pending.isNotEmpty) {
    final intermediate = pending.removeLast();
    for (final fragment in intermediate.fragments) {
      addFile(
        fragment.source.fullName,
        fileScheme: intermediate.uri.scheme == 'file',
      );
    }
    addDirectives(intermediate);
  }
  final host = _relativeSourcePath(library.firstFragment.source.fullName, root);
  for (final directive in unit.unit.directives) {
    if (directive is! UriBasedDirective) continue;
    final declared = directive.uri.stringValue;
    if (declared == null || declared.isEmpty) continue;
    final uri = Uri.tryParse(declared);
    if (uri == null || uri.scheme.isNotEmpty || uri.path.isEmpty) continue;
    final target = p.joinAll([p.dirname(unit.path), ...uri.path.split('/')]);
    final source = _relativeSourcePath(target, root);
    if (source == null || source == host) continue;
    dependencies.add(source);
    final real = _realSourcePath(target, root, keyCoverage);
    if (real != null) dependencies.add(real);
  }
  // part는 라이브러리 경계 안의 의존이다. part 하나가 바뀌면 라이브러리 전체
  // (호스트와 나머지 part)를 다시 해석해야 한다.
  for (final fragment in library.fragments) {
    addFile(fragment.source.fullName, fileScheme: true);
  }
  if (host != null) dependencies.add(host);
  // 이 유닛 자신도 키가 열거한 파일이어야 한다. 열거가 건너뛴 자리의 유닛
  // (`lib/.dart_tool/m.g.dart`)은 고쳐도 전체 결과 캐시의 키가 그대로다.
  if (keyCoverage.covers(unit.path, fileScheme: true)) {
    uncachedInputs.remove(_inputIdentity(unit.path));
  } else {
    uncachedInputs.add(_inputIdentity(unit.path));
  }
  return (dependencies: dependencies, uncachedInputs: uncachedInputs);
}

/// 루트 밖 라이브러리 하나에서 전이적으로 닿는 키 밖 입력과 루트 안 라이브러리다.
typedef _ExternalReach = ({
  Set<String> uncachedInputs,
  Set<LibraryElement> rootLibraries,
});

/// 루트 밖 라이브러리의 [_ExternalReach]다(라이브러리 element마다 한 번 계산).
final _externalReaches = Expando<_ExternalReach>('externalReach');

/// 키 밖 입력에도 루트 안 라이브러리에도 닿지 않는 루트 밖 라이브러리다.
///
/// 어떤 라이브러리의 전이 폐쇄가 비었으면 그 폐쇄에 든 라이브러리의 폐쇄도 모두
/// 비었다. 이렇게 표시해 두면 프레임워크 같은 큰 의존 그래프를 진입 라이브러리마다
/// 다시 걷지 않는다 — 보통의 프로젝트에서 전체 비용이 라이브러리 수에 비례한다.
final _externalClean = Expando<bool>('externalClean');

const _ExternalReach _noExternalReach = (
  uncachedInputs: <String>{},
  rootLibraries: <LibraryElement>{},
);

/// [root] 밖 라이브러리 [entry]에서 루트 밖 라이브러리의 import·export·part를
/// 따라 닿는 입력이다.
///
/// 캐시 키는 package config가 가리키는 의존 패키지의 라이브러리 디렉터리를 순회해
/// 덮는다(`package:` URI의 파일). 그 밖의 파일 — 의존 패키지가 상대 경로로 읽는
/// `file:` 라이브러리와 part(`export '../../shared/base.dart'`), 순회가 건너뛰는
/// 자리의 `package:` 파일(`export '.dart_tool/m.g.dart'`) — 은 키에 없다. `dart:`
/// 라이브러리는 SDK 신원이 덮는다. 루트 안 라이브러리는 걷지 않고 돌려준다
/// (호출자의 의존 수집이 맡는다).
_ExternalReach _externalReach(
  LibraryElement entry,
  String root,
  _KeyCoverage keyCoverage,
) {
  if (_externalClean[entry] ?? false) return _noExternalReach;
  final known = _externalReaches[entry];
  if (known != null) return known;
  final uncachedInputs = <String>{};
  final rootLibraries = <LibraryElement>{};
  final visited = <LibraryElement>{entry};
  final pending = <LibraryElement>[entry];
  while (pending.isNotEmpty) {
    final current = pending.removeLast();
    for (final fragment in current.fragments) {
      final source = fragment.source;
      // 루트 밖 `file:` 파일은 키에 없다. `package:` 파일(재수출한 라이브러리와
      // 그 part)은 키가 열거한 파일이거나 내용이 고정된 의존이어야 한다.
      if (_relativeSourcePath(source.fullName, root) == null &&
          (source.uri.scheme == 'file' ||
              !keyCoverage.covers(source.fullName, fileScheme: false))) {
        uncachedInputs.add(_inputIdentity(source.fullName));
      }
      for (final target in [
        for (final import in fragment.libraryImports) import.importedLibrary,
        for (final export in fragment.libraryExports) export.exportedLibrary,
      ]) {
        if (target == null || target.uri.scheme == 'dart') continue;
        if (_externalClean[target] ?? false) continue;
        final fullName = target.firstFragment.source.fullName;
        if (_relativeSourcePath(fullName, root) != null) {
          rootLibraries.add(target);
        } else if (visited.add(target)) {
          pending.add(target);
        }
      }
    }
  }
  if (uncachedInputs.isEmpty && rootLibraries.isEmpty) {
    for (final library in visited) {
      _externalClean[library] = true;
    }
    return _noExternalReach;
  }
  return _externalReaches[entry] = (
    uncachedInputs: uncachedInputs,
    rootLibraries: rootLibraries,
  );
}

/// 캐시 키가 열거하지 않는 입력의 신원이다(경로의 해시).
///
/// 사실 파일과 출력에 사용자 경로를 남기지 않으면서 유닛 사이에서 같은 파일을
/// 한 번만 세는 데 쓴다.
String _inputIdentity(String path) =>
    sha256.convert(utf8.encode(p.normalize(path))).toString().substring(0, 16);

/// 캐시 키가 실제로 열거한 파일([_analysisInputFiles])과 대조하는 판정이다.
///
/// analyzer는 import·export·part를 따라 열거가 건너뛴 자리(숨김 디렉터리, 소스
/// 디렉터리 밖의 `build`, 제외 디렉터리)의 파일도 읽는다. 어느 파일이 키에 들었는지는
/// 경로 모양으로 추정하지 않고 열거 결과에서 찾는다.
///
/// 기준은 analyzer가 **읽은 경로**다. 링크를 다 푼 실제 파일이 키에 들었는지만
/// 보면, 키에 없는 링크(`lib/src/.generated/base.dart -> ../a.dart`)가 가리키는
/// 대상을 키에 든 다른 파일로 바꿔도 키가 그대로다. 그래서 읽은 경로가 열거된
/// 경로이거나, 그 경로의 디렉터리가 열거된 디렉터리에 닿기까지 거치는 링크가 모두
/// 키에 든 대응일 때만 덮였다고 본다. 마지막 구성 요소(파일 링크)는 풀지 않는다 —
/// 열거된 자리의 파일 링크는 그 경로로 내용이 해시된다.
final class _KeyCoverage {
  /// [files]는 키가 열거한 파일이다. [anchors]는 실제 디렉터리와의 대응이 키에 든
  /// 디렉터리 경로다: 분석 루트, package config가 가리키는 의존 패키지의 라이브러리
  /// 디렉터리(설정에 적힌 경로가 실제 디렉터리와 다르면 그 대응이 키에 든다),
  /// 같은 디렉터리를 다시 가리켜 건너뛴 링크(경로와 대상이 키에 든다). 대응은
  /// [_PathMapping]으로 전체 키·증분 지문·입력 캡처에 똑같이 든다.
  _KeyCoverage(Iterable<File> files, {Iterable<String> anchors = const []})
    : _files = {for (final file in files) p.normalize(file.absolute.path)},
      _anchors = [
        for (final anchor in anchors) p.normalize(p.absolute(anchor)),
      ];

  final Set<String> _files;
  final List<String> _anchors;

  /// 열거한 파일을 (실제 디렉터리, 파일 이름)으로 적은 것이다(처음 필요할 때
  /// 만든다). 의존 패키지는 실제 경로로 열거하고 analyzer는 package config에 적힌
  /// 경로로 읽으므로(macOS의 `/var`와 `/private/var`), 디렉터리는 실제 경로로 맞춘다.
  Set<String>? _entries;

  final _canonicalDirectories = <String, String?>{};

  /// 디렉터리가 내용 고정 의존(pub cache) 아래인지의 메모다.
  final _contentLocked = <String, bool>{};

  final _answers = <String, bool>{};

  /// analyzer가 읽은 [fullName]을 키가 덮는지다.
  ///
  /// [fileScheme]이 아닌(`package:`) 파일은 pub cache 아래면 rootUri가 내용
  /// 지문이다 — 키가 그 파일을 하나씩 해시하지 않아도 버전이 바뀌면 경로가 바뀐다.
  bool covers(String fullName, {required bool fileScheme}) =>
      _answers['${fileScheme ? 'f' : 'p'}$fullName'] ??= _covers(
        p.normalize(p.absolute(fullName)),
        fileScheme,
      );

  bool _covers(String path, bool fileScheme) {
    if (_files.contains(path)) return true;
    final directory = p.dirname(path);
    // 없는 디렉터리의 파일은 열거에도 없다.
    final canonical = _canonical(directory);
    if (canonical == null) return false;
    final locked =
        !fileScheme &&
        (_contentLocked[canonical] ??= isContentLockedDependency(canonical));
    if (!locked) {
      final entries = _entries ??= {
        for (final file in _files)
          if (_canonical(p.dirname(file)) case final parent?)
            p.join(parent, p.basename(file)),
      };
      if (!entries.contains(p.join(canonical, p.basename(path)))) return false;
    }
    // 읽은 경로의 디렉터리가 그 실제 디렉터리에 닿는 길이 키에 든 대응뿐인지 본다.
    // 대응이 키에 든 디렉터리 아래로는 링크가 없어야 한다 — 숨김 디렉터리 링크
    // (`lib/src/.generated -> a`)처럼 열거가 지나지 않은 링크는 키에 없다.
    for (final anchor in _anchors) {
      if (!p.equals(anchor, directory) && !p.isWithin(anchor, directory)) {
        continue;
      }
      final base = _canonical(anchor);
      if (base != null &&
          p.equals(
            p.normalize(p.join(base, p.relative(directory, from: anchor))),
            canonical,
          )) {
        return true;
      }
    }
    return false;
  }

  /// [directory]의 링크를 모두 푼 실제 디렉터리다. 없으면 null이다.
  String? canonicalDirectory(String directory) => _canonical(directory);

  String? _canonical(String directory) =>
      _canonicalDirectories.putIfAbsent(directory, () {
        try {
          return Directory(directory).resolveSymbolicLinksSync();
        } on FileSystemException {
          return null;
        }
      });
}

/// [root]의 캐시 키 열거로 [_KeyCoverage]를 만든다.
///
/// 열거가 [FileSystemException]으로 멈추면(읽을 수 없는 디렉터리, 순회 중 사라진
/// 대상) 키도 계산되지 않는다 — 어떤 파일도 덮였다고 증명하지 못한다. 장치·FIFO와
/// 상한 초과([FormatException])는 다른 열거 경로와 같이 분석 실패로 전파한다.
Future<_KeyCoverage> _keyCoverage(String root) async {
  // 키 계산과 같은 방식으로 순회한다 — 건너뛴 중복 링크도 같아야 한다.
  final packageLibraries = <String>{};
  final mappings = <_PathMapping>[];
  try {
    final files = await _analysisInputFiles(
      root,
      packageLibraries: packageLibraries,
      pathMappings: mappings,
    );
    return _KeyCoverage(
      files,
      anchors: [
        root,
        ...packageLibraries,
        for (final mapping in mappings)
          if (mapping.kind == _skippedLinkMapping) mapping.path,
      ],
    );
  } on FileSystemException {
    return _KeyCoverage(const []);
  }
}

/// 선택되지 않은 구성 URI도 실제 analyzer URI 변환기로 파일 경로에 귀속한다.
/// 이 목록은 보존 근거이며 현재 구성의 import/export 사용 간선은 아니다.
List<String> _unselectedConditionalSources(
  String root,
  ResolvedUnitResult unit,
) {
  final sources = <String>{};
  for (final directive in unit.unit.directives) {
    final List<Configuration> configurations;
    final String? selected;
    final String? defaultUri;
    switch (directive) {
      case ImportDirective():
        configurations = directive.configurations;
        defaultUri = directive.uri.stringValue;
        selected = directive
            .libraryImport
            ?.importedLibrary
            ?.firstFragment
            .source
            .fullName;
      case ExportDirective():
        configurations = directive.configurations;
        defaultUri = directive.uri.stringValue;
        selected = directive
            .libraryExport
            ?.exportedLibrary
            ?.firstFragment
            .source
            .fullName;
      default:
        continue;
    }
    if (configurations.isEmpty) continue;
    for (final declared in [
      defaultUri,
      ...configurations.map((configuration) => configuration.uri.stringValue),
    ]) {
      if (declared == null) continue;
      final uri = Uri.tryParse(declared);
      if (uri == null) continue;
      final target = unit.session.uriConverter.uriToPath(
        Uri.file(unit.path).resolveUri(uri),
      );
      if (target == null ||
          p.normalize(target) == p.normalize(selected ?? '')) {
        continue;
      }
      final source = _relativeSourcePath(target, root);
      if (source != null) sources.add(source);
    }
  }
  return sources.toList()..sort();
}

/// 유닛의 import/export 지시문이 선언한 `package:` 이름 집합이다(정렬).
///
/// 지시문 문자열(`uri.stringValue`)을 읽으므로 해석 성공 여부와 무관하게 잡힌다
/// — pubspec에 선언되지 않아 해석에 실패한 import도 deps 감사의 근거가 된다.
/// 조건부 지시문의 구성 URI도 센다(선택된 구성만 해석돼도 선언된 의존은 사실).
List<String> _packageReferences(CompilationUnit unit) {
  final names = <String>{};
  void addUri(String? declared) {
    if (declared == null || !declared.startsWith('package:')) return;
    final uri = Uri.tryParse(declared);
    if (uri == null || uri.pathSegments.isEmpty) return;
    names.add(uri.pathSegments.first);
  }

  for (final directive in unit.directives) {
    final List<Configuration> configurations;
    switch (directive) {
      case ImportDirective():
        addUri(directive.uri.stringValue);
        configurations = directive.configurations;
      case ExportDirective():
        addUri(directive.uri.stringValue);
        configurations = directive.configurations;
      default:
        continue;
    }
    for (final configuration in configurations) {
      addUri(configuration.uri.stringValue);
    }
  }
  return names.toList()..sort();
}

/// 최상위 선언마다 정규화 토큰 열을 뽑는다(`dup`의 입력 사실).
///
/// 토큰 범위는 `firstTokenAfterCommentAndMetadata`부터 선언 끝까지다 —
/// 주석은 토큰 사슬에 없고 annotation·doc comment는 제외되어, 주석만 다른
/// 복사본도 같은 열을 만든다. 지시문은 선언 범위 밖이라 자연스럽게 빠진다.
/// 생성 파일의 반복은 검토 신호가 아니므로 비교 대상에서 뺀다.
List<TokenSegment> _tokenSegments(
  CompilationUnit unit,
  String source, {
  required bool generated,
}) {
  if (generated) return const [];
  final segments = <TokenSegment>[];
  for (final declaration in unit.declarations) {
    final codes = <int>[];
    final lines = <int>[];
    var token = declaration.firstTokenAfterCommentAndMetadata;
    final end = declaration.end;
    while (!token.isEof && token.offset < end) {
      codes.add(_tokenCode(token));
      lines.add(unit.lineInfo.getLocation(token.offset).lineNumber);
      token = token.next!;
    }
    segments.add(
      TokenSegment(source: 'project:$source', codes: codes, lines: lines),
    );
  }
  return segments;
}

/// 토큰을 구조 버킷 해시로 정규화한다.
///
/// 식별자와 리터럴은 이름·값을 버려 이름만 바꾼 복붙도 같은 코드다. 키워드·
/// 연산자·문자열 보간 경계(`$`·`${`…`}`)는 어휘를 유지해 제어 흐름 차이를
/// 구별한다.
int _tokenCode(Token token) {
  final type = token.type;
  final bucket = switch (type) {
    TokenType.IDENTIFIER => 'I',
    TokenType.INT ||
    TokenType.DOUBLE ||
    TokenType.HEXADECIMAL ||
    TokenType.STRING => 'L',
    _ => token.lexeme,
  };
  return _fnv1a(bucket);
}

/// 결정적인 FNV-1a 해시다(63bit). `Object.hash`는 isolate 시드로 실행마다
/// 달라져 캐시·출력 결정성을 깨므로 직접 구현한다.
int _fnv1a(String text) {
  var hash = 0xcbf29ce484222325;
  for (final unit in text.codeUnits) {
    hash ^= unit;
    hash = (hash * 0x100000001b3) & 0x7fffffffffffffff;
  }
  return hash;
}

/// 라이브러리 수준 사실(간선 대상·공개 API 후보)을 뽑는다.
///
/// 같은 라이브러리의 모든 유닛이 같은 값을 얻는다 — 조립은 유닛 순서로 첫 항목을
/// 쓰므로 어느 유닛이 제공해도 결과가 같다(part만 있는 파일에서도 라이브러리
/// 간선을 잃지 않는다).
_LibraryFacts _libraryFacts(
  String root,
  LibraryElement library,
  Set<String> entryLibraryPaths,
) {
  final imports = <String>[];
  for (final import in library.firstFragment.libraryImports) {
    final target = _libraryId(import.importedLibrary?.uri, root);
    if (!imports.contains(target)) imports.add(target);
  }
  final exports = <String>[];
  for (final export in library.firstFragment.libraryExports) {
    final target = _libraryId(export.exportedLibrary?.uri, root);
    if (!exports.contains(target)) exports.add(target);
  }
  final publicApi = <String>[];
  final librarySource = p.normalize(library.firstFragment.source.fullName);
  if (entryLibraryPaths.any(
    (entry) => librarySource == p.normalize(p.join(root, entry)),
  )) {
    final exported = library.exportNamespace.definedNames2.entries.toList()
      ..sort((a, b) => a.key.compareTo(b.key));
    final surface = <Element>[];
    for (final symbol in exported) {
      // 비공개 이름은 공개 API가 아니다. 정렬 순서(이름 사전순)를 그대로
      // 보존해 보존 루트 삽입 순서가 전체 해석과 같게 유지된다.
      if (symbol.key.startsWith('_')) continue;
      final element = symbol.value;
      publicApi.add(_elementId(_graphTarget(element) ?? element, root));
      // 명시적 setter의 정점 ID는 변수(`value`)가 아니라 `value=`다. 변수로만
      // 접으면 setter 단독 선언이 정점 존재 검사에서 떨어져 공개 API에서 빠진다.
      final base = element.baseElement;
      if (base is SetterElement && base.isOriginDeclaration) {
        publicApi.add(_elementId(base, root));
      }
      surface.add(base);
    }
    // export 이름의 ID를 모두 넣은 뒤에 폐쇄를 잇는다 — 앞 항목의 순서가 그대로다.
    final known = publicApi.toSet();
    for (final id in _publicApiClosure(root, library, surface)) {
      if (known.add(id)) publicApi.add(id);
    }
  }
  return _LibraryFacts(
    imports: imports,
    exports: exports,
    publicApi: publicApi,
  );
}

/// 공개 선언 [surface]에서 소비자가 닿을 수 있는 같은 패키지 타입 선언의 ID다.
///
/// export한 이름과 그 직접 멤버만 보존하면, 소비자가 정상적으로 쓰는 선언이
/// 한계 없이 미도달로 보고된다: export한 클래스가 `src/`의 상위 클래스·mixin에서
/// 물려받은 멤버(`Public().helper()`), 공개 시그니처의 반환·매개변수 타입의
/// 멤버(`make().consume()`), export한 typedef가 가리키는 타입(`Handler().run()`).
/// 그 타입 선언을 고정점까지 따라가 돌려주고, 호출자가 export 이름과 같이
/// `publicApi`로 보존한다(직접 공개 멤버 포함). `--closed-app`은 이 근거를 모두
/// 뺀다.
///
/// 같은 패키지 선언만 따라간다 — 의존 패키지의 타입은 그래프 정점이 아니고,
/// 그 안으로 들어가면 폐쇄가 프레임워크 전체로 번진다. 비공개 멤버의 시그니처와
/// 타입 매개변수의 사용처는 소비자가 닿는 표면이 아니라 따라가지 않는다.
List<String> _publicApiClosure(
  String root,
  LibraryElement library,
  List<Element> surface,
) {
  final home = library.uri;
  bool samePackage(Element element) {
    final other = element.library?.uri;
    if (other == null) return false;
    if (home.scheme == 'package') {
      return other.scheme == 'package' &&
          other.pathSegments.isNotEmpty &&
          home.pathSegments.isNotEmpty &&
          other.pathSegments.first == home.pathSegments.first;
    }
    return other.scheme == home.scheme;
  }

  final ids = <String>[];
  final visited = <Element>{};
  final pending = <Element>[];
  final bounded = <TypeParameterElement>{};
  void reachType(DartType? type) {
    if (type == null) return;
    final targets = <Element>{};
    _collectSurfaceTypeElements(type, targets, bounded);
    for (final target in targets) {
      final declaration = target.baseElement;
      if (!samePackage(declaration) || !visited.add(declaration)) continue;
      if (_isGraphElement(declaration)) {
        ids.add(_elementId(declaration, root));
      }
      pending.add(declaration);
    }
  }

  void reachSignature(Element member) {
    switch (member) {
      case ExecutableElement():
        reachType(member.returnType);
        for (final parameter in member.formalParameters) {
          reachType(parameter.type);
        }
        for (final parameter in member.typeParameters) {
          reachType(parameter.bound);
        }
      case VariableElement():
        reachType(member.type);
      default:
    }
  }

  void expand(Element element) {
    switch (element) {
      case TypeAliasElement():
        reachType(element.aliasedType);
        // `typedef Factory<T extends Model> = T Function();`의 소비자는 `Model`을
        // import하지 않고도 `f().run()`을 부른다.
        for (final parameter in element.typeParameters) {
          reachType(parameter.bound);
        }
      case InstanceElement():
        if (element is InterfaceElement) {
          for (final supertype in element.allSupertypes) {
            reachType(supertype);
          }
          for (final constructor in element.constructors) {
            if (!constructor.isPrivate) reachSignature(constructor);
          }
        }
        if (element is ExtensionElement) reachType(element.extendedType);
        for (final parameter in element.typeParameters) {
          reachType(parameter.bound);
        }
        for (final member in <Element>[
          ...element.fields,
          ...element.getters,
          ...element.setters,
          ...element.methods,
        ]) {
          if (!member.isPrivate) reachSignature(member);
        }
      default:
        reachSignature(element);
    }
  }

  for (final element in surface) {
    visited.add(element);
    expand(element);
  }
  while (pending.isNotEmpty) {
    expand(pending.removeLast());
  }
  return ids;
}

/// 한 파일에서 뽑은 사실이다. 캐시에 저장되고 캐시에서 복원된다.
final class _UnitFacts {
  const _UnitFacts({
    required this.source,
    required this.librarySource,
    required this.libraryRealSource,
    required this.libraryId,
    required this.nodes,
    required this.edges,
    required this.roots,
    required this.inheritedRoots,
    required this.classes,
    required this.mainEntry,
    required this.hasErrors,
    required this.hasUnresolvedInvocations,
    required this.conditionalDirectives,
    required this.conditionalSources,
    required this.routeTables,
    required this.routeUses,
    required this.dependencies,
    required this.uncachedInputs,
    required this.libraryFacts,
    required this.packageReferences,
    required this.complexity,
    required this.tokenSegments,
  });

  /// 루트 기준 posix 상대 경로다(캐시 키).
  final String source;

  /// 이 유닛이 속한 라이브러리의 **소스 경로**다(part는 호스트 라이브러리).
  /// 루트 밖이면 null이고, 그때는 무효화 단위로 쓰지 않는다.
  final String? librarySource;

  /// [librarySource]의 디렉터리 링크를 모두 푼 실제 경로다([_realSourcePath]).
  /// 논리 경로와 같으면 null이다.
  final String? libraryRealSource;

  /// 이 유닛이 속한 라이브러리 ID다(노드·간선 ID의 근거, package URI 가능).
  final String libraryId;

  /// 이 유닛이 선언한 정점이다(유닛 안에서 ID는 유일하다).
  final List<GraphNode> nodes;

  /// 이 유닛의 AST에서 나온 간선 후보다. 양끝 정점 존재 검사는 조립이 한다 —
  /// 전체 해석과 증분 해석이 같은 전역 정점 집합으로 같은 판정을 내린다.
  final List<GraphEdge> edges;

  /// 이 유닛이 정한 보존 사유다.
  final Map<String, RetentionReason> roots;

  /// 이 유닛의 타입 선언이 인터페이스 계약과 묶은, 물려받은 구현 멤버의 ID다
  /// (정렬). 멤버를 선언한 유닛이 아닐 수 있어 [roots]와 따로 두고, 조립은
  /// 선언 유닛이 정한 사유를 덮지 않게 `putIfAbsent`로 채운다.
  final List<String> inheritedRoots;

  /// 이 유닛이 선언한 클래스의 ID다(정렬). 플러그인 진입점은 클래스만 될 수
  /// 있고, 정점의 `isTypeDeclaration`은 enum·mixin도 참이라 따로 둔다.
  final List<String> classes;

  /// 표준 디렉터리의 `main` 진입점을 이 유닛에서 관측했는지.
  final bool mainEntry;

  /// 분석 오류(ERROR 진단)가 있는지.
  final bool hasErrors;

  /// 미해석 호출이 있는지.
  final bool hasUnresolvedInvocations;

  /// 조건부 import/export 지시문 수.
  final int conditionalDirectives;

  /// 현재 구성 밖 조건부 라이브러리의 프로젝트 상대 경로다.
  final List<String> conditionalSources;

  /// 이 유닛이 관측한 route table 키와 named route 사용이다.
  final List<String> routeTables;
  final List<String> routeUses;

  /// 이 라이브러리가 의존하는 라이브러리의 소스 경로 집합이다. 분석 단위가 아닌
  /// 루트 안 라이브러리를 거친 의존도 펼쳐 담는다([_libraryDependencies]).
  final List<String> dependencies;

  /// 이 유닛의 해석이 읽었지만 캐시 키가 열거하지 않는 파일의 신원이다(정렬).
  ///
  /// 루트 밖 상대 import·part와, 키가 가지치기하는 디렉터리(숨김·루트 `build`)
  /// 안의 파일이다. 그 파일이 바뀌어도 키가 그대로라, 이런 유닛이 있는 결과는
  /// 전체 캐시에 쓰지 않고 증분 실행은 그 유닛을 매번 다시 해석한다.
  final List<String> uncachedInputs;

  /// 라이브러리 수준 사실이다.
  final _LibraryFacts libraryFacts;

  /// 이 유닛의 import/export 지시문이 선언한 `package:` 이름이다(정렬).
  /// 지시문 문자열을 직접 읽으므로 미해결 import도 잡힌다 — 미선언 의존은
  /// 해석 결과가 아니라 선언 텍스트가 근거다.
  final List<String> packageReferences;

  /// 이 유닛이 선언한 실행 선언의 순환 복잡도다(선언 ID → 점수).
  final Map<String, int> complexity;

  /// 이 유닛의 최상위 선언별 정규화 토큰 세그먼트다(생성 파일은 빈 목록).
  ///
  /// 사실 파일에는 저장하지 않는다([toJson]). 토큰 파일에서 따로 읽어 넘기거나
  /// 해석에서 뽑으며, 토큰을 읽지 않은 실행의 재사용 유닛은 빈 목록이다.
  final List<TokenSegment> tokenSegments;

  /// `project:` source ID다.
  String get sourceId => 'project:$source';

  /// 사실 파일의 저장 형식이다. `dup` 전용 [tokenSegments]는 토큰 파일에 따로
  /// 둔다([_unitTokensJson]).
  Map<String, Object?> toJson() => {
    'complexity': complexity,
    'conditional': conditionalDirectives,
    'conditionalSources': conditionalSources,
    'dependencies': dependencies,
    'edges': [for (final edge in edges) _edgeJson(edge)],
    'errors': hasErrors,
    'classes': classes,
    'inheritedRoots': inheritedRoots,
    'library': libraryId,
    'libraryFacts': libraryFacts.toJson(),
    'libraryRealSource': ?libraryRealSource,
    'librarySource': librarySource,
    'mainEntry': mainEntry,
    'nodes': [for (final node in nodes) _nodeJson(node)],
    'packageReferences': packageReferences,
    'roots': {for (final entry in roots.entries) entry.key: entry.value.name},
    'routes': routeTables,
    'routeUses': routeUses,
    'source': source,
    'uncachedInputs': uncachedInputs,
    'unresolved': hasUnresolvedInvocations,
  };

  /// 캐시 항목을 복원한다. 형식이 어긋나면 null이고 호출자는 그 파일만 다시
  /// 해석한다 — 캐시 손상이 분석 실패가 되지 않는다. [tokenSegments]는 토큰
  /// 파일에서 따로 읽은 이 유닛의 토큰이다.
  static _UnitFacts? fromJson(
    Object? value, {
    List<TokenSegment> tokenSegments = const [],
  }) {
    try {
      if (value is! Map) return null;
      final source = value['source'];
      final libraryId = value['library'];
      final nodes = value['nodes'];
      final edges = value['edges'];
      final roots = value['roots'];
      final libraryFacts = _LibraryFacts.fromJson(value['libraryFacts']);
      if (source is! String ||
          libraryId is! String ||
          nodes is! List ||
          edges is! List ||
          roots is! Map ||
          libraryFacts == null) {
        return null;
      }
      return _UnitFacts(
        source: source,
        librarySource: value['librarySource'] as String?,
        libraryRealSource: value['libraryRealSource'] as String?,
        libraryId: libraryId,
        nodes: [
          for (final node in nodes) _nodeFromJson(node as Map<String, Object?>),
        ],
        edges: [
          for (final edge in edges) _edgeFromJson(edge as Map<String, Object?>),
        ],
        roots: {
          for (final entry in roots.entries)
            entry.key as String: RetentionReason.values.byName(
              entry.value as String,
            ),
        },
        inheritedRoots: [
          for (final id in value['inheritedRoots'] as List? ?? const [])
            id as String,
        ],
        classes: [
          for (final id in value['classes'] as List? ?? const []) id as String,
        ],
        mainEntry: value['mainEntry'] == true,
        hasErrors: value['errors'] == true,
        hasUnresolvedInvocations: value['unresolved'] == true,
        conditionalDirectives: value['conditional'] as int? ?? 0,
        conditionalSources: [
          for (final source in value['conditionalSources'] as List? ?? const [])
            source as String,
        ],
        routeTables: [
          for (final route in value['routes'] as List? ?? const [])
            route as String,
        ],
        routeUses: [
          for (final route in value['routeUses'] as List? ?? const [])
            route as String,
        ],
        dependencies: [
          for (final dependency in value['dependencies'] as List? ?? const [])
            dependency as String,
        ],
        uncachedInputs: [
          for (final input in value['uncachedInputs'] as List? ?? const [])
            input as String,
        ],
        packageReferences: [
          for (final name in value['packageReferences'] as List? ?? const [])
            name as String,
        ],
        complexity: {
          for (final entry in (value['complexity'] as Map? ?? const {}).entries)
            entry.key as String: entry.value as int,
        },
        tokenSegments: tokenSegments,
        libraryFacts: libraryFacts,
      );
    } on Object {
      return null;
    }
  }
}

/// 라이브러리 수준 사실이다. 같은 라이브러리의 모든 유닛이 같은 값을 가진다.
final class _LibraryFacts {
  const _LibraryFacts({
    required this.imports,
    required this.exports,
    required this.publicApi,
  });

  /// 라이브러리 ID로 정규화한 import 대상이다(선언 순서).
  final List<String> imports;

  /// 라이브러리 ID로 정규화한 export 대상이다(선언 순서).
  final List<String> exports;

  /// 대표 라이브러리가 공개하는 선언 ID다(이름 사전순, 비공개 제외).
  final List<String> publicApi;

  Map<String, Object?> toJson() => {
    'exports': exports,
    'imports': imports,
    'publicApi': publicApi,
  };

  static _LibraryFacts? fromJson(Object? value) {
    try {
      if (value is! Map) return null;
      final imports = value['imports'];
      final exports = value['exports'];
      final publicApi = value['publicApi'];
      if (imports is! List || exports is! List || publicApi is! List) {
        return null;
      }
      return _LibraryFacts(
        imports: [for (final item in imports) item as String],
        exports: [for (final item in exports) item as String],
        publicApi: [for (final item in publicApi) item as String],
      );
    } on Object {
      return null;
    }
  }
}

Map<String, Object?> _nodeJson(GraphNode node) => {
  'column': ?node.column,
  'id': node.id,
  'isAbstract': node.isAbstract,
  'isEnumConstant': node.isEnumConstant,
  'isLibrary': node.isLibrary,
  'isSealed': node.isSealed,
  'isTypeDeclaration': node.isTypeDeclaration,
  'line': ?node.line,
  'sourceUri': ?node.sourceUri,
  'synthesized': node.synthesized,
};

GraphNode _nodeFromJson(Map<String, Object?> node) => GraphNode(
  id: node['id']! as String,
  sourceUri: node['sourceUri'] as String?,
  line: node['line'] as int?,
  column: node['column'] as int?,
  synthesized: node['synthesized']! as bool,
  isLibrary: node['isLibrary']! as bool,
  isTypeDeclaration: node['isTypeDeclaration']! as bool,
  isAbstract: node['isAbstract']! as bool,
  isEnumConstant: node['isEnumConstant']! as bool,
  isSealed: node['isSealed']! as bool,
);

Map<String, Object?> _edgeJson(GraphEdge edge) => {
  'kind': edge.kind.name,
  'source': edge.sourceId,
  'target': edge.targetId,
};

GraphEdge _edgeFromJson(Map<String, Object?> edge) => GraphEdge(
  sourceId: edge['source']! as String,
  targetId: edge['target']! as String,
  kind: EdgeKind.values.byName(edge['kind']! as String),
);

/// 파일별 사실을 하나의 그래프로 조립한다.
///
/// 전체 해석과 증분 해석이 같은 함수를 지난다 — 사실이 같으면 산출물도 같다.
/// 순서가 의미를 갖는 지점(중복 정점의 첫 승리, 보존 사유의 마지막 승리,
/// 라이브러리·publicApi·plugin 루트의 putIfAbsent)은 원래 유닛 순서를 따른다.
///
/// [unresolvedFiles]는 분석 대상으로 열거했지만 analyzer가 해석하지 않아 사실이
/// 없는 파일이다([_unresolvedFiles]). 두 경로가 같은 함수로 센다.
AnalyzerGraphResult _assembleResult({
  required String root,
  required List<String> sources,
  required Map<String, _UnitFacts> facts,
  required Set<String>? entryPoints,
  required String? pubspecContent,
  required _ScopeConfig scope,
  _WorkspaceSpec? workspace,
  Set<String>? linkEscapes,
  required String sdkVersion,
  required List<String> optionsExcludedFiles,
  required List<String> unresolvedFiles,
  int skippedLinkedDirectories = 0,
  int unreadableDirectories = 0,
}) {
  final graph = CodeGraph();
  final retentionRoots = <String, RetentionReason>{};
  final mainEntrySources = <String>{};
  final libraries = <String, _LibraryFacts>{};
  for (final source in sources) {
    final unit = facts[source]!;
    if (!graph.containsNode(unit.libraryId)) {
      // package: ID와 파일 경로는 별개다. 선언 없는 import/export 파일도
      // 변경 씨앗으로 귀속하고, part는 첫 유닛이 아닌 실제 호스트를 가리킨다.
      graph.addNode(
        GraphNode(
          id: unit.libraryId,
          sourceUri: unit.librarySource == null
              ? null
              : 'project:${unit.librarySource}',
          isLibrary: true,
        ),
      );
    }
    for (final node in unit.nodes) {
      if (!graph.containsNode(node.id)) graph.addNode(node);
    }
    retentionRoots.addAll(unit.roots);
    if (unit.mainEntry) mainEntrySources.add(unit.sourceId);
    libraries.putIfAbsent(unit.libraryId, () => unit.libraryFacts);
  }
  // 물려받은 구현이 만족하는 인터페이스 계약(다른 유닛의 타입 선언이 정한다)은
  // 선언 유닛이 정한 사유가 없을 때만 채운다.
  for (final source in sources) {
    for (final id in facts[source]!.inheritedRoots) {
      if (graph.containsNode(id)) {
        retentionRoots.putIfAbsent(id, () => RetentionReason.overrideContract);
      }
    }
  }
  final libraryIds = libraries.keys.toList()..sort();
  for (final libraryId in libraryIds) {
    final library = libraries[libraryId]!;
    for (final target in library.imports) {
      if (graph.containsNode(target)) {
        graph.addEdge(
          GraphEdge(
            sourceId: libraryId,
            targetId: target,
            kind: EdgeKind.import,
          ),
        );
      }
    }
    for (final target in library.exports) {
      if (graph.containsNode(target)) {
        graph.addEdge(
          GraphEdge(
            sourceId: libraryId,
            targetId: target,
            kind: EdgeKind.export,
          ),
        );
      }
    }
  }
  for (final source in sources) {
    for (final edge in facts[source]!.edges) {
      if (edge.sourceId != edge.targetId &&
          graph.containsNode(edge.sourceId) &&
          graph.containsNode(edge.targetId)) {
        graph.addEdge(edge);
      }
    }
  }
  _retainConditionalSources(facts, retentionRoots);
  final limitations = <AnalyzerLimitation>{};
  // 집계된 멤버의 pubspec도 플러그인 진입점을 선언할 수 있다 — federated
  // plugin 모노레포가 pub workspace의 대표 배치라 멤버 클래스가 미보존으로
  // 죽은 코드가 되지 않게 패키지마다 같은 스캔을 적용한다.
  final memberPrefixes = [
    for (final member in workspace?.members ?? const <_WorkspaceMember>[])
      'project:${member.relPath}/',
  ];
  final classIds = {for (final source in sources) ...facts[source]!.classes};
  for (final (content, ownerPrefix) in [
    (pubspecContent, null),
    for (final member in workspace?.members ?? const <_WorkspaceMember>[])
      (member.pubspecContent, 'project:${member.relPath}/'),
  ]) {
    limitations.addAll(
      _addPluginRoots(
        graph,
        retentionRoots,
        content,
        classIds: classIds,
        ownerPrefix: ownerPrefix,
        memberPrefixes: memberPrefixes,
      ),
    );
  }
  if (sources.any((source) => facts[source]!.conditionalDirectives > 0)) {
    limitations.add(AnalyzerLimitation.conditionalConfiguration);
  }
  if (retentionRoots.values.contains(RetentionReason.generatedCode)) {
    limitations.add(AnalyzerLimitation.generatedCodeRetention);
  }
  if (retentionRoots.values.contains(RetentionReason.visibleForTesting)) {
    limitations.add(AnalyzerLimitation.testCodeRetention);
  }
  final limitationDetails = _agentLimitations(
    root,
    sources,
    facts,
    memberRelPaths: [
      for (final member in workspace?.members ?? const <_WorkspaceMember>[])
        member.relPath,
    ],
  );
  // build.yaml이 선언한 builder factory는 build_runner가 이름으로 호출하는
  // 진입점이라 사용 간선이 없어도 보존한다(undead의 framework adapter와 같은
  // 계약). 파싱 실패는 한계로 남기고 분석 실패로 만들지 않는다.
  for (final entry in [
    ('build.yaml', root, pubspecContent),
    for (final member in workspace?.members ?? const <_WorkspaceMember>[])
      ('${member.relPath}/build.yaml', member.absPath, member.pubspecContent),
  ]) {
    if (!_addBuildRunnerRoots(
      entry.$2,
      graph,
      retentionRoots,
      entry.$3,
      limitationDetails,
    )) {
      limitationDetails.add(
        'build-yaml-unparsed: builder entry points could not be read '
        '(${entry.$1})',
      );
    }
  }
  final manifest = _manifestFacts(pubspecContent);
  final packageImports = <String, List<String>>{};
  final complexity = <String, int>{};
  final tokenSegments = <TokenSegment>[];
  for (final source in sources) {
    final unit = facts[source]!;
    complexity.addAll(unit.complexity);
    tokenSegments.addAll(unit.tokenSegments);
    for (final name in unit.packageReferences) {
      packageImports.putIfAbsent(name, () => []).add(unit.sourceId);
    }
  }
  if (entryPoints != null) {
    // 설정이 보존 루트를 좁혔다는 사실 자체를 출력에 남긴다. 없으면 PR로
    // 추가된 dartograph.yaml이 죽은 코드를 조용히 숨겨도 클린 저장소와
    // 출력상 구별되지 않는다(감사 S5).
    limitationDetails.add(
      'entry-points: main retention roots narrowed to ${entryPoints.length} '
      'declared build target(s)',
    );
    final missing = entryPoints.difference(mainEntrySources).toList()..sort();
    for (final source in missing) {
      limitationDetails.add(
        'configured-entry-point-without-main: ${source.substring('project:'.length)}',
      );
    }
  }
  // 설정 파일이 추가한 보존도 출력에 남긴다 — entry_points 한계 기록과 같은
  // 이유로, 설정이 조용히 죽은 코드를 숨기면 클린 저장소와 구별되지 않는다.
  final configuredRoots = _addConfiguredRetentionRoots(
    graph,
    retentionRoots,
    scope,
  );
  if (configuredRoots.isNotEmpty) {
    limitationDetails.add(
      'retention-config: ${configuredRoots.length} declaration(s) retained by '
      'dartograph.yaml retained_names/retained_files',
    );
  }
  // 공개 API는 다른 근거가 없는 정점에만 마지막으로 채운다. 먼저 채우면
  // 플러그인 진입점·builder factory·retained_names 같은 명시적 근거가 기존 키에
  // 막혀 기록되지 않고, `--closed-app`이 publicApi를 뺄 때 함께 사라진다.
  // 대표 라이브러리 판정은 소스 경로로 한다(노드 ID는 package URI일 수 있다).
  // 후보가 있는 라이브러리는 대표 라이브러리 하나뿐이라 순서는 유닛 순서를 따른다.
  // 멤버 색인은 후보가 처음 나올 때 한 번만 만든다 — 라이브러리마다 전체 정점을
  // 다시 훑으면 비용이 O(라이브러리 수 × 정점 수)다. 이 루프는 정점을 더하지
  // 않으므로 한 번 만든 색인이 모든 대표 라이브러리(--workspace 멤버 포함)에 맞다.
  Map<String, List<String>>? membersByDeclaration;
  for (final MapEntry(key: libraryId, value: library) in libraries.entries) {
    if (library.publicApi.isEmpty) continue;
    // 대표 라이브러리 자체도 소비자가 import하는 공개 API다. export만 하는
    // barrel은 자기 선언이 없어, 이 루트가 없으면 그 export로 보존한 선언은
    // 살아 있는데 정작 그 근거인 파일이 dead 파일로 보고됐다. --closed-app은
    // publicApi 루트를 빼므로 이 루트도 함께 빠진다.
    retentionRoots.putIfAbsent(libraryId, () => RetentionReason.publicApi);
    _addPublicApiRoots(
      graph,
      retentionRoots,
      library.publicApi,
      membersByDeclaration ??= _publicMembersByDeclaration(graph),
    );
  }
  // 모든 보존 루트(build.yaml builder·설정 보존 포함)가 정해진 뒤에 센다. 그 전에
  // 세면 이 한계가 권하는 retained_files를 따른 파일과 builder factory만 있는
  // lib/builder.dart도 '미도달로 보고된다'고 알렸다.
  final publicLibraries = _publicLibrariesLimitations(
    pubspecContent,
    workspace?.members ?? const [],
    sources,
    facts,
    retentionRoots,
  );
  for (final lines in publicLibraries.values) {
    limitationDetails.addAll(lines);
  }
  final packageLimitationDetails = _packageLimitationScopes(
    publicLibraries,
    manifest.name,
    workspace?.members ?? const [],
    sources,
    facts,
  );
  if (scope.unknownKeys.isNotEmpty) {
    limitationDetails.add(
      'config-unknown-keys: dartograph.yaml has unrecognized keys: '
      '${scope.unknownKeys.join(', ')}',
    );
  }
  if (linkEscapes != null && linkEscapes.isNotEmpty) {
    // 링크 경로만 남긴다(링크는 항상 경계 안) — 탈출한 대상의 절대 경로를
    // 출력에 반향하지 않는다(_cacheWriteFailureDetail과 같은 경계).
    for (final escape in linkEscapes.toList()..sort()) {
      limitationDetails.add(
        'symlink-escape: $escape resolves outside its package root; its '
        'contents are analyzed as project sources',
      );
    }
  }
  if (skippedLinkedDirectories > 0) {
    // 같은 디렉터리로 가는 링크 경로 중 첫 경로만 분석했다 — 나머지 경로의 선언은
    // 그래프에 없으므로 그 경로를 묻는 질의가 '미발견'인 이유를 출력에 남긴다.
    limitationDetails.add(
      skippedLinkedDirectoriesLimitation(skippedLinkedDirectories),
    );
  }
  if (unreadableDirectories > 0) {
    // 분석 범위 안에서 목록을 읽지 못한 디렉터리의 소스는 그래프에 없다. 건너뛰지
    // 않으면 디렉터리 하나로 색인 전체가 실패하고(#160), 조용히 건너뛰면 빈 결과가
    // "소스 없음"과 구분되지 않는다.
    limitationDetails.add(
      unreadableDirectoriesLimitation(unreadableDirectories),
    );
  }
  // 분석한 패키지(루트와 집계한 워크스페이스 멤버)가 요구하는 SDK보다 오래된
  // SDK로 해석했다. 오류로 만들지 않는다 — 그 SDK로도 대부분은 해석되며, 실제로
  // 해석하지 못한 파일은 source-* 한계가 따로 센다. 이 SDK·pubspec은 둘 다 전체
  // 결과 캐시 키 입력이라 캐시 적중이 이 한계를 가리거나 남기지 않는다.
  final sdkBelowMinimum = sdkBelowMinimumLimitation(sdkVersion, {
    'pubspec.yaml': pubspecContent,
    for (final member in workspace?.members ?? const <_WorkspaceMember>[])
      '${member.relPath}/pubspec.yaml': member.pubspecContent,
  });
  if (sdkBelowMinimum != null) limitationDetails.add(sdkBelowMinimum);
  // analysis options가 뺀 파일은 그래프에 없어 그 파일만 쓰는 선언이 미도달로
  // 보고된다. 조용히 빼면 analyzer 14.6부터 include 체인 exclude로 생긴 보고와
  // 이유가 출력에 드러나지 않는다.
  if (optionsExcludedFiles.isNotEmpty) {
    limitationDetails.add(
      _optionsExcludedFilesLimitation(optionsExcludedFiles),
    );
  }
  final uncachedInputs = <String>{
    for (final source in sources) ...facts[source]!.uncachedInputs,
  };
  if (uncachedInputs.isNotEmpty) {
    limitationDetails.add(
      '$uncachedInputsLimitationPrefix ${uncachedInputs.length} file(s) read '
      'through relative imports are outside the analysis cache key (outside '
      'the package root, or in a hidden or build directory); this result is '
      'not cached and the files that read them are analyzed on every run',
    );
  }
  // 열거한 파일을 analyzer가 해석하지 않으면 그 파일의 선언·참조가 그래프에 없다.
  // 조용히 빼면 그 파일에서만 쓰는 선언이 이유 없이 미도달로 보고된다.
  if (unresolvedFiles.isNotEmpty) {
    limitationDetails.add(_unresolvedFilesLimitation(unresolvedFiles));
  }
  if (workspace == null) {
    final workspaceMembers = _workspaceMemberPaths(pubspecContent);
    if (workspaceMembers.isNotEmpty) {
      // 워크스페이스 루트를 직접 스캔하면 멤버 패키지의 소스는 분석 대상
      // 디렉터리 밖이라 결과에 나타나지 않는다 — 빈 그래프가 "소스 없음"과
      // 구분되도록 선언된 멤버를 출력에 남긴다.
      limitationDetails.add(
        'workspace-members-not-indexed: ${workspaceMembers.join(', ')} are '
        'separate workspace packages; run dartograph on each member root',
      );
    }
  } else {
    // 집계된 범위를 출력에 남긴다 — 같은 루트의 단일 패키지 결과와 합집합
    // 결과가 limitation으로 구별돼야 스코프를 알 수 있다.
    if (workspace.members.isNotEmpty) {
      limitationDetails.add(
        'workspace-members-indexed: '
        '${workspace.members.map((member) => member.relPath).join(', ')} '
        'were analyzed as part of this workspace',
      );
    }
    if (workspace.skipped.isNotEmpty) {
      limitationDetails.add(
        'workspace-members-not-indexed: ${workspace.skipped.join(', ')} are '
        'declared but were not indexed (unreadable member directory or '
        'pubspec)',
      );
    }
    // 멤버가 자기 pubspec에 `workspace:`를 두면 pub은 그 멤버도 같은 해석에 넣는다.
    // 집계는 루트 목록만 따르므로, 알리지 않으면 중첩 멤버 소스가 빠진 결과가
    // "발견 없음"과 구분되지 않는다.
    limitationDetails.addAll(
      _nestedWorkspaceMembersLimitations(root, workspace.members, [
        ...sources,
        ...unresolvedFiles,
      ]),
    );
    // 멤버의 dartograph.yaml은 읽지 않는다 — 설정 경로는 스캔 루트 하나라
    // 멤버가 자체 설정을 두고도 적용되지 않는 사실을 출력에 남긴다.
    for (final member in workspace.members) {
      if (File(p.join(member.absPath, 'dartograph.yaml')).existsSync()) {
        limitationDetails.add(
          'workspace-member-config-ignored: ${member.relPath} has '
          'dartograph.yaml; member configs are not read during workspace '
          'aggregation',
        );
      }
    }
  }
  return AnalyzerGraphResult(
    graph: graph,
    limitations: limitations.toList()..sort((a, b) => a.index - b.index),
    limitationDetails: limitationDetails,
    retentionRoots: Map.unmodifiable(retentionRoots),
    configuredRoots: Set.unmodifiable(configuredRoots),
    packageName: manifest.name,
    declaredDependencies: manifest.dependencies,
    declaredDevDependencies: manifest.devDependencies,
    declaredDependencyOverrides: manifest.dependencyOverrides,
    packageImports: Map.unmodifiable(packageImports),
    complexity: Map.unmodifiable(complexity),
    includeGlobs: List.unmodifiable(scope.includeGlobs),
    excludeGlobs: List.unmodifiable(scope.excludeGlobs),
    metricsDistanceThreshold: scope.distanceThreshold,
    workspacePackages: [
      for (final member in workspace?.members ?? const <_WorkspaceMember>[])
        WorkspacePackage(
          path: member.relPath,
          name: member.name,
          dependencies: member.dependencies,
          devDependencies: member.devDependencies,
          dependencyOverrides: member.dependencyOverrides,
        ),
    ],
    metricsComplexityThreshold: scope.complexityThreshold,
    tokenSegments: List.unmodifiable(tokenSegments),
    packageLimitationDetails: Map.unmodifiable(packageLimitationDetails),
  );
}

/// 구성 밖 선언은 호출 여부를 입증하지 못한다. 실제 파일 의존 폐쇄만 보존한다.
/// parts와 import cycle도 한 번만 방문하며 다른 파일의 미사용 판정은 유지한다.
void _retainConditionalSources(
  Map<String, _UnitFacts> facts,
  Map<String, RetentionReason> roots,
) {
  final unitsByLibrary = <String, List<String>>{};
  for (final unit in facts.values) {
    final librarySource = unit.librarySource;
    if (librarySource != null) {
      (unitsByLibrary[librarySource] ??= []).add(unit.source);
    }
  }
  final pending = [for (final unit in facts.values) ...unit.conditionalSources];
  final visited = <String>{};
  while (pending.isNotEmpty) {
    final source = pending.removeLast();
    if (!visited.add(source)) continue;
    pending.addAll(unitsByLibrary[source] ?? const []);
    final unit = facts[source];
    if (unit == null) continue;
    pending.addAll(unit.dependencies);
    for (final node in unit.nodes) {
      roots.putIfAbsent(
        node.id,
        () => RetentionReason.conditionalConfiguration,
      );
    }
  }
}

/// pubspec에서 deps 감사가 쓰는 매니페스트 사실이다.
///
/// 이름·의존 섹션 키만 읽는다 — 버전 제약·sdk 조건은 선언 사실이 아니므로
/// 건드리지 않는다. 섹션 값이 map이 아니면 그 섹션을 비어 있는 것으로 둔다
/// (잘못된 형태의 pubspec은 analyzer가 이미 진단한다).
({
  String? name,
  List<String> dependencies,
  List<String> devDependencies,
  List<String> dependencyOverrides,
})
_manifestFacts(String? pubspecContent) {
  if (pubspecContent == null) {
    return (
      name: null,
      dependencies: const [],
      devDependencies: const [],
      dependencyOverrides: const [],
    );
  }
  final document = loadYaml(pubspecContent);
  List<String> keysOf(Object? section) {
    if (section is! YamlMap) return const [];
    return [for (final key in section.keys) '$key']..sort();
  }

  return (
    name: document is YamlMap && document['name'] is String
        ? document['name'] as String
        : null,
    dependencies: keysOf(document is YamlMap ? document['dependencies'] : null),
    devDependencies: keysOf(
      document is YamlMap ? document['dev_dependencies'] : null,
    ),
    dependencyOverrides: keysOf(
      document is YamlMap ? document['dependency_overrides'] : null,
    ),
  );
}

/// pubspec `workspace:` 키가 선언한 멤버 경로 목록이다(정렬).
///
/// pub 워크스페이스 루트는 자신의 패키지 소스와 별개로 멤버 패키지를 열거한다 —
/// 멤버 소스는 스캔 루트의 분석 대상 디렉터리(lib·test 등) 밖에 있으므로 직접
/// 스캔해도 결과에 나타나지 않는다. 목록 형태가 아니거나 파싱할 수 없으면
/// 워크스페이스가 아닌 것으로 본다(잘못된 pubspec은 analyzer가 진단한다).
List<String> _workspaceMemberPaths(String? pubspecContent) {
  if (pubspecContent == null) return const [];
  final Object? document;
  try {
    document = loadYaml(pubspecContent);
  } on Object {
    return const [];
  }
  if (document is! YamlMap) return const [];
  final workspace = document['workspace'];
  if (workspace is! YamlList) return const [];
  return [
    for (final entry in workspace)
      if (entry is String) entry,
  ]..sort();
}

/// `--workspace`가 집계하지 않은 중첩 워크스페이스 멤버를 센 limitation 줄이다.
///
/// pub은 멤버 pubspec의 `workspace:`가 선언한 패키지(중첩 워크스페이스)도 같은
/// 해석(루트 package config)에 넣지만, 집계는 루트 pubspec의 목록만 따른다. 집계한
/// 멤버 [members]에서 시작해 선언된 중첩 멤버의 pubspec을 다시 따라가며(방문 집합,
/// 깊이 상한 [_nestedWorkspaceDepthLimit]) 선언한 패키지마다 항목을 펼친다
/// ([_expandNestedWorkspaceEntries]). [root]는 링크를 푼 스캔 루트의 절대 경로다.
///
/// 펼친 디렉터리 중 루트 목록으로 이미 집계한 멤버와, [analyzedFiles](분석 대상으로
/// 열거한 파일의 루트 기준 POSIX 경로) 가운데 가장 가까운 패키지가 그 디렉터리인
/// 파일이 있는 디렉터리([_analyzedPackageDirectories])는 세지 않는다. 멤버의 표준
/// 소스 디렉터리(예: `pkgs/a/example`) 안에 있어 통째로 분석되거나
/// `source_packages`여서 `lib/`가 분석되는 경우다(그 밖은 `source_packages`의
/// 계약대로 분석하지 않는다). 그 안의 다른 패키지만 분석되는 디렉터리는 센다.
/// Dart 파일이 하나도 없는 중첩 멤버도 센다.
///
/// pub이 넣는데 분석하지 않는 것은 이름을 대거나 세고, 조용히 빼지 않는다.
/// 펼치지 못한 글롭은 이유와 함께 패턴으로, 숨김·`build` 디렉터리를 고를 수 있는
/// 글롭은 패턴 글자만 보고 따로, 따라가지 않은 pubspec은 이유별로 센다.
List<String> _nestedWorkspaceMembersLimitations(
  String root,
  List<_WorkspaceMember> members,
  List<String> analyzedFiles,
) {
  final aggregated = {for (final member in members) member.relPath};
  final analyzed = _analyzedPackageDirectories(root, analyzedFiles);
  final budget = _GlobExpansionBudget(_nestedWorkspaceGlobBudget);
  final lines = <String>[];
  final visited = {...aggregated};
  final unfollowed = <String, Set<String>>{};
  final pending = Queue<(String, String, int)>.of([
    for (final member in members) (member.relPath, member.pubspecContent, 0),
  ]);
  while (pending.isNotEmpty) {
    final (declarer, pubspec, depth) = pending.removeFirst();
    final expansion = _expandNestedWorkspaceEntries(
      root,
      declarer,
      _workspaceMemberPaths(pubspec),
      budget,
    );
    final unindexed = [
      for (final directory in expansion.directories)
        if (!aggregated.contains(directory) && !analyzed.contains(directory))
          directory,
    ]..sort();
    final listed = unindexed.map(_echoedPath).toList();
    if (unindexed.isNotEmpty) {
      lines.add(
        'workspace-members-not-indexed: ${_firstPaths(listed)} are nested '
        'workspace members declared by $declarer; --workspace aggregates only '
        'the members listed in the root pubspec; run dartograph on each '
        'member root',
      );
    }
    if (expansion.patterns.isNotEmpty) {
      final patterns = [
        for (final (pattern, reason) in expansion.patterns)
          '${_echoedPath(p.posix.normalize(p.posix.join(declarer, pattern)))} '
              '($reason)',
      ]..sort();
      lines.add(
        'workspace-members-not-indexed: workspace member globs declared by '
        '$declarer were not expanded: ${_firstPaths(patterns)}; the packages '
        'they match are not aggregated as workspace members (their files are '
        'analyzed only when they lie in an analyzed source directory); run '
        'dartograph on each member root',
      );
    }
    if (expansion.reachHidden.isNotEmpty) {
      final globs = [
        for (final pattern in expansion.reachHidden)
          _echoedPath(p.posix.normalize(p.posix.join(declarer, pattern))),
      ]..sort();
      lines.add(
        'workspace-members-not-indexed: hidden or build directories that '
        '${_firstPaths(globs)} can match are not matched by dartograph (pub '
        'includes the packages there); run dartograph on each member root',
      );
    }
    for (final directory in expansion.directories) {
      if (!visited.add(directory)) continue;
      final read = _readNestedWorkspacePubspec(root, directory);
      final content = read.content;
      if (read.unfollowed != null) {
        unfollowed.putIfAbsent(read.unfollowed!, () => {}).add(directory);
      } else if (content == null) {
        continue;
      } else if (depth + 1 < _nestedWorkspaceDepthLimit) {
        pending.add((directory, content, depth + 1));
      } else if (_workspaceMemberPaths(content).isNotEmpty) {
        unfollowed.putIfAbsent(_depthReason, () => {}).add(directory);
      }
    }
  }
  for (final reason in _unfollowedReasons) {
    final directories = unfollowed[reason];
    if (directories == null) continue;
    lines.add(
      'workspace-members-not-indexed: workspace members that '
      '${_firstPaths((directories.toList()..sort()).map(_echoedPath).toList())} '
      'may declare were not '
      'followed ($reason); run dartograph on each member root',
    );
  }
  return lines;
}

/// 중첩 pubspec을 따라가지 않은 이유다. 출력 순서도 이 순서다.
const _depthReason = 'nesting deeper than $_nestedWorkspaceDepthLimit levels';
const _hiddenReason = 'hidden or build directory';
const _linkedReason = 'linked pubspec';
const _unreadableReason = 'unreadable pubspec';
const _unfollowedReasons = [
  _depthReason,
  _hiddenReason,
  _linkedReason,
  _unreadableReason,
];

/// 정렬된 [paths]의 앞 세 개와 나머지 수다(`a, b, c and 2 more`).
///
/// 글롭 하나가 수천 패키지를 고를 수 있고, 이 줄은 모든 finding에 붙는다.
/// `options-excluded-files:`·`unresolved-files:`와 같은 규칙으로 줄 길이를 묶는다.
String _firstPaths(List<String> paths) {
  const shown = 3;
  final listed = paths.take(shown).join(', ');
  return paths.length > shown
      ? '$listed and ${paths.length - shown} more'
      : listed;
}

/// 중첩 멤버 줄이 경로·패턴 하나를 반향하는 최대 rune 수다.
const _echoedPathLimit = 200;

/// [path]가 [_echoedPathLimit] rune을 넘으면 자르고 `…`를 붙인다.
///
/// 경로는 저장소의 pubspec 항목에서 온다. 30만 자짜리 글롭이 모든 finding에
/// 실리지 않게 한다(제어 문자는 리포터가 이스케이프한다).
String _echoedPath(String path) => path.runes.length > _echoedPathLimit
    ? '${String.fromCharCodes(path.runes.take(_echoedPathLimit))}…'
    : path;

/// 중첩 워크스페이스 pubspec을 따라가는 깊이 상한이다.
///
/// 방문 집합이 순환을 끊으므로 상한은 병적인 깊이에서 일을 묶는 장치다. 상한에
/// 닿아 따라가지 않은 pubspec이 다시 멤버를 선언하면 그 패키지를 따로 센다.
const _nestedWorkspaceDepthLimit = 32;

/// 분석 한 번에서 모든 글롭을 펼치는 데 쓰는 일의 상한이다.
///
/// 디렉터리 항목 하나를 글롭 마디 하나와 견주는 비용을 (이름 길이 + 1) ×
/// (마디 길이 + 1)로 센다([_matchesWildcardSegment]의 최악 단계 수의 위쪽 한계).
/// 디렉터리 목록은 처음 읽을 때 [_globListingCost] + 항목 수로 센다(같은 분석의
/// 다른 글롭은 기억한 목록을 쓴다). 다 쓰면 나머지 글롭은 펼치지 않고 패턴으로
/// 센다.
const _nestedWorkspaceGlobBudget = 5000000;

/// 디렉터리 목록 하나를 처음 읽는 고정 비용이다(시스템 호출 비용을 비교 단계로 환산).
const _globListingCost = 1000;

/// 분석 한 번 동안 글롭 펼치기가 나눠 쓰는 예산과 디렉터리 목록 기억이다.
final class _GlobExpansionBudget {
  _GlobExpansionBudget(this._remaining);

  int _remaining;

  /// 읽은 디렉터리(절대 경로)의 항목: 이름과 디렉터리 링크·디렉터리 여부다.
  final _listings = <String, List<_GlobListingEntry>>{};

  /// [_listings]의 이름(Windows는 소문자) → 항목이다. 글자 마디를 찾을 때 쓴다.
  final _byName = <String, Map<String, _GlobListingEntry>>{};

  /// [cost]만큼 쓸 수 있으면 쓰고 참이다. 모자라면 남은 예산을 모두 버린다 —
  /// 그 뒤의 글롭도 모두 패턴으로 세어 결과가 처리 순서에 덜 기대게 한다.
  bool spend(int cost) {
    if (cost > _remaining) {
      _remaining = 0;
      return false;
    }
    _remaining -= cost;
    return true;
  }

  /// [directory]의 항목을 이름순으로 돌려준다. 처음 읽을 때 예산을 쓰고, 모자라면
  /// null이다. 링크는 따라가지 않고 링크가 디렉터리를 가리키는지만 기록한다.
  List<_GlobListingEntry>? list(String directory) {
    final known = _listings[directory];
    if (known != null) return known;
    final children = Directory(directory).listSync(followLinks: false);
    if (!spend(_globListingCost + children.length)) return null;
    final listing = [
      for (final child in children)
        (
          name: p.basename(child.path),
          link: child is Link,
          directory:
              child is Directory ||
              (child is Link && FileSystemEntity.isDirectorySync(child.path)),
        ),
    ]..sort((a, b) => a.name.compareTo(b.name));
    final caseSensitive = p.style != p.Style.windows;
    _byName[directory] = {
      for (final entry in listing)
        caseSensitive ? entry.name : entry.name.toLowerCase(): entry,
    };
    return _listings[directory] = listing;
  }

  /// [directory]에서 이름이 [name]인 항목이다([list]의 기억을 쓴다). 예산이
  /// 모자라면 null, 없으면 [_missingListingEntry]다.
  _GlobListingEntry? find(String directory, String name) {
    if (list(directory) == null || !spend(name.length + 1)) return null;
    final key = p.style != p.Style.windows ? name : name.toLowerCase();
    return _byName[directory]![key] ?? _missingListingEntry;
  }
}

/// 글롭 펼치기가 기억하는 디렉터리 항목 하나다.
typedef _GlobListingEntry = ({String name, bool link, bool directory});

/// [_GlobExpansionBudget.find]가 찾지 못한 항목을 나타낸다.
const _GlobListingEntry _missingListingEntry = (
  name: '',
  link: false,
  directory: false,
);

/// [analyzedFiles](루트 기준 POSIX 경로)마다 가장 가까운 패키지 디렉터리의 집합이다.
///
/// 파일의 디렉터리에서 루트로 올라가며 `pubspec.yaml`이 있는 첫 디렉터리가 그
/// 파일의 패키지다(루트는 `.`). 디렉터리마다 결과를 기억해 한 번만 확인한다. 이 키는
/// 분석 캐시 키가 해시하는 pubspec(숨김·`build` 밖)으로만 정해진다.
Set<String> _analyzedPackageDirectories(
  String root,
  List<String> analyzedFiles,
) {
  final nearest = <String, String>{};
  String packageOf(String directory) {
    final walked = <String>[];
    var current = directory;
    String package;
    while (true) {
      final known = nearest[current];
      if (known != null) {
        package = known;
        break;
      }
      walked.add(current);
      if (current == '.' ||
          File(
            p.joinAll([root, ...p.posix.split(current), 'pubspec.yaml']),
          ).existsSync()) {
        package = current;
        break;
      }
      current = p.posix.dirname(current);
    }
    for (final directory in walked) {
      nearest[directory] = package;
    }
    return package;
  }

  return {for (final file in analyzedFiles) packageOf(p.posix.dirname(file))};
}

/// [declarer](스캔 루트 기준 POSIX 경로)의 `workspace:` 항목 [entries]를 펼친다.
///
/// `directories`는 루트 기준 POSIX 경로, `patterns`는 펼치지 못한 항목과 이유,
/// `reachHidden`은 숨김·`build` 디렉터리 이름에 맞을 수 있는 글롭이다(뒤 둘은
/// 선언한 패키지 기준). pub(Dart 3.13.3에서 확인)은 항목을 그 패키지 기준으로 읽고,
/// 언어 버전 3.11부터 글롭을 받아 `pubspec.yaml`이 있는 디렉터리(숨김 포함)를 고르고,
/// 맞는 것이 없으면 `pub get`이 실패한다.
///
/// - 절대 경로나 `..` 마디가 든 항목은 건너뛴다. pub이 그런 워크스페이스를
///   거부하고(`../other` 확인), 루트 해석도 스캔 루트 밖을 읽지 않는다.
/// - 글롭이 아닌 항목은 그대로 디렉터리다(없어도 센다).
/// - `**`·`[...]`·`{...}`·`\`가 든 글롭은 펼치지 않는다. 패키지 `glob`의 정규식
///   매처를 저장소가 고른 패턴에 쓰지 않는다(`PathGlob` 문서의 역추적 비용).
/// - `*`·`?`만 쓰는 글롭은 [_expandWildcardEntry]가 펼친다.
({
  List<String> directories,
  List<(String, String)> patterns,
  List<String> reachHidden,
})
_expandNestedWorkspaceEntries(
  String root,
  String declarer,
  List<String> entries,
  _GlobExpansionBudget budget,
) {
  final directories = <String>{};
  final patterns = <String, String>{};
  final reachHidden = <String>{};
  for (final entry in entries) {
    final relative = p.posix.normalize(entry.trim());
    if (relative.isEmpty ||
        p.posix.isAbsolute(relative) ||
        p.posix.split(relative).contains('..')) {
      continue;
    }
    if (!relative.contains(_wildcardCharacters)) {
      directories.add(p.posix.normalize(p.posix.join(declarer, relative)));
      continue;
    }
    if (relative.contains(_unexpandedGlobSyntax)) {
      patterns[relative] = 'unsupported glob syntax';
      continue;
    }
    if (p.posix
        .split(relative)
        .any((segment) => _wildcardSegmentReachesHidden(segment))) {
      reachHidden.add(relative);
    }
    final expanded = _expandWildcardEntry(root, declarer, relative, budget);
    if (expanded.failure != null) {
      patterns[relative] = expanded.failure!;
    } else if (expanded.matches.isEmpty) {
      patterns[relative] =
          'no package directory matches outside hidden and build directories';
    } else {
      directories.addAll(expanded.matches);
    }
  }
  return (
    directories: directories.toList(),
    patterns: [for (final entry in patterns.entries) (entry.key, entry.value)],
    reachHidden: reachHidden.toList(),
  );
}

/// 글롭 마디 [segment]가 숨김 디렉터리 이름(`.`로 시작)이나 [indexExcludedDirectories]
/// 이름에 맞을 수 있는지다. 패턴 글자만 본다 — 그런 디렉터리의 pubspec은 분석 캐시
/// 키에 없어서, 실제 디렉터리를 보고 판정하면 캐시 적중이 낡은 줄을 낸다.
bool _wildcardSegmentReachesHidden(String segment) {
  if (!segment.contains(_wildcardCharacters)) return false;
  final caseSensitive = p.style != p.Style.windows;
  final pattern = caseSensitive ? segment : segment.toLowerCase();
  return pattern.startsWith('*') ||
      pattern.startsWith('?') ||
      pattern.startsWith('.') ||
      indexExcludedDirectories.any(
        (name) => _matchesWildcardSegment(pattern, name),
      );
}

/// 이름이 분석 캐시 키 밖(숨김이거나 [indexExcludedDirectories])인 디렉터리인지다.
bool _outsideCacheKey(String name) =>
    name.startsWith('.') || indexExcludedDirectories.contains(name);

/// `*`·`?`만 쓰는 글롭 [relative]를 [declarer] 아래에서 펼친다(루트 기준 경로).
///
/// 마디 수만큼만 내려가고, 숨김·`build` 디렉터리는 고르거나 지나가지 않는다(분석
/// 캐시 키 밖). 디렉터리 링크는 따라가지 않는다 — 글자 마디나 와일드카드 마디가
/// 링크를 지나야 하면 `failure`다(`l1 -> .`·`l2 -> .` 같은 링크로 일이 거듭
/// 늘어나지 않는다). 읽지 못한 디렉터리, [budget] 소진도 `failure`다.
({List<String> matches, String? failure}) _expandWildcardEntry(
  String root,
  String declarer,
  String relative,
  _GlobExpansionBudget budget,
) {
  final caseSensitive = p.style != p.Style.windows;
  var frontier = [declarer];
  try {
    for (final segment in p.posix.split(relative)) {
      final next = <String>[];
      final pattern = caseSensitive ? segment : segment.toLowerCase();
      for (final directory in frontier) {
        final absolute = p.joinAll([root, ...p.posix.split(directory)]);
        if (!segment.contains(_wildcardCharacters)) {
          if (_outsideCacheKey(segment)) {
            return (
              matches: const [],
              failure: 'crosses a hidden or build directory',
            );
          }
          final child = budget.find(absolute, segment);
          if (child == null) {
            return (matches: const [], failure: 'expansion budget exhausted');
          }
          if (!child.directory) continue;
          if (child.link) {
            return (matches: const [], failure: 'crosses a directory link');
          }
          next.add(p.posix.join(directory, child.name));
          continue;
        }
        final children = budget.list(absolute);
        if (children == null) {
          return (matches: const [], failure: 'expansion budget exhausted');
        }
        for (final child in children) {
          final name = child.name;
          if (!budget.spend((name.length + 1) * (segment.length + 1))) {
            return (matches: const [], failure: 'expansion budget exhausted');
          }
          if (!child.directory ||
              _outsideCacheKey(name) ||
              !_matchesWildcardSegment(
                pattern,
                caseSensitive ? name : name.toLowerCase(),
              )) {
            continue;
          }
          if (child.link) {
            return (matches: const [], failure: 'crosses a directory link');
          }
          next.add(p.posix.join(directory, name));
        }
      }
      frontier = next;
    }
  } on FileSystemException {
    return (matches: const [], failure: 'an unreadable directory');
  }
  return (
    matches: [
      for (final directory in frontier)
        if (File(
          p.joinAll([root, ...p.posix.split(directory), 'pubspec.yaml']),
        ).existsSync())
          directory,
    ],
    failure: null,
  );
}

/// [name]이 `*`(0자 이상)·`?`(한 글자)만 쓰는 글롭 마디 [pattern]에 맞는지다.
///
/// 마지막 `*` 하나로만 되돌아가는 탐욕 매처라 최악 비용이 O(이름 × 패턴)이다.
bool _matchesWildcardSegment(String pattern, String name) {
  var patternIndex = 0;
  var nameIndex = 0;
  var star = -1;
  var resume = 0;
  while (nameIndex < name.length) {
    if (patternIndex < pattern.length &&
        (pattern[patternIndex] == '?' ||
            pattern[patternIndex] == name[nameIndex])) {
      patternIndex++;
      nameIndex++;
    } else if (patternIndex < pattern.length && pattern[patternIndex] == '*') {
      star = patternIndex++;
      resume = nameIndex;
    } else if (star >= 0) {
      patternIndex = star + 1;
      nameIndex = ++resume;
    } else {
      return false;
    }
  }
  while (patternIndex < pattern.length && pattern[patternIndex] == '*') {
    patternIndex++;
  }
  return patternIndex == pattern.length;
}

/// 중첩 멤버 [directory](루트 기준 POSIX 경로)의 pubspec을 읽는다.
///
/// `content`는 따라갈 pubspec 내용이고, `unfollowed`는 따라가지 않은 이유다. 둘 다
/// null이면 pubspec이 없다(그 디렉터리는 패키지가 아니므로 더 선언할 것이 없다).
/// - 경로에 숨김·`build` 마디가 있으면 파일을 보지 않고 [_hiddenReason]이다(그
///   pubspec은 분석 캐시 키에 없다).
/// - 경로 어딘가가 링크라 실제 위치가 다르면 [_linkedReason]이다(루트 해석이 symlink
///   멤버를 건너뛰는 것과 같은 경계, `loop -> .` 같은 링크로 같은 pubspec을 거듭
///   읽지 않는다).
/// - 상한(1 MiB) 초과·UTF-8 아님·장치 파일·읽기 실패는 [_unreadableReason]이다.
({String? content, String? unfollowed}) _readNestedWorkspacePubspec(
  String root,
  String directory,
) {
  if (p.posix.split(directory).any(_outsideCacheKey)) {
    return (content: null, unfollowed: _hiddenReason);
  }
  final path = p.joinAll([root, ...p.posix.split(directory), 'pubspec.yaml']);
  final file = File(path);
  try {
    if (!regularFileExistsSync(file)) {
      return (content: null, unfollowed: null);
    }
    if (!p.equals(p.normalize(file.resolveSymbolicLinksSync()), path)) {
      return (content: null, unfollowed: _linkedReason);
    }
    return (content: readConfigurationSync(file), unfollowed: null);
  } on Exception {
    return (content: null, unfollowed: _unreadableReason);
  }
}

/// pub `workspace:` 글롭의 와일드카드 문자다(이것이 없으면 글롭이 아니다).
final _wildcardCharacters = RegExp(r'[*?\[\]{}\\]');

/// 펼치지 않는 글롭 문법이다: `**`, 문자 클래스, 선택지, 이스케이프.
final _unexpandedGlobSyntax = RegExp(r'\*\*|[\[\]{}\\]');

/// `--workspace` 집계에서 분석할 워크스페이스 멤버 하나다.
final class _WorkspaceMember {
  const _WorkspaceMember({
    required this.relPath,
    required this.absPath,
    required this.name,
    required this.pubspecContent,
    required this.dependencies,
    required this.devDependencies,
    required this.dependencyOverrides,
  });

  /// 스캔 루트 기준 posix 상대 경로다(예: `pkgs/pkg_a`).
  final String relPath;

  /// 정규화된 절대 경로다(심볼릭 링크는 풀지 않는다 — 어휘적 경계).
  final String absPath;

  /// 멤버 pubspec의 패키지 이름이다.
  final String name;

  /// 멤버 pubspec 내용이다(플러그인·build.yaml 보존과 deps 감사 입력).
  final String pubspecContent;

  /// 멤버 pubspec `dependencies` 섹션의 선언 패키지 이름이다(정렬).
  final List<String> dependencies;

  /// 멤버 pubspec `dev_dependencies` 섹션의 선언 패키지 이름이다(정렬).
  final List<String> devDependencies;

  /// 멤버 pubspec `dependency_overrides` 섹션의 선언 패키지 이름이다(정렬).
  final List<String> dependencyOverrides;
}

/// `--workspace` 집계 해석 결과다.
final class _WorkspaceSpec {
  const _WorkspaceSpec({
    required this.members,
    required this.skipped,
    required this.skippedAbsPaths,
  });

  /// 색인된 멤버다(relPath 정렬).
  final List<_WorkspaceMember> members;

  /// 선언됐지만 색인하지 못한 항목의 표기다(정렬, 중복 제거).
  final List<String> skipped;

  /// [skipped] 항목의 절대 경로다 — 비문자열 항목 등 경로로 정규화할 수
  /// 없는 표기는 들어 있지 않을 수 있다.
  final List<String> skippedAbsPaths;
}

/// `--workspace` 집계가 쓸 워크스페이스 멤버를 해석한다.
///
/// 루트 pubspec이 없거나 `workspace:` 멤버 목록을 선언하지 않으면
/// [ProjectConfigurationException]이다 — 플래그를 명시적으로 요구한 분석이 조용히
/// 단일 패키지로 내려가지 않는다. 루트·멤버 pubspec이 YAML이 아니면 그 파일을
/// 짚는 같은 실패다. 경로가 잘못됐거나 디렉터리·pubspec이 없는 멤버와 symlink
/// 멤버 경로는 건너뛰고 `skipped`에 남긴다 — symlink는 해석 경로가 어휘적
/// 접두사와 어긋나 루트 밖 읽기로 이어진다. 선언된 멤버가 전부 건너뛰어지거나
/// 멤버 pubspec 이름이 잘못되면 역시 [ProjectConfigurationException]이다(모두
/// [FormatException]이라 종료 코드 2 계약은 그대로다).
_WorkspaceSpec _resolveWorkspace(String root, String? pubspecContent) {
  if (pubspecContent == null) {
    throw const ProjectConfigurationException(
      '--workspace requires a pub workspace root: the package root has no '
      'pubspec.yaml',
    );
  }
  // 깨진 pubspec을 '멤버 선언 없음'으로 뭉개지 않는다. --workspace 없이 같은 루트를
  // 분석할 때와 같은 진단(줄·열 포함)이 나야 원인을 고칠 수 있다.
  final document = readProjectConfiguration(
    'pubspec.yaml',
    () => loadYaml(pubspecContent),
  );
  final workspace = document is YamlMap ? document['workspace'] : null;
  if (workspace is! YamlList || workspace.isEmpty) {
    throw const ProjectConfigurationException(
      '--workspace requires a pub workspace root: pubspec.yaml declares no '
      'workspace members',
    );
  }
  final members = <String, _WorkspaceMember>{};
  final skipped = <String>{};
  final skippedAbsPaths = <String>{};
  // 루트 자체는 symlink 조상을 가질 수 있다(/var→/private/var) — 멤버가
  // 자기 경로 안에 링크를 숨기는지만 검사하려면 해석된 루트를 기준으로 비교한다.
  final canonicalRoot = p.normalize(Directory(root).resolveSymbolicLinksSync());
  for (final entry in workspace) {
    if (entry is! String || entry.trim().isEmpty) {
      skipped.add('$entry');
      continue;
    }
    final rel = p.posix.normalize(entry);
    final abs = p.normalize(p.joinAll([root, ...rel.split('/')]));
    final canonicalMember = p.normalize(
      p.joinAll([canonicalRoot, ...rel.split('/')]),
    );
    if (p.isAbsolute(rel) ||
        rel == '.' ||
        rel.split('/').contains('..') ||
        !isPathWithinRoot(abs, root) ||
        !Directory(abs).existsSync() ||
        !File(p.join(abs, 'pubspec.yaml')).existsSync() ||
        // 멤버 경로 자체가 symlink면 analyzer가 보고하는 해석 경로와 어휘적
        // 멤버 접두사가 어긋나 루트 밖 파일을 탈출 기록 없이 읽는다 —
        // source_packages와 같은 비symlink 계약으로 건너뛴다.
        !p.equals(
          p.normalize(Directory(abs).resolveSymbolicLinksSync()),
          canonicalMember,
        ) ||
        // 멤버 pubspec만 바깥을 가리키는 symlink여도 같은 탈출 읽기다 —
        // 이름 검증·매니페스트·plugin 스캔이 전부 그 내용을 먹는다.
        !p.equals(
          p.normalize(
            File(p.join(abs, 'pubspec.yaml')).resolveSymbolicLinksSync(),
          ),
          p.join(canonicalMember, 'pubspec.yaml'),
        )) {
      skipped.add(rel);
      skippedAbsPaths.add(abs);
      continue;
    }
    final memberPubspec = readConfigurationSync(
      File(p.join(abs, 'pubspec.yaml')),
    );
    final memberDocument = readProjectConfiguration(
      p.posix.join(rel, 'pubspec.yaml'),
      () => loadYaml(memberPubspec),
    );
    final name = memberDocument is YamlMap ? memberDocument['name'] : null;
    if (name is! String ||
        !RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$').hasMatch(name)) {
      throw ProjectConfigurationException(
        'workspace member pubspec name must be a valid package name: $rel',
      );
    }
    final manifest = _manifestFacts(memberPubspec);
    members.putIfAbsent(
      rel,
      () => _WorkspaceMember(
        relPath: rel,
        absPath: abs,
        name: name,
        pubspecContent: memberPubspec,
        dependencies: manifest.dependencies,
        devDependencies: manifest.devDependencies,
        dependencyOverrides: manifest.dependencyOverrides,
      ),
    );
  }
  if (members.isEmpty) {
    throw ProjectConfigurationException(
      '--workspace resolved no members: every declared workspace entry was '
      'skipped (${(skipped.toList()..sort()).join(', ')})',
    );
  }
  final ordered = members.keys.toList()..sort();
  return _WorkspaceSpec(
    members: [for (final rel in ordered) members[rel]!],
    skipped: skipped.toList()..sort(),
    skippedAbsPaths: skippedAbsPaths.toList()..sort(),
  );
}

/// 멤버 소스의 `project:` ID를 그 멤버 패키지 기준 상대 경로로 바꾼다.
///
/// [memberRelPaths]는 긴 것 먼저 정렬돼 있어야 한다(중첩 경로 방어).
/// 멤버 밖 소스는 입력을 그대로 돌려준다.
String _packageRelativeSource(String source, List<String> memberRelPaths) {
  for (final rel in memberRelPaths) {
    final prefix = 'project:$rel/';
    if (source.startsWith(prefix)) {
      return 'project:${source.substring(prefix.length)}';
    }
  }
  return source;
}

/// `build.yaml`의 builder factory를 보존 루트로 삼는다. 읽을 수 있으면 true다.
///
/// `builders.*.builder_factories`(목록)와 `post_process_builders.*.
/// builder_factory`(단수)의 이름을 `import:`가 가리키는 라이브러리의 선언으로
/// 해석한다. `package:` URI는 그대로 쓰고 상대 경로는 이 패키지의 `lib/`
/// 라이브러리로 해석한다 — 두 형태가 그래프 노드 ID와 일치해야 매치된다.
/// build.yaml이 없으면 아무것도 하지 않는다(플러그인이 아닌 패키지의 정상
/// 상태이며 한계가 아니다).
bool _addBuildRunnerRoots(
  String root,
  CodeGraph graph,
  Map<String, RetentionReason> roots,
  String? pubspecContent,
  List<String> limitationDetails,
) {
  final file = File(p.join(root, 'build.yaml'));
  if (!file.existsSync()) return true;
  final Object? document;
  try {
    document = loadYaml(readConfigurationSync(file));
  } on Object {
    return false;
  }
  if (document is! YamlMap) return true;
  final name = pubspecContent == null
      ? null
      : switch (loadYaml(pubspecContent)) {
          YamlMap map when map['name'] is String => map['name'] as String,
          _ => null,
        };
  void addFactory(String? libraryId, String factory) {
    if (libraryId == null || factory.isEmpty) return;
    final id = '$libraryId::$factory';
    if (graph.containsNode(id)) {
      roots.putIfAbsent(id, () => RetentionReason.buildRunner);
      return;
    }
    limitationDetails.add(
      'build-yaml-builder-unresolved: $id was declared but not found',
    );
  }

  String? libraryIdOf(Object? import) {
    if (import is! String || import.isEmpty) return null;
    if (import.startsWith('package:')) return import;
    // `lib/…` 상대 경로는 이 패키지의 라이브러리 ID로 해석한다.
    final normalized = import.startsWith('./') ? import.substring(2) : import;
    if (!normalized.startsWith('lib/') || name == null) return null;
    return 'package:$name/${normalized.substring('lib/'.length)}';
  }

  void addEntries(Object? section, {required bool listValue}) {
    if (section is! YamlMap) return;
    for (final entry in section.entries) {
      final value = entry.value;
      if (value is! YamlMap) continue;
      // 컬렉션 리터럴의 if-else는 else가 안쪽 if에 붙어 목록·단일 분기가
      // 어긋난다 — 명령형으로 분리한다.
      final rawFactories = listValue
          ? value['builder_factories']
          : value['builder_factory'];
      final factories = <String>[
        if (rawFactories is YamlList)
          ...rawFactories.whereType<String>()
        else if (rawFactories is String)
          rawFactories,
      ];
      if (factories.isEmpty) continue;
      final libraryId = libraryIdOf(value['import']);
      if (libraryId == null) {
        // import를 해석하지 못했는데 factory가 선언돼 있으면 조용히 넘기지
        // 않는다 — 실제로 보존되지 않은 빌더 루트는 한계로 남긴다.
        final rawImport = value['import'];
        limitationDetails.add(
          'build-yaml-import-unresolved: ${entry.key} declares builder '
          'factories but its import (${rawImport ?? 'missing'}) could not '
          'be interpreted',
        );
        continue;
      }
      for (final factory in factories) {
        addFactory(libraryId, factory);
      }
    }
  }

  addEntries(document['builders'], listValue: true);
  addEntries(document['post_process_builders'], listValue: false);
  return true;
}

/// 증분 실행이 쓰는 입력 해시를 한 번의 파일 순회로 모은다.
///
/// 단위 파일은 파일별 키의 내용 부분이 되고, 나머지 분석 입력(설정 파일·package
/// config·의존 패키지 `lib`·표준 디렉터리 밖 `.dart`)은 설정 지문이 된다. 단위
/// 파일을 지문에 넣으면 파일 하나만 바뀌어도 전체가 무효화되므로 뺀다.
Future<({Map<String, String> unitHashes, String configFingerprint})>
_incrementalInputs(
  String root,
  Set<String> unitSources, {
  Set<String>? linkEscapes,
  bool aggregateWorkspace = false,
}) async {
  final unitHashes = <String, String>{};
  final inputs = <String>[];
  final mappings = <_PathMapping>[];
  for (final file in await _analysisInputFiles(
    root,
    linkEscapes: linkEscapes,
    pathMappings: mappings,
  )) {
    final relative = p.posix.joinAll(
      p.relative(file.path, from: root).split(p.separator),
    );
    final digest = fileContentHash(file);
    if (unitSources.contains(relative)) {
      unitHashes[relative] = digest;
      continue;
    }
    inputs.add('$relative\u0000$digest');
  }
  for (final source in unitSources) {
    if (unitHashes.containsKey(source)) continue;
    // 방어: 분석 입력 열거에 없는 분석 대상(경계 밖 링크 등)도 키를 갖는다.
    // 열거가 건너뛰는 디렉터리(`build` 등) 안 단위는 여기서 처음 읽힌다. 그래서
    // 장치·FIFO 링크는 해시하기 전에 거부한다 — 해석보다 먼저라 analyzer 읽기
    // 경계가 막기 전에 이 해시가 FIFO에서 영구 대기한다.
    final file = File(p.join(root, source));
    if (!regularFileExistsSync(file)) continue;
    unitHashes[source] = fileContentHash(file);
  }
  // 경로 대응은 어느 유닛의 것인지 가리지 않고 설정 지문에 넣는다 — 대상만 바뀐
  // 링크·패키지 루트는 파일 내용이 그대로여도 import가 묶이는 선언을 바꾼다.
  inputs
    ..add('\u0000path-mappings')
    ..addAll(_mappingLines(root, mappings).map((line) => line.text));
  final fingerprint = sha256
      .convert(
        utf8.encode(
          '$_cacheIdentity\u0000${aggregateWorkspace ? 'w1' : 'w0'}\u0000'
          '${inputs.join('\u0000')}\u0000',
        ),
      )
      .toString();
  return (unitHashes: unitHashes, configFingerprint: fingerprint);
}

/// 해석한 파일의 내용이 해석 중에 바뀌지 않았는지 확인한다.
///
/// 바뀌었으면 이번 사실은 이미 낡은 키에 묶여 있으므로 캐시를 갱신하지 않는다
/// (전체 결과 캐시가 쓰기 전에 키를 다시 확인하는 것과 같은 경계다). 다시 읽는
/// 비용은 이번 실행이 이미 해석한 파일 수에 비례한다.
Future<bool> _incrementalInputsUnchanged(
  String root,
  Set<String> resolvedSources,
  ({Map<String, String> unitHashes, String configFingerprint}) inputs,
) async {
  for (final source in resolvedSources) {
    final before = inputs.unitHashes[source];
    if (before == null) return false;
    final file = File(p.join(root, source));
    if (!file.existsSync()) return false;
    if (fileContentHash(file) != before) return false;
  }
  return true;
}

/// [rootPath] 아래 표준 소스 디렉터리의 resolved unit을 결정적 순서로 돌려준다.
///
/// 그래프가 아닌 다른 analyzer 사실(예: 런타임 의존성)을 읽는 모듈이 쓴다. 같은
/// 파일 열거·SDK 탐색·컨텍스트 선택 규칙을 공유해, 그래프와 다른 사실이 서로
/// 다른 파일 집합을 보지 않게 한다. 그래프 캐시는 그래프 전용이므로 여기서는
/// 읽지도 쓰지도 않는다 — 캐시를 재사용하면 런타임 사실이 낡은 해석을 보게 된다.
/// [aggregateWorkspace]는 `AnalyzerGraphIndex`의 같은 이름과 같은 계약이다 —
/// 선언된 워크스페이스 멤버의 표준 소스 디렉터리도 열거한다.
///
/// 모든 유닛을 리스트로 붙잡으므로 유닛 사이를 오가는 2단계 방문(route 호출의
/// 값 선언 색인)이 쓴다. 유닛마다 독립인 방문은 [resolveProjectUnitsEach]를 써서
/// 프로젝트 전체의 resolved AST를 동시에 붙잡지 않는다.
///
/// [linkedDirectories]를 주면 열거가 같은 디렉터리로 가는 링크 경로를 건너뛴 기록을
/// 거기에 남긴다(그래프의 `symlink-duplicate-directories:`와 같은 규칙). 호출자가
/// 자기 출력의 limitation으로 싣는다.
Future<List<ResolvedUnitResult>> resolveProjectUnits(
  String rootPath, {
  Set<String>? linkEscapes,
  bool aggregateWorkspace = false,
  LinkedDirectoryVisits? linkedDirectories,
}) async {
  final units = <ResolvedUnitResult>[];
  await resolveProjectUnitsEach(
    rootPath,
    units.add,
    linkEscapes: linkEscapes,
    aggregateWorkspace: aggregateWorkspace,
    linkedDirectories: linkedDirectories,
  );
  return units;
}

/// [resolveProjectUnits]와 같은 유닛을 같은 순서로 해석하는 즉시 [onUnit]에
/// 넘긴다.
///
/// 파일 열거·SDK 탐색·컨텍스트 선택과 [linkEscapes]·[aggregateWorkspace]·
/// [linkedDirectories]의 계약은 [resolveProjectUnits]와 같다. [onUnit]은 분석
/// 컨텍스트를 닫기 전에 불리고, 넘긴 유닛을 보관할지는 호출자가 정한다 — 유닛마다
/// 독립인 방문자(런타임 사실)는 보관하지 않아 최대 메모리가 파일 수에 비례해 커지지
/// 않는다. [onUnit]이 던진 예외는 컨텍스트를 닫은 뒤 그대로 전파된다.
Future<void> resolveProjectUnitsEach(
  String rootPath,
  void Function(ResolvedUnitResult unit) onUnit, {
  Set<String>? linkEscapes,
  bool aggregateWorkspace = false,
  LinkedDirectoryVisits? linkedDirectories,
}) async {
  final root = Directory(rootPath).absolute.resolveSymbolicLinksSync();
  // 이 경로는 그래프 캐시 입력 열거가 안 돌아 탈출 링크 기록과 비정규 입력
  // 거부를 따로 한다([linkEscapes]가 없어도 analyzer보다 먼저 거부한다).
  await _scanAnalysisInputs(root, linkEscapes);
  final sourcePackages = _readSourcePackages(root);
  final workspace = aggregateWorkspace
      ? _resolveWorkspace(root, _readPubspec(root))
      : null;
  final memberAbsPaths = [
    for (final member in workspace?.members ?? const <_WorkspaceMember>[])
      member.absPath,
  ];
  final collection = await _openCollection(root);
  try {
    for (final path in _dartFilesUnder(
      root,
      collection,
      sourcePackages,
      memberAbsPaths,
      workspace?.skippedAbsPaths ?? const [],
      linkedDirectories ?? LinkedDirectoryVisits(),
    )) {
      final result = await _resolvedUnit(collection, path);
      if (result is ResolvedUnitResult) onUnit(result);
    }
  } finally {
    await collection.dispose();
  }
}

/// [rootPath] 그래프가 색인하는 Dart 파일 중 [paths]만 해석한 유닛이다(경로 →
/// 유닛).
///
/// 구문 스캔으로 사실을 찾는 생산자(`schema`)가 사실이 난 파일만 해석해
/// [enclosingGraphDeclarationId]를 쓰게 한다 — 프로젝트 전체를 해석하는
/// [resolveProjectUnits]보다 싸다. 파일 집합·컨텍스트 선택은 그와 같아서, 그래프
/// 밖 파일(표준 소스 디렉터리 밖·중첩 패키지)은 결과에 없고 신원을 얻지 못한다.
Future<Map<String, ResolvedUnitResult>> resolveProjectUnitsAt(
  String rootPath,
  Set<String> paths,
) async {
  if (paths.isEmpty) return const {};
  final root = Directory(rootPath).absolute.resolveSymbolicLinksSync();
  final wanted = {for (final path in paths) p.normalize(path)};
  await _scanAnalysisInputs(root, null);
  final collection = await _openCollection(root);
  try {
    final units = <String, ResolvedUnitResult>{};
    // 건너뛴 링크 경로는 schema가 자기 열거([indexProjectFiles], 같은 규칙)에서
    // 센다. 여기서는 사실이 난 파일의 유닛만 고른다.
    final files = _dartFilesUnder(
      root,
      collection,
      _readSourcePackages(root),
      const [],
      const [],
      LinkedDirectoryVisits(),
    ).where((path) => wanted.contains(p.normalize(path)));
    for (final path in files) {
      final result = await _resolvedUnit(collection, path);
      if (result is ResolvedUnitResult) units[p.normalize(path)] = result;
    }
    return units;
  } finally {
    await collection.dispose();
  }
}

// 노드 직렬화에 isEnumConstant를 추가해 스키마를 v2로 올렸다. 옛 캐시는 decode에서
// schemaVersion 불일치로 거부되어 재분석됐으므로 그때는 identity를 올리지 않았다.
// 노드 직렬화에 isLibrary를 추가할 때도 같다(v3). isSealed와 deps 감사 필드
// (packageImports·manifest) 추가로 v4가 됐다 — 추출 의미 변화 없이 필드만 늘었다.
// 선언별 순환 복잡도 필드 추가로 v5다 — 역시 형식만 바뀐다.
// include/exclude·thresholds 필드 추가로 v6다 — 역시 형식만 바뀐다.
// workspacePackages 필드 추가로 v7다 — 역시 형식만 바뀐다.
// dup 전용 토큰 세그먼트를 결과 항목에서 빼 별도 항목([_tokenSegmentsCacheKey])에
// 두어 v8이다 — 추출 의미는 그대로라 identity는 올리지 않는다.
// 패키지별 한계 문장(packageLimitationDetails) 필드 추가로 v9다 — 문장 자체는 v36
// identity의 것과 같고 필드만 늘었다.
const _cacheSchemaVersion = 9;
// 연산자 호출 usage 간선(v4)과 dartograph:ignore 주석 보존 루트(v5) 추가로
// 추출 의미가 바뀌어 identity를 올렸다. 당시 직렬화 형식은 그대로라 schemaVersion은
// 올리지 않았다. packageReferences 지시문 수집(v7 — 미해결·조건부 URI까지
// deps 감사 입력으로 쓰는 새 추출)과 build.yaml·인터롭 annotation 보존 루트로
// 추출 의미가 바뀌어 다시 올린다. @anonymous 인식과 build.yaml 미해석 import
// 한계 기록(v8)으로 다시 올린다. 복잡도 추출 시작(v9)으로 다시 올린다.
// dup 입력용 정규화 토큰 추출(v10)로 다시 올린다. retained_names/retained_files
// 설정 보존 루트(v11)로 다시 올린다 — 같은 dartograph.yaml 내용의 해석이 바뀐다.
// 복잡도 카운터가 컬렉션 if 요소까지 세기 시작해(v12) 같은 소스의 점수가 바뀐다.
// 워크스페이스 루트의 미색인 멤버 limitation(v13)으로 같은 입력의 결과가 바뀐다 —
// 이전 캐시는 이 limitation 없이 재사용되므로 identity를 올려 폐기한다.
// --workspace 멤버 집계(v14)로 같은 입력의 분석 대상·보존 루트가 바뀐다 — 플래그
// 값도 키에 섞어 두 모드의 캐시 항목이 서로를 대신하지 않게 한다.
// callable 객체의 암묵 `call` 호출·tear-off 간선(v15)으로 같은 소스의 간선이
// 늘어난다 — 이전 캐시는 `call`을 dead로 남기므로 identity를 올려 폐기한다.
// 객체 패턴 필드의 getter 읽기 간선(v16)으로 다시 간선이 늘어난다 — 이전 캐시는
// 패턴으로만 읽는 필드를 dead로 남기므로 identity를 올려 폐기한다.
// build.yaml 입력 누락(v17)을 고친다. 파일이 이미 삭제된 경우에도 옛 키로
// 저장한 builder 보존·파싱 한계가 재사용되지 않도록 이전 캐시를 폐기한다.
// analyzer 읽기 경계(v18)는 import로 끌어온 장치·FIFO·상한 초과 입력을 분석
// 실패로 바꾼다. 그런 대상(숨김 디렉터리·build 디렉터리 안 파일, 절대 경로)은
// 키 열거 밖이라, 같은 도구 버전의 이전 캐시가 남긴 성공 결과가 거부를 가린다.
// 링크 경로 중복 제거(v19)로 같은 입력의 분석 단위가 바뀐다 — 같은 디렉터리로 가는
// 링크 경로는 하나만 분석하고 나머지는 symlink-duplicate-directories로 센다. 이전
// 캐시는 경로마다 펼친 단위를 이 limitation 없이 남기므로 폐기한다.
// 라이브러리 소스 귀속(v20)을 복원한다. 소스 없는 이전 전체 그래프 캐시는
// 선언 없는 barrel 변경을 누락하므로 폐기한다. 증분 사실도 같은 신원을 쓴다.
// 복합 대입·증감의 property 읽기/쓰기 간선(v21)을 보완한다. 이전 캐시는
// `++field`로만 쓰는 필드를 미도달로 남기므로 같은 입력도 다시 해석해야 한다.
// 조건부 구성 보존(v22)은 선택되지 않은 파일의 선언·의존 폐쇄를 루트로 남긴다.
// `@override` 멤버의 다른 annotation 보존 근거(v23)를 우선한다. 이전 캐시는
// `@override @pragma('vm:entry-point')`를 재정의 계약으로만 남긴다.
// 범위 밖 진입점 디렉터리 limitation(v24)을 싣는다. 이전 캐시에는 이 한계가 없다.
// 리다이렉트 factory의 대상 클래스 call 간선(v25)을 더한다. 이전 캐시는 그 간선이
// 없어 리다이렉트로만 만들어지는 구현을 미도달로 남긴다.
// 범위 밖 진입점 한계(v26)가 test_driver/·워크스페이스 멤버를 센다. 이전 캐시의
// 한계 문구는 다르다.
// 루트 밖 링크 아래 파일(v27)은 symlink-escape에 맡기고 세지 않는다.
// 생성 파일 접미사를 route 사실과 공유하고 chopper·auto_route·mockito·
// dart_mappable·flutter_gen 출력을 더해(v29) 같은 소스의 보존 루트가 바뀐다.
// pubspec plugin 진입점을 YAML로 읽어(v30) 따옴표 값이 보존되고 네이티브
// pluginClass의 미해석 한계가 빠진다. 대표 라이브러리 밖 공개 라이브러리를 세는
// public-libraries 한계(같은 v30)가 더해진다.
// 필드 재정의·감싼 선언 annotation·pragma 두 번째 인자 보존 루트, 명시적 setter와
// typedef 사용 지점의 간선(v28)이 더해진다. 이전 캐시는 그 근거 없이 같은 소스를
// 미도달로 남기므로 폐기한다.
// 분석 SDK가 environment.sdk 하한보다 낮다는 sdk-below-minimum 한계(v31)를 싣는다.
// 이전 캐시에는 이 한계가 없다.
// analysis options가 제외한 비생성 파일을 세는 options-excluded-files 한계(v32)를
// 싣는다. 이전 캐시에는 이 한계가 없다. 같은 무렵 키에 더한 include 체인의 옵션
// 파일과 analyzer 패키지 신원은 키 구성 자체가 바뀌므로 신원 변경이 필요 없었다.
// 대표 라이브러리 자체를 publicApi 보존 루트로 더한다(v33). 이전 캐시는 export만
// 하는 대표 라이브러리를 dead 파일로 남기므로 폐기한다. public-libraries 한계가
// 다른 근거로 보존된 선언을 세지 않는다(같은 v33). 이전 캐시는 builder·
// retained_files로 보존한 파일을 이 한계에 남긴다.
// public-libraries 한계가 루트가 아닌 공개 멤버도 본다(v34). v33 캐시는 멤버를
// 보존하지 않는 annotation·설정 루트 클래스의 파일을 이 한계에서 뺀다.
// public-libraries 한계가 part 유닛의 선언을 호스트 라이브러리로 센다(v35). v34
// 캐시는 part에만 보고될 선언이 있는 라이브러리를 이 한계에서 빼고, 최상위 part
// 파일을 라이브러리로 센다.
// public-libraries 한계를 `--workspace` 멤버마다 센다(v36). v35 캐시는 루트
// pubspec만 봐서 게시 가능한 멤버의 최상위 라이브러리를 이 한계에서 뺀다.
// public-libraries 줄을 붙일 범위(packageLimitationDetails)가 그 패키지가 닿는
// workspace 패키지까지 넓어지고 스캔 루트의 줄은 모든 패키지에 든다(v37). v36
// 캐시의 범위는 그 패키지 자신뿐이다.
// 그 범위의 간선이 선언한 dependencies와 lib/ 파일의 import·export로 좁아지고
// source_packages 이름도 따른다(v38). v37 캐시는 dev_dependencies와 테스트 import를
// 따라 넓다.
// analyzer가 해석하지 않은 파일을 세는 unresolved-files 한계와 `--workspace`가
// 집계하지 않은 중첩 워크스페이스 멤버의 workspace-members-not-indexed 줄을
// 싣는다(v39). 입력이 같아도 v38 캐시에는 두 줄이 없다.
// unresolved-files 문구에 백슬래시를 더한다(v40, 발행 전 브랜치 안의 변경).
// 중첩 멤버 줄이 `*`·`?` 글롭을 펼치고 중첩 pubspec을 따라가며 안내 문구가
// 바뀐다(v41, 발행 전 브랜치 안의 변경).
// 중첩 멤버 판정이 가장 가까운 패키지로 바뀌고, 따라가지 않은 pubspec·숨김 디렉터리를
// 고를 수 있는 글롭·펼치지 못한 글롭의 이유를 센다(v42, 발행 전 브랜치 안의 변경).
// 키 열거가 소스 디렉터리 안의 `build`와 의존 패키지의 packageUri 디렉터리를 읽고,
// 키 밖 파일을 읽은 결과는 쓰지 않는다(cache-external-imports). 물려받은 구현의
// override 간선·보존, dot shorthand·for-in setter·관계 패턴·최상위 변수 타입·
// 생성자 위치 typedef 간선, 공개 API 폐쇄(상위 타입·시그니처·typedef 대상)와
// 명시적 최상위 setter, 명시적 보존 근거가 publicApi보다 먼저 서는 순서,
// 소유 패키지의 타입만 고르는 플러그인 진입점, dynamic 멤버 사용 한계,
// 워크스페이스 멤버의 낡은 생성 파일 수로 같은 입력의 결과가 바뀐다(v43).
// 유닛 사실은 분석 단위가 아닌 라이브러리를 거친 의존을 펼쳐 담는다 — v42 사실은
// 그 의존이 없어 barrel을 거친 변경을 놓친다.
// 루트 밖 라이브러리를 거쳐 닿는 키 밖 `file:` 입력(로컬 의존의 배럴이 재수출하는
// 공유 파일)도 유닛의 키 밖 입력으로 센다. 소스 `build/` 안 숨김 디렉터리의 생성
// 파일이 키에 들고, 소스 디렉터리 안 패키지 루트의 `build/`는 키와 유닛에서 빠진다.
// SDK·다른 패키지의 인터페이스를 물려받은 구현으로 만족하는 멤버의 보존, typedef·
// 제네릭 함수 타입의 타입 매개변수 상한을 따르는 공개 API 폐쇄, 클래스만 고르는
// 플러그인 진입점(유닛 사실의 `classes`), dynamic 복합 대입 한계가 더해진다(v44).
// v43 캐시는 이 입력과 근거 없이 만든 결과다.
// 유닛이 읽은 루트 안 파일과 유닛 자신을 키가 실제로 열거한 파일과 대조한다
// (v45). v44는 경로 중간의 소스 디렉터리 이름으로 포함 여부를 추정해, 열거가
// 건너뛴 자리의 파일(`tool/lib/build/.generated/`, `lib/.dart_tool/`)을 읽은 결과를
// 캐시에 썼다 — 그 결과와 유닛 사실은 다시 쓰지 않는다.
// 키 대조의 기준이 analyzer가 읽은 경로로 바뀐다(v46). v45는 링크를 다 푼 실제
// 파일이 키에 들었는지만 보아, 키에 없는 링크의 대상을 키에 든 다른 파일로 바꾼
// 뒤에도 낡은 결과를 재사용했다. 로컬 경로 의존의 `package:` 파일도 열거 결과와
// 대조한다 — v45는 루트 밖 `package:` 파일을 모두 덮였다고 보았다.
// 열거가 따라간 경로 대응을 전체 키·증분 지문·입력 캡처에 똑같이 넣는다(v47).
// v46은 파일 목록과 내용, 그리고 전체 키에만 건너뛴 중복 링크를 넣어, package
// config의 패키지 루트가 거치는 링크(`.dep -> a`)나 중복 링크(`zz -> a`)의 대상을
// 이미 열거된 다른 디렉터리로 바꾼 뒤에도 낡은 결과를 재사용했다.
// 자기 패키지의 라이브러리 디렉터리(`packageUri`)가 거치는 링크도 대응으로 넣고,
// 유닛 사실은 링크 별칭으로 읽은 의존을 실제 경로로도 적는다(v48). v47은 자기
// 패키지를 대응 기록 전에 건너뛰어 `packageUri: lib/src/.generated/`의 대상을
// 바꾼 뒤에도 낡은 결과를 재사용했고, v47 유닛 사실은 `zz/base.dart`로 import한
// 유닛을 바뀐 `a/base.dart`와 잇지 못한다.
// `toJson()` 구현이 `jsonProtocol` 보존 루트가 된다(v49). v48 결과에는 그 루트가 없다.
// 설정이 보존하는 루트(configuredRoots) 필드 추가로 v50이다. v49 결과에는 그 목록이
// 없어 `--report-override-only`가 설정으로 보존한 멤버를 다시 보고한다.
const _cacheIdentity =
    'dartograph-analysis-$toolVersion-cache-v50-configured-roots';

/// 캐시 키를 계산하지 않는 경로에서 analyzer보다 먼저 분석 입력을 열거한다.
///
/// 두 역할이 있다. [linkEscapes]가 있으면 루트 밖 링크를 기록한다. 그리고
/// 열거한 장치·FIFO·소켓 입력을 [NonRegularFileException]으로 일찍 거부한다.
/// 이 거부는 보장이 아니라 빠른 실패다. 열거는 숨김 디렉터리를 건너뛰고,
/// import가 가리키는 절대 경로를 모르며, 아래처럼 중간에 멈출 수 있다. analyzer가
/// 실제로 여는 모든 파일은 읽기 경계([BoundedResourceProvider])가 확인한다.
/// 전체 결과 캐시 경로는 키 열거([_tryAnalysisCacheKey])가 같은 거부를 먼저 한다.
///
/// 링크 기록은 보고용 부수 효과다. 열거가 [FileSystemException]으로 멈추면(읽을
/// 수 없는 디렉터리, 순회 중 사라진 대상) 분석을 멈추지 않고 그 지점까지의
/// 기록을 남긴다. 전체 결과 캐시 경로가 같은 열거 실패를 흡수하므로, 이렇게
/// 해야 캐시 유무에 따라 종료 코드가 갈라지지 않는다. analyzer도 읽지 못하는
/// 디렉터리는 조용히 건너뛴다. 남은 링크는 읽기 경계가 막는다.
Future<void> _scanAnalysisInputs(String root, Set<String>? linkEscapes) async {
  try {
    await _analysisInputFiles(root, linkEscapes: linkEscapes);
  } on FileSystemException {
    // 위 문서 주석의 수습이다. 결과에는 이미 모은 탈출 링크만 남는다.
    return;
  }
}

Future<String?> _tryAnalysisCacheKey(
  String root,
  String sdkIdentity, [
  Set<String>? linkEscapes,
  bool aggregateWorkspace = false,
]) async {
  try {
    return await _analysisCacheKey(
      root,
      sdkIdentity: sdkIdentity,
      linkEscapes: linkEscapes,
      aggregateWorkspace: aggregateWorkspace,
    );
  } on FormatException {
    // 장치·FIFO·소켓 입력과 상한을 넘는 입력·package_config는 캐시 실패가 아니라
    // 분석 실패다(fail-closed). 흡수하면 같은 입력이 캐시 유무에 따라 종료 2와
    // 다른 결과로 갈린다.
    rethrow;
  } on Object {
    return null;
  }
}

Future<String> _analysisCacheKey(
  String root, {
  required String sdkIdentity,
  Set<String>? linkEscapes,
  bool aggregateWorkspace = false,
}) async {
  final mappings = <_PathMapping>[];
  final files = await _analysisInputFiles(
    root,
    linkEscapes: linkEscapes,
    pathMappings: mappings,
  );
  late Digest digest;
  final digestSink = ChunkedConversionSink<Digest>.withCallback(
    (digests) => digest = digests.single,
  );
  final bytes = sha256.startChunkedConversion(digestSink);
  bytes.add(
    utf8.encode(
      '$_cacheIdentity\u0000$sdkIdentity\u0000'
      '${aggregateWorkspace ? 'w1' : 'w0'}\u0000',
    ),
  );
  for (final file in files) {
    final relative = p.posix.joinAll(
      p.relative(file.path, from: root).split(p.separator),
    );
    final stat = await file.stat();
    // analyzer 읽기 경계와 같은 상한이다. 길이를 0으로 보고하는 가상 파일은
    // 스트림이 끝나지 않으므로 읽은 양으로도 센다.
    if (stat.size > analysisReadLimit) throw analysisInputTooLarge();
    bytes
      ..add(utf8.encode(relative))
      ..add(const [0])
      ..add(utf8.encode(stat.modified.microsecondsSinceEpoch.toString()))
      ..add(const [0]);
    var read = 0;
    await for (final chunk in file.openRead()) {
      read += chunk.length;
      if (read > analysisReadLimit) throw analysisInputTooLarge();
      bytes.add(chunk);
    }
    bytes.add(const [0]);
  }
  // 파일 목록과 내용이 같아도 경로가 가리키는 곳이 다르면 다른 입력이다
  // ([_PathMapping]).
  for (final line in _mappingLines(root, mappings)) {
    bytes
      ..add(utf8.encode('path-mapping'))
      ..add(const [0])
      ..add(utf8.encode(line.text))
      ..add(const [0]);
  }
  bytes.close();
  return digest.toString();
}

/// [root]의 캐시 키·증분 해시가 읽는 분석 입력 파일이다(경로순).
///
/// [packageLibraries]를 주면 package config가 가리키는 패키지의 라이브러리 디렉터리를
/// 설정에 적힌 경로 그대로(링크를 풀지 않고) 담는다 — analyzer가 `package:` 파일을
/// 읽는 경로다.
///
/// [pathMappings]를 주면 열거가 따라간 경로 대응을 담는다([_PathMapping]).
Future<List<File>> _analysisInputFiles(
  String root, {
  Set<String>? linkEscapes,
  Set<String>? packageLibraries,
  List<_PathMapping>? pathMappings,
}) async {
  final files = <String, File>{};
  final rootVisits = LinkedDirectoryVisits();
  // 의존 패키지의 라이브러리 디렉터리는 하나씩 따로 순회한다(중복 판정을 서로
  // 나누지 않는다).
  final dependencyVisits = <LinkedDirectoryVisits>[];

  void addFile(File file) {
    // 존재하는 장치·FIFO·소켓은 FormatException이다 — 키 해시가 장치를 끝없이
    // 스트리밍하거나 FIFO에서 영구 대기하지 않게 한다.
    if (regularFileExistsSync(file)) {
      files[p.normalize(file.absolute.path)] = file;
    }
  }

  void addDirectory(Directory directory, String boundary, String displayBase) {
    if (!directory.existsSync()) return;
    final visits = LinkedDirectoryVisits();
    dependencyVisits.add(visits);
    for (final file in _projectFiles(
      directory,
      boundary: boundary,
      displayBase: displayBase,
      linkEscapes: linkEscapes,
      linkedDirectories: visits,
      // 의존 패키지의 라이브러리 디렉터리는 소스다 — 그 안의 `build`도 읽는다.
      insideSourceDirectory: true,
    )) {
      if (file.path.endsWith('.dart') ||
          p.basename(file.path) == 'analysis_options.yaml') {
        addFile(file);
      }
    }
  }

  Future<void> addPackage(Directory packageRoot) async {
    addFile(File(p.join(packageRoot.path, 'pubspec.yaml')));
    addFile(File(p.join(packageRoot.path, 'analysis_options.yaml')));
    addFile(File(p.join(packageRoot.path, 'dartograph.yaml')));
    addFile(File(p.join(packageRoot.path, 'build.yaml')));
    var packageConfiguration = File(
      p.join(packageRoot.path, '.dart_tool', 'package_config.json'),
    );
    addFile(packageConfiguration);
    if (!packageConfiguration.existsSync()) {
      // pub 워크스페이스 멤버는 자체 package_config를 두지 않는다 — 루트
      // `pub get`이 멤버 캐시를 무효화하도록 조상의 실제 설정을 지문에 넣는다.
      final ancestor = nearestPackageConfigFile(packageRoot.path);
      if (ancestor == null) return;
      packageConfiguration = ancestor;
      addFile(packageConfiguration);
    }
    final String content;
    try {
      // 비정규 파일·상한 초과는 FormatException으로 전파한다(fail-closed).
      content = await readBoundedFile(
        packageConfiguration,
        _packageConfigurationSizeLimit,
        tooLargeMessage: _packageConfigurationTooLarge,
      );
    } on FileSystemException {
      // 읽기·UTF-8 디코드 실패다. analyzer도 이 문서를 버리고 패키지 없이
      // 해석하므로 의존 열거만 건너뛴다(설정 바이트는 위에서 키에 들어갔다).
      return;
    }
    for (final package in _packageRootPaths(packageConfiguration, content)) {
      final Directory dependencyRoot;
      try {
        dependencyRoot = await _resolved(Directory(package.root));
      } on FileSystemException {
        // 지운 path 의존·옮긴 pub cache처럼 루트가 사라진 항목에는 해시할
        // 파일이 없다. rootUri는 package_config 바이트로 이미 지문에 들었고,
        // 디렉터리가 다시 생기면 그 pubspec·lib가 더해져 키가 바뀐다.
        continue;
      }
      packageLibraries?.add(package.library);
      // 설정에 적힌 루트가 링크를 거치면(`rootUri: ../.dep`, `.dep -> a`) 그
      // 링크의 대상이 `package:` URI가 묶이는 파일을 정한다. 설정 바이트는 대상이
      // 바뀌어도 그대로다. 내용 고정 의존도 같다 — 링크가 다른 버전을 가리킬 수
      // 있다.
      final writtenRoot = p.normalize(package.root);
      if (!p.equals(writtenRoot, dependencyRoot.path)) {
        pathMappings?.add((
          kind: _packageRootMapping,
          path: writtenRoot,
          target: dependencyRoot.path,
        ));
      }
      // 자기 패키지의 파일은 루트 순회가 이미 열거했다. 그래도 라이브러리
      // 디렉터리의 대응은 아래에서 적는다 — `packageUri: lib/src/.generated/`의
      // `.generated`가 링크면 `package:app/…`가 묶이는 파일을 그 대상이 정한다.
      final self = p.equals(dependencyRoot.path, packageRoot.path);
      if (!self) {
        addFile(File(p.join(dependencyRoot.path, 'pubspec.yaml')));
        addFile(File(p.join(dependencyRoot.path, 'analysis_options.yaml')));
        // pub-cache 의존은 버전·커밋 단위로 내용이 고정된다 — rootUri 경로 자체가
        // 지문이 되므로 `lib/` 전체를 해시하지 않는다. 무관한 패키지 파일 변경이
        // 아니라 버전이 바뀔 때만 무효화된다. path dep처럼 내용이 변하는 의존은
        // 그대로 `lib/` 전체를 지문에 넣는다.
        if (isContentLockedDependency(dependencyRoot.path)) continue;
      }
      // `package:` URI가 해석되는 디렉터리다(packageUri, 보통 `lib/`).
      final library = Directory(
        p.join(
          dependencyRoot.path,
          p.relative(package.library, from: package.root),
        ),
      );
      // 프로젝트 안 의존(중첩 패키지·path dep)은 프로젝트 루트가 경계다.
      // 바깥 의존(pub-cache 등)의 링크는 그 패키지 루트를 경계로 본다.
      final inside = isPathWithinRoot(dependencyRoot.path, root);
      final resolvedLibrary = library.existsSync()
          ? await _resolved(library)
          : library;
      // 패키지 루트 아래의 라이브러리 디렉터리가 또 링크일 수 있다(`lib -> src`).
      if (!p.equals(resolvedLibrary.path, library.path)) {
        pathMappings?.add((
          kind: _packageLibraryMapping,
          path: p.normalize(package.library),
          target: resolvedLibrary.path,
        ));
      }
      if (self) continue;
      addDirectory(
        resolvedLibrary,
        inside ? root : dependencyRoot.path,
        inside ? '' : '${p.basename(dependencyRoot.path)}/',
      );
    }
  }

  final nestedPackages = <String, Directory>{};
  // analyzer는 import 클로저로 표준 5디렉터리(_sourceDirectories) 밖의 루트 안
  // .dart(tool/·루트 스크립트 등)도 읽는다. 해석 오류·미해석 호출 limitation은
  // 표준 디렉터리 파일에 붙지만 그 원인이 밖의 파일일 수 있으므로, 키가 표준
  // 디렉터리만 열거하면 그 파일 변경 후 낡은 해석 결과가 재사용된다(stale hit
  // 실측 확인). 루트 전체를 열거해 해석 클로저를 보수적으로 커버한다.
  // 숨김 디렉터리는 가지치기한다: `.fvm`처럼 Flutter SDK 전체로 향하는 링크를
  // 따라가면 키 계산마다 수천 파일을 해싱한다. analyzer의 컨텍스트 루트도
  // 숨김 디렉터리는 분석 대상으로 열거하지 않으므로, 잔여 공백은 "숨김
  // 디렉터리 안 파일을 보이는 파일이 import하는" 병적 배치뿐이다. 루트 밖
  // 상대 경로 import(모노레포 공유 디렉터리)는 값싸고 안전하게 열거할 방법이
  // 없어 커버하지 않는다 — 루트 경계가 이 보수의 한계다.
  // 중첩 패키지 탐지도 이 순회 하나로 표준 디렉터리 밖(tool/pkg 등)까지 넓힌다.
  for (final file in _projectFiles(
    Directory(root),
    skipHiddenDirectories: true,
    boundary: root,
    linkEscapes: linkEscapes,
    linkedDirectories: rootVisits,
  )) {
    final base = p.basename(file.path);
    if (file.path.endsWith('.dart') || base == 'analysis_options.yaml') {
      addFile(file);
    } else if (base == 'pubspec.yaml') {
      final packageRoot = file.parent;
      if (!p.equals(packageRoot.path, root)) {
        nestedPackages[p.normalize(packageRoot.path)] = packageRoot;
      }
    }
  }
  _addHiddenSourceFiles(root, rootVisits, addFile);
  await addPackage(Directory(root));
  final nestedPaths = nestedPackages.keys.toList()..sort();
  for (final path in nestedPaths) {
    await addPackage(nestedPackages[path]!);
  }
  _addIncludedOptionsFiles(root, files.values.toList(), addFile);
  _addInheritedOptionsFiles(root, [root, ...nestedPaths], addFile);
  if (pathMappings != null) {
    for (final visits in [rootVisits, ...dependencyVisits]) {
      for (final link in visits.followed) {
        pathMappings.add((
          kind: _followedLinkMapping,
          path: link.path,
          target: link.canonical,
        ));
      }
      for (final link in visits.skipped) {
        pathMappings.add((
          kind: _skippedLinkMapping,
          path: link.path,
          target: link.canonical,
        ));
      }
      for (final directory in visits.unreadable) {
        pathMappings.add((
          kind: _unreadableDirectoryMapping,
          path: directory,
          target: '',
        ));
      }
    }
  }
  final result = files.values.toList()
    ..sort((a, b) => a.path.compareTo(b.path));
  return result;
}

/// 분석 입력 열거가 따라간 경로 대응 하나다 — [path]로 읽으면 [target]이 나온다.
///
/// 파일 목록과 내용만으로는 입력이 정해지지 않는다. 대상만 바꾼 링크가 가리키는
/// 파일이 이미 다른 경로로 열거돼 있으면 목록과 내용은 그대로인데, 그 경로의
/// import가 묶이는 선언은 달라진다. 전체 결과 캐시의 키, 증분 설정 지문, 입력
/// 캡처([captureAnalysisInputs])가 같은 대응을 넣는다([_mappingLines]).
///
/// - [_followedLinkMapping]: 순회가 따라간 심볼릭 링크다(연 디렉터리 링크와 파일
///   링크). 그 아래 파일은 링크 경로로 열거된다.
/// - [_skippedLinkMapping]: 같은 디렉터리를 이미 다른 링크로 열어 건너뛴 링크다.
///   파일 목록에는 흔적이 없지만 분석 단위의 경로와
///   symlink-duplicate-directories 수를 바꾸고, 그 경로의 import를 정한다.
/// - [_unreadableDirectoryMapping]: 목록을 읽지 못해 건너뛴 디렉터리다([target]은
///   빈 문자열). 잠그거나 풀어도 파일 목록이 그대로일 수 있다.
/// - [_packageRootMapping]·[_packageLibraryMapping]: package config에 적힌 패키지
///   루트와 라이브러리 디렉터리가 링크를 거쳐 닿는 실제 디렉터리다. 설정 바이트는
///   링크의 대상이 바뀌어도 그대로다.
typedef _PathMapping = ({String kind, String path, String target});

const _followedLinkMapping = 'link';
const _skippedLinkMapping = 'linked-directory-skipped';
const _unreadableDirectoryMapping = 'directory-unreadable';
const _packageRootMapping = 'package-root';
const _packageLibraryMapping = 'package-library';

/// [mappings]를 지문에 넣을 줄로 바꾼다. 중복을 없애고 정렬한다.
///
/// 경로는 [root] 기준 posix 상대 경로로 적는다 — 내용이 같은 두 checkout의 지문이
/// 놓인 자리 때문에 달라지지 않는다. [inside]는 [path]가 [root] 안인지다.
List<({String path, bool inside, String text})> _mappingLines(
  String root,
  List<_PathMapping> mappings,
) {
  String relative(String path) => path.isEmpty
      ? ''
      : p.posix.joinAll(p.relative(path, from: root).split(p.separator));
  final lines = <String, ({String path, bool inside, String text})>{};
  for (final mapping in mappings) {
    final path = relative(mapping.path);
    final text = '${mapping.kind}\u0000$path\u0000${relative(mapping.target)}';
    lines[text] = (
      path: path,
      inside: isPathWithinRoot(mapping.path, root),
      text: text,
    );
  }
  return [for (final text in lines.keys.toList()..sort()) lines[text]!];
}

/// 루트 안 `analysis_options.yaml`이 `include:`로 닿는 옵션 파일을 [addFile]에 더한다.
///
/// analyzer는 include한 파일의 `analyzer: exclude:`도 적용한다. 그 파일은 이름이
/// 다르거나(`shared_options.yaml`) 루트 밖(`../../analysis_options.yaml`)·lint 패키지
/// 안에 있을 수 있어 위 열거가 놓친다. 키에 없으면 그 파일을 고쳐도 데워진 캐시가
/// 이전 제외로 만든 결과를 돌려준다. `package:` include는 그 옵션 파일에서 가장
/// 가까운 package config로 푼다([includedOptionsFiles]).
void _addIncludedOptionsFiles(
  String root,
  List<File> inputs,
  void Function(File file) addFile,
) {
  for (final options in inputs) {
    if (p.basename(options.path) != 'analysis_options.yaml' ||
        !isPathWithinRoot(options.path, root)) {
      continue;
    }
    final configuration = nearestPackageConfigFile(options.parent.path);
    includedOptionsFiles(
      options,
      packageConfig: configuration,
    ).forEach(addFile);
  }
}

/// 자기 `analysis_options.yaml`이 없는 [packageRoots]가 물려받는 루트 밖 옵션 파일과
/// 그 include 체인을 [addFile]에 더한다.
///
/// analyzer는 컨텍스트 루트의 옵션 파일을 그 디렉터리부터 조상으로 올라가며 처음
/// 만나는 `analysis_options.yaml`로 고른다(14.3–14.7의 `findAnalysisOptionsYamlFile`).
/// 모노레포의 `packages/app`처럼 자기 옵션 파일이 없는 패키지는 루트 밖 상위 파일의
/// exclude를 그대로 쓴다. 그 파일이 키에 없으면 고쳐도 데워진 캐시가 이전 결과를
/// 돌려준다. 루트 안 파일은 루트 순회와 [_addIncludedOptionsFiles]가 이미 더한다.
/// `package:` include는 그 패키지 루트에서 가장 가까운 package config로 푼다 —
/// analyzer가 그 컨텍스트의 package config로 푸는 것과 같다.
void _addInheritedOptionsFiles(
  String root,
  List<String> packageRoots,
  void Function(File file) addFile,
) {
  for (final packageRoot in packageRoots) {
    final inherited = nearestAnalysisOptionsFile(packageRoot);
    if (inherited == null || isPathWithinRoot(inherited.path, root)) continue;
    addFile(inherited);
    includedOptionsFiles(
      inherited,
      packageConfig: nearestPackageConfigFile(packageRoot),
    ).forEach(addFile);
  }
}

/// 표준 소스 디렉터리 안 숨김 디렉터리의 생성 파일을 [addFile]에 더한다.
///
/// 루트 순회는 `.fvm` 같은 거대 링크 트리를 피하려고 숨김 디렉터리를 가지치기한다.
/// 그런데 그래프의 생성 파일 보충([_filePathsUnder])은 `lib/.x/` 같은 소스 디렉터리
/// 안 숨김 디렉터리에도 내려가 생성 파일을 읽는다. 키가 그 파일을 보지 않으면 고쳐도
/// 낡은 결과가 재사용된다. 그래서 그래프가 실제로 읽는 것만 키에 더한다.
///
/// - 숨김 디렉터리 아래의 생성 파일([_isGenerated])만 더한다. 숨김이 아닌 곳은 루트
///   순회가 이미 덮는다. 생성 파일이 아닌 항목(FIFO 등)은 그래프가 읽지 않으므로 키도
///   열지 않는다 — 그런 항목 하나로 키 계산이 실패하지 않는다.
/// - [_filePathsUnder]처럼 링크를 따라가지 않는다. `example/ios/.symlinks/plugins/*`나
///   SDK 링크를 따라가면 그래프와 무관한 파일을 매번 해시한다.
/// - 목록을 읽지 못한 디렉터리는 [linkedDirectories]에 남겨 키에 넣는다.
void _addHiddenSourceFiles(
  String root,
  LinkedDirectoryVisits? linkedDirectories,
  void Function(File file) addFile,
) {
  for (final name in _sourceDirectories) {
    _addHiddenGeneratedFiles(
      Directory(p.join(root, name)),
      underHidden: false,
      inSource: true,
      visits: linkedDirectories,
      addFile: addFile,
    );
  }
}

/// [directory] 아래, 숨김 디렉터리 안에 든 생성 파일을 링크를 따라가지 않고 더한다.
///
/// `build`는 루트 순회([indexProjectFiles])와 같은 규칙으로 연다: 소스 디렉터리
/// 안([inSource])이면 소스라 내려가고(`lib/build/.generated/m.g.dart`), 소스
/// 디렉터리 안의 패키지 루트(`example/pubspec.yaml`) 바로 아래처럼 산출물 자리면
/// 건너뛴다.
void _addHiddenGeneratedFiles(
  Directory directory, {
  required bool underHidden,
  required bool inSource,
  required LinkedDirectoryVisits? visits,
  required void Function(File file) addFile,
}) {
  final List<FileSystemEntity> entities;
  try {
    entities = directory.listSync(followLinks: false);
  } on FileSystemException {
    // 없는 소스 디렉터리는 조용히 넘긴다. 있는데 못 읽으면 남긴다.
    if (directory.existsSync()) visits?.recordUnreadable(directory.path);
    return;
  }
  final packageRoot = entities.any(
    (entity) =>
        entity is! Directory && p.basename(entity.path) == 'pubspec.yaml',
  );
  final sourceHere = inSource && !packageRoot;
  for (final entity in entities) {
    final name = p.basename(entity.path);
    if (entity is Directory) {
      final skipped = name == buildOutputDirectoryName
          ? !sourceHere
          : indexExcludedDirectories.contains(name);
      if (skipped) continue;
      _addHiddenGeneratedFiles(
        entity,
        underHidden: underHidden || name.startsWith('.'),
        inSource: sourceHere || _sourceDirectories.contains(name),
        visits: visits,
        addFile: addFile,
      );
    } else if (underHidden && entity is File && _isGenerated(entity.path)) {
      addFile(entity);
    }
  }
}

/// 캐시 키 열거와 `source_packages` 확인이 읽는 package_config의 상한이다.
///
/// 항목 하나는 이름·rootUri·packageUri·languageVersion으로 200바이트 안팎이라,
/// 설정 상한(1 MiB, 약 5천 항목)은 대형 모노레포에서 넘을 수 있다. 16 MiB는 약
/// 8만 항목이다 — 정상 해석에는 넉넉하고, 비정상적으로 큰 문서가 키 계산
/// 메모리를 키우기 전에 실패한다(종료 코드 2).
const _packageConfigurationSizeLimit = 16 * 1024 * 1024;

const _packageConfigurationTooLarge =
    'package configuration exceeds the 16 MiB limit';

/// package_config [content]가 가리키는 `file:` 의존 패키지의 루트와 라이브러리
/// 디렉터리다(문서 순서).
///
/// `library`는 `rootUri` 기준으로 `packageUri`를 푼 디렉터리다 — `package:` URI가
/// 실제로 해석되는 곳이다. `lib/`로 고정하면 `packageUri: src/` 같은 정상 배치의
/// 소스가 키에서 빠져, 그 패키지의 타입이 바뀌어도 낡은 결과가 재사용된다.
/// `packageUri`가 없으면 루트 자체다(package config 규격).
///
/// 문서가 JSON이 아니거나 `packages`·`rootUri` 모양이 기대와 다르면 빈
/// 목록이다. analyzer도 이런 문서는 통째로 버리고 패키지 없이 해석하므로
/// (`parsePackageConfigJsonFile`) 의존 내용은 해석 결과에 쓰이지 않는다. 깨진
/// 설정 하나로 캐시 키 열거가 실패하면 증분·runtime 경로만 종료 2가 되고
/// 전체 결과 캐시 경로는 정상 결과를 내 두 경로가 갈라진다.
List<({String root, String library})> _packageRootPaths(
  File configuration,
  String content,
) {
  final Object? document;
  try {
    document = jsonDecode(content);
  } on FormatException {
    return const [];
  }
  if (document is! Map<String, Object?>) return const [];
  final packages = document['packages'];
  if (packages is! List<Object?>) return const [];
  final paths = <({String root, String library})>[];
  for (final package in packages) {
    if (package is! Map<String, Object?>) return const [];
    final rootUri = package['rootUri'];
    if (rootUri is! String) return const [];
    final packageUri = package['packageUri'];
    final Uri resolved;
    final Uri library;
    try {
      resolved = configuration.parent.uri.resolve(rootUri).normalizePath();
      // packageUri는 루트 디렉터리 기준 상대 경로다(루트 밖으로 나가지 못한다).
      final base = resolved.path.endsWith('/')
          ? resolved
          : resolved.replace(path: '${resolved.path}/');
      library = packageUri is String && packageUri.isNotEmpty
          ? base.resolve(packageUri).normalizePath()
          : base;
    } on FormatException {
      return const [];
    }
    if (resolved.scheme != 'file') continue;
    try {
      final root = resolved.toFilePath();
      final libraryPath = library.scheme == 'file'
          ? library.toFilePath()
          : root;
      paths.add((
        root: root,
        library: isPathWithinRoot(libraryPath, root) ? libraryPath : root,
      ));
    } on UnsupportedError {
      // query·fragment가 붙은 file URI다. analyzer는 이 문서도 버린다.
      return const [];
    }
  }
  return paths;
}

Future<Directory> _resolved(Directory directory) async =>
    Directory(await directory.resolveSymbolicLinks());

/// [path]가 pub cache 아래의 내용 고정 의존성인지다.
///
/// hosted·git 의존은 버전/커밋이 바뀌면 캐시 내 경로도 바뀌므로 rootUri가 곧
/// 내용 지문이다. path dep·로컬 오버라이드는 같은 경로에서 내용이 변하므로
/// false다. `PUB_CACHE`가 없으면 플랫폼 기본 위치를 본다. [environment]는
/// 테스트가 주입하는 환경 변수 뷔다.
bool isContentLockedDependency(
  String path, {
  Map<String, String>? environment,
}) {
  final values = environment ?? Platform.environment;
  final configured = values['PUB_CACHE'];
  final String? pubCache;
  if (configured != null && configured.isNotEmpty) {
    pubCache = configured;
  } else {
    final home = Platform.isWindows
        ? values['LOCALAPPDATA'] ?? values['USERPROFILE']
        : values['HOME'];
    pubCache = home == null
        ? null
        : Platform.isWindows
        ? p.join(home, 'Pub', 'Cache')
        : p.join(home, '.pub-cache');
  }
  if (pubCache == null) return false;
  final String resolvedCache;
  try {
    resolvedCache = Directory(pubCache).absolute.resolveSymbolicLinksSync();
  } on FileSystemException {
    return false;
  }
  return p.equals(path, resolvedCache) || p.isWithin(resolvedCache, path);
}

FactCache? _defaultFactCache(String root, Map<String, String>? environment) {
  final directory = defaultAnalyzerCacheDirectory(
    root,
    environment: environment,
  );
  return directory == null ? null : FileFactCache(directory);
}

/// `--incremental-user-cache`가 [canonicalProjectRoot]의 파일별 사실 캐시를
/// 두는 디렉터리다. 사용자 캐시 위치를 정하지 못하면 null이다.
///
/// [defaultAnalyzerCacheDirectory] 아래 `incremental`이고, [aggregateWorkspace]
/// 실행은 `incremental-workspace`다. 전체 결과 캐시와 같은 루트별 디렉터리라
/// 프로젝트 하나의 캐시가 분석 대상 밖 한곳에 모인다. 결과 캐시는 `<64hex>.json`
/// 파일만 쓰므로 하위 디렉터리와 겹치지 않는다. 집계 여부로 나누는 이유는 MCP
/// 세션 캐시와 같다 — 두 모드는 설정 지문이 달라, 한 파일을 공유하면 번갈아
/// 실행할 때마다 서로의 사실을 덮어쓴다.
Directory? defaultIncrementalCacheDirectory(
  String canonicalProjectRoot, {
  required bool aggregateWorkspace,
  Map<String, String>? environment,
}) {
  final base = defaultAnalyzerCacheDirectory(
    canonicalProjectRoot,
    environment: environment,
  );
  if (base == null) return null;
  return Directory(
    p.join(
      base.path,
      aggregateWorkspace ? 'incremental-workspace' : 'incremental',
    ),
  );
}

/// 신뢰하지 않는 프로젝트 밖의 사용자 캐시 위치를 선택한다.
Directory? defaultAnalyzerCacheDirectory(
  String canonicalProjectRoot, {
  Map<String, String>? environment,
}) {
  final values = environment ?? Platform.environment;
  String? base;
  if (Platform.isWindows) {
    base = values['LOCALAPPDATA'];
  } else if (Platform.isMacOS) {
    final userDirectory = values['HOME'];
    if (userDirectory != null) {
      base = p.join(userDirectory, 'Library', 'Caches');
    }
  } else {
    final xdg = values['XDG_CACHE_HOME'];
    if (xdg != null && p.isAbsolute(xdg)) {
      base = xdg;
    } else {
      final userDirectory = values['HOME'];
      if (userDirectory != null) base = p.join(userDirectory, '.cache');
    }
  }
  if (base == null || !p.isAbsolute(base)) return null;
  final projectKey = sha256
      .convert(utf8.encode(canonicalProjectRoot))
      .toString();
  return Directory(p.join(base, 'dartograph', projectKey));
}

/// 전체 결과 캐시의 [key] 항목이다. 없거나 망가졌으면 null이다(재분석).
///
/// [includeTokenSegments]면 dup 전용 토큰 항목([_tokenSegmentsCacheKey])도 읽는다.
/// 토큰 항목이 없거나 망가졌으면 결과 항목이 멀쩡해도 미스다 — 다시 분석해 두
/// 항목을 함께 복구한다. dup이 아닌 색인은 토큰 항목을 읽지 않는다.
Future<AnalyzerGraphResult?> _readCachedAnalysis(
  FactCache cache,
  String key, {
  required bool includeTokenSegments,
}) async {
  try {
    final payload = await cache.read(key);
    if (payload == null) return null;
    var tokenSegments = const <TokenSegment>[];
    if (includeTokenSegments) {
      final tokenPayload = await cache.read(_tokenSegmentsCacheKey(key));
      final decoded = tokenPayload == null
          ? null
          : _decodeCachedTokenSegments(tokenPayload);
      if (decoded == null) return null;
      tokenSegments = decoded;
    }
    return _decodeCachedAnalysis(payload, tokenSegments: tokenSegments);
  } on Object {
    return null;
  }
}

/// 분석 결과를 결과 항목과 dup 전용 토큰 항목으로 나눠 쓴다.
///
/// 토큰 항목을 먼저 쓴다. 결과 항목만 남는 중단은 다음 dup 실행 하나가 재분석으로
/// 복구한다. 두 항목은 따로 읽히므로 한쪽 쓰기 실패가 다른 쪽 저장을 막지 않는다.
Future<void> _writeCachedAnalysis(
  FactCache cache,
  String key,
  AnalyzerGraphResult result,
) async {
  for (final (entryKey, encode) in [
    (
      _tokenSegmentsCacheKey(key),
      () => _encodeCachedTokenSegments(result.tokenSegments),
    ),
    (key, () => _encodeCachedAnalysis(result)),
  ]) {
    try {
      await cache.write(entryKey, encode());
    } on Object {
      // 캐시는 성능 계층이다. 쓸 수 없어도 같은 분석 결과를 반환한다.
    }
  }
}

/// [key] 결과 항목의 dup 전용 토큰 항목 키다(SHA-256 hex).
///
/// 결과 키에서 만들므로 두 항목은 같은 입력·identity·SDK·집계 여부에 묶인다.
String _tokenSegmentsCacheKey(String key) =>
    sha256.convert(utf8.encode('$key\u0000token-segments')).toString();

String _encodeCachedTokenSegments(List<TokenSegment> segments) => jsonEncode({
  'schemaVersion': _cacheSchemaVersion,
  'tokenSegments': [
    for (final segment in segments)
      {'c': segment.codes, 'l': segment.lines, 's': segment.source},
  ],
});

/// 토큰 항목을 복원한다. 형식·스키마 버전이 어긋나면 null이다.
List<TokenSegment>? _decodeCachedTokenSegments(String payload) {
  final Object? document;
  try {
    document = jsonDecode(payload);
  } on FormatException {
    // 잘린 JSON 같은 손상은 캐시 미스다. 호출자가 다시 분석해 복구한다.
    return null;
  }
  if (document is! Map || document['schemaVersion'] != _cacheSchemaVersion) {
    return null;
  }
  return _tokenSegmentsFromJson(document['tokenSegments'], (segment) {
    final source = segment['s'];
    return source is String ? source : null;
  });
}

String _encodeCachedAnalysis(AnalyzerGraphResult result) {
  final snapshot = result.graph.snapshot();
  final rootIds = result.retentionRoots.keys.toList()..sort();
  return jsonEncode({
    'declaredDependencies': result.declaredDependencies,
    'declaredDependencyOverrides': result.declaredDependencyOverrides,
    'declaredDevDependencies': result.declaredDevDependencies,
    'edges': [for (final edge in snapshot.edges) _edgeJson(edge)],
    'limitationDetails': result.limitationDetails,
    'limitations': result.limitations.map((item) => item.name).toList(),
    'nodes': [for (final node in snapshot.nodes) _nodeJson(node)],
    'complexity': result.complexity,
    'excludeGlobs': result.excludeGlobs,
    'includeGlobs': result.includeGlobs,
    'metricsComplexityThreshold': ?result.metricsComplexityThreshold,
    'metricsDistanceThreshold': ?result.metricsDistanceThreshold,
    'packageImports': result.packageImports,
    'packageLimitationDetails': result.packageLimitationDetails,
    'packageName': ?result.packageName,
    'retentionRoots': {
      for (final id in rootIds) id: result.retentionRoots[id]!.name,
    },
    'configuredRoots': result.configuredRoots.toList()..sort(),
    'workspacePackages': [
      for (final package in result.workspacePackages)
        {
          'dependencies': package.dependencies,
          'dependencyOverrides': package.dependencyOverrides,
          'devDependencies': package.devDependencies,
          'name': package.name,
          'path': package.path,
        },
    ],
    'schemaVersion': _cacheSchemaVersion,
  });
}

/// 결과 항목을 복원한다. [tokenSegments]는 토큰 항목에서 따로 읽은 값이다.
AnalyzerGraphResult? _decodeCachedAnalysis(
  String payload, {
  required List<TokenSegment> tokenSegments,
}) {
  try {
    final document = (jsonDecode(payload) as Map).cast<String, Object?>();
    if (document['schemaVersion'] != _cacheSchemaVersion) return null;
    final graph = CodeGraph();
    for (final value in document['nodes']! as List<Object?>) {
      graph.addNode(_nodeFromJson((value! as Map).cast<String, Object?>()));
    }
    for (final value in document['edges']! as List<Object?>) {
      graph.addEdge(_edgeFromJson((value! as Map).cast<String, Object?>()));
    }
    final encodedRoots = (document['retentionRoots']! as Map)
        .cast<String, Object?>();
    return AnalyzerGraphResult(
      graph: graph,
      limitations: (document['limitations']! as List<Object?>)
          .map((value) => AnalyzerLimitation.values.byName(value! as String))
          .toList(growable: false),
      limitationDetails: (document['limitationDetails']! as List<Object?>)
          .map((value) => value! as String)
          .toList(growable: false),
      retentionRoots: {
        for (final entry in encodedRoots.entries)
          entry.key: RetentionReason.values.byName(entry.value! as String),
      },
      configuredRoots: {
        for (final id in document['configuredRoots']! as List<Object?>)
          id! as String,
      },
      packageName: document['packageName'] as String?,
      declaredDependencies: [
        for (final name in document['declaredDependencies']! as List<Object?>)
          name! as String,
      ],
      declaredDevDependencies: [
        for (final name
            in document['declaredDevDependencies']! as List<Object?>)
          name! as String,
      ],
      declaredDependencyOverrides: [
        for (final name
            in document['declaredDependencyOverrides']! as List<Object?>)
          name! as String,
      ],
      packageImports: {
        for (final entry
            in (document['packageImports']! as Map)
                .cast<String, Object?>()
                .entries)
          entry.key: [
            for (final source in entry.value! as List<Object?>)
              source! as String,
          ],
      },
      complexity: {
        for (final entry
            in (document['complexity']! as Map).cast<String, Object?>().entries)
          entry.key: entry.value! as int,
      },
      excludeGlobs: [
        for (final value in document['excludeGlobs']! as List<Object?>)
          value! as String,
      ],
      includeGlobs: [
        for (final value in document['includeGlobs']! as List<Object?>)
          value! as String,
      ],
      metricsComplexityThreshold:
          document['metricsComplexityThreshold'] as int?,
      metricsDistanceThreshold: (document['metricsDistanceThreshold'] as num?)
          ?.toDouble(),
      tokenSegments: tokenSegments,
      workspacePackages: [
        for (final value in document['workspacePackages']! as List<Object?>)
          _workspacePackageFromJson((value! as Map).cast<String, Object?>()),
      ],
      packageLimitationDetails: {
        for (final entry
            in (document['packageLimitationDetails']! as Map)
                .cast<String, Object?>()
                .entries)
          entry.key: [
            for (final line in entry.value! as List<Object?>) line! as String,
          ],
      },
    );
  } on Object {
    return null;
  }
}

WorkspacePackage _workspacePackageFromJson(Map<String, Object?> json) =>
    WorkspacePackage(
      path: json['path']! as String,
      name: json['name']! as String,
      dependencies: [
        for (final name in json['dependencies']! as List<Object?>)
          name! as String,
      ],
      devDependencies: [
        for (final name in json['devDependencies']! as List<Object?>)
          name! as String,
      ],
      dependencyOverrides: [
        for (final name in json['dependencyOverrides']! as List<Object?>)
          name! as String,
      ],
    );

/// 패키지 자신의 한계 문장 [ownLines](패키지 경로 → 문장)를 붙일 finding의 범위로
/// 바꾼다([AnalyzerGraphResult.packageLimitationDetails]).
///
/// 한 패키지의 `public-libraries:` 줄은 그 패키지의 최상위 `lib/` 라이브러리 선언이
/// 보존되지 않는다는 뜻이고, 그 선언만 쓰는 코드는 다른 workspace 패키지에도 있을
/// 수 있다(멤버 `b`의 `lib/testing.dart`만 의존 `c`의 `src/` 함수를 부른다). 그래서
/// 멤버의 줄을 그 멤버가 전이적으로 닿는 패키지의 finding에도 붙인다. 간선은 그
/// 멤버가 선언한 `dependencies`와, 그 멤버의 `lib/` 아래 파일이 실제로 쓴 `package:`
/// import·export 지시문(해석 실패·조건부 URI 포함)이다. workspace는 선언하지 않은
/// 형제 import도 해석하므로 선언만 보면 원인을 놓친다. `dev_dependencies`와
/// `test/`·`bin/`·`example/` 파일의 import는 넣지 않는다 — 그 파일에서 닿는 코드는
/// 이미 보존 루트에서 닿고, 넣으면 테스트 도우미 패키지를 거쳐 대부분의 멤버가 한
/// 순환으로 묶여 모든 finding이 모든 멤버의 줄을 싣는다. `lib/`가 dev_dependency를
/// import하면 그 import가 간선이 된다. `dependency_overrides`도 코드 사용이 아니다.
///
/// 패키지 이름은 그 이름의 `package:` 라이브러리 파일이 든 패키지 경로로 바꾼다
/// (`source_packages`의 패키지는 어느 멤버에도 들지 않아 스캔 루트 패키지 ''다).
/// 스캔 루트 패키지의 줄은 모든 패키지에 붙인다(이전처럼 모든 finding에 실린다).
/// 그래서 ''에서 나가는 간선은 보지 않는다. 강하게 연결된 패키지는 하나로 묶어
/// 위상 순서로 한 번만 전파한다(패키지 수 + 간선 수에 비례하고, 결과 크기는 패키지
/// 수 × 그 패키지에 닿는 줄 수다).
Map<String, List<String>> _packageLimitationScopes(
  Map<String, List<String>> ownLines,
  String? rootName,
  List<_WorkspaceMember> members,
  List<String> sources,
  Map<String, _UnitFacts> facts,
) {
  final paths = ['', for (final member in members) member.relPath];
  // 긴 접두 먼저 — 중첩 멤버(pkgs/a 안의 pkgs/a/sub)의 파일은 안쪽 멤버 것이다.
  final memberPaths = [for (final member in members) member.relPath]
    ..sort((a, b) => b.length.compareTo(a.length));
  String packageOf(String source) {
    for (final member in memberPaths) {
      if (source.startsWith('$member/')) return member;
    }
    return '';
  }

  final pathsByName = <String, Set<String>>{
    ?rootName: {''},
  };
  for (final member in members) {
    (pathsByName[member.name] ??= {}).add(member.relPath);
  }
  final referencedNames = <String, Set<String>>{
    for (final member in members) member.relPath: {...member.dependencies},
  };
  for (final source in sources) {
    final unit = facts[source]!;
    final package = packageOf(unit.source);
    final slash = unit.libraryId.indexOf('/');
    if (unit.libraryId.startsWith('package:') && slash > 'package:'.length) {
      final name = unit.libraryId.substring('package:'.length, slash);
      (pathsByName[name] ??= {}).add(package);
    }
    if (package.isNotEmpty && unit.source.startsWith('$package/lib/')) {
      referencedNames[package]!.addAll(unit.packageReferences);
    }
  }
  final reaches = <String, Set<String>>{
    '': const {},
    for (final MapEntry(key: path, value: names) in referencedNames.entries)
      path: {for (final name in names) ...?pathsByName[name]},
  };

  // 강하게 연결된 성분(Tarjan, 반복형). 성분은 그 성분에서 닿는 성분보다 늦게
  // 나오므로 역순이 위상 순서다.
  final index = <String, int>{};
  final low = <String, int>{};
  final onStack = <String>{};
  final stack = <String>[];
  final componentOf = <String, int>{};
  final components = <List<String>>[];
  for (final start in paths) {
    if (index.containsKey(start)) continue;
    final work = <(String, Iterator<String>)>[];
    void visit(String node) {
      index[node] = low[node] = index.length;
      stack.add(node);
      onStack.add(node);
      work.add((node, reaches[node]!.iterator));
    }

    visit(start);
    while (work.isNotEmpty) {
      final (node, edges) = work.last;
      if (edges.moveNext()) {
        final next = edges.current;
        if (!index.containsKey(next)) {
          visit(next);
        } else if (onStack.contains(next) && index[next]! < low[node]!) {
          low[node] = index[next]!;
        }
        continue;
      }
      work.removeLast();
      if (work.isNotEmpty) {
        final parent = work.last.$1;
        if (low[node]! < low[parent]!) low[parent] = low[node]!;
      }
      if (low[node] != index[node]) continue;
      final component = <String>[];
      String member;
      do {
        member = stack.removeLast();
        onStack.remove(member);
        componentOf[member] = components.length;
        component.add(member);
      } while (member != node);
      components.add(component);
    }
  }
  // 성분마다 그 성분에 닿는(자기 포함) 멤버 중 줄이 있는 멤버다.
  final owners = [
    for (final component in components)
      {
        for (final path in component)
          if (path.isNotEmpty && (ownLines[path] ?? const []).isNotEmpty) path,
      },
  ];
  for (var id = components.length - 1; id >= 0; id--) {
    for (final path in components[id]) {
      for (final next in reaches[path]!) {
        final target = componentOf[next]!;
        if (target != id) owners[target].addAll(owners[id]);
      }
    }
  }
  final rootLines = ownLines[''] ?? const <String>[];
  return {
    for (final path in paths)
      path: [
        ...rootLines,
        for (final owner in paths)
          if (owners[componentOf[path]!].contains(owner)) ...?ownLines[owner],
      ],
  };
}

/// 대표 라이브러리 밖 공개 라이브러리를 세는 `public-libraries:` 한계다.
///
/// 공개 API 보존은 `lib/<package-name>.dart`가 export하는 선언만 본다. 게시되는
/// 패키지의 다른 최상위 `lib/*.dart`(예: `lib/testing.dart`)도 소비자가 import하는
/// 공개 라이브러리인데, 그 선언을 소비자만 쓰면 아무 표시 없이 미도달로 보고됐다.
/// 공개 최상위 선언과 공개 멤버가 모두 보존 루트인 파일은 세지 않는다. 대표
/// 라이브러리가 다시 export한 선언은 공개 멤버까지 publicApi 루트가 되고,
/// `retained_files`는 파일의 모든 선언을 루트로 삼는다. annotation·
/// `dartograph:ignore`·`retained_names`·build.yaml builder·plugin 루트는 그
/// 선언만 보존하고 멤버는 보존하지 않으므로, 그 클래스의 공개 멤버를 소비자만
/// 쓰면 여전히 미도달로 보고된다. 그런 파일은 센다. 그래서 [retentionRoots]가
/// 모두 정해진 뒤에 부른다. part 유닛의 선언은 호스트 라이브러리의 것으로 본다.
/// `publish_to: none`인 패키지(앱)는 소비자가 없으므로 알리지 않는다. 공개 API
/// 보존을 넓히지는 않는다 — 앱의 최상위 lib 파일까지 보존하면 미사용이 가려진다.
///
/// 스캔 루트 패키지와 `--workspace` [members]마다 따로 센다. 멤버도 대표
/// 라이브러리(`<member>/lib/<name>.dart`)로 공개 API를 보존하는 게시 가능한
/// 패키지다. 흔한 pub workspace는 루트가 `publish_to: none`이고 멤버를 게시하므로,
/// 루트 pubspec만 보면 멤버의 `lib/testing.dart`가 단독 분석과 달리 이 한계 없이
/// 보고됐다.
///
/// 결과는 분석한 패키지마다(스캔 루트 기준 경로, 스캔 루트 패키지는 '') 그
/// 패키지 자신의 한계 문장 목록이다(알릴 것이 없으면 빈 목록). 어느 finding에
/// 붙일지는 [_packageLimitationScopes]가 정한다.
Map<String, List<String>> _publicLibrariesLimitations(
  String? pubspecContent,
  List<_WorkspaceMember> members,
  List<String> sources,
  Map<String, _UnitFacts> facts,
  Map<String, RetentionReason> retentionRoots,
) {
  // part의 선언은 호스트 라이브러리의 것이다. 라이브러리마다 자기 유닛과 part
  // 유닛을 함께 본다. 최상위 `lib/` 아래 part 파일은 라이브러리가 아니라 세지 않고
  // 그 선언을 호스트 라이브러리에 돌린다.
  final unitsByLibrary = <String, List<_UnitFacts>>{};
  for (final source in sources) {
    final unit = facts[source]!;
    final library = unit.librarySource;
    if (library != null) (unitsByLibrary[library] ??= []).add(unit);
  }
  // 최상위 `lib/*.dart` 라이브러리를 그 앞 경로(패키지 접두, 루트는 '')로 한 번에
  // 묶는다. 패키지마다 모든 라이브러리를 다시 훑지 않는다. 접두가 분석한 패키지가
  // 아니면(멤버가 아닌 하위 디렉터리) 아래에서 찾지 않는다.
  final topLevelByPackage = <String, List<String>>{};
  final topLevel = RegExp(r'^(.*/)?lib/[^/]+\.dart$');
  for (final library in unitsByLibrary.keys) {
    final match = topLevel.firstMatch(library);
    if (match != null) {
      (topLevelByPackage[match[1] ?? ''] ??= []).add(library);
    }
  }
  return {
    for (final (path, content) in [
      ('', pubspecContent),
      for (final member in members) (member.relPath, member.pubspecContent),
    ])
      path: [
        ?_publicLibrariesLimitation(
          path.isEmpty ? '' : '$path/',
          content,
          topLevelByPackage[path.isEmpty ? '' : '$path/'] ?? const [],
          unitsByLibrary,
          retentionRoots,
        ),
      ],
  };
}

/// 패키지 하나의 `public-libraries:` 한계다. [packagePrefix]는 그 패키지의 루트
/// 기준 경로(`pkgs/a/`, 스캔 루트는 '')이고 [libraries]는 그 패키지의 최상위
/// `lib/*.dart` 라이브러리다. 알릴 것이 없으면 null이다.
String? _publicLibrariesLimitation(
  String packagePrefix,
  String? pubspecContent,
  List<String> libraries,
  Map<String, List<_UnitFacts>> unitsByLibrary,
  Map<String, RetentionReason> retentionRoots,
) {
  if (pubspecContent == null) return null;
  final document = loadYaml(pubspecContent);
  if (document is! YamlMap || document['publish_to'] == 'none') return null;
  final name = document['name'];
  if (name is! String) return null;
  final entry = '${packagePrefix}lib/$name.dart';
  final unretained = <String>[];
  var unnamedExtension = false;
  for (final library in libraries) {
    if (library == entry) continue;
    final units = unitsByLibrary[library]!;
    final reportable = [
      for (final unit in units)
        for (final node in unit.nodes)
          if (_isReportablePublicDeclaration(node) &&
              !retentionRoots.containsKey(node.id))
            node.id,
    ];
    if (reportable.isEmpty) continue;
    unretained.add(library);
    if (reportable.any((id) => id.contains('::<unnamed-extension@'))) {
      unnamedExtension = true;
    }
  }
  unretained.sort();
  if (unretained.isEmpty) return null;
  const shown = 3;
  final listed = unretained.take(shown).join(', ');
  final more = unretained.length > shown
      ? ' and ${unretained.length - shown} more'
      : '';
  // 익명 extension은 이름이 없어 export할 수 없다. 그런 선언이 있으면 export 권고가
  // 통하지 않으므로 파일 보존을 짚는다.
  final unnamedNote = unnamedExtension
      ? '; an unnamed extension cannot be exported, so retain its file with '
            'retained_files'
      : '';
  if (unretained.length == 1) {
    return 'public-libraries: $listed is a public library outside $entry; '
        'its declarations are not retained as public API, so ones used only '
        'by package consumers are reported as unreachable (export it from '
        '$entry or retain it with retained_files$unnamedNote)';
  }
  return 'public-libraries: $listed$more are public libraries outside $entry; '
      'their declarations are not retained as public API, so ones used only '
      'by package consumers are reported as unreachable (export them from '
      '$entry or retain them with retained_files$unnamedNote)';
}

/// [unitPaths] 가운데 사실이 없는 파일의 루트 기준 POSIX 상대 경로다(정렬).
///
/// [_resolveUnitFacts]는 analyzer가 [ResolvedUnitResult]를 주지 않으면 null이다.
/// analyzer(검증 집합 14.3~14.7의 코드가 같다)는 파일 경로를 URI로 바꿨다가 되돌린
/// 경로가 원래 경로와 같을 때만 해석하고, 아니면 `NotPathOfUriResult`를 준다. 패키지 `lib/` 아래 경로는
/// `PackageMapUriResolver.pathToUri`가 이스케이프 없이 `package:` URI로 만들므로
/// `%20` 같은 유효한 퍼센트 이스케이프나 `#`·`?`·`\`가 든 경로는 되돌리면 다른 경로가
/// 된다(`#`·`?`부터는 fragment·query가 되고 `\`는 `/`로 읽힌다). 루트 밖
/// 경로는 원래 source가 없어 세지 않는다. 증분 경로는 해석하지 못한 파일의 사실을
/// 캐시하지 않으므로 매번 다시 해석해 같은 목록이 된다.
List<String> _unresolvedFiles(
  List<String> unitPaths,
  String root,
  Map<String, _UnitFacts> facts,
) {
  final unresolved = <String>[];
  for (final path in unitPaths) {
    final source = _relativeSourcePath(path, root);
    if (source != null && !facts.containsKey(source)) unresolved.add(source);
  }
  return unresolved..sort();
}

/// analyzer가 해석하지 않아 그래프에 없는 파일 [files]를 센 limitation 문구다.
/// [files]는 루트 기준 POSIX 상대 경로이고 정렬돼 있다.
///
/// 앞의 세 경로만 싣고 나머지는 개수로 적는다(`options-excluded-files:`와 같은 규칙).
/// 확인한 원인은 경로가 URI로 왕복하지 않는 경우 하나라 그것을 예로 든다.
String _unresolvedFilesLimitation(List<String> files) {
  const shown = 3;
  final listed = files.take(shown).join(', ');
  final more = files.length > shown ? ' and ${files.length - shown} more' : '';
  return 'unresolved-files: ${files.length} Dart file(s) in analyzed source '
      'directories were not resolved by the analyzer and are not in the '
      'graph: $listed$more; the analyzer resolves a file only when its path '
      'maps to a URI and back (for example, a path under a package lib/ that '
      'contains #, ?, a backslash, or a percent escape such as %20 does not); '
      'declarations used only from them are reported as unreachable';
}

/// analysis options가 제외해 분석하지 않은 비생성 Dart 파일 [files]를 센 limitation
/// 문구다. [files]는 루트 기준 POSIX 상대 경로이고 정렬돼 있다.
///
/// 앞의 세 경로만 싣고 나머지는 개수로 적는다(`public-libraries:`와 같은 규칙).
/// 그 파일에서만 쓰는 선언이 미도달로 보고되는 이유를 출력에 남긴다.
String _optionsExcludedFilesLimitation(List<String> files) {
  const shown = 3;
  final listed = files.take(shown).join(', ');
  final more = files.length > shown ? ' and ${files.length - shown} more' : '';
  return 'options-excluded-files: ${files.length} Dart file(s) in analyzed '
      'source directories are excluded by analysis options '
      '(analysis_options.yaml or a file it includes) and were not analyzed: '
      '$listed$more; declarations used only from them are reported as '
      'unreachable (retain them with retained_names or retained_files in '
      'dartograph.yaml)';
}

/// 소비자가 이름으로 쓸 수 있고 보존 루트가 아니면 미도달로 보고될 수 있는
/// 선언인지 본다.
///
/// 최상위 선언(`lib::Name`)과 그 멤버(`lib::Name.member`)를 모두 본다. 이름의
/// 어느 마디든 `_`로 시작하면 비공개다(비공개 클래스의 멤버도 소비자가 쓸 수
/// 없다). 익명 extension 표식(`<unnamed-extension@…>`)은 경로의 점을 담을 수
/// 있어 한 마디로 본다(import한 소비자에게 적용되므로 공개다). enum 상수는 enum이
/// 살아 있으면 구조적으로 보존되므로 빼고, enum 자체는 최상위 선언으로 센다.
bool _isReportablePublicDeclaration(GraphNode node) {
  if (node.isEnumConstant) return false;
  final separator = node.id.indexOf('::');
  if (separator < 0) return false;
  var name = node.id.substring(separator + 2);
  if (name.startsWith('<')) {
    final markerEnd = name.indexOf('>');
    if (markerEnd < 0) return true;
    name = name.substring(markerEnd + 1);
  }
  return !name.split('.').any((segment) => segment.startsWith('_'));
}

List<String> _agentLimitations(
  String root,
  List<String> sources,
  Map<String, _UnitFacts> facts, {
  List<String> memberRelPaths = const [],
}) {
  final sourceGaps = <String>{};
  var conditionalCount = 0;
  final routeTables = <String>{};
  final routeUses = <String>[];
  for (final source in sources) {
    final unit = facts[source]!;
    if (unit.hasErrors) {
      sourceGaps.add('source-analysis-errors: ${unit.sourceId}');
    }
    if (unit.hasUnresolvedInvocations) {
      sourceGaps.add('source-unresolved-invocations: ${unit.sourceId}');
    }
    if (unit.conditionalDirectives > 0) {
      sourceGaps.add('source-conditional-configuration: ${unit.sourceId}');
    }
    conditionalCount += unit.conditionalDirectives;
    routeTables.addAll(unit.routeTables);
    routeUses.addAll(unit.routeUses);
  }
  final unmatchedRoutes = routeUses
      .where((route) => !routeTables.contains(route))
      .length;
  final staleGenerated = _staleGeneratedCount(root, memberRelPaths);
  final unanalyzed = _unanalyzedEntryDirectoryCounts(root, memberRelPaths);
  return [
    if (sourceGaps.isNotEmpty)
      'analysis gaps may affect reachability outside the source files where they were observed',
    ...sourceGaps.toList()..sort(),
    if (conditionalCount > 0)
      'conditional-imports: $conditionalCount directive(s) use only the analyzer-selected configuration',
    if (unmatchedRoutes > 0)
      'string-routes: $unmatchedRoutes named route use(s) have no matching route table entry',
    if (staleGenerated > 0)
      'generated-code-staleness: $staleGenerated generated file(s) are older than their source',
    if (unanalyzed.isNotEmpty)
      'unanalyzed-directories: Dart files under '
          '${[for (final MapEntry(:key, :value) in unanalyzed.entries) '$key ($value)'].join(', ')} '
          'are not analyzed; declarations used only from them are reported as '
          'unreachable (retain them with retained_names or retained_files in '
          'dartograph.yaml)',
  ];
}

/// 표준 분석 디렉터리([_sourceDirectories]) 밖에서 Dart 패키지가 관례적으로
/// 진입점을 두는 패키지 디렉터리다. web/(웹 앱 main), tool/(빌드·생성 스크립트),
/// hook/(native assets 훅), benchmark/, test_driver/(flutter_driver 진입점)는
/// analyzer 해석 대상이 아니므로 그 파일의 main은 보존 루트가 되지 않는다.
const _unanalyzedEntryDirectories = [
  'benchmark',
  'hook',
  'test_driver',
  'tool',
  'web',
];

/// 스캔 루트 패키지와 `--workspace` 멤버([memberRelPaths])마다
/// [_unanalyzedEntryDirectories]에 든 그 패키지의 `.dart` 파일 수다.
///
/// 키는 루트 기준 posix 경로에 `/`를 붙인 표기(`tool/`, `pkgs/a/web/`)이고
/// 이름순이다. 분석 범위를 넓히지 않고 범위 밖 진입점이 있다는 사실만 limitation으로
/// 남긴다. 숨김 디렉터리와 중첩 패키지(그 패키지 안에서 `pubspec.yaml`이 있는 하위
/// 디렉터리)의 파일은 이 패키지의 진입점이 아니므로 세지 않는다. 루트 밖을 가리키는
/// 링크(디렉터리 자체 포함) 아래 파일도 세지 않는다 — 그 경로는 `symlink-escape`
/// 한계가 따로 알리며, 같은 경로를 두 한계가 서로 다르게 말하지 않게 한다.
Map<String, int> _unanalyzedEntryDirectoryCounts(
  String root,
  List<String> memberRelPaths,
) {
  final counts = <String, int>{};
  for (final base in ['', ...memberRelPaths]) {
    final packageRoot = base.isEmpty
        ? root
        : p.join(root, p.joinAll(p.posix.split(base)));
    final packageRoots = <String, bool>{};
    bool insideNestedPackage(String path) {
      for (
        var parent = p.dirname(path);
        p.isWithin(packageRoot, parent);
        parent = p.dirname(parent)
      ) {
        final nested = packageRoots.putIfAbsent(
          parent,
          () => File(p.join(parent, 'pubspec.yaml')).existsSync(),
        );
        if (nested) return true;
      }
      return false;
    }

    for (final name in _unanalyzedEntryDirectories) {
      final directory = Directory(p.join(packageRoot, name));
      if (!directory.existsSync()) continue;
      final label = base.isEmpty ? '$name/' : '$base/$name/';
      final escapes = <String>{};
      final files = <String>[];
      try {
        if (FileSystemEntity.isLinkSync(directory.path) &&
            !isPathWithinRoot(directory.resolveSymbolicLinksSync(), root)) {
          continue;
        }
        for (final file in _projectFiles(
          directory,
          skipHiddenDirectories: true,
          boundary: root,
          linkEscapes: escapes,
        )) {
          if (file.path.endsWith('.dart') && !insideNestedPackage(file.path)) {
            files.add(
              p.posix.joinAll(p.split(p.relative(file.path, from: root))),
            );
          }
        }
      } on FileSystemException {
        // 진단용 수다. 읽을 수 없는 디렉터리가 분석을 실패시키지 않게 하는
        // 입력 열거(_scanAnalysisInputs)와 같은 수습으로 그 디렉터리를 뺀다.
        // 장치·FIFO 링크(NonRegularFileException)는 그 열거처럼 그대로 실패한다.
        continue;
      }
      final count = files
          .where(
            (file) => !escapes.any(
              (escape) => file == escape || file.startsWith('$escape/'),
            ),
          )
          .length;
      if (count > 0) counts[label] = count;
    }
  }
  return {
    for (final label in counts.keys.toList()..sort()) label: counts[label]!,
  };
}

/// 해석되지 않은 멤버 사용이 있는지 본다(`source-unresolved-invocations`).
///
/// 메서드 호출만 세면 `dynamic` 수신자의 속성 읽기·쓰기(`d.weight`,
/// `d.tag = 'x'`), 인덱스·연산자(`d[0]`, `d + 1`), 값 호출(`f()`)로만 쓰는 멤버가
/// 한계 없이 미도달로 보고된다. 수신자의 정적 타입이 `dynamic`(또는 해석 실패)이고
/// analyzer가 멤버를 고르지 못한 사용을 같은 한계로 센다. `dynamic`에서도
/// `Object` 멤버(`hashCode`·`==`)는 해석되므로 세지 않는다.
final class _UnresolvedInvocationVisitor extends RecursiveAstVisitor<void> {
  bool found = false;

  static bool _isDynamic(Expression? expression) {
    final type = expression?.staticType;
    return type is DynamicType || type is InvalidType;
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (node.methodName.element == null) found = true;
    super.visitMethodInvocation(node);
  }

  @override
  void visitPropertyAccess(PropertyAccess node) {
    if (node.propertyName.element == null && _isDynamic(node.realTarget)) {
      found = true;
    }
    super.visitPropertyAccess(node);
  }

  @override
  void visitPrefixedIdentifier(PrefixedIdentifier node) {
    // import 접두어(`prefix.name`)는 정적 타입이 없어 걸리지 않는다.
    if (node.identifier.element == null && _isDynamic(node.prefix)) {
      found = true;
    }
    super.visitPrefixedIdentifier(node);
  }

  @override
  void visitIndexExpression(IndexExpression node) {
    if (node.element == null && _isDynamic(node.realTarget)) found = true;
    super.visitIndexExpression(node);
  }

  @override
  void visitBinaryExpression(BinaryExpression node) {
    if (node.element == null &&
        node.operator.isUserDefinableOperator &&
        _isDynamic(node.leftOperand)) {
      found = true;
    }
    super.visitBinaryExpression(node);
  }

  @override
  void visitPrefixExpression(PrefixExpression node) {
    // `-d`·`~d`와 `++d`(연산자 `+`)다. `!d`는 연산자 호출이 아니다.
    if (node.element == null &&
        node.operator.type != TokenType.BANG &&
        _isDynamic(node.operand)) {
      found = true;
    }
    super.visitPrefixExpression(node);
  }

  @override
  void visitPostfixExpression(PostfixExpression node) {
    // `d++`·`d--`다. `d!`는 null 검사다.
    if (node.element == null &&
        node.operator.type != TokenType.BANG &&
        _isDynamic(node.operand)) {
      found = true;
    }
    super.visitPostfixExpression(node);
  }

  @override
  void visitFunctionExpressionInvocation(FunctionExpressionInvocation node) {
    if (node.element == null && _isDynamic(node.function)) found = true;
    super.visitFunctionExpressionInvocation(node);
  }

  /// `d += 1`·`d -= 1`은 읽은 값의 연산자(`+`·`-`)를 부른다. `=`는 연산자가
  /// 없고 `??=`는 null 검사다.
  @override
  void visitAssignmentExpression(AssignmentExpression node) {
    final operator = node.operator.type;
    final readType = node.readType;
    if (operator != TokenType.EQ &&
        operator != TokenType.QUESTION_QUESTION_EQ &&
        node.element == null &&
        (readType is DynamicType || readType is InvalidType)) {
      found = true;
    }
    super.visitAssignmentExpression(node);
  }
}

final class _RouteCollector extends RecursiveAstVisitor<void> {
  _RouteCollector(this.tables, this.uses);

  final Set<String> tables;
  final List<String> uses;

  @override
  void visitMapLiteralEntry(MapLiteralEntry node) {
    final key = node.key;
    final map = node.parent;
    final owner = map?.parent;
    final isRouteTable =
        (owner is VariableDeclaration && owner.name.lexeme == 'routes') ||
        (owner is NamedArgument && owner.name.lexeme == 'routes');
    if (isRouteTable && key is SimpleStringLiteral) tables.add(key.value);
    super.visitMapLiteralEntry(node);
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    if (_namedNavigationMethods.contains(node.methodName.name)) {
      final arguments = node.argumentList.arguments;
      final target = node.target;
      final staticNavigator =
          target is SimpleIdentifier && target.name == 'Navigator';
      final routeIndex = staticNavigator ? 1 : 0;
      if (arguments.length > routeIndex &&
          arguments[routeIndex] is SimpleStringLiteral) {
        uses.add((arguments[routeIndex] as SimpleStringLiteral).value);
      }
    }
    super.visitMethodInvocation(node);
  }
}

/// 원본보다 오래된 생성 파일 수다.
///
/// 스캔 루트와 `--workspace`가 집계한 멤버([memberRelPaths])의 표준 소스
/// 디렉터리를 본다. 루트만 보면 멤버의 생성 선언은 보존되는데 그 생성물이
/// 낡았다는 한계는 집계에서 사라진다. 멤버가 루트의 표준 디렉터리 안에 있어도
/// (`example/app`) 같은 파일을 두 번 세지 않는다.
int _staleGeneratedCount(
  String root, [
  List<String> memberRelPaths = const [],
]) {
  final stale = <String>{};
  for (final packageRoot in [
    root,
    for (final member in memberRelPaths) p.join(root, member),
  ]) {
    for (final name in _sourceDirectories) {
      final directory = Directory(p.join(packageRoot, name));
      if (!directory.existsSync()) continue;
      for (final entity in _projectFiles(directory)) {
        if (!_isGenerated(entity.path)) continue;
        final suffix = _generatedSiblingPattern.firstMatch(entity.path);
        if (suffix == null) continue;
        final source = File(
          entity.path.replaceRange(suffix.start, suffix.end, '.dart'),
        );
        if (source.existsSync() &&
            source.lastModifiedSync().isAfter(entity.lastModifiedSync())) {
          stale.add(p.normalize(entity.path));
        }
      }
    }
  }
  return stale.length;
}

Iterable<File> _projectFiles(
  Directory directory, {
  bool skipHiddenDirectories = false,
  String? boundary,
  String displayBase = '',
  Set<String>? linkEscapes,
  LinkedDirectoryVisits? linkedDirectories,
  bool? insideSourceDirectory,
}) => indexProjectFiles(
  directory,
  skipHiddenDirectories: skipHiddenDirectories,
  boundary: boundary,
  displayBase: displayBase,
  linkEscapes: linkEscapes,
  linkedDirectories: linkedDirectories,
  insideSourceDirectory: insideSourceDirectory,
);
const _namedNavigationMethods = {
  'popAndPushNamed',
  'pushNamed',
  'pushNamedAndRemoveUntil',
  'pushReplacementNamed',
  'restorablePopAndPushNamed',
  'restorablePushNamed',
  'restorablePushNamedAndRemoveUntil',
  'restorablePushReplacementNamed',
};

/// 색인이 analyzer에 넘기는 Dart SDK다.
///
/// [identity]는 캐시 키에 넣는 SDK 신원이다. AOT 바이너리의 [Platform.version]은
/// 컴파일 당시 런타임 버전이라 실제로 해석에 쓰는 SDK와 다를 수 있으므로, 찾은
/// SDK의 `version` 파일 내용을 함께 넣는다. 그래야 SDK를 바꾸면 낡은 결과를
/// 재사용하지 않는다. [version]은 그 파일 내용이다(읽지 못하면 빈 문자열). 패키지의
/// `environment.sdk` 하한과 비교한다([sdkBelowMinimumLimitation]). 신원에는 이
/// 프로세스의 analyzer 패키지 신원도 넣는다 — 같은 도구 버전·SDK라도 analyzer
/// 마이너가 다르면 결과가 다를 수 있다([analyzerPackageIdentity]).
typedef _AnalyzerSdk = ({String path, String identity, String version});

/// 이 프로세스의 analyzer 패키지 신원이다. 처음 쓸 때 한 번 읽는다.
final _processAnalyzerIdentity = analyzerPackageIdentity();

/// 색인에 쓸 SDK를 찾는다. 찾지 못하면 [DartSdkNotFoundException]이다.
_AnalyzerSdk _analyzerSdk(String analyzerIdentity) {
  final path = _requireDartSdkPath();
  final version = _sdkVersionText(path);
  return (
    path: path,
    identity: '${Platform.version}\u0000$version\u0000$analyzerIdentity',
    version: version,
  );
}

/// analyzer에 넘길 SDK 디렉터리다. 찾지 못하면 [DartSdkNotFoundException]이다.
///
/// analyzer 기본값(실행 파일 두 단계 위)에 맡기지 않는다. AOT 바이너리에서는 그
/// 위치가 SDK가 아니라서 원인을 알 수 없는 색인 실패가 된다(#160).
String _requireDartSdkPath() =>
    locateDartSdk() ?? (throw const DartSdkNotFoundException());

/// [sdk]의 `version` 파일 내용이다. 읽지 못하면 빈 문자열이다(신원의 보조 성분).
String _sdkVersionText(String sdk) {
  try {
    return File(p.join(sdk, 'version')).readAsStringSync().trim();
  } on FileSystemException {
    return '';
  }
}

final class _DeclarationCollector extends GeneralizingAstVisitor<void> {
  _DeclarationCollector(
    this.graph,
    this.root,
    this.retentionRoots,
    this.entryPoints,
    this.mainEntrySources,
    this.complexity,
    this.memberRelPaths,
  );

  final CodeGraph graph;
  final String root;
  final Map<String, RetentionReason> retentionRoots;

  /// 이 유닛이 선언한 클래스의 ID다(enum·mixin·extension type은 아니다).
  final classes = <String>{};

  /// 본문이 있는 실행 선언의 순환 복잡도다(선언 ID → 점수).
  final Map<String, int> complexity;

  /// `--workspace` 집계 시 스캔 루트 기준 멤버 상대 경로다(긴 것 먼저 정렬).
  /// 멤버 소스의 보존 판정은 그 멤버 패키지 기준 상대 경로로 한다 — 멤버의
  /// `lib/`·`test/` 등이 루트 표준 디렉터리와 같은 보존 규칙을 받는다.
  final List<String> memberRelPaths;

  /// null이면 `lib/`·`bin/`·`example/`의 모든 main을 보수적으로 보존한다.
  /// 값이 있으면 나열된 진입점 파일의 main만 보존 루트로 삼는다.
  final Set<String>? entryPoints;

  /// 관측된 main 진입점의 source ID다. 설정 검증 한계를 계산하는 데 쓴다.
  final Set<String> mainEntrySources;

  /// 컴파일 단위별로 캐시한 `dartograph:ignore` 주석의 부착 토큰 offset이다.
  final Map<CompilationUnit, Set<int>> _ignoreClaims = {};

  @override
  void visitDeclaration(Declaration node) {
    final element = node.declaredFragment?.element;
    if (element != null && _isGraphElement(element)) {
      final unit = node.thisOrAncestorOfType<CompilationUnit>()!;
      final location = unit.lineInfo.getLocation(node.offset);
      final id = _elementId(element, root);
      // 같은 fullName·source 계산을 선언마다 두 번 하지 않는다(감사 P10).
      final fullName = element.firstFragment.libraryFragment!.source.fullName;
      final source = _sourcePathId(fullName, root);
      if (element is ClassElement) classes.add(id);
      if (!graph.containsNode(id)) {
        graph.addNode(
          GraphNode(
            id: id,
            sourceUri: source,
            line: location.lineNumber,
            column: location.columnNumber,
            synthesized: _isGenerated(fullName),
            isTypeDeclaration: element is InterfaceElement,
            isAbstract:
                (element is ClassElement && element.isAbstract) ||
                element is MixinElement,
            isEnumConstant: element is FieldElement && element.isEnumConstant,
            isSealed: element is ClassElement && element.isSealed,
          ),
        );
      }
      final reason = _retentionReason(
        node,
        element,
        source,
        entryPoints,
        mainEntrySources,
        memberRelPaths,
      );
      if (reason != null) retentionRoots[id] = reason;
      // 사용자의 명시적 억제 지시(인라인 주석)가 다른 보존 이유를 덮는다.
      // _retentionReason은 항상 평가해 main 진입점 source 관측
      // (mainEntrySources)이 건너뛰어지지 않게 한다.
      if (_hasIgnoreClaim(node, _ignoreClaimsFor(unit))) {
        retentionRoots[id] = RetentionReason.inlineIgnore;
      }
      final body = switch (node) {
        FunctionDeclaration declaration => declaration.functionExpression.body,
        MethodDeclaration declaration => declaration.body,
        ConstructorDeclaration declaration => declaration.body,
        // 람다 초기값은 자기 정점이 없으므로 변수 선언의 복잡도에 귀속한다.
        VariableDeclaration declaration => switch (declaration.initializer) {
          FunctionExpression initializer => initializer.body,
          _ => null,
        },
        _ => null,
      };
      // abstract·시그니처 선언의 EmptyFunctionBody는 분기 대상이 아니다.
      if (body != null && body is! EmptyFunctionBody) {
        final counter = _ComplexityVisitor();
        body.accept(counter);
        complexity[id] = counter.score;
      }
    }
    super.visitDeclaration(node);
  }

  Set<int> _ignoreClaimsFor(CompilationUnit unit) =>
      _ignoreClaims.putIfAbsent(unit, () => _collectIgnoreClaims(unit));

  /// `// dartograph:ignore` 주석이 부착되는 선언 claim 토큰의 offset을 모은다.
  ///
  /// 주석은 다음 실 토큰의 precedingComments 사슬에 붙는다(14.3.0 실측 계약).
  /// 같은 줄 꼬리 주석은 다음 선언의 억제가 아니다 — 이전 실 토큰의 끝 줄보다
  /// 아래 줄에서 시작하는 주석만 지시문이다(`void a() {} // dartograph:ignore`가
  /// b를 억제하지 않는다). 선언 claim이 아닌 토큰(클래스 `{`·지시문·EOF 등)에
  /// 붙은 주석은 [_hasIgnoreClaim]의 offset 대조에서 자연스럽게 버려진다.
  static Set<int> _collectIgnoreClaims(CompilationUnit unit) {
    final lineInfo = unit.lineInfo;
    final claims = <int>{};
    Token? token = unit.beginToken;
    while (token != null && token.type != TokenType.EOF) {
      var comment = token.precedingComments;
      while (comment != null) {
        if (_isIgnoreDirective(comment.lexeme)) {
          // 파일 첫 토큰의 previous는 EOF 센티널(14.3.0 실측 offset -1)이라
          // 이전 토큰 없음과 같이 취급한다. isEof와 offset을 함께 본다.
          final previous = token.previous;
          final leading =
              previous == null ||
              previous.isEof ||
              previous.offset < 0 ||
              lineInfo.getLocation(comment.offset).lineNumber >
                  lineInfo.getLocation(previous.end).lineNumber;
          if (leading) claims.add(token.offset);
        }
        comment = comment.next as CommentToken?;
      }
      token = token.next;
    }
    return claims;
  }

  /// 선언의 claim 토큰 offset들이 억제 주석과 매치되는지 확인한다.
  ///
  /// claim은 annotation `@`(metadata.first)·doc comment 뒤 키워드
  /// (firstTokenAfterCommentAndMetadata)·선언 시작(node.offset)이다. 변수·필드는
  /// fragment가 없어 VariableDeclaration이 노드를 만들고 마커는 감싸는
  /// FieldDeclaration·TopLevelVariableDeclaration의 타입 키워드에 붙으므로
  /// (14.3.0 실측) 감싼 선언의 claim도 대조한다 — `int a = 1, b = 2;`의 마커는
  /// 두 변수 모두에 적용된다.
  static bool _hasIgnoreClaim(Declaration node, Set<int> claims) {
    if (_declarationClaims(node, claims)) return true;
    if (node is VariableDeclaration) {
      final field = node.thisOrAncestorOfType<FieldDeclaration>();
      if (field != null && _declarationClaims(field, claims)) return true;
      final topLevel = node.thisOrAncestorOfType<TopLevelVariableDeclaration>();
      if (topLevel != null && _declarationClaims(topLevel, claims)) {
        return true;
      }
    }
    return false;
  }

  static bool _declarationClaims(Declaration node, Set<int> claims) =>
      claims.contains(node.offset) ||
      claims.contains(node.firstTokenAfterCommentAndMetadata.offset) ||
      (node.metadata.isNotEmpty && claims.contains(node.metadata.first.offset));
}

/// 선언 본문 하나의 순환 복잡도를 센다.
///
/// 기본값 1에 분기 지점마다 1을 더한다: `if`·`for`(컬렉션 리터럴의 if·for
/// 요소 포함)·`while`·`do`·switch/switch-expression의 각 `case` 라벨·`catch`/
/// `on`·조건부 `?:`·`&&`·`||`·`??`·`??=`. `default` 라벨은 새 분기가 아니라
/// 세지 않는다. 람다·지역 함수 같은 중첩 본문의 분기는 감싸는 이름 있는 선언에
/// 귀속한다 — 지역 함수는 그래프 정점이 아니라 따로 보고할 대상이 없다.
final class _ComplexityVisitor extends RecursiveAstVisitor<void> {
  /// 분기점을 더한 점수다. 분기 없는 본문은 1이다.
  int score = 1;

  @override
  void visitIfStatement(IfStatement node) {
    score++;
    super.visitIfStatement(node);
  }

  @override
  void visitForStatement(ForStatement node) {
    score++;
    super.visitForStatement(node);
  }

  @override
  void visitForElement(ForElement node) {
    score++;
    super.visitForElement(node);
  }

  @override
  void visitIfElement(IfElement node) {
    score++;
    super.visitIfElement(node);
  }

  @override
  void visitWhileStatement(WhileStatement node) {
    score++;
    super.visitWhileStatement(node);
  }

  @override
  void visitDoStatement(DoStatement node) {
    score++;
    super.visitDoStatement(node);
  }

  @override
  void visitSwitchCase(SwitchCase node) {
    score++;
    super.visitSwitchCase(node);
  }

  @override
  void visitSwitchPatternCase(SwitchPatternCase node) {
    score++;
    super.visitSwitchPatternCase(node);
  }

  @override
  void visitSwitchExpressionCase(SwitchExpressionCase node) {
    score++;
    super.visitSwitchExpressionCase(node);
  }

  @override
  void visitCatchClause(CatchClause node) {
    score++;
    super.visitCatchClause(node);
  }

  @override
  void visitConditionalExpression(ConditionalExpression node) {
    score++;
    super.visitConditionalExpression(node);
  }

  @override
  void visitBinaryExpression(BinaryExpression node) {
    const decisionOperators = {
      TokenType.AMPERSAND_AMPERSAND,
      TokenType.BAR_BAR,
      TokenType.QUESTION_QUESTION,
    };
    if (decisionOperators.contains(node.operator.type)) score++;
    super.visitBinaryExpression(node);
  }

  @override
  void visitAssignmentExpression(AssignmentExpression node) {
    if (node.operator.type == TokenType.QUESTION_QUESTION_EQ) score++;
    super.visitAssignmentExpression(node);
  }
}

/// `dartograph:ignore`로 시작하는 줄 주석 지시문이다.
///
/// `//` 접두를 벗긴 본문이 마커로 **시작**해야 하므로 산문이 마커를 언급해도
/// 오해석되지 않는다. doc comment(`///`)와 블록 주석은 문서지 지시문이 아니다.
/// 마커 뒤에 단어 문자가 오면(`dartograph:ignorex`) 다른 토큰으로 본다.
final _ignoreDirective = RegExp(r'^dartograph:ignore(?![A-Za-z0-9_])');

/// 생성 파일의 sibling source를 짝짓는 접미 패턴이다. 파일마다 컴파일하지
/// 않게 상단에서 한 번 만든다.
final _generatedSiblingPattern = RegExp(r'\.(g|freezed|pb)\.dart$');

bool _isIgnoreDirective(String lexeme) {
  final text = lexeme.trim();
  if (!text.startsWith('//') || text.startsWith('///')) return false;
  return _ignoreDirective.hasMatch(text.substring(2).trim());
}

/// `entry_points`가 가리킬 수 있는 보존 루트 디렉터리다.
/// 이 밖의 `main`은 원래 mainEntryPoint 루트가 아니므로 설정으로 받지 않는다.
const _entryPointDirectories = {'bin', 'example', 'lib'};

/// `dartograph.yaml`의 `source_packages`를 읽는다([_parseSourcePackages]).
///
/// 설정 오류는 그 파일을 짚는 [ProjectConfigurationException]이다.
List<Directory> _readSourcePackages(String root) => readProjectConfiguration(
  'dartograph.yaml',
  () => _parseSourcePackages(root),
);

/// 프로젝트 내부 local package의 `lib/`를 opt-in 분석 대상으로 검증한다.
/// 기본 분석 범위는 유지하며 명시한 package root만 연다. pubspec 없는 폴더나
/// symlink/cache 경계는 조용히 따라가지 않는다.
List<Directory> _parseSourcePackages(String root) {
  final file = File(p.join(root, 'dartograph.yaml'));
  if (!file.existsSync()) return const [];
  final document = loadYaml(readConfigurationSync(file));
  if (document == null) return const [];
  if (document is! YamlMap) {
    throw const FormatException('the document must be a YAML mapping');
  }
  final raw = document['source_packages'];
  if (raw == null) return const [];
  if (raw is! YamlList || raw.isEmpty) {
    throw const FormatException(
      'source_packages must be a non-empty list of package roots',
    );
  }
  final packages = <Directory>[];
  final configuredPackages = _packageConfigRoots(root);
  final packageNames = <String>{};
  final packagePaths = <String>{};
  for (final value in raw) {
    if (value is! String || value.trim().isEmpty) {
      throw const FormatException(
        'source_packages entries must be non-empty project-relative paths',
      );
    }
    final lexical = p.posix.normalize(
      value.replaceAll(r'\', p.posix.separator),
    );
    if (p.posix.isAbsolute(lexical) ||
        lexical == '..' ||
        lexical.startsWith('../')) {
      throw FormatException(
        'source_packages must be project-relative paths: $value',
      );
    }
    final segments = lexical.split('/');
    if (segments.any(
      (segment) =>
          segment.startsWith('.') || indexExcludedDirectories.contains(segment),
    )) {
      throw FormatException(
        'source_packages cannot use generated or cache paths: $value',
      );
    }
    final directory = Directory(p.join(root, lexical));
    if (!directory.existsSync()) {
      throw FormatException('source_packages root does not exist: $value');
    }
    final absolute = p.normalize(directory.absolute.path);
    final canonical = p.normalize(directory.resolveSymbolicLinksSync());
    if (!isPathWithinRoot(canonical, root) || !p.equals(absolute, canonical)) {
      throw FormatException(
        'source_packages root must be a non-symlink path inside the project: $value',
      );
    }
    if (p.equals(absolute, p.normalize(root))) {
      throw FormatException(
        'source_packages root must be a nested package: $value',
      );
    }
    final pubspec = File(p.join(canonical, 'pubspec.yaml'));
    final lib = Directory(p.join(canonical, 'lib'));
    if (!pubspec.existsSync() || !lib.existsSync()) {
      throw FormatException(
        'source_packages root must contain pubspec.yaml and lib/: $value',
      );
    }
    // 이 pubspec의 오류(줄·열 포함)는 dartograph.yaml이 아니라 이 파일을 짚는다.
    final packageDocument = readProjectConfiguration(
      p.posix.join(lexical, 'pubspec.yaml'),
      () => loadYaml(readConfigurationSync(pubspec)),
    );
    final name = packageDocument is YamlMap ? packageDocument['name'] : null;
    if (name is! String ||
        !RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$').hasMatch(name)) {
      throw FormatException('source_packages pubspec name is invalid: $value');
    }
    final configuredName = configuredPackages[canonical];
    if (configuredName != name) {
      throw FormatException(
        'source_packages root must be resolved in .dart_tool/package_config.json: $value',
      );
    }
    if (!packagePaths.add(canonical) || !packageNames.add(name)) {
      throw FormatException(
        'source_packages entries must identify unique packages: $value',
      );
    }
    packages.add(Directory(canonical));
  }
  return packages;
}

/// root package config가 제공하는 local package root와 package: 이름을 읽는다.
/// source_packages는 이 매핑이 있어야만 analyzer가 실제 package URI/element를
/// 보존할 수 있으므로, 해석되지 않은 path dependency를 파일로 가장하지 않는다.
Map<String, String> _packageConfigRoots(String root) {
  // nearestPackageConfigFile은 root부터 조상으로 올라가므로 root 자체 검사를
  // 앞에 중복할 필요가 없다.
  final file = nearestPackageConfigFile(root);
  if (file == null) {
    throw const FormatException(
      'source_packages requires .dart_tool/package_config.json',
    );
  }
  // 오류는 dartograph.yaml이 아니라 이 파일을 짚는다. 워크스페이스 멤버는 조상의
  // 설정을 쓰므로 루트 기준 상대 경로로 적는다(호스트 절대 경로를 싣지 않는다).
  final name = p.posix.joinAll(p.split(p.relative(file.path, from: root)));
  return readProjectConfiguration(name, () {
    // 캐시 키 열거와 같은 16 MiB 상한이다. 설정 상한(1 MiB)은 대형 모노레포의
    // package_config가 넘을 수 있다.
    final document = jsonDecode(
      readBoundedFileSync(
        file,
        _packageConfigurationSizeLimit,
        tooLargeMessage: _packageConfigurationTooLarge,
      ),
    );
    final packages = document is Map ? document['packages'] : null;
    if (packages is! List) {
      throw const FormatException('packages must be a list');
    }
    final result = <String, String>{};
    for (final value in packages) {
      if (value is! Map ||
          value['name'] is! String ||
          value['rootUri'] is! String) {
        throw const FormatException(
          'packages entries must have a string name and rootUri',
        );
      }
      final Uri rootUri;
      try {
        rootUri = file.parent.uri.resolve(value['rootUri'] as String);
      } on FormatException {
        throw FormatException(
          'rootUri is not a valid URI: ${value['rootUri']}',
        );
      }
      if (rootUri.scheme != 'file') continue;
      final String packageRoot;
      try {
        packageRoot = Directory.fromUri(rootUri).resolveSymbolicLinksSync();
      } on FileSystemException {
        // 지워진 path 의존처럼 없는 루트다. 프로젝트 안에 실제로 있어야 하는
        // source package와 짝지어질 수 없으므로 건너뛴다(analyzer도 그 패키지만
        // 해석하지 못하고 계속한다). 그 항목이 source package 자신이면 아래
        // 이름 대조가 'must be resolved' 오류로 알린다.
        continue;
      }
      result[p.normalize(packageRoot)] = value['name'] as String;
    }
    return result;
  });
}

/// 프로젝트 루트의 선택적 `dartograph.yaml`에서 `entry_points`를 읽어
/// canonical `project:` source ID 집합으로 변환한다.
///
/// 파일이나 `entry_points` 키가 없으면 null을 반환해 기본 보수 정책
/// (`lib/`·`bin/`·`example/`의 모든 main 보존)을 유지한다. 아무것도 선언하지 않는
/// 문서(빈 문서·주석뿐·`---`만·명시적 `null`)도 같게 취급한다. 항목이 비어 있거나
/// 문자열이 아니거나, 절대·루트 밖 경로이거나, `lib/`·`bin/`·`example/` 밖이거나,
/// 존재하지 않거나, `.dart`가 아니면 [FormatException]을 던진다. 잘못된 설정으로
/// 사용자가 선언한 build target이 조용히 무시되거나 보존 루트가 잘못 좁혀지는
/// 것을 막기 위해서다. malformed YAML의 `YamlException`도 `FormatException`이라
/// 같은 종료 코드 계약(2)을 따른다. 형식 오류는 그 파일을 짚는
/// [ProjectConfigurationException]이다.
Set<String>? _readEntryPoints(String root) =>
    readProjectConfiguration('dartograph.yaml', () => _parseEntryPoints(root));

/// [_readEntryPoints]의 해석이다. 오류는 일반 [FormatException]으로 던진다.
Set<String>? _parseEntryPoints(String root) {
  final file = File(p.join(root, 'dartograph.yaml'));
  if (!file.existsSync()) return null;
  final document = loadYaml(readConfigurationSync(file));
  // loadYaml은 빈 문서·주석뿐인 문서·`---`만 있는 문서·명시적 `null`을 모두
  // null로 돌려준다. 선언한 진입점이 없다는 점에서 키가 없는 것과 같으므로 기본
  // 보수 정책으로 되돌린다. 내용이 있는데 mapping이 아닌 문서만 거부한다.
  if (document == null) return null;
  if (document is! YamlMap) {
    throw const FormatException('the document must be a YAML mapping');
  }
  final raw = document['entry_points'];
  if (raw == null) return null;
  if (raw is! YamlList || raw.isEmpty) {
    throw const FormatException(
      'entry_points must be a non-empty list of project-relative .dart paths',
    );
  }
  final sources = <String>{};
  for (final entry in raw) {
    if (entry is! String || entry.trim().isEmpty) {
      throw const FormatException(
        'entry_points entries must be non-empty strings',
      );
    }
    sources.add(_entryPointSourceId(root, entry));
  }
  return sources;
}

/// 사용자 설정 진입점을 검증하고 analyzer source ID와 일치하는 canonical
/// `project:` ID로 변환한다. symlink·대소문자 차이를 resolveSymbolicLinks로
/// 정규화해 보존 루트 매칭이 어긋나지 않게 한다.
String _entryPointSourceId(String root, String entry) {
  final lexical = p.posix.normalize(entry.replaceAll(r'\', p.posix.separator));
  if (p.posix.isAbsolute(lexical) ||
      lexical == '..' ||
      lexical.startsWith('../')) {
    throw FormatException(
      'entry_points must be project-relative paths: $entry',
    );
  }
  final file = File(p.join(root, lexical));
  if (!file.existsSync()) {
    throw FormatException('entry_points file does not exist: $entry');
  }
  final id = projectIdForPath(file.resolveSymbolicLinksSync(), root);
  if (!id.startsWith('project:')) {
    throw FormatException(
      'entry_points must resolve inside the package: $entry',
    );
  }
  final relative = id.substring('project:'.length);
  if (!_entryPointDirectories.contains(relative.split('/').first) ||
      !relative.endsWith('.dart')) {
    throw FormatException(
      'entry_points must be .dart files under lib/, bin/, or example/: $entry',
    );
  }
  return id;
}

/// `dartograph.yaml`의 보고 범위·보존·임계 설정이다.
///
/// `entry_points`·`source_packages`와 달리 이 키들은 analyzer 해석 대상을
/// 바꾸지 않는다 — include/exclude는 발견 보고를 좁히고, retained_*는 보존
/// 루트를 추가하고, thresholds는 metrics 게이트를 바꾼다.
final class _ScopeConfig {
  const _ScopeConfig({
    this.includeGlobs = const [],
    this.excludeGlobs = const [],
    this.retainedNameGlobs = const [],
    this.retainedFileGlobs = const [],
    this.distanceThreshold,
    this.complexityThreshold,
    this.unknownKeys = const [],
  });

  final List<String> includeGlobs;
  final List<String> excludeGlobs;
  final List<String> retainedNameGlobs;
  final List<String> retainedFileGlobs;
  final double? distanceThreshold;
  final int? complexityThreshold;

  /// 알려진 키가 아닌 최상위 키다 — 오타가 조용히 무시되지 않게 한계로 남긴다.
  final List<String> unknownKeys;
}

/// `dartograph.yaml`이 알아보는 최상위 키다.
const _knownConfigKeys = {
  'entry_points',
  'source_packages',
  'include',
  'exclude',
  'retained_names',
  'retained_files',
  'thresholds',
};

/// `dartograph.yaml`에서 보고 범위·보존·임계 키를 읽는다.
///
/// `_readEntryPoints`와 같은 검증 철학을 따른다 — 잘못된 타입·빈 목록·빈
/// 문자열·컴파일되지 않는 glob은 조용히 무시하지 않고 [FormatException]으로
/// 실패시킨다(종료 코드 2). 키가 없으면 빈 설정을 돌려준다. 형식 오류는 그
/// 파일을 짚는 [ProjectConfigurationException]이다.
_ScopeConfig _readScopeConfig(String root) =>
    readProjectConfiguration('dartograph.yaml', () => _parseScopeConfig(root));

/// [_readScopeConfig]의 해석이다. 오류는 일반 [FormatException]으로 던진다.
_ScopeConfig _parseScopeConfig(String root) {
  final file = File(p.join(root, 'dartograph.yaml'));
  if (!file.existsSync()) return const _ScopeConfig();
  final document = loadYaml(readConfigurationSync(file));
  if (document == null) return const _ScopeConfig();
  if (document is! YamlMap) {
    throw const FormatException('the document must be a YAML mapping');
  }
  final unknown = [
    for (final key in document.keys)
      if (key is! String || !_knownConfigKeys.contains(key)) '$key',
  ]..sort();
  List<String> globList(String key) {
    final raw = document[key];
    if (raw == null) return const [];
    if (raw is! YamlList || raw.isEmpty) {
      throw FormatException('$key must be a non-empty list of glob patterns');
    }
    final globs = <String>[];
    for (final value in raw) {
      if (value is! String || value.trim().isEmpty) {
        throw FormatException('$key entries must be non-empty glob strings');
      }
      final pattern = value.trim();
      if (PathGlob.compile(pattern) == null) {
        throw FormatException('$key glob does not compile: $value');
      }
      globs.add(pattern);
    }
    return globs;
  }

  double? distance;
  int? complexity;
  final rawThresholds = document['thresholds'];
  if (rawThresholds != null) {
    if (rawThresholds is! YamlMap) {
      throw const FormatException(
        'thresholds must be a mapping of metric names to limits',
      );
    }
    for (final entry in rawThresholds.entries) {
      final key = entry.key;
      final value = entry.value;
      switch (key) {
        case 'distance':
          if (value is! num || value <= 0) {
            throw FormatException(
              'thresholds.distance must be a positive number: $value',
            );
          }
          distance = value.toDouble();
        case 'complexity':
          if (value is! int || value < 1) {
            throw FormatException(
              'thresholds.complexity must be a positive integer: $value',
            );
          }
          complexity = value;
        default:
          throw FormatException(
            'thresholds key must be distance or complexity: $key',
          );
      }
    }
  }
  return _ScopeConfig(
    includeGlobs: globList('include'),
    excludeGlobs: globList('exclude'),
    retainedNameGlobs: globList('retained_names'),
    retainedFileGlobs: globList('retained_files'),
    distanceThreshold: distance,
    complexityThreshold: complexity,
    unknownKeys: unknown,
  );
}

/// 소스 ID에서 스킴(`project:`·`package:`)을 떼고 glob 매칭용 경로를 얻는다.
String _sourceGlobPath(String source) {
  final scheme = source.indexOf(':');
  return scheme < 0 ? source : source.substring(scheme + 1);
}

/// `retained_files`·`retained_names` glob을 보존 루트로 적용한다.
///
/// glob은 파일마다가 아니라 한 번만 컴파일한다. 이름 glob은 선언 ID의
/// `::` 뒤 부분(`Class.member` 포함)과 파일 glob은 스킴을 뗀 소스 경로에
/// 맞춘다. 라이브러리 노드는 선언이 아니므로 이름 매칭에서 빠진다.
///
/// 설정으로 보존한 루트를 돌려준다. 이미 무조건 보존하는 근거가 있던 루트는 설정이
/// 바꾼 것이 없어 넣지 않는다.
Set<String> _addConfiguredRetentionRoots(
  CodeGraph graph,
  Map<String, RetentionReason> roots,
  _ScopeConfig scope,
) {
  if (scope.retainedNameGlobs.isEmpty && scope.retainedFileGlobs.isEmpty) {
    return const {};
  }
  final nameMatchers = <PathGlobMatcher>[
    for (final pattern in scope.retainedNameGlobs) PathGlob.compile(pattern)!,
  ];
  final fileMatchers = <PathGlobMatcher>[
    for (final pattern in scope.retainedFileGlobs) PathGlob.compile(pattern)!,
  ];
  final configured = <String>{};
  // 한 파일의 선언은 sourceUri가 같다. 파일 glob 판정은 파일마다 한 번만
  // 한다(정점마다 하면 정점 수 × glob 수 매칭이다).
  final retainedFiles = <String?, bool>{};
  // 정점만 훑는다. snapshot()은 호출마다 전체 간선을 복사·정렬·검증하므로
  // 캐시된 정렬 뷰(같은 ID 순서)를 쓴다. 보존 루트 삽입 순서가 같다.
  for (final node in graph.nodes.values) {
    if (node.isLibrary) continue;
    final id = node.id;
    final separator = id.indexOf('::');
    if (separator < 0) continue;
    var retain = retainedFiles.putIfAbsent(
      node.sourceUri,
      () => fileMatchers.any(
        (matcher) => matcher.hasMatch(_sourceGlobPath(node.sourceUri ?? '')),
      ),
    );
    if (!retain) {
      final name = id.substring(separator + 2);
      retain = nameMatchers.any((matcher) => matcher.hasMatch(name));
    }
    if (!retain) continue;
    // 기존 보존 루트를 덮지 않는다 — 더 강한 근거(진입점·annotation)가 우선이다.
    // 조건부 사유도 그대로 두지만, 그 루트를 항상 켜도록 설정이 보존했다고 남긴다.
    final reason = roots.putIfAbsent(
      id,
      () => RetentionReason.configuredRetention,
    );
    if (reason == RetentionReason.configuredRetention ||
        conditionalRetentionReasons.contains(reason)) {
      configured.add(id);
    }
  }
  return configured;
}

RetentionReason? _retentionReason(
  Declaration node,
  Element element,
  String source,
  Set<String>? entryPoints,
  Set<String> mainEntrySources,
  List<String> memberRelPaths,
) {
  // 워크스페이스 멤버 소스의 보존 판정은 그 멤버 패키지 기준 상대 경로로 한다 —
  // `pkgs/pkg_a/lib/x.dart`는 pkg_a 패키지의 `lib/x.dart`로 평가된다.
  final packageSource = _packageRelativeSource(source, memberRelPaths);
  final isMemberSource = packageSource != source;
  if (element is TopLevelFunctionElement &&
      element.displayName == 'main' &&
      const [
        'project:lib/',
        'project:bin/',
        'project:example/',
      ].any(packageSource.startsWith)) {
    mainEntrySources.add(source);
    // 설정된 진입점의 축소는 스캔 루트 패키지에만 적용한다 — 멤버 패키지는
    // 자체 entry_points 설정 경로가 없어 기본 보수 정책을 유지한다.
    if (isMemberSource || entryPoints == null || entryPoints.contains(source)) {
      return RetentionReason.mainEntryPoint;
    }
    // 설정된 진입점이 아닌 main은 강제 루트로 보존하지 않는다.
    // 다른 보존 근거(pragma·생성 코드 등)는 계속 검사한다.
  }
  if (isTestSourceUri(packageSource)) {
    return RetentionReason.visibleForTesting;
  }
  if (_isGenerated(packageSource)) {
    return RetentionReason.generatedCode;
  }
  // `@override`는 다른 annotation을 다 본 뒤에 판정한다. 같은 멤버에 붙은
  // pragma·binding·visibleForTesting은 컨테이너 타입과 무관한 보존 근거라,
  // annotation 순서 때문에 재정의 계약으로 덮이면 `--report-override-only`가
  // 그 멤버를 조건부 루트로 잘못 다룬다.
  var annotatedOverride = false;
  for (final annotation in _declarationMetadata(node)) {
    final name = annotation.name.name.split('.').last;
    final annotationLibrary = annotation.element?.library?.uri.toString();
    if (name == 'override' && annotationLibrary == 'dart:core') {
      annotatedOverride = true;
      continue;
    }
    if (name == 'visibleForTesting' &&
        annotationLibrary == 'package:meta/meta.dart') {
      return RetentionReason.visibleForTesting;
    }
    if (_isExternalBinding(name, annotationLibrary)) {
      return RetentionReason.externalBinding;
    }
    if (name == 'pragma' &&
        annotationLibrary == 'dart:core' &&
        _isVmEntryPointPragma(annotation.arguments?.arguments)) {
      return RetentionReason.vmEntryPoint;
    }
  }
  // @JS·@staticInterop 같은 binding annotation이 붙은 타입의 멤버는 외부
  // 런타임이 호출한다 — 멤버 자신의 metadata만 보면 놓친다. analyzer 14의
  // ClassBody는 Declaration이 아니라 선언 사이에 끼므로 Declaration만 검사하고
  // 계속 올라간다. extension 멤버는 on 절 타겟 타입의 annotation을 본다
  // (@staticInterop 타입에 API를 얹는 관용구).
  for (
    AstNode? ancestor = node.parent;
    ancestor != null && ancestor is! CompilationUnit;
    ancestor = ancestor.parent
  ) {
    if (ancestor is! Declaration) continue;
    final bound = ancestor.metadata.any(
      (annotation) => _isExternalBinding(
        annotation.name.name.split('.').last,
        annotation.element?.library?.uri.toString(),
      ),
    );
    if (bound) return RetentionReason.externalBinding;
    if (ancestor is ExtensionDeclaration) {
      final extended = ancestor.onClause?.extendedType.type?.element;
      if (extended is InterfaceElement &&
          extended.metadata.annotations.any(_isExternalBindingElement)) {
        return RetentionReason.externalBinding;
      }
    }
  }
  if (annotatedOverride || _overridesInheritedMember(element)) {
    return RetentionReason.overrideContract;
  }
  if (_answersJsonProtocol(node, element)) return RetentionReason.jsonProtocol;
  return null;
}

/// `jsonEncode`가 dynamic으로 부를 수 있는 `toJson()` 구현인지다.
///
/// 인코더는 인자 없이 부르므로 필수 매개변수가 있는 메서드는 아니다. extension과
/// extension type의 멤버는 dynamic 호출로 닿지 않고, 추상 선언은 실행할 본문이
/// 없다. 의존 패키지(dio 등)가 대신 인코딩할 수 있어 `dart:convert`를 import하는
/// 프로젝트로 좁히지 않는다.
bool _answersJsonProtocol(Declaration node, Element element) =>
    node is MethodDeclaration &&
    node.body is! EmptyFunctionBody &&
    element is MethodElement &&
    !element.isStatic &&
    element.name == 'toJson' &&
    element.enclosingElement is InterfaceElement &&
    element.enclosingElement is! ExtensionTypeElement &&
    element.formalParameters.every((parameter) => parameter.isOptional);

/// [node] 자신과, 변수·필드라면 그것을 감싼 선언의 annotation이다.
///
/// 변수·필드는 `VariableDeclaration`이 정점을 만들지만 annotation은 감싸는
/// `FieldDeclaration`·`TopLevelVariableDeclaration`에 붙는다([_hasIgnoreClaim]과
/// 같은 14.3.0 실측 구조). 자기 metadata만 보면 `@override final x`·
/// `@pragma('vm:entry-point') static int y` 같은 보존 근거를 놓친다.
/// `int a = 1, b = 2;`의 annotation은 두 변수 모두에 적용된다.
Iterable<Annotation> _declarationMetadata(Declaration node) sync* {
  yield* node.metadata;
  if (node is! VariableDeclaration) return;
  final enclosing =
      node.thisOrAncestorOfType<FieldDeclaration>() ??
      node.thisOrAncestorOfType<TopLevelVariableDeclaration>();
  if (enclosing != null) yield* enclosing.metadata;
}

/// `@pragma('vm:entry-point'[, 옵션])` 인자인지 판정한다.
///
/// VM 계약의 두 번째 인자(`true`·`'get'`·`'set'`·`'call'`, 또는 상수 bool 식)는
/// 진입점의 종류를 좁힐 뿐 진입점이 아니라는 뜻이 아니다. 리터럴 `false`만이
/// 진입점이 아니라고 선언하므로 그때만 제외한다. 상수 식은 값을 계산하지 않고
/// 보존 쪽으로 판정한다.
bool _isVmEntryPointPragma(List<Argument>? arguments) {
  if (arguments == null || arguments.isEmpty || arguments.length > 2) {
    return false;
  }
  final name = arguments.first;
  if (name is! SimpleStringLiteral || name.value != 'vm:entry-point') {
    return false;
  }
  if (arguments.length == 1) return true;
  final option = arguments[1];
  return option is! BooleanLiteral || option.value;
}

/// 외부 런타임이 이름으로 호출하는 binding annotation인지 판정한다.
///
/// package:js 계열(`JS`·`JSExport`·`JSAnonymous`·`staticInterop`)과 FFI 계열
/// (`Native`·`FfiNative`)은 annotation이 실제 그 라이브러리에서 와야 한다 —
/// 이름만 같은 사용자 선언이 호출 계약을 위장하지 못한다(visibleForTesting과
/// 같은 검증 규칙).
bool _isExternalBinding(String name, String? annotationLibrary) {
  if (annotationLibrary == null) return false;
  if (annotationLibrary == 'dart:js_interop' ||
      annotationLibrary.startsWith('package:js/')) {
    return _jsBindingAnnotations.contains(name);
  }
  if (annotationLibrary == 'dart:ffi' ||
      annotationLibrary.startsWith('package:ffi/')) {
    return _ffiBindingAnnotations.contains(name);
  }
  return false;
}

// `anonymous`는 `const _Anonymous anonymous`로 선언된 상수라 작성명·요소명 모두
// 'anonymous'다 — 클래스 이름(JSAnonymous·_Anonymous)이 아니라 적힌 이름을 본다.
const _jsBindingAnnotations = {
  'JS',
  'JSAnonymous',
  'JSExport',
  'anonymous',
  'staticInterop',
};

const _ffiBindingAnnotations = {'FfiNative', 'Native'};

/// 요소 수준 annotation(ElementAnnotation)이 외부 binding 계약인지 본다.
///
/// AST의 `Annotation.element`와 달리 생성자 호출은 `element.name`이 생성자
/// 이름(`new`·`JS.named`)이라 클래스 이름은 enclosingElement에서 가져온다.
bool _isExternalBindingElement(ElementAnnotation annotation) {
  final element = annotation.element;
  if (element == null) return false;
  final name = element is ConstructorElement
      ? element.enclosingElement.name
      : element.name;
  return name != null &&
      _isExternalBinding(name, element.library?.uri.toString());
}

/// 대표 라이브러리가 공개하는 선언과 그 멤버를 보존 루트로 삼는다.
///
/// 후보 ID는 라이브러리 해석에서 나온다(`_libraryFacts`). 여기서는 전역 정점
/// 집합으로 존재 여부만 판정한다 — 전체 해석과 증분 해석이 같은 정점 집합을
/// 보므로 같은 결정을 낸다. [membersByDeclaration]은 호출자가 완성된 그래프로
/// 한 번 만든 [_publicMembersByDeclaration]이다.
void _addPublicApiRoots(
  CodeGraph graph,
  Map<String, RetentionReason> roots,
  Iterable<String> exportedIds,
  Map<String, List<String>> membersByDeclaration,
) {
  for (final id in exportedIds) {
    if (!graph.containsNode(id)) continue;
    roots.putIfAbsent(id, () => RetentionReason.publicApi);
    for (final nodeId in membersByDeclaration[id] ?? const <String>[]) {
      roots.putIfAbsent(nodeId, () => RetentionReason.publicApi);
    }
  }
}

/// 선언 ID → 그 선언의 공개 직접 멤버 ID 목록(정점 ID 순)이다.
///
/// export 심볼마다 노드 전체를 다시 스캔하면 O(export 수 × 노드 수)다 —
/// 선언 prefix 기준으로 한 번만 묶어 멤버 조회를 O(멤버 수)로 만든다
/// (감사 P2; CodeGraph 뷰 캐시와 별개의 루프 측 hoist). 정점이 모두 더해진 뒤에
/// 만들어야 한다 — 그 뒤에 더한 정점은 색인에 없다.
Map<String, List<String>> _publicMembersByDeclaration(CodeGraph graph) {
  final membersByDeclaration = <String, List<String>>{};
  for (final nodeId in graph.nodes.keys) {
    final dot = nodeId.lastIndexOf('.');
    if (dot == -1 || !nodeId.contains('::')) continue;
    final memberName = nodeId.substring(dot + 1);
    // 비공개 멤버는 공개 API로 보존하지 않는다. 마지막 '.' 뒤가 멤버명이므로
    // 이 목록에는 직접 멤버만 온다.
    if (memberName.startsWith('_')) continue;
    membersByDeclaration
        .putIfAbsent(nodeId.substring(0, dot), () => [])
        .add(nodeId);
  }
  return membersByDeclaration;
}

/// [element]가 상위 타입에서 물려받은 같은 이름의 멤버를 재정의하는지 본다.
///
/// 인스턴스 필드도 암묵 getter·setter로 상위의 getter·setter를 구현한다
/// (`@override final String message`). 실행 가능 요소만 보면 이런 필드가 상위
/// 타입을 거친 읽기로만 쓰일 때 미도달로 보고된다. 정적 멤버는 재정의하지 않는다.
bool _overridesInheritedMember(Element element) {
  if (!_canOverride(element)) return false;
  final enclosing = element.enclosingElement;
  final name = element.name;
  return enclosing is InterfaceElement &&
      name != null &&
      enclosing.inheritedMembers.values.any(
        (candidate) => candidate.name == name,
      );
}

/// 재정의 관계를 가질 수 있는 선언인지 본다 — 실행 가능 요소와 인스턴스 필드다.
///
/// 실행 가능 요소는 기존 판정을 그대로 둔다. 정적 필드와 enum 상수는 인스턴스
/// 인터페이스에 속하지 않아 상위 멤버를 재정의하지 않는다.
bool _canOverride(Element element) =>
    element is ExecutableElement ||
    (element is FieldElement && !element.isStatic && !element.isEnumConstant);

/// pubspec이 선언한 플러그인 진입점 클래스를 보존한다.
///
/// 후보는 그 pubspec의 패키지가 소유한 **클래스**([classIds])뿐이다. 이름만
/// 맞추면 같은 이름의 함수·enum이나 다른 워크스페이스 멤버의 클래스가 진입점으로
/// 보존되고, 정작 없는 Dart 클래스의 미해석 한계가 사라진다. [ownerPrefix]는 멤버
/// 패키지의 소스 접두어(`project:pkgs/a/`)이고 null이면 스캔 루트 패키지다.
/// 소스는 그 경로를 품는 [memberPrefixes] 가운데 가장 긴 접두어의 패키지가
/// 소유한다 — `pkgs/a/sub/`가 멤버면 그 아래 클래스는 `pkgs/a/`의 것이 아니다.
/// 어느 접두어에도 들지 않는 소스는 루트의 것이다.
Set<AnalyzerLimitation> _addPluginRoots(
  CodeGraph graph,
  Map<String, RetentionReason> roots,
  String? pubspecContent, {
  required Set<String> classIds,
  String? ownerPrefix,
  List<String> memberPrefixes = const [],
}) {
  if (pubspecContent == null) return const {};
  final entries = _pluginEntries(pubspecContent);
  if (entries.isEmpty) return const {};
  bool owned(GraphNode node) {
    final source = node.sourceUri;
    if (source == null) return false;
    String? owner;
    for (final prefix in memberPrefixes) {
      if (source.startsWith(prefix) &&
          (owner == null || prefix.length > owner.length)) {
        owner = prefix;
      }
    }
    return owner == ownerPrefix;
  }

  final limitations = <AnalyzerLimitation>{};
  for (final MapEntry(key: className, value: dartSide) in entries.entries) {
    final candidates = [
      for (final node in graph.nodes.values)
        if (classIds.contains(node.id) &&
            node.id.endsWith('::$className') &&
            owned(node))
          node.id,
    ]..sort();
    if (candidates.isEmpty) {
      // 네이티브 pluginClass(Kotlin·Swift 등)는 Dart 그래프에 없는 것이 정상이다.
      if (dartSide) {
        limitations.add(AnalyzerLimitation.unresolvedPluginEntryPoint);
      }
      continue;
    }
    if (candidates.length > 1) {
      limitations.add(AnalyzerLimitation.ambiguousPluginEntryPoint);
    }
    for (final candidate in candidates) {
      // 선언 수준 이유(inlineIgnore 등 사용자 지시 포함)가 이미 있으면 덮지
      // 않는다 — publicApi와 같은 putIfAbsent 규약이다.
      roots.putIfAbsent(candidate, () => RetentionReason.pluginEntryPoint);
      final registration = '$candidate.registerWith';
      if (graph.containsNode(registration)) {
        roots.putIfAbsent(registration, () => RetentionReason.pluginEntryPoint);
      }
    }
  }
  return limitations;
}

/// pubspec `flutter.plugin`이 선언한 진입점 클래스 이름 → Dart 쪽 클래스인지다.
///
/// 예전 정규식은 따옴표 값(`dartPluginClass: 'FooWeb'`)과 행 끝 주석을 놓쳐
/// `registerWith`가 미도달로 보고됐고, 네이티브 `pluginClass`와 `none`까지 Dart
/// 클래스로 찾아 매번 미해석 한계를 냈다. YAML로 읽되 보존 대상은 줄이지 않는다 —
/// 네이티브 이름과 같은 Dart 클래스가 있으면 예전처럼 보존한다. Dart 쪽 진입점은
/// 모든 플랫폼의 `dartPluginClass`와 web의 `pluginClass`(web은 Dart 구현이다)다.
/// 옛 형식의 `flutter.plugin.pluginClass`는 네이티브다.
Map<String, bool> _pluginEntries(String pubspecContent) {
  final entries = <String, bool>{};
  void add(Object? value, {required bool dartSide}) {
    if (value is! String || value == 'none') return;
    if (!RegExp(r'^[A-Za-z_$][\w$]*$').hasMatch(value)) return;
    entries[value] = (entries[value] ?? false) || dartSide;
  }

  final document = loadYaml(pubspecContent);
  final flutter = document is YamlMap ? document['flutter'] : null;
  final plugin = flutter is YamlMap ? flutter['plugin'] : null;
  if (plugin is! YamlMap) return entries;
  add(plugin['pluginClass'], dartSide: false);
  final platforms = plugin['platforms'];
  if (platforms is! YamlMap) return entries;
  for (final MapEntry(:key, :value) in platforms.entries) {
    if (value is! YamlMap) continue;
    add(value['dartPluginClass'], dartSide: true);
    add(value['pluginClass'], dartSide: key == 'web');
  }
  return entries;
}

final class _RelationshipCollector extends GeneralizingAstVisitor<void> {
  _RelationshipCollector(this.edges, this.root, {Set<String>? inheritedRoots})
    : inheritedRoots = inheritedRoots ?? {};

  /// 이 유닛의 타입 선언이 인터페이스 계약과 처음 묶은 **물려받은** 구현 멤버의
  /// ID다(다른 유닛의 선언일 수 있다). 조립이 `overrideContract` 루트로 채운다.
  final Set<String> inheritedRoots;

  /// 이 유닛의 AST에서 나온 간선 후보다.
  ///
  /// 양끝 정점 존재 여부는 조립 단계가 전역 정점 집합으로 판정한다
  /// (`_assembleResult`) — 전체 해석과 증분 해석이 같은 판정을 내리고, 캐시된
  /// 사실이 다른 유닛의 정점 존재 여부에 좌우되지 않는다.
  final List<GraphEdge> edges;

  final String root;
  String? _owner;

  // element→ID 메모. 같은 선언을 가리키는 참조는 식별자 방문마다 반복되므로
  // (간선 시도 수 ≈ 식별자 수) _elementId의 경로 정규화·이름 체인 구성을
  // element당 1회로 줄인다(감사 P1). 순수 함수의 결과 캐시라 출력은 불변이고,
  // collector는 인덱싱 1회만 살아있으므로 Element 인스턴스 동일성이 안전하다.
  final Map<Element, String> _idMemo = {};

  String _idOf(Element element) =>
      _idMemo.putIfAbsent(element, () => _elementId(element, root));

  @override
  void visitDeclaration(Declaration node) {
    final previous = _owner;
    final element = node.declaredFragment?.element;
    if (element != null && _isGraphElement(element)) {
      _owner = _idOf(element);
      final enclosing = element.enclosingElement;
      if (enclosing != null && _isGraphElement(enclosing)) {
        _add(_idOf(enclosing), _owner!, EdgeKind.member);
      }
      if (element is InterfaceElement) {
        final supertype = element.supertype;
        if (supertype != null &&
            supertype.element.library.uri.scheme != 'dart') {
          _add(_owner!, _idOf(supertype.element), EdgeKind.inheritance);
        }
        for (final type in element.interfaces) {
          _add(_owner!, _idOf(type.element), EdgeKind.implements);
        }
        for (final type in element.mixins) {
          _add(_owner!, _idOf(type.element), EdgeKind.mixin);
        }
      }
      if (_canOverride(element) && enclosing is InterfaceElement) {
        final name = element.name;
        if (name != null) {
          for (final overridden in enclosing.inheritedMembers.values.where(
            (candidate) => candidate.name == name,
          )) {
            _add(_owner!, _idOf(overridden.baseElement), EdgeKind.override);
          }
        }
      }
      if (element is ClassElement || element is EnumElement) {
        _addInheritedImplementations(element as InterfaceElement);
      }
    }
    node.visitChildren(this);
    _owner = previous;
  }

  /// 물려받은 구현이 이 타입에서 처음 만족하는 인터페이스 계약을 잇는다.
  ///
  /// `class Both extends BaseImpl implements Contract {}`나 mixin 적용
  /// (`class C with M implements I<int> {}`)에서 계약을 구현하는 것은 본문에
  /// 선언한 멤버가 아니라 상위 클래스·mixin에서 온 멤버다. 선언 멤버의 override
  /// 간선은 그 멤버를 선언한 타입의 상위만 보므로, 둘을 묶는 이 타입에서 간선을
  /// 만들지 않으면 계약 타입을 거친 호출이 구현에 닿지 않아 실제로 실행되는
  /// 멤버가 미도달로 보고된다. analyzer가 고른 구체 구현
  /// ([InterfaceElement.inheritedConcreteMembers])과 이 타입이 그 이름으로
  /// 재정의하게 되는 상위 멤버([InterfaceElement.getOverridden], 제네릭은 치환된
  /// 멤버의 원본 선언)를 잇는다. 구현 자신과, 구현을 선언한 타입이 이미 상위로
  /// 가진 계약은 선언 쪽 간선이 맡으므로 건너뛴다. 이름이 같아도 이 타입의
  /// 상위가 아닌 타입의 멤버는 [InterfaceElement.getOverridden]에 없다.
  void _addInheritedImplementations(InterfaceElement type) {
    final Map<Name, ExecutableElement> concrete;
    try {
      concrete = type.inheritedConcreteMembers;
    } on Object {
      // 오류가 있는 계층(순환 상속 등)에서는 계약을 입증하지 않는다.
      return;
    }
    for (final MapEntry(key: name, value: member) in concrete.entries) {
      final implementation = _memberNodeElement(member);
      if (!_isGraphElement(implementation)) continue;
      final implementer = member.baseElement.enclosingElement;
      if (implementer is! InterfaceElement) continue;
      final overridden = type.getOverridden(name);
      if (overridden == null) continue;
      final implementationId = _idOf(implementation);
      for (final contract in overridden) {
        final contractOwner = contract.baseElement.enclosingElement;
        if (contractOwner is! InterfaceElement ||
            identical(contractOwner, implementer)) {
          continue;
        }
        // 구현을 선언한 타입이 이미 그 계약 타입의 하위면 선언 쪽이 이었다.
        if (implementer.allSupertypes.any(
          (supertype) => identical(supertype.element, contractOwner),
        )) {
          continue;
        }
        // 계약이 SDK·다른 패키지의 타입이면(`implements Comparable<Object>`)
        // 간선을 이을 정점은 없지만, 그 타입을 거친 호출은 그래프 밖에서도 이
        // 구현에 들어온다. 간선 대상이 없다는 것과 구현을 보존하는 것은 별개다.
        final target = _memberNodeElement(contract);
        if (!_isGraphElement(target)) {
          inheritedRoots.add(implementationId);
          continue;
        }
        final targetId = _idOf(target);
        if (targetId == implementationId) continue;
        _add(implementationId, targetId, EdgeKind.override);
        inheritedRoots.add(implementationId);
      }
    }
  }

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    final owner = _owner;
    final element = _graphTarget(node.element);
    if (owner != null && !node.inDeclarationContext() && element != null) {
      final target = _callTarget(node, element);
      if (target != null && _isGraphElement(target)) {
        _add(
          owner,
          _idOf(target),
          _isCall(node) ? EdgeKind.call : EdgeKind.reference,
        );
      }
      // 식별자가 명시적 setter로 해석되는 쓰기(`for (count in items)`)는
      // AssignmentExpression을 거치지 않는다. 변수로 접은 위 간선만으로는
      // setter 정점(`count=`)에 닿지 않는다.
      _addExplicitSetterUse(node.element);
    }
    super.visitSimpleIdentifier(node);
  }

  /// `for (target in items)`의 대상이 명시적 setter면 반복마다 그 setter를 쓴다.
  @override
  void visitForEachPartsWithIdentifier(ForEachPartsWithIdentifier node) {
    _addExplicitSetterUse(node.identifier.element);
    super.visitForEachPartsWithIdentifier(node);
  }

  /// 관계 패턴(`case > const Ver(0)`)은 매치 값의 연산자를 호출한다. 연산자는
  /// 토큰이라 식별자 경로를 타지 않는다.
  @override
  void visitRelationalPattern(RelationalPattern node) {
    _addOperatorCall(node.element);
    super.visitRelationalPattern(node);
  }

  /// 최상위 변수의 명시 타입(`Aux<Model>? a, b;`)은 변수 선언의 형제라 방문
  /// 시점에 소유 선언이 없다. 목록의 변수마다 타입 주석을 그 변수의 참조로
  /// 귀속한다 — 쓰이는 변수(`b`)가 타입을 살리고, 쓰이지 않는 변수의 판정은
  /// 그대로다. 필드는 감싸는 클래스가 이미 소유자다.
  @override
  void visitVariableDeclarationList(VariableDeclarationList node) {
    final type = node.type;
    if (_owner != null ||
        type == null ||
        node.parent is! TopLevelVariableDeclaration) {
      super.visitVariableDeclarationList(node);
      return;
    }
    for (final variable in node.variables) {
      final element = variable.declaredFragment?.element;
      if (element == null || !_isGraphElement(element)) continue;
      _owner = _idOf(element);
      type.accept(this);
    }
    _owner = null;
    for (final child in node.childEntities) {
      if (child is AstNode && !identical(child, type)) child.accept(this);
    }
  }

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    final owner = _owner;
    final target = node.constructorName.element?.enclosingElement;
    if (owner != null && target != null && _isGraphElement(target)) {
      _add(owner, _idOf(target), EdgeKind.call);
    }
    super.visitInstanceCreationExpression(node);
  }

  /// 리다이렉트 factory(`factory S() = C;`)는 대상 생성자를 호출해 인스턴스를
  /// 만든다. 대상은 InstanceCreationExpression이 아니라 [ConstructorName]으로만
  /// 나타나고 그 타입 이름은 구조적 위치라 [visitNamedType]이 간선을 만들지 않는다.
  /// 생성자는 소속 클래스로 모델링하므로(README 한계) 리다이렉트하는 클래스에서
  /// 대상 클래스로 call 간선을 둔다. 없으면 리다이렉트로만 만들어지는 구현
  /// 클래스가 미도달로 보고된다.
  @override
  void visitConstructorDeclaration(ConstructorDeclaration node) {
    final owner = _owner;
    final target = node.redirectedConstructor?.element?.enclosingElement;
    if (owner != null && target != null && _isGraphElement(target)) {
      _add(owner, _idOf(target.baseElement), EdgeKind.call);
    }
    super.visitConstructorDeclaration(node);
  }

  @override
  void visitAssignmentExpression(AssignmentExpression node) {
    final owner = _owner;
    final target = _graphTarget(node.writeElement);
    if (owner != null && target != null && _isGraphElement(target)) {
      _add(owner, _idOf(target), EdgeKind.reference);
    }
    // 복합 대입(`a += b`)은 연산자도 호출한다. 단순 대입에서는 null이다.
    _addOperatorCall(node.element);
    _addCompoundTargets(node);
    super.visitAssignmentExpression(node);
  }

  @override
  void visitBinaryExpression(BinaryExpression node) {
    _addOperatorCall(node.element);
    super.visitBinaryExpression(node);
  }

  @override
  void visitIndexExpression(IndexExpression node) {
    _addOperatorCall(node.element);
    super.visitIndexExpression(node);
  }

  @override
  void visitPrefixExpression(PrefixExpression node) {
    _addOperatorCall(node.element);
    _addCompoundTargets(node);
    super.visitPrefixExpression(node);
  }

  @override
  void visitPostfixExpression(PostfixExpression node) {
    _addOperatorCall(node.element);
    _addCompoundTargets(node);
    super.visitPostfixExpression(node);
  }

  /// callable 객체 호출(`validator('x')`)은 analyzer가 암묵 `call` 메서드를
  /// [FunctionExpressionInvocation.element]로 단다. 호출 대상 식은 매개변수·
  /// getter 결과라 식별자 경로로는 `call` 간선이 생기지 않는다. analyzer는
  /// `h.v('x')`·`h?.v('x')`·`h..v('x')`도 이 노드로 재작성한다. 괄호로 감싼
  /// 메서드 tear-off 호출(`(o.m)()`)도 element가 그 메서드라 호출 간선이 된다 —
  /// 식별자 경로는 이를 참조로만 남긴다.
  @override
  void visitFunctionExpressionInvocation(FunctionExpressionInvocation node) {
    _addOperatorCall(_asMethod(node.element));
    super.visitFunctionExpressionInvocation(node);
  }

  /// 함수 타입 문맥의 암묵 tear-off(`Function f = validator;`)도 `call`을
  /// 가리키지만 호출은 아니므로 참조 간선으로 남긴다.
  @override
  void visitImplicitCallReference(ImplicitCallReference node) {
    final owner = _owner;
    final target = _graphTarget(node.element);
    if (owner != null && target != null && _isGraphElement(target)) {
      _add(owner, _idOf(target), EdgeKind.reference);
    }
    super.visitImplicitCallReference(node);
  }

  /// 객체 패턴의 필드(`if (x case Foo(:final bar))`, `switch`의 `Foo(bar: > 0)`,
  /// 구조 분해 `var Foo(:bar) = x`)는 그 getter를 읽는다. 필드 이름은 토큰이거나
  /// (`bar:`) 변수 패턴에서 암시되어(`:bar`) 식별자 경로를 타지 않으므로, analyzer가
  /// 해석한 [PatternField.element]로 읽기(reference) 간선을 단다. 레코드 패턴의
  /// 필드는 element가 null이다 — 레코드 필드는 그래프 정점이 아니다.
  @override
  void visitPatternField(PatternField node) {
    final owner = _owner;
    final target = _graphTarget(node.element);
    if (owner != null && target != null && _isGraphElement(target)) {
      _add(owner, _idOf(target), EdgeKind.reference);
    }
    super.visitPatternField(node);
  }

  /// 복합 대입·증감은 인덱스 연산자뿐 아니라 property도 읽고 쓴다.
  /// analyzer가 `++field` 식별자의 element를 비워 두는 경우가 있어 구문 식별자
  /// 방문만으로는 부족하다. 해석된 read/write element로 필드·getter/setter의
  /// reference와 `[]`·`[]=`의 call을 각각 보탠다.
  void _addCompoundTargets(CompoundAssignmentExpression node) {
    for (final element in [node.readElement, node.writeElement]) {
      if (element is MethodElement) {
        _addOperatorCall(element);
      } else {
        final owner = _owner;
        final target = _graphTarget(element);
        if (owner != null && target != null && _isGraphElement(target)) {
          _add(owner, _idOf(target), EdgeKind.reference);
        }
      }
    }
    _addExplicitSetterUse(node.writeElement);
  }

  /// 명시적으로 선언한 setter(`set count(int v) {...}`)에 쓰기 간선을 더한다.
  ///
  /// [_graphTarget]은 getter·setter를 변수로 접어 필드·getter 정점(`A.count`)과
  /// 맞춘다. 명시적 setter의 정점 ID는 `lookupName`(`A.count=`)이라 그 간선만으로는
  /// 대입으로만 쓰는 setter와 setter 본문이 호출하는 선언이 미도달로 보고됐다.
  /// 변수 쪽 간선은 그대로 두어 보존을 좁히지 않는다. 필드의 암묵 setter는 변수
  /// 정점이 곧 선언이므로 더할 것이 없다.
  void _addExplicitSetterUse(Element? writeElement) {
    final owner = _owner;
    final setter = writeElement?.baseElement;
    if (owner != null &&
        setter is SetterElement &&
        setter.isOriginDeclaration) {
      _add(owner, _idOf(setter), EdgeKind.reference);
    }
  }

  /// 연산자 호출은 식별자가 아니라 토큰이라 [visitSimpleIdentifier] 경로를
  /// 타지 않는다. dart:core 같은 내장 연산자는 그래프 노드가 없으므로
  /// [_add]의 양끝 존재 검사에서 걸러진다.
  void _addOperatorCall(MethodElement? element) {
    final owner = _owner;
    if (owner == null) return;
    final target = _graphTarget(element);
    if (target != null && _isGraphElement(target)) {
      _add(owner, _idOf(target), EdgeKind.call);
    }
  }

  @override
  void visitNamedType(NamedType node) {
    final owner = _owner;
    final element = node.element?.baseElement;
    final parent = node.parent;
    final isStructural =
        parent is ExtendsClause ||
        parent is ImplementsClause ||
        parent is WithClause ||
        parent is ConstructorName;
    if (owner != null &&
        element != null &&
        !isStructural &&
        _isGraphElement(element)) {
      _add(owner, _idOf(element), EdgeKind.reference);
    }
    if (owner != null && element is TypeAliasElement) {
      // 구조적 위치(`Models()`·`extends Models`)는 별칭이 가리키는 타입 자체를
      // 생성자 호출·상속 간선이 이미 잇는다. 그 간선은 별칭 본문의 타입 인자
      // (`typedef Models = Box<Model>`의 `Model`)를 싣지 않으므로 인자만 편다.
      _addAliasedTypeReferences(
        owner,
        element.aliasedType,
        argumentsOnly: isStructural,
      );
    }
    super.visitNamedType(node);
  }

  /// typedef를 쓰는 선언이 별칭 본문의 타입을 참조하게 한다.
  ///
  /// typedef는 그래프 정점이 아니고 최상위 typedef 본문에는 소유 선언이 없어,
  /// `typedef Models = List<Model>`만 거쳐 쓰는 `Model`이 미도달로 보고됐다.
  /// 사용 지점에서 별칭이 가리키는 타입을 펼치면 의존이 실제 사용자에게 귀속되고
  /// 사실이 그 파일(과 import 폐쇄)의 함수로 남는다. 쓰이지 않는 typedef의 본문은
  /// 여전히 아무에게도 귀속되지 않는다(README 한계).
  void _addAliasedTypeReferences(
    String owner,
    DartType aliasedType, {
    bool argumentsOnly = false,
  }) {
    final targets = <Element>{};
    if (argumentsOnly && aliasedType is InterfaceType) {
      for (final argument in aliasedType.typeArguments) {
        _collectTypeElements(argument, targets);
      }
    } else {
      _collectTypeElements(aliasedType, targets);
    }
    for (final target in targets) {
      if (_isGraphElement(target)) {
        _add(owner, _idOf(target), EdgeKind.reference);
      }
    }
  }

  Element? _callTarget(SimpleIdentifier node, Element element) {
    final constructorName = node.thisOrAncestorOfType<ConstructorName>();
    if (constructorName != null) {
      return constructorName.element?.enclosingElement ?? element;
    }
    // dot shorthand(`.named()`·`.new`)의 이름은 ConstructorName 아래가 아니라
    // 식 바로 아래의 식별자다. 생성자는 소속 타입으로 모델링한다. 생성자
    // 초기화 목록의 `super.named()`·`this.named()`는 식이 아니라 그대로 둔다.
    if (element is ConstructorElement && node.parent is Expression) {
      return element.enclosingElement;
    }
    return element;
  }

  bool _isCall(SimpleIdentifier node) {
    final parent = node.parent;
    // MethodInvocation·FunctionExpressionInvocation과 dot shorthand 호출
    // (`.make()`·`.named()`)은 모두 InvocationExpression이고 호출 대상 이름이
    // `function`이다.
    return (parent is InvocationExpression && parent.function == node) ||
        node.thisOrAncestorOfType<ConstructorName>() != null;
  }

  void _add(String source, String target, EdgeKind kind) {
    if (source != target) {
      edges.add(GraphEdge(sourceId: source, targetId: target, kind: kind));
    }
  }
}

/// 멤버 [member]의 정점 element다.
///
/// 명시적 setter는 자기 정점(`A.x=`)이 있다. 필드의 암묵 setter는 필드 정점이
/// 곧 선언이라 변수로 접는다. getter는 ID가 변수와 같아 그대로 둔다.
Element _memberNodeElement(ExecutableElement member) {
  final base = member.baseElement;
  if (base is SetterElement && !base.isOriginDeclaration) return base.variable;
  return base;
}

/// 호출 element가 메서드일 때만 돌려준다. 암묵 `call`은 클래스·extension의
/// 메서드다. 함수 타입 값 호출처럼 메서드가 아닌 element는 그래프 대상이
/// 아니거나 식별자 경로가 이미 수집하므로 거른다.
MethodElement? _asMethod(Element? element) =>
    element is MethodElement ? element : null;

/// [type]이 구조적으로 가리키는 선언 element를 [into]에 모은다.
///
/// 인터페이스 타입과 그 타입 인자, 함수 타입의 반환·매개변수, 레코드 필드를
/// 따라간다. 중첩 typedef는 analyzer가 이미 펼친 구조로 들어온다. 타입 매개변수의
/// bound는 그 타입의 사용이 아니므로 따라가지 않는다. Dart 타입은 유한한 트리라
/// 재귀가 끝난다.
void _collectTypeElements(DartType type, Set<Element> into) {
  switch (type) {
    case InterfaceType():
      into.add(type.element);
      for (final argument in type.typeArguments) {
        _collectTypeElements(argument, into);
      }
    case FunctionType():
      _collectTypeElements(type.returnType, into);
      for (final parameter in type.formalParameters) {
        _collectTypeElements(parameter.type, into);
      }
    case RecordType():
      for (final field in type.positionalFields) {
        _collectTypeElements(field.type, into);
      }
      for (final field in type.namedFields) {
        _collectTypeElements(field.type, into);
      }
    default:
  }
}

/// 공개 표면의 [type]에서 소비자가 닿는 선언 element를 [into]에 모은다.
///
/// [_collectTypeElements]가 따라가는 구조에 더해 타입 매개변수의 상한을 따라간다:
/// 타입 매개변수 타입(`T`)의 값은 상한의 멤버로 쓸 수 있고, 제네릭 함수 타입
/// (`R Function<R extends Model>()`)의 타입 매개변수도 같다. 상한은 자기 자신을
/// 가리킬 수 있어(`T extends Comparable<T>`) 이미 본 타입 매개변수는 [seen]으로
/// 건너뛴다.
void _collectSurfaceTypeElements(
  DartType type,
  Set<Element> into,
  Set<TypeParameterElement> seen,
) {
  switch (type) {
    case InterfaceType():
      into.add(type.element);
      for (final argument in type.typeArguments) {
        _collectSurfaceTypeElements(argument, into, seen);
      }
    case FunctionType():
      for (final parameter in type.typeParameters) {
        final bound = parameter.bound;
        if (bound != null && seen.add(parameter)) {
          _collectSurfaceTypeElements(bound, into, seen);
        }
      }
      _collectSurfaceTypeElements(type.returnType, into, seen);
      for (final parameter in type.formalParameters) {
        _collectSurfaceTypeElements(parameter.type, into, seen);
      }
    case RecordType():
      for (final field in type.positionalFields) {
        _collectSurfaceTypeElements(field.type, into, seen);
      }
      for (final field in type.namedFields) {
        _collectSurfaceTypeElements(field.type, into, seen);
      }
    case TypeParameterType():
      final bound = type.element.bound;
      if (bound != null && seen.add(type.element)) {
        _collectSurfaceTypeElements(bound, into, seen);
      }
    default:
  }
}

Element? _graphTarget(Element? element) {
  final base = element?.baseElement;
  return switch (base) {
    GetterElement() => base.variable,
    SetterElement() => base.variable,
    _ => base,
  };
}

bool _isGraphElement(Element element) =>
    element is ClassElement ||
    element is MixinElement ||
    element is EnumElement ||
    element is ExtensionElement ||
    element is ExtensionTypeElement ||
    element is TopLevelFunctionElement ||
    element is MethodElement ||
    element is FieldElement ||
    element is TopLevelVariableElement ||
    element is GetterElement ||
    element is SetterElement;

/// [node]를 감싸는 그래프 선언의 ID다(교환 사실의 `symbol.usr` 헬퍼).
///
/// 관계 수집기(`_RelationshipCollector.visitDeclaration`)가 간선의 출발점으로
/// 쓰는 소유자와 같은 규칙이다 — [node]에서 조상으로 올라가며 element가 그래프
/// 선언인 첫 `Declaration`을 고른다. 생성자·지역 함수·지역 변수는 그래프
/// 정점이 아니므로 바깥 선언(클래스·메서드)에 귀속한다. [root]는 `impact`에
/// 넘기는 패키지 루트와 같아야 같은 ID 공간이 된다. 해석되지 않은 선언이면
/// null이다 — 신원을 지어내지 않는다.
String? enclosingGraphDeclarationId(AstNode node, String root) {
  for (AstNode? current = node; current != null; current = current.parent) {
    if (current is! Declaration) continue;
    final element = current.declaredFragment?.element;
    if (element != null && _isGraphElement(element)) {
      return _elementId(element, root);
    }
  }
  return null;
}

/// 그래프 선언 [element]의 ID다. 그래프 정점이 아닌 element면 null이다.
String? graphElementId(Element element, String root) =>
    _isGraphElement(element) ? _elementId(element, root) : null;

/// 라이브러리 [uri]의 그래프 ID다(`package:`는 그대로, 파일은 `project:`).
String graphLibraryId(Uri? uri, String root) => _libraryId(uri, root);

String _elementId(Element element, String root) {
  final libraryUri = _libraryId(element.library?.uri, root);
  final names = <String>[];
  Element? current = element;
  while (current != null && current is! LibraryElement) {
    final name = current.lookupName ?? current.displayName;
    if (name.isNotEmpty) {
      names.add(name);
    } else if (current is ExtensionElement) {
      final sourceId = _sourceId(
        current.firstFragment.libraryFragment.source.uri,
        root,
      );
      names.add(
        '<unnamed-extension@$sourceId#${current.firstFragment.offset}>',
      );
    }
    current = current.enclosingElement;
  }
  return '$libraryUri::${names.reversed.join('.')}';
}

String _libraryId(Uri? uri, String root) {
  if (uri == null) return '<no-library>';
  if (uri.scheme != 'file') return uri.toString();
  return _sourceId(uri, root);
}

String _sourceId(Uri uri, String root) {
  if (uri.scheme != 'file') return uri.toString();
  return projectIdForPath(File.fromUri(uri).absolute.path, root);
}

String _sourcePathId(String path, String root) {
  return projectIdForPath(path, root);
}

/// [path]를 플랫폼 경로 구분자와 무관한 프로젝트 source ID로 바꾼다.
String projectIdForPath(String path, String root, {p.Context? context}) {
  final paths = context ?? p.context;
  final absolutePath = paths.normalize(paths.absolute(path));
  final absoluteRoot = paths.normalize(paths.absolute(root));
  if (!isPathWithinRoot(absolutePath, absoluteRoot, context: paths)) {
    return Uri.file(
      absolutePath,
      windows: paths.style == p.Style.windows,
    ).toString();
  }
  final relativePath = paths.relative(absolutePath, from: absoluteRoot);
  return 'project:${p.url.joinAll(paths.split(relativePath))}';
}

/// [root] 그래프가 분석하는 Dart 파일 경로다(정렬됨).
///
/// 후보는 [_analyzedFilesOf]로 열거하고 디렉터리는 [linkedDirectories]의 규칙으로
/// 한 번만 연다. 건너뛴 경로는 [linkedDirectories]에 남아 호출자가 limitation으로
/// 싣는다. 분석 단위가 들 수 없는 디렉터리(아래 범위 경계와 무관한 경로)에는
/// 내려가지 않는다. [optionsExcluded]를 주면 analysis options가 제외해 분석하지 않은
/// 비생성 Dart 파일을 그 집합에 더한다([_optionsExcludedFiles]).
List<String> _dartFilesUnder(
  String root,
  AnalysisContextCollection collection,
  List<Directory> sourcePackages,
  List<String> memberAbsPaths,
  List<String> skippedMemberAbsPaths,
  LinkedDirectoryVisits linkedDirectories, {
  Set<String>? optionsExcluded,
}) {
  final paths = <String>{};
  final buildOutput = BuildOutputPaths(root);
  bool inAnalysisScope(String path) {
    for (final member in memberAbsPaths) {
      if (!isPathWithinRoot(path, member)) continue;
      final relative = p.split(p.relative(path, from: member));
      if (relative.isNotEmpty && _sourceDirectories.contains(relative.first)) {
        return true;
      }
    }
    if (_isStandardSourcePath(path, root)) {
      // 표준 디렉터리 안 패키지 루트의 `build/`(예: `example/build/`)는 그
      // 패키지의 산출물이다. 키 열거가 건너뛰는 파일을 유닛으로 삼으면 고쳐도
      // 낡은 결과가 재사용된다.
      if (buildOutput.contains(
        p.posix.joinAll(p.split(p.relative(path, from: root))),
      )) {
        return false;
      }
      // 표준 디렉터리 안에 든 skip 멤버(예: example/nope)는 선언된 패키지인데
      // 루트 소스로 색인되면 소유가 뒤바뀐다 — skipped 보고가 참이 되도록
      // 루트 스코프에서 제외한다. skip 안쪽의 색인 멤버는 위 멤버 검사가
      // 먼저 잡아낸다.
      for (final skipped in skippedMemberAbsPaths) {
        if (isPathWithinRoot(path, skipped)) return false;
      }
      return true;
    }
    final package = sourcePackages.where(
      (item) => isPathWithinRoot(path, p.join(item.path, 'lib')),
    );
    if (package.isEmpty) return false;
    try {
      // Analyzer may report a symlinked file even when filesystem traversal
      // uses followLinks:false. Keep the opt-in package scope lexical.
      return p.equals(
        p.normalize(path),
        p.normalize(File(path).resolveSymbolicLinksSync()),
      );
    } on FileSystemException {
      return false;
    }
  }

  // inAnalysisScope가 받는 경로는 모두 이 경계 중 하나 아래에 있다. 경계의 조상이나
  // 경계 안이 아닌 디렉터리 아래 파일은 결과에서 빠지므로 내려가지 않는다. 그러면
  // 범위 밖 링크(`tool/x -> ../shared`)가 범위 안 링크(`lib/x -> ../shared`)보다
  // 먼저 그 디렉터리를 차지하지 않는다.
  final scopeRoots = [
    for (final name in _sourceDirectories) p.join(root, name),
    for (final member in memberAbsPaths)
      for (final name in _sourceDirectories) p.join(member, name),
    for (final package in sourcePackages) p.join(package.path, 'lib'),
  ];
  bool mayHoldUnits(String directory) => scopeRoots.any(
    (scopeRoot) =>
        isPathWithinRoot(directory, scopeRoot) ||
        isPathWithinRoot(scopeRoot, directory),
  );

  // 컨텍스트 순서를 고정해야 같은 디렉터리로 가는 경로 중 남는 경로가 정해진다.
  final contexts = [
    ...collection.contexts,
  ]..sort((a, b) => a.contextRoot.root.path.compareTo(b.contextRoot.root.path));
  for (final context in contexts) {
    paths.addAll(
      _analyzedFilesOf(
        context.contextRoot,
        linkedDirectories,
        mayHoldUnits,
      ).where(
        (path) =>
            path.endsWith('.dart') &&
            isPathWithinRoot(path, root) &&
            inAnalysisScope(path),
      ),
    );
  }
  // analysis_options가 제외한 생성 파일을 보충한다. 인덱스 제외 디렉터리와 분석
  // 범위가 닿지 않는 디렉터리는 내려가기 전에 건너뛴다 — 그 아래 생성물은 원래부터
  // 결과에서 빠졌으므로 결과는 같고, build 산출물·git 객체·플랫폼 디렉터리를 분석마다
  // 열거하거나 그 안의 읽을 수 없는 디렉터리 하나로 색인 전체가 실패하지 않는다.
  final scoped = _filePathsUnder(
    Directory(root),
    mayHoldUnits,
    linkedDirectories,
  ).where(inAnalysisScope).toList();
  paths.addAll(scoped.where(_isGenerated));
  optionsExcluded?.addAll(_optionsExcludedFiles(scoped, paths, contexts));
  return paths.toList()..sort();
}

/// [scoped] 중 analysis options의 `analyzer: exclude:`(include한 파일의 패턴 포함)가
/// 제외해 분석하지 않는 비생성 `.dart` 파일이다.
///
/// [analyzed]에 없고, 그 파일을 담는 가장 안쪽 컨텍스트([contexts])가 분석하지 않는
/// 파일만 고른다([_excludedByOptions]). 공개 API(`isAnalyzed`·`excludedPaths`)로만
/// 판정한다. 생성 파일은 제외돼도 호출자가 이미 [analyzed]에 다시 더했으므로 따로
/// 거르지 않아도 세지 않는다.
Iterable<String> _optionsExcludedFiles(
  List<String> scoped,
  Set<String> analyzed,
  List<AnalysisContext> contexts,
) sync* {
  final innermostFirst = [...contexts]
    ..sort(
      (a, b) => b.contextRoot.root.path.length.compareTo(
        a.contextRoot.root.path.length,
      ),
    );
  for (final path in scoped) {
    if (!path.endsWith('.dart') || analyzed.contains(path)) continue;
    final context = innermostFirst
        .where((item) => isPathWithinRoot(path, item.contextRoot.root.path))
        .firstOrNull;
    if (context != null && _excludedByOptions(context.contextRoot, path)) {
      yield path;
    }
  }
}

/// [contextRoot]가 [path]를 분석하지 않는 이유가 analysis options의 exclude glob인지다.
///
/// `isAnalyzed`가 거짓인 이유는 셋이다: 컨텍스트 루트 기준 숨김 경로, `excludedPaths`,
/// 옵션의 exclude glob. 앞의 둘을 빼면 glob만 남는다.
///
/// `excludedPaths` 확인은 방어적이다. 지금 dartograph는 클라이언트 제외 경로를 넘기지
/// 않고, `excludedPaths`에 오르는 중첩 컨텍스트 루트의 파일은 호출자가 그 중첩
/// 컨텍스트를 가장 안쪽으로 먼저 고르므로 이 확인에 닿지 않는다. 그래도 컨텍스트 없이
/// 제외 목록에만 오르는 폴더(클라이언트 제외 등)가 생기면 그 아래 파일을 옵션 제외로
/// 잘못 세지 않도록 둔다.
bool _excludedByOptions(ContextRoot contextRoot, String path) {
  if (contextRoot.isAnalyzed(path)) return false;
  final relative = p.split(p.relative(path, from: contextRoot.root.path));
  if (relative.any((segment) => segment.startsWith('.'))) return false;
  return !contextRoot.excludedPaths.any(
    (excluded) => isPathWithinRoot(path, excluded),
  );
}

/// [contextRoot]가 분석하는 파일 경로를 analyzer의 `ContextRoot.analyzedFiles()`와
/// 같은 규칙으로 돌려준다.
///
/// analyzer의 열거는 링크 순환만 스택 범위 집합으로 막는다. 그래서 단계마다 다음
/// 단계를 두 번 가리키는 링크 트리를 경로마다 다시 펼쳐, 실제 파일 십여 개로 수천
/// 개의 분석 단위를 만든다. 여기서는 세 가지가 다르다.
///
/// - 디렉터리는 [visits]의 규칙으로 연다. 순환은 지금처럼 조용히 건너뛰고, 다른
///   링크 경로로 이미 연 디렉터리는 열지 않고 [visits]에 남긴다.
/// - 항목을 이름순으로 훑는다. 남는 경로가 파일 시스템의 목록 순서에 따라
///   갈리지 않는다.
/// - [mayHoldUnits]가 거짓인 디렉터리에는 내려가지 않는다.
///
/// 나머지는 analyzer와 같다. 제외 규칙(숨김 경로·중첩 컨텍스트·analysis_options의
/// exclude)은 [ContextRoot.isAnalyzed]가 판정한다. 목록은 링크를 따라가 받는다.
/// 끊어진 링크는 건너뛰고, 장치·FIFO와 그 링크는 파일로 돌려준다. 해석할 때 읽기
/// 경계([BoundedResourceProvider])가 거부한다. 읽을 수 없거나 정규 경로를 풀 수
/// 없는 디렉터리는 analyzer처럼 조용히 건너뛴다.
Iterable<String> _analyzedFilesOf(
  ContextRoot contextRoot,
  LinkedDirectoryVisits visits,
  bool Function(String directory) mayHoldUnits,
) sync* {
  for (final included in contextRoot.includedPaths.toList()..sort()) {
    switch (FileSystemEntity.typeSync(included)) {
      case FileSystemEntityType.file:
        yield included;
      case FileSystemEntityType.directory:
        final String canonical;
        try {
          canonical = Directory(included).resolveSymbolicLinksSync();
        } on FileSystemException {
          // 확인한 뒤 사라졌다. analyzer도 읽지 못한 폴더는 건너뛴다.
          continue;
        }
        yield* _analyzedFilesIn(
          contextRoot,
          included,
          canonical,
          visits,
          mayHoldUnits,
          ancestors: <String>{},
          throughLink: false,
        );
      default:
        // analyzer도 없는 포함 경로에서는 아무것도 열거하지 않는다.
        continue;
    }
  }
}

/// [_analyzedFilesOf]의 재귀다. [canonical]은 [directory]의 정규 경로다.
/// [ancestors]는 지금 경로에서 연 조상 디렉터리들의 정규 경로다(포함 경로 자신은
/// 넣지 않는다 — analyzer와 같다). [throughLink]는
/// [LinkedDirectoryVisits.admits]의 같은 이름이다.
Iterable<String> _analyzedFilesIn(
  ContextRoot contextRoot,
  String directory,
  String canonical,
  LinkedDirectoryVisits visits,
  bool Function(String directory) mayHoldUnits, {
  required Set<String> ancestors,
  required bool throughLink,
}) sync* {
  final List<FileSystemEntity> children;
  try {
    children = Directory(directory).listSync()
      ..sort((a, b) => a.path.compareTo(b.path));
  } on FileSystemException {
    // analyzer도 읽을 수 없는 디렉터리는 건너뛴다. 그 아래 소스가 그래프에서
    // 빠지므로 조용히 넘기지 않고 [visits]에 남겨 호출자가 한계로 센다.
    visits.recordUnreadable(directory);
    return;
  }
  for (final child in children) {
    final path = child.path;
    if (!contextRoot.isAnalyzed(path)) continue;
    if (child is File) {
      yield path;
      continue;
    }
    if (child is! Directory || !mayHoldUnits(path)) continue;
    final String childCanonical;
    try {
      childCanonical = child.resolveSymbolicLinksSync();
    } on FileSystemException {
      // 목록을 읽은 뒤 사라졌거나 경로를 풀 권한이 없다. 그 디렉터리만 건너뛰고
      // 읽지 못한 디렉터리로 남긴다.
      visits.recordUnreadable(path);
      continue;
    }
    // 목록은 링크를 따라가 받으므로 링크인지는 정규 경로로 안다. 링크가 아닌 하위
    // 디렉터리의 정규 경로는 부모의 정규 경로 아래 같은 이름이다.
    final childThroughLink =
        throughLink ||
        !p.equals(childCanonical, p.join(canonical, p.basename(path)));
    if (!visits.admits(
      path,
      childCanonical,
      ancestors,
      throughLink: childThroughLink,
    )) {
      continue;
    }
    ancestors.add(childCanonical);
    yield* _analyzedFilesIn(
      contextRoot,
      path,
      childCanonical,
      visits,
      mayHoldUnits,
      ancestors: ancestors,
      throughLink: childThroughLink,
    );
    ancestors.remove(childCanonical);
  }
}

/// [root] 아래 파일 경로를 링크를 따라가지 않고 돌려준다.
///
/// [indexExcludedDirectories] 이름의 디렉터리에는 내려가지 않는다. 링크는 파일을
/// 가리켜도 `Link`로 나와 제외된다 — `listSync(recursive: true,
/// followLinks: false)`에서 `File`만 고르던 규칙과 같다. [mayHoldUnits]가 거짓인
/// 하위 디렉터리에도 내려가지 않는다. 그 아래 파일은 호출자의 분석 범위 밖이라
/// 결과가 같고, 플랫폼 빌드 산출물(`ios/Pods`·`android/.gradle`)을 매번 열거하거나
/// 그 안의 읽을 수 없는 디렉터리 하나로 색인 전체가 실패하지 않는다(#160). 범위
/// 안의 하위 디렉터리를 읽지 못하면 건너뛰고 [visits]에 남긴다. [root] 자체를
/// 읽지 못하면 그 실패를 그대로 던진다.
List<String> _filePathsUnder(
  Directory root,
  bool Function(String directory) mayHoldUnits,
  LinkedDirectoryVisits visits,
) {
  final paths = <String>[];
  _addFilePaths(root.listSync(followLinks: false), mayHoldUnits, visits, paths);
  return paths;
}

/// [entities]의 파일을 [paths]에 더하고, 내려갈 디렉터리는 재귀한다.
void _addFilePaths(
  List<FileSystemEntity> entities,
  bool Function(String directory) mayHoldUnits,
  LinkedDirectoryVisits visits,
  List<String> paths,
) {
  for (final entity in entities) {
    if (entity is File) {
      paths.add(entity.path);
    } else if (entity is Directory && _descendsInto(entity, mayHoldUnits)) {
      final children = _listOrRecord(entity, visits);
      if (children != null) {
        _addFilePaths(children, mayHoldUnits, visits, paths);
      }
    }
  }
}

/// [directory]에 내려가 파일을 찾을지다.
bool _descendsInto(
  Directory directory,
  bool Function(String directory) mayHoldUnits,
) =>
    !indexExcludedDirectories.contains(p.basename(directory.path)) &&
    mayHoldUnits(directory.path);

/// [directory]의 항목이다. 읽지 못하면 [visits]에 남기고 null이다.
List<FileSystemEntity>? _listOrRecord(
  Directory directory,
  LinkedDirectoryVisits visits,
) {
  try {
    return directory.listSync(followLinks: false);
  } on FileSystemException {
    visits.recordUnreadable(directory.path);
    return null;
  }
}

bool _isStandardSourcePath(String path, String root) {
  final relative = p.relative(path, from: root);
  final segments = p.split(relative);
  return segments.isNotEmpty && _sourceDirectories.contains(segments.first);
}

const _sourceDirectories = standardSourceDirectories;

/// [_openCollection]이 만든 컨텍스트 모음마다 그 모음의 읽기 경계다.
///
/// [_resolvedUnit]은 해석 뒤 이 경계의 거부를 확인한다. 경계를 analyzer가 돌려주는
/// 컨텍스트(`contextRoot.resourceProvider`)에서 찾지 않는 것은, analyzer가 받은
/// provider를 다른 provider로 감싸 넘기는 순간 확인이 조용히 빠지기(fail-open)
/// 때문이다. 모음이 사라지면 항목도 함께 사라진다.
final _readBoundaries = Expando<BoundedResourceProvider>('readBoundary');

/// [root]를 분석하는 컨텍스트 모음을 analyzer 읽기 경계 위에 만든다.
///
/// analyzer는 모음을 만들며 pubspec·analysis_options·package_config를 읽는다.
/// 경계가 그중 하나를 거부했으면 모음을 닫고 그 거부를 던진다. analyzer가
/// 거부를 수습하지 않고 예외로 내보낸 경우(루트 pubspec 등)도 원인은 같은
/// 거부다. [sdkPath]를 주지 않으면 여기서 SDK를 찾고, 찾지 못하면
/// [DartSdkNotFoundException]이다.
Future<AnalysisContextCollection> _openCollection(
  String root, [
  String? sdkPath,
]) async {
  final sdk = sdkPath ?? _requireDartSdkPath();
  final boundary = BoundedResourceProvider();
  final AnalysisContextCollection collection;
  try {
    collection = AnalysisContextCollection(
      includedPaths: [root],
      resourceProvider: boundary,
      sdkPath: sdk,
    );
  } on Object {
    boundary.throwIfRejected();
    rethrow;
  }
  try {
    boundary.throwIfRejected();
  } on InputRejectedException {
    await collection.dispose();
    rethrow;
  }
  _readBoundaries[collection] = boundary;
  return collection;
}

/// [path]의 resolved unit이다. 해석 중 읽기 경계가 막은 입력이 있으면 실패한다.
///
/// 해석은 import·part 폐쇄 전체와 그 패키지 설정을 읽는다. analyzer는 막힌
/// 파일을 대개 '없음'으로 다루고 계속하므로, 여기서 확인하지 않으면 결과가
/// 조용히 달라지고 증분·결과 캐시에 그 결과가 남는다. [collection]은
/// [_openCollection]이 만든 모음이어야 한다. 경계가 없는 모음이면 확인 없이
/// 해석하지 않고 [StateError]로 실패한다(분석 실패, 종료 코드 2).
Future<SomeResolvedUnitResult> _resolvedUnit(
  AnalysisContextCollection collection,
  String path,
) async {
  final boundary =
      _readBoundaries[collection] ??
      (throw StateError('The analysis collection has no read boundary.'));
  final context = _contextIncluding(collection, path);
  final SomeResolvedUnitResult result;
  try {
    result = await context.currentSession.getResolvedUnit(path);
  } on Object {
    boundary.throwIfRejected();
    rethrow;
  }
  boundary.throwIfRejected();
  return result;
}

AnalysisContext _contextIncluding(
  AnalysisContextCollection collection,
  String path,
) {
  try {
    return collection.contextFor(path);
  } on StateError {
    final contexts = [...collection.contexts]
      ..sort(
        (a, b) => b.contextRoot.root.path.length.compareTo(
          a.contextRoot.root.path.length,
        ),
      );
    return contexts.firstWhere(
      (context) => isPathWithinRoot(path, context.contextRoot.root.path),
      orElse: () => throw StateError(
        'No analyzer context contains the generated source.',
      ),
    );
  }
}

bool _isGenerated(String path) => isGeneratedDartPath(path);
