import 'dart:collection';

import '../core/graph_edge.dart';
import '../core/graph_snapshot.dart';
import '../core/member_containers.dart';
import '../core/retention_reason.dart';
import '../core/test_source.dart';

export '../core/retention_reason.dart';

/// 도달하지 않는 선언이나 파일을 뒷받침하는 비삭제 판정이다.
final class DeadFinding {
  /// 보고 대상과 근거를 보존한다.
  const DeadFinding({
    required this.id,
    required this.kind,
    required this.source,
    required this.reason,
    required this.retentionRootsChecked,
    this.line,
    this.column,
    this.limitations = const [],
  });

  /// 그래프 정점 ID다.
  final String id;

  /// `declaration` 또는 `file`이다.
  final String kind;

  /// 사용자가 확인할 프로젝트 상대 소스다.
  final String source;

  /// 알 수 있을 때의 1부터 시작하는 줄이다.
  final int? line;

  /// 알 수 있을 때의 1부터 시작하는 열이다.
  final int? column;

  /// 발견을 만든 관찰이며 삭제 권고가 아니다.
  final String reason;

  /// 도달성을 시작할 때 실제로 확인한 루트다.
  ///
  /// dead 발견에서는 확인한 전체 보존 루트다. `--report-test-only` 발견에서는
  /// 이 선언에 실제로 도달한 witness 테스트 루트 하나로 의미가 좁아진다
  /// (reason `reached only from test code`와 함께 읽는다).
  /// `--report-redundant-public` 발견은 보존 루트 질문이 아니므로 빈 목록이다
  /// (reason `public but only referenced within its own library`가 근거다).
  final List<String> retentionRootsChecked;

  /// 이 발견을 해석할 때 함께 보여야 하는 한계다.
  final List<String> limitations;

  /// 큰 프로젝트에서도 출력 크기가 루트 수×finding 수로 폭증하지 않는 근거다.
  Map<String, Object> get retentionEvidence =>
      _retentionEvidence(retentionRootsChecked);

  /// 키와 목록 순서가 안정적인 JSON 값이다.
  Map<String, Object> toJson() => {
    'column': ?column,
    'evidence': retentionEvidence,
    'id': id,
    'kind': kind,
    'limitations': limitations,
    'line': ?line,
    'reason': reason,
    'source': source,
  };
}

/// 한 정점이 보존되는 경로 또는 미도달 근거다.
final class ReachabilityExplanation {
  /// 설명에 필요한 모든 근거를 보존한다.
  const ReachabilityExplanation({
    required this.id,
    this.known = true,
    required this.reachable,
    required this.reason,
    required this.rootsChecked,
    required this.path,
    required this.evidence,
    required this.retentionReason,
    required this.limitations,
    this.witness,
  });

  /// 설명 대상 ID다.
  final String id;

  /// 대상 ID가 분석 그래프에 실제로 존재하는지 나타낸다.
  final bool known;

  /// 보존 루트에서 도달했는지 나타낸다.
  final bool reachable;

  /// 미도달일 때의 관찰이다.
  final String? reason;

  /// 미도달 판정에서 확인한 루트다.
  ///
  /// 같은 분석 결과의 미도달 설명끼리 하나의 불변 목록을 공유한다.
  final List<String> rootsChecked;

  /// 루트부터 대상까지의 결정적 최단 경로다.
  ///
  /// 구조적 보존 선언에서 닿은 선언이면 그 보존 선언([witness])에서 시작한다.
  /// 멤버·enum·sealed 보존 설명이면 [witness]까지의 경로라 대상에서 끝나지 않는다.
  final List<String> path;

  /// 경로를 구성한 간선이다.
  final List<GraphEdge> evidence;

  /// 경로 시작점의 보존 이유다.
  final RetentionReason? retentionReason;

  /// 파일 도달성을 시작하게 한 선언 ID다.
  final String? witness;

  /// 설명에 적용되는 분석 한계다.
  final List<String> limitations;

  /// 소비자가 분기하기 쉬운 결정적 JSON 값이다.
  Map<String, Object?> toJson() => !known
      ? {
          'id': id,
          'known': false,
          'limitations': limitations,
          'reachable': false,
          'reason': reason,
        }
      : reachable
      ? {
          'evidence': evidence
              .map(
                (edge) => {
                  'from': edge.sourceId,
                  'kind': edge.kind.name,
                  'to': edge.targetId,
                },
              )
              .toList(),
          'id': id,
          'limitations': limitations,
          'path': path,
          'reachable': true,
          'reason': ?reason,
          'retentionReason': ?retentionReason?.name,
          'witness': ?witness,
        }
      : {
          'evidence': _retentionEvidence(rootsChecked),
          'id': id,
          'limitations': limitations,
          'reachable': false,
          'reason': reason,
        };
}

/// 한 번의 도달성 순회에서 나온 선언·파일 발견과 설명 자료다.
final class ReachabilityResult {
  ReachabilityResult._({
    required this.reachableIds,
    required this.deadDeclarations,
    required this.deadFiles,
    required Map<String, _PathStep> paths,
    required Map<String, _PathStep> structuralPaths,
    required Map<String, String> structuralCauses,
    required Map<String, _PathStep> libraryPaths,
    required Map<String, String> libraryWitnesses,
    required Set<String> nodeIds,
    required Set<String> reachableEnumConstants,
    required Map<String, String> sealedSubtypeParents,
    required Map<String, RetentionReason> roots,
    required this.limitations,
  }) : _paths = paths,
       _structuralPaths = structuralPaths,
       _structuralCauses = structuralCauses,
       _libraryPaths = libraryPaths,
       _libraryWitnesses = libraryWitnesses,
       _nodeIds = nodeIds,
       _reachableEnumConstants = reachableEnumConstants,
       _sealedSubtypeParents = sealedSubtypeParents,
       _roots = roots;

  /// 정렬된 도달 선언 ID다.
  ///
  /// 보존 루트에서, 또는 구조적으로 보존된 선언에서 사용 간선으로 닿은 선언이다.
  /// 구조적 보존 선언 자체(컨테이너·enum 상수·sealed 서브타입)는 사용 간선 없이
  /// 살아 있으므로 담지 않는다 — [isStructurallyRetained]가 그 질문을 답한다.
  final List<String> reachableIds;

  /// 정렬된 미도달 선언 발견이다.
  final List<DeadFinding> deadDeclarations;

  /// 정렬된 미사용 파일 발견이다.
  final List<DeadFinding> deadFiles;

  final Map<String, _PathStep> _paths;

  /// 구조적으로 보존된 선언(도달 멤버의 컨테이너·도달 enum의 상수·도달 sealed의
  /// 서브타입)에서 사용 간선으로 닿은 선언의 한 걸음이다. 사슬은 구조적 보존 선언
  /// 하나(witness)에서 끝난다. 루트에서 시작하는 [_paths]와 섞지 않아 기존 설명의
  /// 경로·근거가 바뀌지 않는다.
  final Map<String, _PathStep> _structuralPaths;

  /// 루트 경로 없이 살아난 선언 → 그것을 처음 살린 선언이다. 먼저 살아난 선언만
  /// 가리키므로 순환하지 않는다.
  final Map<String, String> _structuralCauses;
  final Map<String, _PathStep> _libraryPaths;
  final Map<String, String> _libraryWitnesses;
  final Set<String> _nodeIds;
  final Set<String> _reachableEnumConstants;
  final Map<String, String> _sealedSubtypeParents;
  final Map<String, RetentionReason> _roots;

  /// 전체 결과에 적용되는 분석 한계다.
  final List<String> limitations;

  Set<String>? _reachableIdSet;
  Map<String, String>? _memberWitnesses;

