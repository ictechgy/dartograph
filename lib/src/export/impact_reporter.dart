import 'dart:convert';
import 'report_escapes.dart';

import '../analysis/impact_analyzer.dart';
import '../core/graph_node.dart';

/// `impact`가 지원하는 출력 형식이다.
enum ImpactFormat {
  /// 사람이 읽고 IDE가 경로를 클릭할 수 있는 텍스트다.
  text,

  /// 자동화 소비자를 위한 결정적 JSON이다.
  json,

  /// 사람과 AI가 모두 읽는 Markdown 리포트다.
  markdown,

  /// GitHub Actions workflow command다.
  githubActions,

  /// 정적 분석 도구 교환 형식 SARIF 2.1.0이다.
  sarif,

  /// 영향받는 테스트 라이브러리 경로를 한 줄에 하나씩 낸다.
  ///
  /// `dart test`의 인자로 곧바로 쓰는 소비 형식이다. `--limit`은 `impacted`
  /// 목록만 좁히고 이 목록은 항상 전체 테스트를 싣는다. 영향받는 테스트가
  /// 없으면 빈 출력이다 — 인자 없는 `dart test`는 전체를 실행하므로 소비자는
  /// 빈 출력을 걸러야 한다(GNU `xargs -r`, 또는 macOS/BSD `xargs`는 빈 입력을
  /// 건너뛴다).
  testList,

  /// 에이전트 문맥을 아끼는 심볼당 한 줄 요약이다.
  ///
  /// 영향 심볼을 기본 [defaultAgentMaxLines]줄까지만 싣고 생략한 수를 밝힌다.
  /// limitations는 개수만 싣는다. 전체 근거는 [json]이 낸다.
  agent,
}

/// [ImpactFormat.agent]가 싣는 영향 심볼 줄의 기본 상한이다(`--limit`이 바꾼다).
const defaultAgentMaxLines = 20;

/// [ImpactFormat.agent]의 소스 미리보기 글자 수 상한이다.
const _maxPreviewCharacters = 72;

/// 프로젝트 상대 경로와 1부터 시작하는 줄의 소스 한 줄이다. 읽을 수 없으면 null.
typedef SourceLineReader = String? Function(String path, int line);

/// 영향 사전 점검 결과를 형식별로 손실 없이 직렬화한다.
///
/// 동적 값(text·markdown·github-actions)에는 dead와 같은 제어문자 정책을
/// 적용한다: C0·DEL은 가시 이스케이프로, GitHub property는 퍼센트 인코딩으로
/// 바꿔 진단줄 위조·ANSI 주입·러너 로그 오염을 막는다. Markdown은 ID·경로를
/// [ReportEscapes.mdCode] span에, 그 밖의 문구를 [ReportEscapes.mdText]로 넣어
/// 링크·HTML·멘션 주입도 막는다. 정상 입력은 바이트 불변이다.
abstract final class ImpactReporter {
  /// [format]에 맞춰 [report]를 렌더링한다.
  ///
  /// [seed]·[agentMaxLines]·[sourceLine]은 [ImpactFormat.agent]만 쓴다. [seed]는
  /// [explainId]의 그래프 정점이고(미발견이면 null), 상한 밖 항목을 셀 수 있게
  /// [report]는 `limit` 없이 계산한 것이어야 한다.
  static String render(
    ImpactFormat format,
    ImpactReport report, {
    Iterable<String> limitations = const [],
    String? explainId,
    bool? known,
    Map<String, Object?> input = const {},
    GraphNode? seed,
    int agentMaxLines = defaultAgentMaxLines,
    SourceLineReader? sourceLine,
  }) {
    final limits = {
      ...limitations,
      'static-candidates-only: empty results do not prove safety; related tests are review candidates, not failure predictions or permission to skip tests',
      'call-site-location: line and column identify the caller declaration, not a call expression',
      if (report.changedSources.isNotEmpty)
        'file-wide-seeds: every declaration in a changed source is selected; changed lines are not isolated',
      if (report.depthLimited)
        'impact-depth-truncated: unvisited dependents remain beyond the requested depth',
      // json은 input을 필드로 싣고, agent는 json에서 볼 수 있는 한계만 센다.
      if (input.isNotEmpty &&
          format != ImpactFormat.json &&
          format != ImpactFormat.agent)
        'input-provenance: ${jsonEncode(input)}',
    }.toList()..sort();
    return switch (format) {
      ImpactFormat.text => _text(report, limits),
      ImpactFormat.json => _json(
        report,
        limits,
        explainId: explainId,
        known: known,
        input: input,
      ),
      ImpactFormat.markdown => _markdown(report, limits),
      ImpactFormat.githubActions => _githubActions(report, limits),
      ImpactFormat.sarif => _sarif(report, limits),
      ImpactFormat.testList => _testList(report),
      ImpactFormat.agent => _agent(
        report,
        limits.length,
        symbolId: explainId,
        seed: seed,
        maxLines: agentMaxLines,
        sourceLine: sourceLine,
      ),
    };
  }

