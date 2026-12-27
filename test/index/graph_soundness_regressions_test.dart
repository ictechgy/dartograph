import 'dart:io';

import 'package:dartograph/dartograph.dart';
import 'package:dartograph/src/analysis/reachability_analyzer.dart';
import 'package:dartograph/src/index/analyzer_graph_index.dart';
import 'package:test/test.dart';

/// 실제로 실행되거나 소비자가 닿는 선언이 한계 없이 미도달로 보고되던 회귀를
/// 실제 analyzer로 고정한다. 기대값은 아래 Dart 소스를 손으로 읽어 옮긴 것이다 —
/// 제품 helper로 정답을 계산하지 않는다.
const _files = {
  'pubspec.yaml': 'name: demo\nenvironment:\n  sdk: ^3.11.0\n',
  'dartograph.yaml': 'retained_names:\n  - keep\n',
  // 대표 라이브러리: export와 명시적 최상위 setter.
  'lib/demo.dart': '''
export 'src/pub.dart'
    show Public, make, Handler, PublicModel, Factory, Maker, SelfFactory;

set value(int n) {
  _notify();
}

void _notify() {}

void keep() {}

void other() {}
''',
  'lib/src/pub.dart': '''
class Base {
  void helper() {}
  int field = 0;
  void _hidden() {}
}

class Public extends Base {}

class Result {
  void consume() {}
}

Result make() => Result();

class HandlerImpl {
  void run() {}
}

typedef Handler = HandlerImpl;

class Model {}

typedef PublicModel = List<Model>;

class NotExported {
  void never() {}
}

// 소비자는 상한 타입을 import하지 않고도 `f().run()`을 부른다.
class BoundModel {
  void run() {}
}

typedef Factory<T extends BoundModel> = T Function();

class GenericBound {
  void go() {}
}

typedef Maker = R Function<R extends GenericBound>();

// 자기 자신을 가리키는 상한에서도 폐쇄가 끝난다.
class Self<T extends Self<T>> {
  void same() {}
}

typedef SelfFactory<T extends Self<T>> = T Function();
''',
  'lib/src/contracts.dart': '''
abstract class Contract {
  void perform();
  int get level;
}

class BaseImpl {
  void perform() {}
  int get level => 1;
  void unrelated() {}
}

class Both extends BaseImpl implements Contract {}

abstract class Greeter {
  String greet();
}

mixin GreetMixin {
  String greet() => 'hi';
}

class Person with GreetMixin implements Greeter {}

abstract interface class I<T> {
  void send(T x);
}

mixin M {
  void send(int x) {
    helper();
  }
}

class C with M implements I<int> {}

void helper() {}

abstract class Tagged {
  set tag(String v);
}

class TagBase {
  set tag(String v) {}
}

class TagBoth extends TagBase implements Tagged {}

// SDK 인터페이스의 계약을 상위 클래스의 구현으로 만족한다.
class CompareBase {
  int compareTo(Object other) => 0;
  void idle() {}
}

class CompareChild extends CompareBase implements Comparable<Object> {}

// 대조군: 계약과 묶이지 않은 동명 메서드는 계속 미도달이다.
class Loose {
  void perform() {}
}
''',
  'lib/src/usage.dart': '''
class Model2 {}

class Aux<T> {}

Aux<Model2>? a, b;

class Inner {}

class Box<T> {}

typedef Models = Box<Inner>;

class ShorthandModel {
  ShorthandModel();
  ShorthandModel.fromCode(int code);
  static ShorthandModel makeViaStatic() => ShorthandModel();
  static final ShorthandModel shared = ShorthandModel();
}

int consumeModel(ShorthandModel model) => 1;

void useHost(ShorthandModel model) {}

int _backing = 0;

void setterSideEffect(int v) {
  _backing = v;
}

set explicitForInSetter(int v) {
  setterSideEffect(v);
}

int readBacking() => _backing;

class Ver {
  const Ver(this.n);
  final int n;
  bool operator >(Ver o) => n > o.n;
  bool operator <(Ver o) => n < o.n;
}
''',
  'lib/src/dyn.dart': '''
class Bag {
  int weight = 1;
  Bag operator +(int o) => this;
  int operator [](int i) => i;
  set tag(String v) {}
}

class Callee {
  void call() {}
}

void readProperty(dynamic d) => print(d.weight);
''',
  'lib/src/dyn_write.dart': '''
void writeProperty(dynamic d) {
  d.tag = 'x';
}
''',
  'lib/src/dyn_index.dart': 'void index(dynamic d) => print(d[0]);\n',
  'lib/src/dyn_operator.dart': 'void operate(dynamic d) => print(d + 1);\n',
  'lib/src/dyn_call.dart': '''
void invoke(dynamic f) {
  f();
}
''',
  'lib/src/dyn_compound.dart': '''
void bump(dynamic d) {
  d += 1;
}
''',
  'lib/src/dyn_chain.dart':
      'void chain(List<dynamic> l) => print(l.first.weight);\n',
  // 대조군: dynamic이어도 Object 멤버와 정적으로 해석되는 접근은 세지 않는다.
  'lib/src/dyn_none.dart': '''
void plain(dynamic d, List<int> l) {
  print(d.hashCode);
  print(d == 1);
  print(l[0] + l.length);
  print(d.toString());
  var count = 0;
  count += l.length;
  d ??= count;
  d = 2;
}
''',
  'bin/main.dart': '''
import '../lib/src/contracts.dart';
import '../lib/src/usage.dart';

void main() {
  final Contract c = Both();
  c.perform();
  print(c.level);
  final Greeter g = Person();
  print(g.greet());
  final I<int> x = C();
  x.send(1);
  final Tagged t = TagBoth();
  t.tag = 'x';
  print(Loose());
  final Comparable<Object> ordered = CompareChild();
  print(ordered.compareTo(1));
  print(b);
  print(Models());
  final got = consumeModel(.fromCode(41));
  useHost(.makeViaStatic());
  final ShorthandModel shared = .shared;
  print(shared);
  for (explicitForInSetter in [got, 2]) {}
  if (readBacking() == -1) print('never');
  switch (const Ver(1)) {
    case > const Ver(0):
      print('greater');
    default:
  }
}
''',
};