  /// 미도달 설명이 공유하는 보존 루트 ID의 불변 목록이다.
  ///
  /// 그래프에 없는 루트까지 이름순으로 담는다. 처음 쓸 때 한 번 만든다.
  /// query batch는 미도달 질의마다 [explain]을 부르므로, 매번 복사하면 질의
  /// 수 × 루트 수가 된다. 설명끼리 공유하므로 불변이다.
  List<String>? _rootsChecked;

  /// [id]가 사용 간선으로 도달했는지다(O(1)). [reachableIds]와 같은 집합이다.
  ///
  /// [reachableIds]는 출력용 정렬 목록으로 남고, 반복 질의(배치·finding별
  /// explain)는 이 판정으로 선형 주사를 피한다(감사 P6).
  bool isReachable(String id) =>
      (_reachableIdSet ??= reachableIds.toSet()).contains(id);

  /// [id]가 사용 간선 없이 구조적으로만 보존된 선언인지 돌려준다 — 도달 가능한
  /// sealed 상위의 서브타입·도달 가능한 멤버의 컨테이너·도달 enum의 상수다.
  /// 이런 선언은 직접 참조가 관측되지 않아도 살아 있으므로(런타임 디스패치·
  /// 멤버 경유 사용) 가시성 축소 권고의 근거가 될 수 없다.
  bool isStructurallyRetained(String id) =>
      _sealedSubtypeParents.containsKey(id) ||
      _reachableEnumConstants.contains(id) ||
      reachableMemberOf(id) != null;

  /// [id]를 보존하는 도달 가능한 멤버 중 첫 번째다(O(1), 최초 1회 색인 구축).
  ///
  /// [reachableIds]가 정렬되어 있으므로 witness 선택은 결정적이다 — dot-접두
  /// 색인을 정렬 순서 putIfAbsent로 채워 `'$id.'` 접두의 firstOrNull 선형 주사와
  /// 같은 결과를 돌려준다(감사 P3: test-only는 finding마다 explain을 호출한다).
  /// 또한 그 값은 `_paths` 또는 `_structuralPaths`의 키이므로 돌려준 witness는
  /// 반드시 사용 간선 경로를 갖는다. 두 경우 모두 [explain]이 더 재귀하지 않는
  /// 분기라 witness로 한 단계만 재귀하고 끝난다.
  ///
  /// 라이브러리 ID에는 선언이 `::`로 붙으므로 `'$id.'` 접두는 걸리지 않는다.
  /// 라이브러리는 항상 null이 되어 기존 라이브러리 분기 판정을 바꾸지 않는다.
  String? reachableMemberOf(String id) =>
      (_memberWitnesses ??= _buildWitnesses())[id];

  Map<String, String> _buildWitnesses() {
    final witnesses = <String, String>{};
    for (final candidate in reachableIds) {
      var dot = candidate.indexOf('.');
      while (dot >= 0) {
        witnesses.putIfAbsent(candidate.substring(0, dot), () => candidate);
        dot = candidate.indexOf('.', dot + 1);
      }
    }
    return witnesses;
  }

  /// 선언 [id]를 살린 보존 루트다. 살아 있지 않으면 null이다.
  ///
  /// [explain]의 경로가 루트에서 시작하면 그 루트다. 경로는 구조적 보존 선언(컨테이너
  /// 등)에서 시작할 수도 있고 그 시작점은 루트가 아니다. 그때는 그 선언을 살린
  /// 것까지 거슬러 올라간다.
  String? retentionRootOf(String id) {
    final start = explain(id).path.firstOrNull;
    if (_roots.containsKey(start)) return start;
    var current = start ?? id;
    for (
      var cause = _structuralCauses[current];
      cause != null;
      cause = _structuralCauses[current]
    ) {
      current = cause;
    }
    if (!_paths.containsKey(current)) return null;
    for (
      var previous = _paths[current]!.previous;
      previous != null;
      previous = _paths[current]!.previous
    ) {
      current = previous;
    }
    return current;
  }

  /// [id]의 보존 경로 또는 모든 루트에서 미도달한 근거를 돌려준다.
  ReachabilityExplanation explain(String id) {
    if (!_nodeIds.contains(id)) {
      return ReachabilityExplanation(
        id: id,
        known: false,
        reachable: false,
        reason: 'not found in graph',
        rootsChecked: const [],
        path: const [],
        evidence: const [],
        retentionReason: null,
        limitations: limitations,
      );
    }
    if (!id.contains('::') && _libraryPaths.containsKey(id)) {
      final ids = <String>[];
      final edges = <GraphEdge>[];
      String? current = id;
      while (current != null) {
        ids.add(current);
        final step = _libraryPaths[current]!;
        if (step.edge != null) edges.add(step.edge!);
        current = step.previous;
      }
      final path = ids.reversed.toList();
      final directRetention = _roots[id];
      return ReachabilityExplanation(
        id: id,
        reachable: true,
        reason: directRetention != null
            ? 'retained as a root'
            : path.length == 1
            ? 'contains a reachable declaration'
            : _libraryWitnesses[path.first] == null
            ? 'reachable from a retained library'
            : 'reachable from a library containing a reachable declaration',
        rootsChecked: const [],
        path: path,
        evidence: edges.reversed.toList(),
        retentionReason: directRetention,
        limitations: limitations,
        witness: _libraryWitnesses[id],
      );
    }
    if (!_paths.containsKey(id)) {
      // 구조적 보존 선언에서 사용 간선으로 닿은 선언은 그 사슬을 그대로 준다.
      // witness 분기들보다 먼저 본다 — 이 분기는 다른 선언으로 재귀하지 않으므로
      // 컨테이너↔enum 상수 사이의 witness 재귀가 돌지 않는다.
      if (_structuralPaths.containsKey(id)) return _explainStructural(id);
      // 도달 가능한 멤버가 있으면 컨테이너는 보존된다. deadDeclarations도 같은
      // 근거로 제외하므로, 여기서 미도달로 답하면 한 실행에서 상반된 결론이 된다.
      // path·evidence는 witness까지의 실제 체인이라 `path.last == witness`다.
      // 존재하지 않는 멤버→컨테이너 간선을 지어내지 않기 위해 그대로 돌려준다.
      final memberWitness = reachableMemberOf(id);
      if (memberWitness != null) {
        final witnessExplanation = explain(memberWitness);
        return ReachabilityExplanation(
          id: id,
          reachable: true,
          reason: 'retained by a reachable member',
          rootsChecked: const [],
          path: witnessExplanation.path,
          evidence: witnessExplanation.evidence,
          retentionReason: null,
          limitations: limitations,
          witness: memberWitness,
        );
      }
      // enum 상수는 도달 가능한 enum 컨테이너로 보존된다. deadDeclarations도 같은
      // 근거로 제외하므로, 여기서 미도달로 답하면 한 실행에서 상반된 결론이 된다.
      // path·evidence는 enum 컨테이너까지의 실제 체인이라 컨테이너에서 끝난다.
      if (_reachableEnumConstants.contains(id)) {
        final container = id.substring(0, id.lastIndexOf('.'));
        final containerExplanation = explain(container);
        return ReachabilityExplanation(
          id: id,
          reachable: true,
          reason: 'retained by its reachable enum',
          rootsChecked: const [],
          path: containerExplanation.path,
          evidence: containerExplanation.evidence,
          retentionReason: null,
          limitations: limitations,
          witness: container,
        );
      }
      // sealed 타입의 직접 서브타입은 도달 가능한 상위로 보존된다.
      // deadDeclarations도 같은 근거로 제외하므로 상반된 결론이 되지 않는다.
      final sealedParent = _sealedSubtypeParents[id];
      if (sealedParent != null) {
        final parentExplanation = explain(sealedParent);
        return ReachabilityExplanation(
          id: id,
          reachable: true,
          reason: 'retained as a subtype of a reachable sealed type',
          rootsChecked: const [],
          path: parentExplanation.path,
          evidence: parentExplanation.evidence,
          retentionReason: null,
          limitations: limitations,
          witness: sealedParent,
        );
      }
      return ReachabilityExplanation(
        id: id,
        reachable: false,
        reason: 'unreachable from all retention roots',
        rootsChecked: _rootsChecked ??= List.unmodifiable(_roots.keys),
        path: const [],
        evidence: const [],
        retentionReason: null,
        limitations: limitations,
      );
    }
    final ids = <String>[];
    final edges = <GraphEdge>[];
    String? current = id;
    while (current != null) {
      ids.add(current);
      final step = _paths[current]!;
      if (step.edge != null) edges.add(step.edge!);
      current = step.previous;
    }
    return ReachabilityExplanation(
      id: id,
      reachable: true,
      reason: null,
      rootsChecked: const [],
      path: ids.reversed.toList(),
      evidence: edges.reversed.toList(),
      retentionReason: _roots[ids.last],
      limitations: limitations,
    );
  }