  /// 심볼당 한 줄로 줄인 에이전트용 요약이다.
  static String _agent(
    ImpactReport report,
    int limitationCount, {
    required String? symbolId,
    required GraphNode? seed,
    required int maxLines,
    required SourceLineReader? sourceLine,
  }) {
    // impacted는 (깊이, ID) 순이라 마지막 항목이 가장 깊다.
    final maxDepth = report.impacted.isEmpty ? 0 : report.impacted.last.depth;
    final output = StringBuffer()
      ..writeln(
        '[IMPACT] ${_agentRoots(report, symbolId, seed)} '
        '| reached:${report.coverage.transitivelyImpacted} | depth:$maxDepth'
        '${report.depthLimited ? ' | truncated:depth' : ''}',
      );
    final shown = report.impacted.take(maxLines).toList();
    for (final item in shown) {
      // 구현→계약 투영을 거친 경로는 동적 디스패치 후보일 뿐이다
      // (language-traversal의 evidence와 같은 이름).
      final evidence = item.pathEvidence.isEmpty ? 'direct' : 'candidate';
      output.writeln(
        '  d${item.depth} ${_agentLocation(item.id, item.source, item.line)} '
        '${_agentName(item.id)} [$evidence]${_agentPreview(item, sourceLine)}',
      );
    }
    final omitted = report.coverage.transitivelyImpacted - shown.length;
    if (omitted > 0) {
      output.writeln(
        '  ... +$omitted more (re-run with --format json for full list)',
      );
    }
    // 그래프에 없는 요청은 "영향 0개"와 구분한다.
    final notFound = [
      ...report.missingSymbols,
      ...report.unattributedSources.map(ReportEscapes.sourcePath),
    ];
    if (notFound.isNotEmpty) {
      output.writeln('not-found: ${_agentList(notFound, 5)}');
    }
    if (limitationCount > 0) {
      output.writeln(
        'unknown: $limitationCount repo-wide limitation(s) '
        '(see --format json)',
      );
    }
    return output.toString();
  }

  /// 요약 첫 줄의 씨앗이다. 파일 씨앗은 선언을 모두 고르므로 파일 이름으로 적는다.
  static String _agentRoots(
    ImpactReport report,
    String? symbolId,
    GraphNode? seed,
  ) {
    if (symbolId != null) {
      if (seed == null) {
        return '${ReportEscapes.escapeText(symbolId)} (not-found)';
      }
      final source = seed.sourceUri;
      final path = source == null ? null : ReportEscapes.sourcePath(source);
      return '${_agentName(symbolId)} '
          '(${_agentLocation(symbolId, path, seed.line)})';
    }
    if (report.changedSources.isEmpty) return '(no changed sources)';
    return _agentList([
      for (final source in report.changedSources)
        report.unattributedSources.contains(source)
            ? '${ReportEscapes.sourcePath(source)} (not-found)'
            : '${source.split('/').last} (${ReportEscapes.sourcePath(source)}:1)',
    ], 2);
  }

  /// 앞 [max]개와 나머지 수다.
  static String _agentList(List<String> values, int max) {
    final head = values.take(max).map(ReportEscapes.escapeText).join(', ');
    return values.length > max ? '$head +${values.length - max}' : head;
  }

