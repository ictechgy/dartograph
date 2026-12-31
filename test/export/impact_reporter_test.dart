import 'package:dartograph/src/analysis/impact_analyzer.dart';
import 'package:dartograph/src/core/code_graph.dart';
import 'package:dartograph/src/core/graph_edge.dart';
import 'package:dartograph/src/core/graph_node.dart';
import 'package:dartograph/src/export/impact_reporter.dart';
import 'package:test/test.dart';

const _target = 'project:lib/target.dart::run';

GraphNode _node(String id, String path, int line) =>
    GraphNode(id: id, sourceUri: 'project:$path', line: line, column: 1);

/// [callers]개의 선언이 `run`을 직접 부르는 그래프다.
CodeGraph _callers(int callers) {
  final graph = CodeGraph()..addNode(_node(_target, 'lib/target.dart', 5));
  for (var index = 0; index < callers; index++) {
    final name = 'c${'$index'.padLeft(2, '0')}';
    graph
      ..addNode(_node('project:lib/$name.dart::$name', 'lib/$name.dart', 10))
      ..addEdge(
        GraphEdge(
          sourceId: 'project:lib/$name.dart::$name',
          targetId: _target,
          kind: EdgeKind.call,
        ),
      );
  }
  return graph;
}

List<String> _render(
  CodeGraph graph, {
  String symbol = _target,
  int? maxDepth,
  int maxLines = defaultAgentMaxLines,
  SourceLineReader? sourceLine,
}) {
  final snapshot = graph.snapshot();
  final output = ImpactReporter.render(
    ImpactFormat.agent,
    ImpactAnalysis.analyze(
      snapshot,
      changedSymbols: [symbol],
      maxDepth: maxDepth,
    ),
    limitations: const ['gap: one'],
    explainId: symbol,
    input: const {'origin': 'symbol'},
    seed: snapshot.nodes.where((node) => node.id == symbol).firstOrNull,
    agentMaxLines: maxLines,
    sourceLine: sourceLine,
  );
  expect(output, endsWith('\n'));
  return output.substring(0, output.length - 1).split('\n');
}

void main() {
  test('agent renders one line per symbol and folds limitations', () {
    expect(
      _render(
        _callers(2),
        sourceLine: (path, line) => path == 'lib/c00.dart' && line == 10
            ? '  void c00() => run();  '
            : null,
      ),
      [
        '[IMPACT] run (lib/target.dart:5) | reached:2 | depth:1',
        '  d1 lib/c00.dart:10 c00 [direct] | void c00() => run();',
        '  d1 lib/c01.dart:10 c01 [direct]',
        // 준 한계 하나와 리포터가 늘 붙이는 둘이다. json이 싣지 않는
        // input-provenance는 세지 않는다.
        'unknown: 3 repo-wide limitation(s) (see --format json)',
      ],
    );
  });

  test('agent stops at 20 symbol lines and counts the rest', () {
    const more = 'more (re-run with --format json for full list)';
    final exact = _render(_callers(20));
    expect(exact.where((line) => line.startsWith('  d1 ')), hasLength(20));
    expect(exact.where((line) => line.contains(more)), isEmpty);

    final over = _render(_callers(23));
    expect(over.first, contains('| reached:23 |'));
    expect(over.where((line) => line.startsWith('  d1 ')), hasLength(20));
    expect(over, contains('  ... +3 $more'));
    expect(_render(_callers(23), maxLines: 5), contains('  ... +18 $more'));
  });

  test('agent marks override projections as candidate evidence', () {
    const contract = 'project:lib/base.dart::Base.go';
    const impl = 'project:lib/impl.dart::Impl.go';
    const caller = 'project:lib/use.dart::use';
    final graph = CodeGraph()
      ..addNode(_node(contract, 'lib/base.dart', 2))
      ..addNode(_node(impl, 'lib/impl.dart', 3))
      ..addNode(_node(caller, 'lib/use.dart', 4))
      ..addEdge(
        const GraphEdge(
          sourceId: impl,
          targetId: contract,
          kind: EdgeKind.override,
        ),
      )
      ..addEdge(
        const GraphEdge(
          sourceId: caller,
          targetId: contract,
          kind: EdgeKind.call,
        ),
      );

    expect(_render(graph, symbol: impl).take(3), [
      '[IMPACT] Impl.go (lib/impl.dart:3) | reached:2 | depth:2',
      '  d1 lib/base.dart:2 Base.go [candidate]',
      '  d2 lib/use.dart:4 use [candidate]',
    ]);
    expect(_render(graph, symbol: contract).skip(1).take(2), [
      '  d1 lib/impl.dart:3 Impl.go [direct]',
      '  d1 lib/use.dart:4 use [direct]',
    ]);
    expect(
      _render(graph, symbol: impl, maxDepth: 1).first,
      '[IMPACT] Impl.go (lib/impl.dart:3) | reached:1 | depth:1 '
      '| truncated:depth',
    );
  });

  test('agent previews stay on one line within 72 characters', () {
    String preview(String source) => _render(
      _callers(1),
      sourceLine: (_, _) => source,
    )[1].split('[direct] | ').last;

    expect(preview('x' * 72), 'x' * 72);
    expect(preview('x' * 73), 'x' * 72);
    // 서러게이트 쌍은 가르지 않고, 제어문자는 가시 이스케이프로 바꾼다.
    expect(preview('${'x' * 71}😀y'), '${'x' * 71}😀');
    expect(preview('a\u001b[31m\u2028b'), r'a\x1b[31m\u{2028}b');
  });
}