  /// 구조적 보존 선언(witness)에서 [id]까지의 사용 간선 사슬을 설명한다.
  ///
  /// `path.first`가 witness이고 `evidence`는 그 뒤의 실제 간선이다. witness가
  /// 왜 살아 있는지는 그 witness의 [explain]이 답한다 — 존재하지 않는 간선을
  /// 지어내 루트까지 잇지 않는다.
  ReachabilityExplanation _explainStructural(String id) {
    final ids = <String>[];
    final edges = <GraphEdge>[];
    String? current = id;
    while (current != null) {
      ids.add(current);
      final step = _structuralPaths[current];
      if (step == null) break;
      edges.add(step.edge!);
      current = step.previous;
    }
    return ReachabilityExplanation(
      id: id,
      reachable: true,
      reason: 'reachable from a structurally retained declaration',
      rootsChecked: const [],
      path: ids.reversed.toList(),
      evidence: edges.reversed.toList(),
      retentionReason: null,
      limitations: limitations,
      witness: ids.last,
    );
  }
}

/// `EdgeKind.impliesUsage`만으로 전역 도달성을 계산한다.
final class ReachabilityAnalyzer {
  /// [packageLimitations]는 분석한 패키지마다(스캔 루트 기준 경로, 스캔 루트
  /// 패키지는 '', `--workspace` 멤버는 `pkgs/a`) source가 그 패키지에 든 finding에
  /// 붙일 패키지 한계 문장을 담는다(없으면 빈 목록). 어느 패키지에 어떤 문장을
  /// 둘지는 만든 쪽(색인)이 정한다. source가 어느 멤버에도 들지 않으면 스캔 루트
  /// 패키지('')의 목록을 쓴다. 키가 있는 멤버는 그 목록만 쓰고 ''의 목록을 물려받지
  /// 않는다.
  const ReachabilityAnalyzer({this.packageLimitations = const {}});

  /// 패키지 경로 → 그 패키지의 finding에 붙일 패키지 한계 문장이다.
  ///
  /// 문장은 분석 메서드가 받는 `limitations`에도 있어야 finding에 붙는다(finding의
  /// 한계는 전체 목록의 부분집합이다). 어느 목록에도 없는 문장은 이전처럼 전역
  /// 한계다.
  final Map<String, List<String>> packageLimitations;

  /// 보존 [roots]에서 그래프를 순회해 선언과 파일 발견을 만든다.
  ReachabilityResult analyze(
    GraphSnapshot graph, {
    required Map<String, RetentionReason> roots,
    List<String> limitations = const [],
  }) {
    final sortedRoots = SplayTreeMap<String, RetentionReason>.from(roots);
    final outgoing = <String, List<GraphEdge>>{};
    for (final edge in graph.edges.where((edge) => edge.kind.impliesUsage)) {
      outgoing.putIfAbsent(edge.sourceId, () => []).add(edge);
    }
    final paths = <String, _PathStep>{};
    final queue = Queue<String>();
    final nodeIds = graph.nodes.map((node) => node.id).toSet();
    for (final root in sortedRoots.keys.where(nodeIds.contains)) {
      paths[root] = const _PathStep(null, null);
      queue.add(root);
    }
    while (queue.isNotEmpty) {
      final source = queue.removeFirst();
      // 라이브러리 루트(대표 라이브러리)의 import·export 간선은 아래 라이브러리
      // 도달성이 따라간다. 여기서 따라가면 그 대상 라이브러리가 선언 도달 집합에
      // 들어가 '도달한 선언을 담은 라이브러리'로 시드되고, 실제 import 경로와
      // witness를 잃는다. 루트가 아닌 정점은 이전과 같이 모두 펼친다.
      if (_isLibraryRoot(source, sortedRoots)) continue;
      for (final edge in outgoing[source] ?? const []) {
        if (paths.containsKey(edge.targetId)) continue;
        paths[edge.targetId] = _PathStep(source, edge);
        queue.add(edge.targetId);
      }
    }

    final rootsChecked = sortedRoots.keys.where(nodeIds.contains).toList();
    // 같은 source의 발견이 filter·toSet·sort를 반복하지 않게 메모한다 —
    // 함수가 결정적이라 목록 공유로 출력이 달라지지 않는다. 메모는 이
    // 메서드 안에서만 유효하다(limitations 인자가 바뀌면 결과도 바뀐다) —
    // source만 키로 하는 더 긴 수명의 저장소로 승격하지 않는다.
    final sourceLimitations = <String, List<String>>{};
    final limitationIndex = _SourceLimitations(limitations, packageLimitations);
    List<String> limitsFor(String source) => sourceLimitations.putIfAbsent(
      source,
      () => limitationIndex.forSource(source),
    );
    final structural = _StructuralRetention(graph, nodeIds, outgoing, paths)
      ..run();
    final reachableContainers = structural.containers;
    final reachableEnumConstants = structural.enumConstants;
    final sealedSubtypeParents = structural.sealedSubtypeParents;
    final structuralPaths = structural.paths;
    final declarations = graph.nodes
        .where((node) => node.id.contains('::'))
        .where((node) => !paths.containsKey(node.id))
        .where((node) => !structuralPaths.containsKey(node.id))
        .where((node) => !reachableContainers.contains(node.id))
        .where((node) => !reachableEnumConstants.contains(node.id))
        .where((node) => !sealedSubtypeParents.containsKey(node.id))
        .map((node) {
          final source = node.sourceUri ?? node.id.split('::').first;
          return DeadFinding(
            id: node.id,
            kind: 'declaration',
            source: source,
            line: node.line,
            column: node.column,
            reason: 'unreachable from all retention roots',
            retentionRootsChecked: rootsChecked,
            limitations: limitsFor(source),
          );
        })
        .toList();

    final libraryPaths = <String, _PathStep>{};
    final libraryWitnesses = <String, String>{};
    final reachableIds = [...paths.keys, ...structuralPaths.keys]..sort();
    // 도달한 선언을 담은 라이브러리를 먼저 시드한다. 그 선언이 witness다.
    for (final id in reachableIds.where((id) => id.contains('::'))) {
      final library = id.split('::').first;
      if (!nodeIds.contains(library) || libraryPaths.containsKey(library)) {
        continue;
      }
      libraryPaths[library] = const _PathStep(null, null);
      libraryWitnesses[library] = id;
    }
    // 그다음 보존 루트인 라이브러리를 시드한다(선언 도달 집합의 라이브러리 ID는
    // 루트뿐이다). 자기 선언이 도달한 루트는 위에서 witness와 함께 시드됐다.
    for (final id in reachableIds.where(_isLibraryId)) {
      if (nodeIds.contains(id)) {
        libraryPaths.putIfAbsent(id, () => const _PathStep(null, null));
      }
    }
    final libraryQueue = Queue<String>.from(libraryPaths.keys);
    while (libraryQueue.isNotEmpty) {
      final library = libraryQueue.removeFirst();
      for (final edge in outgoing[library] ?? const []) {
        if (!edge.targetId.contains('::') &&
            !libraryPaths.containsKey(edge.targetId)) {
          libraryPaths[edge.targetId] = _PathStep(library, edge);
          final witness = libraryWitnesses[library];
          if (witness != null) libraryWitnesses[edge.targetId] = witness;
          libraryQueue.add(edge.targetId);
        }
      }
    }
    // package_config이 없으면 자기 패키지 라이브러리도 project: ID로 들어온다 —
    // 두 스킴 모두 파일 후보다(위의 도달 가능 라이브러리 시드와 같은 기준).
    final files = graph.nodes
        .where((node) => !node.id.contains('::'))
        .where(
          (node) =>
              node.id.startsWith('package:') || node.id.startsWith('project:'),
        )
        .where((node) => !libraryPaths.containsKey(node.id))
        .map((node) {
          // 색인은 라이브러리 정점에 실제 파일 경로를 싣는다. `--workspace` 멤버와
          // `source_packages`의 package: ID는 루트 lib/ 아래 파일이 아니므로 ID에서
          // 경로를 만들면 다른 파일(`lib/x.dart`)을 짚는다. 선언 finding과 같이
          // sourceUri를 먼저 쓰고, 없을 때만 ID에서 만든다.
          final source = node.sourceUri ?? _librarySource(node.id);
          return DeadFinding(
            id: node.id,
            kind: 'file',
            source: source,
            reason: 'no reachable declaration or reachable library import',
            retentionRootsChecked: rootsChecked,
            limitations: limitsFor(source),
          );
        })
        .toList();
    return ReachabilityResult._(
      // :418의 정렬된 로컬을 재사용한다(이중 정렬 제거 — 감사 P5).
      reachableIds: reachableIds,
      deadDeclarations: declarations,
      deadFiles: files,
      paths: paths,
      structuralPaths: structuralPaths,
      structuralCauses: structural.causes,
      libraryPaths: libraryPaths,
      libraryWitnesses: libraryWitnesses,
      nodeIds: nodeIds,
      reachableEnumConstants: reachableEnumConstants,
      sealedSubtypeParents: sealedSubtypeParents,
      roots: sortedRoots,
      limitations: List.unmodifiable(limitations),
    );
  }