  /// text 형식과 같이 줄을 모르면 1로 적고, 소스를 모르면 ID를 적는다.
  static String _agentLocation(String id, String? path, int? line) =>
      path == null
      ? ReportEscapes.escapeText(id)
      : '${ReportEscapes.escapeText(path)}:${line ?? 1}';

  /// 라이브러리를 뺀 선언 이름이다. 라이브러리 정점은 파일 이름이다.
  static String _agentName(String id) {
    final separator = id.indexOf('::');
    return ReportEscapes.escapeText(
      separator < 0 ? id.split('/').last : id.substring(separator + 2),
    );
  }

  /// 위치 줄의 미리보기다(문서 주석이 있는 선언은 주석 첫 줄이다). 줄을 모르거나
  /// 읽을 수 없으면 비운다.
  static String _agentPreview(ImpactedSymbol item, SourceLineReader? read) {
    final source = item.source;
    final line = item.line;
    if (read == null || source == null || line == null) return '';
    final text = ReportEscapes.escapeText((read(source, line) ?? '').trim());
    if (text.isEmpty) return '';
    // rune 단위로 잘라 서러게이트 쌍을 가르지 않는다.
    return ' | ${String.fromCharCodes(text.runes.take(_maxPreviewCharacters))}';
  }

  /// 테스트 라이브러리 경로를 한 줄에 하나씩 낸다.
  ///
  /// 소비자가 `dart test` 인자로 그대로 넘기는 형식이라 추가 장식·헤더·
  /// limitations를 싣지 않는다. 경로만 경로 순으로 정렬해 결정적이다.
  static String _testList(ImpactReport report) {
    final paths = <String>{
      for (final test in report.tests) ?_testPath(test),
    }.toList()..sort();
    return paths.isEmpty ? '' : '${paths.join('\n')}\n';
  }

  /// 테스트 라이브러리의 `dart test` 인자용 프로젝트 상대 경로다.
  ///
  /// `dart test` 인자가 될 수 없는 토큰(비프로젝트 스킴 URI)이면 null이다.
  static String? _testPath(ImpactedTest test) {
    // 소스가 없는 테스트는 정점 ID가 `project:` URI라 그대로 인자가 되지
    // 못하므로 센티널을 벗긴다. ID의 `::symbol` 접미사도 경로가 아니므로
    // 함께 벗긴다 — `project:test/a_test.dart::main` → `test/a_test.dart`.
    var value = test.source ?? test.id;
    if (value.startsWith('project:')) {
      value = value.substring('project:'.length);
    }
    final separator = value.indexOf('::');
    if (separator != -1) value = value.substring(0, separator);
    // `package:`·`dart:` 등 남은 스킴은 파일시스템 경로가 아니라 `dart test`
    // 인자로 쓸 수 없으므로 출력에서 제외한다.
    if (RegExp(r'^[A-Za-z][A-Za-z0-9+.-]*:').hasMatch(value)) return null;
    return value;
  }

  /// 두 revision의 분리된 리포트와 MCP가 같은 JSON 계약을 사용한다.
  static Map<String, Object?> document(
    ImpactReport report,
    List<String> limits, {
    String? explainId,
    bool? known,
    Map<String, Object?> input = const {},
  }) => {
    'analysis': {
      'status': input['freshness'] == 'stale' ? 'stale' : 'incomplete',
      'mode': 'single-snapshot',
      'input': input.isEmpty
          ? {'origin': 'graph-snapshot', 'freshness': 'unknown'}
          : input,
      'limits': {
        'maxDepth': report.maxDepth,
        'outputLimit': report.outputLimit,
        'depthLimited': report.depthLimited,
        'omittedRows': report.truncatedImpacted,
      },
      'scope':
          'observed static usage edges with implementation-to-contract override projection',
      'unresolved':
          'dynamic dispatch, callbacks, configuration and external/runtime paths may be unobserved',
    },
    'callSites': report.callSites.map((item) => item.toJson()).toList(),
    'changed': {
      // 라이브러리 · 심별은 그래프 정점 ID 그대로다(sources만 프로젝트 상대 경로).
      'libraries': report.changedLibraries,
      'sources': report.changedSources.map(ReportEscapes.sourcePath).toList(),
      'symbols': report.changedSymbols,
      'unattributedSources': report.unattributedSources
          .map(ReportEscapes.sourcePath)
          .toList(),
    },
    'coverage': report.coverage.toJson(),
    'explain': ?(explainId == null ? null : 'impact'),
    'id': ?explainId,
    'impacted': report.impacted.map((item) => item.toJson()).toList(),
    'known': ?known,
    'limitations': limits,
    'missingSymbols': report.missingSymbols,
    'risk': report.risk.toJson(),
    'tests': report.tests.map((item) => item.toJson()).toList(),
    'truncated': report.truncatedImpacted,
    'traversalTruncated': report.depthLimited,
    'version': 1,
  };