Future<Directory> _write(String prefix, Map<String, String> files) async {
  final root = await Directory.systemTemp.createTemp(prefix);
  for (final MapEntry(key: path, value: content) in files.entries) {
    final file = File('${root.path}/$path');
    await file.parent.create(recursive: true);
    await file.writeAsString(content);
  }
  return root;
}

void main() {
  late AnalyzerGraphResult result;

  setUpAll(() async {
    final root = await _write('graph-soundness.', _files);
    addTearDown(() => root.delete(recursive: true));
    result = await AnalyzerGraphIndex(
      userCacheEnvironment: const {},
    ).index(root.path);
  });

  String id(String library, String name) => 'project:$library::$name';

  bool hasEdge(String source, String target, EdgeKind kind) =>
      result.graph.edges.any(
        (edge) =>
            edge.sourceId == source &&
            edge.targetId == target &&
            edge.kind == kind,
      );

  Set<String> dead({bool closedApp = false}) {
    final roots = closedApp
        ? (Map.of(result.retentionRoots)
            ..removeWhere((_, reason) => reason == RetentionReason.publicApi))
        : result.retentionRoots;
    final reachability = ReachabilityAnalyzer().analyze(
      result.graph.snapshot(),
      roots: roots,
    );
    return {for (final finding in reachability.deadDeclarations) finding.id};
  }

  const contracts = 'lib/src/contracts.dart';
  const usage = 'lib/src/usage.dart';
  const pub = 'lib/src/pub.dart';
  const demo = 'lib/demo.dart';
  const mainId = 'project:bin/main.dart::main';

  test('the analysis has no errors that would hide a missing edge', () {
    expect(
      result.limitationDetails.where((line) => line.contains('errors')),
      isEmpty,
    );
  });

  group('inherited implementations of an interface contract', () {
    test('a base class member satisfying an added interface is retained', () {
      for (final member in ['perform', 'level']) {
        expect(
          hasEdge(
            id(contracts, 'BaseImpl.$member'),
            id(contracts, 'Contract.$member'),
            EdgeKind.override,
          ),
          isTrue,
          reason: member,
        );
        expect(
          result.retentionRoots[id(contracts, 'BaseImpl.$member')],
          RetentionReason.overrideContract,
        );
      }
      // 계약에 없는 멤버는 그대로다.
      expect(
        result.retentionRoots[id(contracts, 'BaseImpl.unrelated')],
        isNull,
      );
    });

    test('a mixin member satisfying an interface is retained', () {
      expect(
        hasEdge(
          id(contracts, 'GreetMixin.greet'),
          id(contracts, 'Greeter.greet'),
          EdgeKind.override,
        ),
        isTrue,
      );
    });

    test('a generic interface is matched through its declaration', () {
      expect(
        hasEdge(
          id(contracts, 'M.send'),
          id(contracts, 'I.send'),
          EdgeKind.override,
        ),
        isTrue,
      );
      expect(
        result.retentionRoots[id(contracts, 'M.send')],
        RetentionReason.overrideContract,
      );
    });

    test('an explicit setter is matched by its own vertex', () {
      expect(
        hasEdge(
          id(contracts, 'TagBase.tag='),
          id(contracts, 'Tagged.tag='),
          EdgeKind.override,
        ),
        isTrue,
      );
    });

    test('an SDK interface satisfied by a base class member is retained', () {
      expect(
        result.retentionRoots[id(contracts, 'CompareBase.compareTo')],
        RetentionReason.overrideContract,
      );
      expect(result.retentionRoots[id(contracts, 'CompareBase.idle')], isNull);
      final findings = dead(closedApp: true);
      expect(findings, isNot(contains(id(contracts, 'CompareBase.compareTo'))));
      expect(findings, contains(id(contracts, 'CompareBase.idle')));
    });

    test('the implementations and what they call are reachable', () {
      final findings = dead(closedApp: true);
      for (final name in [
        'BaseImpl.perform',
        'BaseImpl.level',
        'GreetMixin.greet',
        'M.send',
        'helper',
        'TagBase.tag=',
      ]) {
        expect(findings, isNot(contains(id(contracts, name))), reason: name);
      }
      // 대조군은 계속 보고된다.
      expect(findings, contains(id(contracts, 'Loose.perform')));
      expect(findings, contains(id(contracts, 'BaseImpl.unrelated')));
      expect(result.retentionRoots[id(contracts, 'Loose.perform')], isNull);
    });
  });

  group('usage edges', () {
    test('a top-level variable list wires its type to each variable', () {
      for (final variable in ['a', 'b']) {
        for (final type in ['Aux', 'Model2']) {
          expect(
            hasEdge(id(usage, variable), id(usage, type), EdgeKind.reference),
            isTrue,
            reason: '$variable -> $type',
          );
        }
      }
      final findings = dead(closedApp: true);
      expect(findings, isNot(contains(id(usage, 'Aux'))));
      expect(findings, isNot(contains(id(usage, 'Model2'))));
      // 쓰이지 않는 변수의 판정은 그대로다.
      expect(findings, contains(id(usage, 'a')));
      expect(findings, isNot(contains(id(usage, 'b'))));
    });

    test('a typedef used as a constructor keeps its type arguments', () {
      expect(hasEdge(mainId, id(usage, 'Box'), EdgeKind.call), isTrue);
      expect(hasEdge(mainId, id(usage, 'Inner'), EdgeKind.reference), isTrue);
      // 생성자 호출이 이미 잇는 타입에 참조 간선을 겹쳐 만들지 않는다.
      expect(hasEdge(mainId, id(usage, 'Box'), EdgeKind.reference), isFalse);
    });

    test('dot shorthand constructors and static calls are calls', () {
      expect(
        hasEdge(mainId, id(usage, 'ShorthandModel'), EdgeKind.call),
        isTrue,
      );
      expect(
        hasEdge(
          mainId,
          id(usage, 'ShorthandModel.makeViaStatic'),
          EdgeKind.call,
        ),
        isTrue,
      );
      expect(
        hasEdge(mainId, id(usage, 'ShorthandModel.shared'), EdgeKind.reference),
        isTrue,
      );
    });

    test('a for-in loop over an explicit setter uses the setter', () {
      expect(
        hasEdge(mainId, id(usage, 'explicitForInSetter='), EdgeKind.reference),
        isTrue,
      );
      final findings = dead(closedApp: true);
      expect(findings, isNot(contains(id(usage, 'explicitForInSetter='))));
      expect(findings, isNot(contains(id(usage, 'setterSideEffect'))));
    });

    test('a relational pattern calls the operator it names', () {
      expect(hasEdge(mainId, id(usage, 'Ver.>'), EdgeKind.call), isTrue);
      final findings = dead(closedApp: true);
      expect(findings, isNot(contains(id(usage, 'Ver.>'))));
      expect(findings, isNot(contains(id(usage, 'Ver.n'))));
      // 쓰지 않는 연산자는 계속 보고된다.
      expect(findings, contains(id(usage, 'Ver.<')));
    });
  });

  group('public API retention', () {
    test('an explicit top-level setter is public API', () {
      expect(
        result.retentionRoots[id(demo, 'value=')],
        RetentionReason.publicApi,
      );
      expect(dead(), isNot(contains(id(demo, '_notify'))));
    });

    test('what a consumer reaches through the surface is public API', () {
      for (final name in [
        'Base',
        'Base.helper',
        'Base.field',
        'Result',
        'Result.consume',
        'HandlerImpl',
        'HandlerImpl.run',
        'Model',
      ]) {
        expect(
          result.retentionRoots[id(pub, name)],
          RetentionReason.publicApi,
          reason: name,
        );
      }
      final findings = dead();
      // 비공개 멤버와 표면에서 닿지 않는 타입은 그대로 보고된다.
      expect(findings, contains(id(pub, 'Base._hidden')));
      expect(findings, contains(id(pub, 'NotExported')));
      expect(findings, contains(id(pub, 'NotExported.never')));
    });

    test('the bound of an exported typedef type parameter is public API', () {
      for (final name in [
        'BoundModel',
        'BoundModel.run',
        'GenericBound',
        'GenericBound.go',
        'Self',
        'Self.same',
      ]) {
        expect(
          result.retentionRoots[id(pub, name)],
          RetentionReason.publicApi,
          reason: name,
        );
      }
      expect(dead(), isNot(contains(id(pub, 'BoundModel.run'))));
      // 대조군: closed-app에서는 이 근거도 빠진다.
      final closed = dead(closedApp: true);
      expect(closed, contains(id(pub, 'BoundModel')));
      expect(closed, contains(id(pub, 'BoundModel.run')));
      expect(closed, contains(id(pub, 'GenericBound.go')));
    });

    test('closed-app strips only the public API reason', () {
      expect(
        result.retentionRoots[id(demo, 'keep')],
        RetentionReason.configuredRetention,
      );
      expect(
        result.retentionRoots[id(demo, 'other')],
        RetentionReason.publicApi,
      );
      final findings = dead(closedApp: true);
      expect(findings, isNot(contains(id(demo, 'keep'))));
      expect(findings, contains(id(demo, 'other')));
      expect(findings, contains(id(pub, 'Base.helper')));
      expect(findings, contains(id(pub, 'Model')));
      expect(dead(), isNot(contains(id(demo, 'other'))));
    });
  });

  group('dynamic member use is an analysis gap', () {
    const prefix = 'source-unresolved-invocations: project:lib/src/';
    for (final file in [
      'dyn.dart',
      'dyn_write.dart',
      'dyn_index.dart',
      'dyn_operator.dart',
      'dyn_call.dart',
      'dyn_compound.dart',
      'dyn_chain.dart',
    ]) {
      test(file, () {
        expect(result.limitationDetails, contains('$prefix$file'));
      });
    }

    test('resolved and Object member accesses are not counted', () {
      expect(
        result.limitationDetails,
        isNot(contains('${prefix}dyn_none.dart')),
      );
      expect(result.limitationDetails, isNot(contains('${prefix}usage.dart')));
    });
  });

  group('plugin entry points', () {
    Future<AnalyzerGraphResult> indexPlugin(String source) async {
      final root = await _write('graph-plugin.', {
        'pubspec.yaml': '''
name: demo
environment:
  sdk: ^3.11.0
flutter:
  plugin:
    platforms:
      linux:
        dartPluginClass: MissingLinux
''',
        'lib/src/plug.dart': source,
      });
      addTearDown(() => root.delete(recursive: true));
      return AnalyzerGraphIndex(
        userCacheEnvironment: const {},
      ).index(root.path);
    }

    const plug = 'project:lib/src/plug.dart::MissingLinux';

    test(
      'a function named like the plugin class is not an entry point',
      () async {
        final indexed = await indexPlugin('void MissingLinux() {}\n');
        expect(indexed.retentionRoots[plug], isNull);
        expect(
          indexed.limitations,
          contains(AnalyzerLimitation.unresolvedPluginEntryPoint),
        );
      },
    );

    test('an enum named like the plugin class is not an entry point', () async {
      final indexed = await indexPlugin('enum MissingLinux { v }\n');
      expect(indexed.retentionRoots[plug], isNull);
      expect(
        indexed.limitations,
        contains(AnalyzerLimitation.unresolvedPluginEntryPoint),
      );
    });

    test('the class and its registerWith are still retained', () async {
      final indexed = await indexPlugin(
        'class MissingLinux {\n  static void registerWith() {}\n}\n',
      );
      expect(indexed.retentionRoots[plug], RetentionReason.pluginEntryPoint);
      expect(
        indexed.retentionRoots['$plug.registerWith'],
        RetentionReason.pluginEntryPoint,
      );
      expect(
        indexed.limitations,
        isNot(contains(AnalyzerLimitation.unresolvedPluginEntryPoint)),
      );
    });
  });
}