  /// 테스트 코드에서만 도달되는 프로덕션 선언을 info 발견으로 반환한다.
  ///
  /// cartograph `dead --report-test-only`와 같은 질문이다. 테스트 디렉터리 루트를
  /// 빼고 도달성을 다시 계산해, 전체 루트로는 살아 있으나 테스트 루트 없이는
  /// 미도달이 되는 **프로덕션** 선언(테스트 디렉터리 밖)을 고른다. 이들은 죽은
  /// 코드가 아니라 "테스트가 유일한 호출자"라는 관측이며 삭제 권고가 아니다.
  /// `@visibleForTesting` 프로덕션 선언은 테스트 디렉터리 밖이라 루트로 남아
  /// 보수적으로 제외된다. 테스트 디렉터리 자체의 선언도 답에서 제외한다.
  ///
  /// JSON 인코더가 부르는 `toJson()` 루트(`jsonProtocol`)는 [overrideOnlyDeclarations]
  /// 처럼 컨테이너가 다른 근거로 살아 있을 때만 켠다. 무조건 켜면 테스트만 만드는
  /// 모델이 자기 `toJson()` 때문에 제품 코드에서 쓰는 것으로 보인다. 재정의 루트는
  /// 무조건 켠 채로 둔다. [configuredRoots]는 [overrideOnlyDeclarations]와 같다.
  ///
  /// [packageRoots]는 `--workspace`가 집계한 멤버 패키지의 스캔 루트 기준
  /// 경로다. 멤버의 `pkgs/a/test/…`를 테스트 디렉터리로 판정하는 데 쓴다.
  List<DeadFinding> testOnlyDeclarations(
    GraphSnapshot graph, {
    required Map<String, RetentionReason> roots,
    Set<String> configuredRoots = const {},
    List<String> limitations = const [],
    Iterable<String> packageRoots = const [],
  }) {
    final ownerRoots = packageRoots.toList();
    final sources = <String, String?>{
      for (final node in graph.nodes) node.id: node.sourceUri,
    };
    final nodeIds = graph.nodes.map((node) => node.id).toSet();
    // 루트 제거는 reason과 source 접두어를 **양쪽** 요구한다. visibleForTesting
    // reason은 테스트 디렉터리 선언과 @visibleForTesting 프로덕션 선언이 공유하므로
    // source로 가르고, reason으로 테스트 관련 루트임을 확인한다. 접두어가 인덱스와
    // 어긋나도 프로덕션 루트를 오제거(거짓 양성)하지 않고 누락(안전)으로 편향된다.
    final nonTestRoots = <String, RetentionReason>{
      for (final entry in roots.entries)
        if (!_isTestRoot(entry.value, sources[entry.key], ownerRoots))
          entry.key: entry.value,
    };
    final testRootsChecked =
        roots.entries
            .where(
              (entry) =>
                  nodeIds.contains(entry.key) &&
                  _isTestRoot(entry.value, sources[entry.key], ownerRoots),
            )
            .map((entry) => entry.key)
            .toList()
          ..sort();
    final activatedWithTests = _activateConditionalRoots(
      graph,
      nodeIds,
      roots,
      const {RetentionReason.jsonProtocol},
      configuredRoots,
    );
    final withTests = analyze(
      graph,
      roots: activatedWithTests.active,
      limitations: limitations,
    );
    final withoutTests = analyze(
      graph,
      roots: _activateConditionalRoots(graph, nodeIds, nonTestRoots, const {
        RetentionReason.jsonProtocol,
      }, configuredRoots).active,
      limitations: limitations,
    );
    final deadWithTests = withTests.deadDeclarations
        .map((finding) => finding.id)
        .toSet();
    final findings = <DeadFinding>[];
    for (final finding in withoutTests.deadDeclarations) {
      // 전체 루트에서도 죽었으면 일반 dead 발견이지 테스트 전용이 아니다.
      if (deadWithTests.contains(finding.id)) continue;
      // 테스트 디렉터리 내부 선언은 cartograph와 같이 답에서 제외한다.
      if (_isTestSource(finding.source, ownerRoots)) continue;
      // 이 선언을 살리는 실제 테스트 루트를 근거로 쓴다. 전체 테스트 루트를
      // 나열하면 대부분 이 선언에 도달하지 않아 근거가 희석되고 20개를 넘으면
      // 진짜 루트가 잘린다. test-only 선언은 모든 도달 경로가 테스트 루트에서
      // 시작한다(아니면 테스트 없이도 도달 가능하다). 조건부로 켜진 루트에서
      // 시작했으면 그것을 켠 쪽으로 거슬러 올라간다.
      final root = withTests.retentionRootOf(finding.id);
      final reachingRoot = root == null
          ? null
          : activatedWithTests.originOf(root);
      findings.add(
        DeadFinding(
          id: finding.id,
          kind: 'declaration',
          source: finding.source,
          line: finding.line,
          column: finding.column,
          reason: 'reached only from test code',
          retentionRootsChecked: reachingRoot != null
              ? [reachingRoot]
              : testRootsChecked,
          limitations: finding.limitations,
        ),
      );
    }
    return findings;
  }