  static String _json(
    ImpactReport report,
    List<String> limits, {
    String? explainId,
    bool? known,
    Map<String, Object?> input = const {},
  }) =>
      '${jsonEncode(document(report, limits, explainId: explainId, known: known, input: input))}\n';

  static String _text(ImpactReport report, List<String> limits) {
    final output = StringBuffer();
    output.writeln(
      'changed: ${report.changedSymbols.length} declaration(s), '
      '${report.changedLibraries.length} library(ies), '
      '${report.changedSources.length} source(s)',
    );
    output.writeln('risk: ${report.risk.level} (${report.risk.score}/100)');
    for (final factor in report.risk.factors) {
      output.writeln(
        '  factor ${factor.name} (weight ${factor.weight}): '
        '${ReportEscapes.escapeText(factor.detail)}',
      );
    }
    output.writeln(
      'impacted: ${report.coverage.transitivelyImpacted} symbol(s)',
    );
    for (final item in report.impacted) {
      final location = item.source == null
          ? ReportEscapes.escapeText(item.id)
          : '${ReportEscapes.escapeText(item.source!)}:${item.line ?? 1}:${item.column ?? 1}';
      output.writeln(
        '  $location: ${item.kind} ${ReportEscapes.escapeText(item.id)} '
        '— depth ${item.depth}, risk ${item.riskLevel} (${item.riskScore})',
      );
      output.writeln(
        '    path: ${item.path.map(ReportEscapes.escapeText).join(' -> ')}',
      );
      for (final step in item.pathEvidence) {
        output.writeln(
          '    projection: ${ReportEscapes.escapeText(step['from']!)} -> ${ReportEscapes.escapeText(step['to']!)} (implementation-to-contract; not a call)',
        );
      }
    }
    if (report.truncatedImpacted > 0) {
      output.writeln(
        '  ${report.truncatedImpacted} more impacted symbol(s) omitted by --limit',
      );
    }
    output.writeln('tests: ${report.tests.length} related test library(ies)');
    for (final test in report.tests) {
      output.writeln(
        '  ${ReportEscapes.escapeText(test.source ?? test.id)}: depth ${test.depth}',
      );
      for (final step in test.pathEvidence) {
        output.writeln(
          '    projection: ${ReportEscapes.escapeText(step['from']!)} -> ${ReportEscapes.escapeText(step['to']!)} (implementation-to-contract; not a call)',
        );
      }
    }
    output.writeln('callSites: ${report.callSites.length}');
    for (final call in report.callSites) {
      final location = call.fromSource == null
          ? ReportEscapes.escapeText(call.fromId)
          : '${ReportEscapes.escapeText(call.fromSource!)}:${call.fromLine ?? 1}:${call.fromColumn ?? 1}';
      output.writeln(
        '  $location: ${ReportEscapes.escapeText(call.fromId)} -> '
        '${ReportEscapes.escapeText(call.toId)} (${ReportEscapes.escapeText(call.kind)})',
      );
    }
    if (report.missingSymbols.isNotEmpty) {
      output.writeln(
        'missing: ${report.missingSymbols.map(ReportEscapes.escapeText).join(', ')}',
      );
    }
    // --limit이 자르는 목록 길이가 아니라 전체 영향 수를 센다.
    output.writeln(
      'coverage: ${report.coverage.transitivelyImpacted} impacted '
      'symbol(s) would be missed by inspecting changed files only',
    );
    for (final limitation in limits) {
      output.writeln('limitation: ${ReportEscapes.escapeText(limitation)}');
    }
    return output.toString();
  }