  /// 재정의 멤버 루트만이 살리는 선언을 info 발견으로 반환한다.
  ///
  /// JSON 인코더가 부르는 `toJson()` 루트(`jsonProtocol`)도 인스턴스가 있어야
  /// 실행되므로 재정의 루트와 똑같이 다룬다.
  ///
  /// 기본 dead는 `overrideContract` 루트를 무조건 보존한다. 상위 타입을 거친
  /// 디스패치·프레임워크 호출은 그래프 간선으로 보이지 않기 때문이다. 하지만
  /// 재정의 멤버는 그 타입(또는 하위 타입)의 인스턴스가 있어야 호출된다. 이
  /// 리포트는 RTA(Rapid Type Analysis)처럼 재정의 루트를 **가장 가까운 컨테이너
  /// 선언이 다른 근거로 살아 있을 때만** 루트로 켠다. 켜진 루트가 새 타입을
  /// 살리면 그 타입의 재정의 루트도 켜지도록 고정점까지 다시 계산한다. "살아
  /// 있음"은 [analyze]의 발견 제외 기준(직접 도달·도달 멤버의 컨테이너·도달
  /// enum의 상수·도달 sealed의 서브타입)과 같다.
  ///
  /// 기본 루트로는 살아 있지만 조건부 재정의 루트로는 미도달인 선언을 고른다.
  /// 삭제 권고가 아니라 "재정의 계약만이 보존 근거"라는 관측이다. 리플렉션·
  /// 외부 코드만 인스턴스를 만드는 타입은 그래프에 없으므로 여기 보고될 수 있다.
  /// 근거는 기본 분석에서 그 선언에 실제로 도달한 재정의 루트 하나다.
  /// 파일 발견은 만들지 않는다(`--report-test-only`와 같은 선언 단위 질문).
  ///
  /// [configuredRoots]는 `retained_names`·`retained_files`로도 보존한 루트다.
  /// 사용자가 보존을 명시했으므로 보존 사유가 조건부여도 항상 켠다.
  List<DeadFinding> overrideOnlyDeclarations(
    GraphSnapshot graph, {
    required Map<String, RetentionReason> roots,
    Set<String> configuredRoots = const {},
    List<String> limitations = const [],
  }) {
    final nodeIds = graph.nodes.map((node) => node.id).toSet();
    final (:active, :pending, originOf: _) = _activateConditionalRoots(
      graph,
      nodeIds,
      roots,
      conditionalRetentionReasons,
      configuredRoots,
    );
    final withOverrides = analyze(
      graph,
      roots: roots,
      limitations: limitations,
    );
    final conditional = analyze(graph, roots: active, limitations: limitations);
    final deadWithOverrides = {
      for (final finding in withOverrides.deadDeclarations) finding.id,
    };
    final unmetRoots = pending.keys.where(nodeIds.contains).toList();
    final findings = <DeadFinding>[];
    for (final finding in conditional.deadDeclarations) {
      // 모든 루트에서도 죽었으면 일반 dead 발견이다.
      if (deadWithOverrides.contains(finding.id)) continue;
      // 이 선언을 살린 실제 재정의 루트를 근거로 쓴다. 조건부 분석에서 켜진
      // 루트는 이 선언을 살리지 못하므로 켜지지 않은 루트다.
      final reachingRoot = withOverrides.retentionRootOf(finding.id);
      findings.add(
        DeadFinding(
          id: finding.id,
          kind: 'declaration',
          source: finding.source,
          line: finding.line,
          column: finding.column,
          reason: roots[reachingRoot] == RetentionReason.jsonProtocol
              ? 'retained only by toJson() of otherwise unreached types'
              : 'retained only by override members of otherwise unreached types',
          retentionRootsChecked: reachingRoot != null
              ? [reachingRoot]
              : unmetRoots,
          limitations: finding.limitations,
        ),
      );
    }
    findings.sort((a, b) => a.id.compareTo(b.id));
    return findings;
  }

  /// [roots] 가운데 사유가 [conditional]인 것을 컨테이너가 살아 있을 때만 켠다.
  ///
  /// `active`가 켠 루트고 `pending`이 켜지지 않은 루트(와 그 컨테이너)다.
  /// `originOf`는 조건부로 켜진 루트를 처음부터 켜 둔 루트까지 거슬러 올라간다.
  ({
    Map<String, RetentionReason> active,
    Map<String, String> pending,
    String? Function(String root) originOf,
  })
  _activateConditionalRoots(
    GraphSnapshot graph,
    Set<String> nodeIds,
    Map<String, RetentionReason> roots,
    Set<RetentionReason> conditional,
    Set<String> configuredRoots,
  ) {
    final active = <String, RetentionReason>{};
    // 조건부 루트 → 그 루트를 켜는 컨테이너 선언. 컨테이너가 그래프에 없는
    // 재정의 루트(합성 입력)는 조건을 판정할 수 없으므로 보수적으로 켜 둔다.
    final pending = SplayTreeMap<String, String>();
    for (final entry in roots.entries) {
      final container =
          conditional.contains(entry.value) &&
              !configuredRoots.contains(entry.key)
          ? nearestMemberContainer(entry.key, nodeIds)
          : null;
      if (container == null) {
        active[entry.key] = entry.value;
      } else {
        pending[entry.key] = container;
      }
    }
    final unconditional = active.keys.toSet();
    final causes = pending.isEmpty
        ? const <String, String>{}
        : _enableReachedOverrideRoots(graph, nodeIds, roots, active, pending);
    return (
      active: active,
      pending: pending,
      originOf: (root) {
        String? current = root;
        while (current != null && !unconditional.contains(current)) {
          current = causes[current];
        }
        return current;
      },
    );
  }