  static String _markdown(ImpactReport report, List<String> limits) {
    final output = StringBuffer();
    output.writeln('# dartograph impact report');
    output.writeln();
    output.writeln('## Summary');
    output.writeln();
    output.writeln('| Metric | Value |');
    output.writeln('|---|---:|');
    output.writeln(
      '| Changed declarations | ${report.changedSymbols.length} |',
    );
    output.writeln('| Changed libraries | ${report.changedLibraries.length} |');
    output.writeln(
      '| Impacted symbols | ${report.coverage.transitivelyImpacted} |',
    );
    output.writeln('| Related test libraries | ${report.tests.length} |');
    output.writeln(
      '| Risk | ${report.risk.level} (${report.risk.score}/100) |',
    );
    output.writeln();
    output.writeln('## Risk factors');
    output.writeln();
    output.writeln('| Factor | Weight | Detail |');
    output.writeln('|---|---:|---|');
    for (final factor in report.risk.factors) {
      output.writeln(
        '| ${ReportEscapes.mdText(factor.name)} | ${factor.weight} | '
        '${ReportEscapes.mdText(factor.detail)} |',
      );
    }
    output.writeln();
    output.writeln('## Impacted symbols');
    output.writeln();
    if (report.impacted.isEmpty) {
      output.writeln('_No dependent symbol uses the changed set._');
    } else {
      output.writeln('| Symbol | Kind | Depth | Risk | Location |');
      output.writeln('|---|---|---:|---|---|');
      for (final item in report.impacted) {
        final location = item.source == null
            ? ''
            : ReportEscapes.mdCode('${item.source!}:${item.line ?? 1}');
        output.writeln(
          '| ${ReportEscapes.mdCode(item.id)} | ${item.kind} | ${item.depth} | '
          '${item.riskLevel} (${item.riskScore}) | $location |',
        );
        output.writeln(
          '| ↳ path |  |  |  | ${ReportEscapes.mdCode(item.path.join(' → '))} |',
        );
        for (final step in item.pathEvidence) {
          output.writeln(
            '| ↳ projection | | | | ${ReportEscapes.mdCode('${step['from']} → ${step['to']}')} (implementation-to-contract; not a call) |',
          );
        }
      }
    }
    if (report.truncatedImpacted > 0) {
      output.writeln();
      output.writeln(
        '_${report.truncatedImpacted} more impacted symbol(s) omitted by --limit._',
      );
    }
    output.writeln();
    output.writeln('## Related tests');
    output.writeln();
    if (report.tests.isEmpty) {
      output.writeln('_No test library depends on the changed set._');
    } else {
      for (final test in report.tests) {
        output.writeln(
          '- ${ReportEscapes.mdCode(test.source ?? test.id)} (depth ${test.depth})',
        );
        for (final step in test.pathEvidence) {
          output.writeln(
            '  - Projection: ${ReportEscapes.mdCode('${step['from']} → ${step['to']}')} (implementation-to-contract; not a call)',
          );
        }
      }
    }
    output.writeln();
    output.writeln('## Call sites into changed declarations');
    output.writeln();
    if (report.callSites.isEmpty) {
      output.writeln('_No external call site was observed._');
    } else {
      for (final call in report.callSites) {
        final location = call.fromSource == null
            ? ''
            : ' at ${ReportEscapes.mdCode('${call.fromSource!}:${call.fromLine ?? 1}:${call.fromColumn ?? 1}')}';
        output.writeln(
          '- ${ReportEscapes.mdCode(call.fromId)} → ${ReportEscapes.mdCode(call.toId)} '
          '(${ReportEscapes.mdText(call.kind)})$location',
        );
      }
    }
    output.writeln();
    output.writeln('## Precheck coverage');
    output.writeln();
    // --limit이 자르는 목록 길이가 아니라 전체 영향 수를 센다.
    output.writeln(
      '${report.coverage.transitivelyImpacted} impacted symbol(s) would '
      'be missed by inspecting changed files only.',
    );
    if (report.missingSymbols.isNotEmpty) {
      output.writeln();
      output.writeln(
        'Requested symbols absent from the graph: '
        '${report.missingSymbols.map(ReportEscapes.mdCode).join(', ')}',
      );
    }
    if (limits.isNotEmpty) {
      output.writeln();
      output.writeln('## Limitations');
      output.writeln();
      for (final limitation in limits) {
        output.writeln('- ${ReportEscapes.mdText(limitation)}');
      }
    }
    output.writeln();
    output.writeln(
      '_Impact is an observed dependency reachability, not a deletion verdict. '
      'Dynamic dispatch and unmatched string routes can limit the evidence._',
    );
    return output.toString();
  }

  static String _githubActions(ImpactReport report, List<String> limits) {
    final output = StringBuffer();
    if (report.risk.level == 'high') {
      output.writeln(
        '::warning title=dartograph impact::risk ${report.risk.level} '
        '(${report.risk.score}/100): '
        '${report.coverage.transitivelyImpacted} impacted symbol(s), '
        '${report.tests.length} related test(s)',
      );
    } else {
      output.writeln(
        '::notice title=dartograph impact::risk ${report.risk.level} '
        '(${report.risk.score}/100): '
        '${report.coverage.transitivelyImpacted} impacted symbol(s), '
        '${report.tests.length} related test(s)',
      );
    }
    for (final item in report.impacted) {
      final properties = <String>[];
      if (item.source != null) {
        properties.add(
          'file=${ReportEscapes.githubProperty(ReportEscapes.sourcePath(item.source!))}',
        );
      }
      if (item.line != null) {
        properties.add('line=${item.line}');
      }
      if (item.column != null) {
        properties.add('col=${item.column}');
      }
      final command = item.riskLevel == 'high' ? 'warning' : 'notice';
      final prefix = properties.isEmpty ? '' : '${properties.join(',')},';
      output.writeln(
        '::$command ${prefix}title=dartograph impact::'
        '${ReportEscapes.githubMessage('${item.kind} ${item.id} — depth ${item.depth}, '
        'risk ${item.riskLevel}')}',
      );
    }
    for (final limitation in limits) {
      output.writeln(
        '::notice title=dartograph limitation::${ReportEscapes.githubMessage(limitation)}',
      );
    }
    return output.toString();
  }

  static String _sarif(ImpactReport report, List<String> limits) {
    final results = <Map<String, Object>>[
      // GitHub code scanning은 모든 result에 물리 위치를 요구한다. 프로젝트
      // 상대 소스가 없는 피영향 심볼은 id가 package: URI라 물리 경로를 발명할
      // 수 없으므로 SARIF에서 제외하고 그 수를 invocation에 남긴다(다른 형식에는
      // 그대로 들어간다).
      for (final item in report.impacted)
        if (item.source != null)
          {
            'level': item.riskLevel == 'high' ? 'warning' : 'note',
            'locations': [
              {
                'physicalLocation': {
                  'artifactLocation': {
                    'uri': ReportEscapes.sarifUri('project:${item.source!}'),
                  },
                  if (item.line != null)
                    'region': {
                      'startColumn': item.column ?? 1,
                      'startLine': item.line!,
                    },
                },
              },
            ],
            'message': {
              'text':
                  '${item.kind} ${item.id} is ${item.depth} usage edge(s) '
                  'from the changed set (risk ${item.riskLevel})',
            },
            'properties': {
              'depth': item.depth,
              'id': item.id,
              'kind': item.kind,
              'path': item.path,
              'riskScore': item.riskScore,
            },
            'ruleId': 'impact-${item.kind}',
          },
    ];
    final withoutLocation = report.impacted
        .where((item) => item.source == null)
        .length;
    return '${jsonEncode({
      r'$schema': 'https://json.schemastore.org/sarif-2.1.0.json',
      'runs': [
        {
          'invocations': [
            {
              'executionSuccessful': true,
              'properties': {'coverage': report.coverage.toJson(), 'limitations': limits, 'resultsWithoutLocation': withoutLocation, 'risk': report.risk.toJson()},
            },
          ],
          'results': results,
          'tool': {
            'driver': {
              'name': 'dartograph',
              'rules': [
                {'id': 'impact-declaration'},
                {'id': 'impact-file'},
              ],
            },
          },
        },
      ],
      'version': '2.1.0',
    })}\n';
  }
}