  /// [pending]의 조건부 재정의 루트 중 컨테이너가 살아 있게 되는 것을 [active]로
  /// 옮긴다. 남는 것이 켜지지 않은 루트다. 살아난 선언마다 그것을 처음 살린 선언을
  /// 돌려준다(먼저 살아난 선언만 가리켜 순환하지 않는다).
  ///
  /// "켤 수 있는 루트를 모두 켜고 [analyze]를 다시 돌린다"를 변화가 없을 때까지
  /// 반복한 최소 고정점과 같은 결과를, 도달 집합과 큐를 유지한 한 번의 순회로
  /// 구한다(반복은 깊이 × (정점+간선)이다). "살아 있음"은 [analyze]의 발견 제외
  /// 기준([_StructuralRetention])을 그대로 따른다: 도달한 정점, 살아 있는 정점의
  /// 점 접두 컨테이너, 살아 있는 enum의 상수, 살아 있는 sealed 타입(과 그 sealed
  /// 서브타입)의 서브타입, 그리고 이 구조적 보존 정점에서 다시 사용 간선으로 닿은
  /// 정점. 정점이 살아나는 순간 그 정점이 켜는 루트를 큐에 넣는다.
  Map<String, String> _enableReachedOverrideRoots(
    GraphSnapshot graph,
    Set<String> nodeIds,
    Map<String, RetentionReason> roots,
    Map<String, RetentionReason> active,
    SplayTreeMap<String, String> pending,
  ) {
    final outgoing = <String, List<GraphEdge>>{};
    final subtypesByParent = <String, List<String>>{};
    for (final edge in graph.edges) {
      if (edge.kind.impliesUsage) {
        outgoing.putIfAbsent(edge.sourceId, () => []).add(edge);
      }
      switch (edge.kind) {
        case EdgeKind.inheritance || EdgeKind.implements || EdgeKind.mixin:
          if (edge.sourceId != edge.targetId && edge.sourceId.contains('::')) {
            subtypesByParent
                .putIfAbsent(edge.targetId, () => [])
                .add(edge.sourceId);
          }
        default:
      }
    }
    final sealed = <String>{
      for (final node in graph.nodes)
        if (node.isSealed) node.id,
    };
    // [analyze]와 같이 enum 상수의 컨테이너는 마지막 점 앞 전체다.
    final enumConstants = <String, List<String>>{};
    for (final node in graph.nodes) {
      if (!node.isEnumConstant) continue;
      final separator = node.id.lastIndexOf('.');
      if (separator < 0) continue;
      enumConstants
          .putIfAbsent(node.id.substring(0, separator), () => [])
          .add(node.id);
    }
    final rootsByContainer = <String, List<String>>{};
    for (final MapEntry(key: root, value: container) in pending.entries) {
      rootsByContainer.putIfAbsent(container, () => []).add(root);
    }

    final reached = <String>{};
    final queue = Queue<String>();
    final alive = <String>{};
    final containers = <String>{};
    final sealedSubtypes = <String>{};
    final causes = <String, String>{};
    // 큐에 들어가거나 살아난 첫 순간의 원인만 남긴다.
    void remember(String id, String? cause) {
      if (cause == null || cause == id) return;
      if (!alive.contains(id) && !reached.contains(id)) causes[id] = cause;
    }

    void reach(String id, String? cause) {
      if (!nodeIds.contains(id)) return;
      remember(id, cause);
      if (reached.add(id)) queue.add(id);
    }

    void markAlive(String id, String? cause) {
      remember(id, cause);
      if (!alive.add(id)) return;
      for (final root in rootsByContainer.remove(id) ?? const <String>[]) {
        pending.remove(root);
        active[root] = roots[root]!;
        reach(root, id);
      }
    }

    // 직접 도달했거나 컨테이너로 살아난 enum이면 상수도 산다. 구조적으로 살아난
    // 선언도 [reach]로 자기 사용 간선을 따라간다([_StructuralRetention]과 같은 정의).
    void reviveConstants(String container) {
      for (final constant in enumConstants[container] ?? const <String>[]) {
        markAlive(constant, container);
        reach(constant, container);
      }
    }

    void reviveSealedSubtypes(String parent) {
      final parents = [parent];
      for (var index = 0; index < parents.length; index++) {
        for (final subtype
            in subtypesByParent[parents[index]] ?? const <String>[]) {
          if (!sealedSubtypes.add(subtype)) continue;
          markAlive(subtype, parents[index]);
          reach(subtype, parents[index]);
          if (sealed.contains(subtype)) parents.add(subtype);
        }
      }
    }

    for (final root in active.keys.toList()) {
      reach(root, null);
    }
    while (queue.isNotEmpty) {
      final id = queue.removeFirst();
      markAlive(id, null);
      reviveConstants(id);
      if (sealed.contains(id)) reviveSealedSubtypes(id);
      visitMemberContainers(id, nodeIds, (container) {
        if (containers.add(container)) {
          markAlive(container, id);
          reviveConstants(container);
          reach(container, id);
        }
        return true;
      });
      // [analyze]와 같이 라이브러리 루트의 import·export는 선언 도달로 펼치지 않는다.
      if (_isLibraryRoot(id, roots)) continue;
      for (final edge in outgoing[id] ?? const <GraphEdge>[]) {
        reach(edge.targetId, id);
      }
    }
    return causes;
  }

  /// Periphery `redundant public accessibility`와 같은 질문이다. 살아 있는
  /// 공개 선언 중 들어오는 사용 간선이 **모두** 자기 라이브러리 안에서
  /// 시작하는 것을 고른다 — 이 관측만으로는 라이브러리 비공개(`_`)로
  /// 좁혀도 깨지는 참조가 없다. 삭제 권고가 아니라 가시성 관측이며 info로만
  /// 보고한다. 단일 패키지 분석이라 외부 소비자는 보이지 않는다 — 게시된
  /// 패키지의 공개 API는 이 관측으로 좁히면 안 된다.
  ///
  /// 보수적 제외: 모든 보존 루트(외부·도구·설정이 유지를 선언한 선언), enum
  /// 상수(enum 도달 보존 정책과 충돌), 공개 계약을 이행하는 override 간선의
  /// source, 연산자(이름에 `_`를 붙일 수 없어 좁힘 조언 자체가 불가능),
  /// `<` 마커 식별자(`<unnamed-extension@…>`는 이미 라이브러리 비공개다),
  /// 이름의 어떤 점 세그먼트라도 `_`로 시작하는 선언(비공개 컨테이너의
  /// 멤버는 겉보기 공개 이름이어도 라이브러리 밖에서 접근 불가능하다).
  /// 사용 간선의 source 라이브러리는 첫 `::` 앞 부분으로 잡는다(사영 접힘과
  /// 같은 관례). 외부 라이브러리의 멤버 호출은 실제 멤버 정점에 정확히
  /// 귀속되고(프로브 실측) 의존 패키지는 그래프 정점이 아니므로(RESEARCH
  /// 확인·실측) 스코프 필터는 불필요하다.
  List<DeadFinding> redundantPublicDeclarations(
    GraphSnapshot graph, {
    required Map<String, RetentionReason> roots,
    List<String> limitations = const [],
  }) {
    final result = analyze(graph, roots: roots, limitations: limitations);
    final notAlive = <String>{
      for (final finding in result.deadDeclarations) finding.id,
      for (final finding in result.deadFiles) finding.id,
    };
    final sourceLibraries = <String, List<String>>{};
    for (final edge in graph.edges.where((edge) => edge.kind.impliesUsage)) {
      sourceLibraries
          .putIfAbsent(edge.targetId, () => [])
          .add(edge.sourceId.split('::').first);
    }
    final overridesPublicContract = <String>{
      for (final edge in graph.edges)
        if (edge.kind == EdgeKind.override) edge.sourceId,
    };
    final findings = <DeadFinding>[];
    // 같은 source의 발견이 filter·toSet·sort를 반복하지 않게 메모한다 —
    // 함수가 결정적이라 목록 공유로 출력이 달라지지 않는다.
    final sourceLimitations = <String, List<String>>{};
    final limitationIndex = _SourceLimitations(limitations, packageLimitations);
    List<String> limitsFor(String source) => sourceLimitations.putIfAbsent(
      source,
      () => limitationIndex.forSource(source),
    );
    for (final node in graph.nodes) {
      final id = node.id;
      final separator = id.indexOf('::');
      // 선언 노드만 본다(라이브러리는 가시성 대상이 아니다).
      if (separator < 0) continue;
      if (roots.containsKey(id) || notAlive.contains(id)) continue;
      if (node.isEnumConstant || overridesPublicContract.contains(id)) continue;
      // 이름은 마지막 `::` 뒤(파일명에 `::`가 있어도 구분자는 마지막 것).
      // `<` 마커는 이름 전체 기준으로 잡는다(`<unnamed-extension@…#n>` 안의
      // 마침표가 멤버 구분처럼 보이지 않게).
      final name = id.substring(id.lastIndexOf('::') + 2);
      if (name.startsWith('<')) continue;
      // 멤버는 마지막 점 뒤 부분이다. 어떤 세그먼트라도 `_` 접두면 이 선언은
      // 라이브러리 밖에서 접근 불가능하다(비공개 컨테이너의 멤버 포함).
      final parts = name.split('.');
      if (parts.any((part) => part.startsWith('_'))) continue;
      final member = parts.last;
      // 연산자(`+`·`==`·`[]=`·`unary-` 등)는 이름에 `_`를 붙일 수 없다.
      // 발견 루프 안에서 패턴을 다시 컴파일하지 않게 상단에서 한 번 만든다.
      if (_operatorNames.contains(member) ||
          _operatorSymbolPattern.hasMatch(member)) {
        continue;
      }
      // 사용 간선 없이 구조적으로만 보존된 선언(sealed 서브타입·도달 멤버의
      // 컨테이너)은 관측 참조가 없을 수 있다 — "내부 전용"이 아니라 미관측이므로
      // 좁히라는 권고가 되면 안 된다(exhaustive switch·외부 멤버 접근이 깨진다).
      if (result.isStructurallyRetained(id)) continue;
      final ownLibrary = id.substring(0, separator);
      final incoming = sourceLibraries[id] ?? const <String>[];
      if (incoming.any((library) => library != ownLibrary)) continue;
      findings.add(
        DeadFinding(
          id: id,
          kind: 'declaration',
          source: node.sourceUri ?? ownLibrary,
          line: node.line,
          column: node.column,
          reason: 'public but only referenced within its own library',
          retentionRootsChecked: const [],
          limitations: limitsFor(node.sourceUri ?? ownLibrary),
        ),
      );
    }
    findings.sort((a, b) => a.id.compareTo(b.id));
    return findings;
  }
}

/// 분석기가 쓰는 연산자 이름 중 문자를 포함하는 것들이다(나머지는 기호만으로
/// 이뤄져 정규식으로 잡는다).
const _operatorNames = {'unary-'};

/// 기호만으로 이뤄진 연산자 이름 패턴이다. 후보 선언마다 컴파일하지 않게
/// 상단에서 한 번 만든다(감사 P4의 layer_rules 패턴 캐시와 같은 부류).
final _operatorSymbolPattern = RegExp(r'^[+\-*/%<>=&|^~\[\]]+$');

bool _isTestSource(String? source, List<String> packageRoots) =>
    isTestSourceUri(source, packageRoots: packageRoots);

/// 보존 루트를 테스트 루트로 분류한다. reason과 source 접두어를 **양쪽** 요구한다.
///
/// `visibleForTesting` reason은 테스트 디렉터리 선언과 `@visibleForTesting`
/// 프로덕션 선언이 공유하므로 source 접두어로 가른다. 양쪽을 요구하면 인덱스의
/// 테스트 디렉터리 판정이 어긋나도 프로덕션 루트를
/// 오제거(거짓 양성)하지 않고 누락(안전) 쪽으로 편향된다.
bool _isTestRoot(
  RetentionReason reason,
  String? source,
  List<String> packageRoots,
) =>
    reason == RetentionReason.visibleForTesting &&
    _isTestSource(source, packageRoots);

/// 소스 한계는 관측된 파일에만 붙이고 전역 한계는 모든 finding에 보존한다.
///
/// limitation 목록을 한 번만 분류해 둔다. source마다 전체 목록을 다시 훑으면
/// source 수 × limitation 수가 되고, `source-*` 한계는 파일 수에 비례해 결국
/// 파일 수의 제곱이 된다. 패키지 한계(`public-libraries:`처럼 패키지에 매인
/// 문장)는 source가 속한 패키지의 목록에 든 것만 붙인다. 전역으로 두면
/// `--workspace`에서 모든 finding이 모든 멤버의 문장을 실어 출력이 멤버 수 ×
/// finding 수로 커진다.
final class _SourceLimitations {
  /// [limitations]를 전역 한계, 마지막 `': '` 뒤 꼬리별 소스 한계, [packages]에
  /// 든 패키지 한계로 나눈다. 패키지 한계는 [limitations]에 있는 문장만 쓴다.
  _SourceLimitations(
    List<String> limitations,
    Map<String, List<String>> packages,
  ) {
    final listed = limitations.toSet();
    final scoped = <String>{};
    for (final MapEntry(key: path, value: lines) in packages.entries) {
      // 문장이 없는 멤버도 접두를 둔다. 그 멤버의 finding이 스캔 루트 패키지의
      // 문장을 받지 않게 한다.
      if (path.isNotEmpty) _memberPrefixes.add('project:$path/');
      final present = [
        for (final line in lines)
          if (listed.contains(line)) line,
      ];
      if (present.isEmpty) continue;
      _byPackage[path] = present;
      scoped.addAll(present);
    }
    // 긴 접두 먼저 — 중첩 멤버(pkgs/a 안의 pkgs/a/sub)의 source는 안쪽 멤버다.
    _memberPrefixes.sort((a, b) => b.length.compareTo(a.length));
    for (final item in limitations) {
      if (scoped.contains(item)) continue;
      if (!item.startsWith('source-')) {
        _global.add(item);
        continue;
      }
      // `': '`가 없는 소스 한계는 어떤 source로도 끝나지 않는다.
      final separator = item.lastIndexOf(': ');
      if (separator < 0) continue;
      (_byTail[item.substring(separator + 2)] ??= <String>[]).add(item);
    }
  }

  /// `source-`로 시작하지 않고 패키지 한계도 아니어서 모든 finding에 붙는 한계다.
  final _global = <String>[];

  /// 소스 한계를 마지막 `': '` 뒤 꼬리로 묶은 후보다.
  final _byTail = <String, List<String>>{};

  /// 패키지 경로('' = 스캔 루트 패키지) → 그 패키지 한계다.
  final _byPackage = <String, List<String>>{};

  /// [packages]에 든 멤버의 source 접두(`project:pkgs/a/`)다. 긴 것 먼저다.
  final _memberPrefixes = <String>[];

  /// [source]에 붙는 한계를 중복 없이 정렬해 돌려준다.
  ///
  /// `item.endsWith(': $source')`이면 item의 마지막 `': '` 뒤 꼬리는 [source]의
  /// 마지막 `': '` 뒤 꼬리(없으면 [source] 전체)와 같다. 그래서 그 꼬리의 후보만
  /// 같은 술어로 거른다. source에 `': '`가 없는 보통 경로는 후보가 모두 맞는다.
  /// 패키지 한계는 [source]가 든 가장 안쪽 멤버의 목록이고, 어느 멤버에도 들지
  /// 않는 source(`project:`가 아닌 source 포함)는 스캔 루트 패키지('')의 목록이다.
  List<String> forSource(String source) {
    final separator = source.lastIndexOf(': ');
    final tail = separator < 0 ? source : source.substring(separator + 2);
    final suffix = ': $source';
    final member = _memberPrefixes.where(source.startsWith).firstOrNull;
    final package = member == null
        ? ''
        : member.substring('project:'.length, member.length - 1);
    return {
      ..._global,
      for (final item in _byTail[tail] ?? const <String>[])
        if (item.endsWith(suffix)) item,
      ...?_byPackage[package],
    }.toList()..sort();
  }
}

/// [id]가 라이브러리 정점 ID 모양인지 본다(`::`가 없는 `package:`·`project:` ID).
///
/// 파일 도달성의 시드·파일 finding 후보와 같은 기준이다.
bool _isLibraryId(String id) =>
    !id.contains('::') &&
    (id.startsWith('package:') || id.startsWith('project:'));

/// [id]가 보존 루트인 라이브러리(대표 라이브러리)인지 본다.
///
/// 선언 도달 순회는 이 정점의 간선을 펼치지 않는다. 그 import·export는 파일
/// 도달성의 라이브러리 순회가 실제 간선과 함께 따라간다.
bool _isLibraryRoot(String id, Map<String, RetentionReason> roots) =>
    _isLibraryId(id) && roots.containsKey(id);

/// sourceUri가 없는 라이브러리 정점 [id]의 소스 경로다(`project:` 접두).
///
/// `package:<name>/<path>`는 스캔 루트 패키지의 `lib/<path>`로 본다. 색인은
/// 라이브러리 파일이 스캔 루트 안에 있으면 정점에 sourceUri를 싣는다(워크스페이스
/// 멤버의 `pkgs/a/lib/x.dart`도 그 경로다). 이 함수는 sourceUri가 없는 정점(손으로
/// 만든 그래프 등)의 대체 경로다.
String _librarySource(String id) {
  final uri = Uri.parse(id);
  // package:<name>/<path>는 패키지명 세그먼트를 건너뛰고 lib/ 아래로 매핑하지만,
  // project:는 이미 프로젝트 상대 경로다 — 첫 세그먼트를 패키지명으로 깎으면
  // test/가 lib/로 손상된다.
  final String encoded;
  final String prefix;
  if (uri.scheme == 'package') {
    final separator = uri.path.indexOf('/');
    encoded = separator < 0 ? uri.path : uri.path.substring(separator + 1);
    prefix = 'project:lib/';
  } else {
    encoded = uri.path;
    prefix = 'project:';
  }
  // Uri.path는 퍼센트 인코딩을 유지한다(%20 등). analyzer가 실제 파일 경로에서 만든
  // source 한계 ID는 디코딩된 경로를 쓰므로, 같은 모양으로 디코딩해야
  // _SourceLimitations의 endsWith 매칭이 성립해 그 파일의 한계가 finding에서
  // 조용히 사라지지 않는다.
  return '$prefix${Uri.decodeComponent(encoded)}';
}

final class _PathStep {
  const _PathStep(this.previous, this.edge);

  final String? previous;
  final GraphEdge? edge;
}

/// [ReachabilityAnalyzer.analyze]의 구조적 보존을 고정점까지 계산한다.
///
/// 살아 있는 선언은 루트에서 사용 간선으로 도달한 선언, 그 점 접두 컨테이너,
/// 살아 있는 enum의 상수, 살아 있는 sealed 타입의 직접 서브타입(서브타입이 다시
/// sealed면 전이), 그리고 이들에서 다시 사용 간선으로 닿은 선언이다.
/// 구조적으로만 살아난 선언도 자기 사용 간선을 따라가야 한다 — enum 상수의 인자
/// (`dev(_devUrl)`)는 그 상수 정점이 소유하므로, 상수만 보존하고 간선을 멈추면
/// 인자로만 쓰는 선언이 미도달로 보고된다. `.values`·switch·직렬화는 상수를 직접
/// 참조하지 않고, sealed 서브타입은 exhaustive 매칭처럼 참조 없이 디스패치된다.
/// `_enableReachedOverrideRoots`가 같은 정의를 따른다.
final class _StructuralRetention {
  _StructuralRetention(
    this._graph,
    this._nodeIds,
    this._outgoing,
    this._rootPaths,
  );

  final GraphSnapshot _graph;
  final Set<String> _nodeIds;
  final Map<String, List<GraphEdge>> _outgoing;
  final Map<String, _PathStep> _rootPaths;

  /// 살아 있는 선언의 컨테이너다.
  final Set<String> containers = {};

  /// 살아 있는 enum의 상수다.
  final Set<String> enumConstants = {};

  /// 살아 있는 sealed 상위로 보존된 서브타입 → 그 상위(사전순 최소)다.
  final Map<String, String> sealedSubtypeParents = {};

  /// 구조적 보존 선언에서 사용 간선으로 처음 닿은 한 걸음이다.
  final Map<String, _PathStep> paths = {};

  /// 루트 경로 없이 살아난 선언 → 그것을 처음 살린 선언이다.
  final Map<String, String> causes = {};

  final Set<String> _alive = {};
  final Queue<String> _queue = Queue();

  /// 구조 규칙의 닫힘이 끝난 뒤 사용 간선을 따라갈 구조적 보존 선언이다.
  final Queue<String> _pendingFollow = Queue();

  /// 루트 도달 선언에서 시작해 살아 있는 집합이 늘지 않을 때까지 넓힌다.
  ///
  /// 간선 따라가기는 구조 규칙(컨테이너·enum 상수·sealed 서브타입)의 닫힘이
  /// 끝난 뒤로 미룬다. 먼저 따라가면 아직 처리되지 않은 enum이 곧 보존할 상수가
  /// 다른 선언에서 시작하는 구조 경로로 기록되어, 기존 보존 설명이 바뀐다.
  void run() {
    final constantsByEnum = _enumConstantsByContainer();
    final subtypesByParent = _subtypesByParent();
    final sealed = {
      for (final node in _graph.nodes)
        if (node.isSealed) node.id,
    };
    _rootPaths.keys.forEach(_live);
    while (_queue.isNotEmpty || _pendingFollow.isNotEmpty) {
      if (_queue.isEmpty) {
        _follow(_pendingFollow.removeFirst());
        continue;
      }
      final id = _queue.removeFirst();
      visitMemberContainers(id, _nodeIds, (container) {
        if (containers.add(container)) _live(container, id);
        return true;
      });
      for (final constant in constantsByEnum[id] ?? const <String>[]) {
        if (enumConstants.add(constant)) _live(constant, id);
      }
      if (sealed.contains(id)) _retainSubtypes(id, subtypesByParent[id]);
      // 루트 도달 선언의 간선은 루트 BFS가 이미 따라갔다.
      if (!_rootPaths.containsKey(id)) _pendingFollow.add(id);
    }
  }

  void _live(String id, [String? cause]) {
    if (!_alive.add(id)) return;
    if (cause != null) causes[id] = cause;
    _queue.add(id);
  }

  void _retainSubtypes(String parent, List<String>? subtypes) {
    for (final subtype in subtypes ?? const <String>[]) {
      final current = sealedSubtypeParents[subtype];
      if (current == null || parent.compareTo(current) < 0) {
        sealedSubtypeParents[subtype] = parent;
      }
      _live(subtype, parent);
    }
  }

  /// 구조적으로 살아 있는 [source]의 사용 간선을 따라간다. 이미 살아 있는 대상에는
  /// 걸음을 새로 기록하지 않는다 — 기존 구조적 보존 선언의 설명이 바뀌지 않는다.
  void _follow(String source) {
    for (final edge in _outgoing[source] ?? const <GraphEdge>[]) {
      final target = edge.targetId;
      if (_alive.contains(target)) continue;
      paths[target] = _PathStep(source, edge);
      _live(target, source);
    }
  }

  /// enum 컨테이너 ID → 상수 ID다. 컨테이너는 마지막 점 앞 전체다.
  Map<String, List<String>> _enumConstantsByContainer() {
    final constants = <String, List<String>>{};
    for (final node in _graph.nodes) {
      if (!node.isEnumConstant) continue;
      final separator = node.id.lastIndexOf('.');
      if (separator < 0) continue;
      constants
          .putIfAbsent(node.id.substring(0, separator), () => [])
          .add(node.id);
    }
    return constants;
  }

  /// 상위 타입 ID → 상속·구현·mixin으로 그것을 잇는 선언 ID다. 큐 항목마다 간선
  /// 전체를 다시 훑으면 O(도달 sealed 수 × 간선 수)가 되므로 한 번만 모은다.
  Map<String, List<String>> _subtypesByParent() {
    final subtypes = <String, List<String>>{};
    for (final edge in _graph.edges) {
      switch (edge.kind) {
        case EdgeKind.inheritance || EdgeKind.implements || EdgeKind.mixin:
          if (edge.sourceId != edge.targetId && edge.sourceId.contains('::')) {
            subtypes.putIfAbsent(edge.targetId, () => []).add(edge.sourceId);
          }
        default:
      }
    }
    return subtypes;
  }
}

const _maximumReportedRetentionRoots = 20;

Map<String, Object> _retentionEvidence(List<String> roots) {
  if (roots.length <= _maximumReportedRetentionRoots) {
    return {'retentionRootsChecked': roots};
  }
  return {
    'retentionRootCount': roots.length,
    'retentionRootsChecked': roots
        .take(_maximumReportedRetentionRoots)
        .toList(growable: false),
    'retentionRootsTruncated': true,
  };
}
