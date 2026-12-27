import 'dart:io';

import 'package:dartograph/src/index/route_call_index.dart';
import 'package:test/test.dart';

import '../support/route_fixture_support.dart';

/// extension type으로 감싼 dio·`BaseOptions`를 새 객체로 세지 않는지 본다.
///
/// extension type은 표현 객체에 씌운 정적 타입이라 `View(d)`의 값은 `d` 그
/// 객체다. 사례마다 따로 스캔한다 — 한 사례가 켠 "누구의 것인지 모르는 쓰기"가
/// 다른 사례의 누락을 가리지 않게 한다. 각 사례의 `change`를 실행하면
/// `d.request('/orders')`는 실제로 `POST https://new.example.test/v2/orders`가
/// 된다. `clean`은 아무와도 설정을 나누지 않는 대조군이다.
void main() {
  const prelude = '''
import 'package:dio/dio.dart';

extension type View(Dio wrapped) implements Dio {
  View.named(Dio other) : wrapped = other;
  factory View.made(Dio other) => View(other);
}

extension type Settings(BaseOptions it) implements BaseOptions {
  Settings.named(BaseOptions other) : it = other;
}

extension type Outer(View inner) implements Dio {}

final opts = BaseOptions(baseUrl: 'https://old.example.test/v1');
final d = Dio(opts);
final next = BaseOptions(
  baseUrl: 'https://new.example.test/v2',
  method: 'POST',
);
final clean = Dio(BaseOptions(baseUrl: 'https://clean.example.test/v1'));

Future<void> run() => d.request('/orders');
Future<void> control() => clean.request('/orders');
''';

  Future<RouteCallIndexResult> scan(String change) async {
    final root = await Directory.systemTemp.createTemp('dartograph-route');
    addTearDown(() => root.delete(recursive: true));
    await writeRoutePackage(root, 'app', {'lib/a.dart': '$prelude\n$change'});
    return indexRouteCalls(root.path);
  }

  Map<String, Object?> factIn(RouteCallIndexResult result, String symbol) =>
      result.facts.singleWhere(
        (fact) =>
            (fact['symbol'] as Map<String, Object?>?)?['qualifiedName'] ==
            symbol,
      );

  /// `d`의 base와 동사가 확정되지 않았는지다.
  void expectChanged(RouteCallIndexResult result) {
    final fact = factIn(result, 'run');
    expect(fact['channel'], '/orders');
    expect(fact['pathAnchor'], 'base');
    expect(fact.containsKey('authority'), isFalse);
    expect(fact['method'], isNull);
    expect(fact['methodDynamic'], isTrue);
  }

  /// 대조군 `clean`은 그대로 확정되는지다.
  void expectControlKept(RouteCallIndexResult result) {
    final fact = factIn(result, 'control');
    expect(fact['channel'], '/v1/orders');
    expect(fact['authority'], 'clean.example.test');
    expect(fact['method'], 'GET');
    expect(fact['dynamic'], isFalse);
  }

  group('a write through the primary constructor of an extension type', () {
    // 기본 생성자는 인자를 그대로 표현 객체로 삼는다 — 감싼 변수 하나를 거친
    // 쓰기로 적고 `clean`은 남긴다.
    final aliased = <String, String>{
      'a cascade that replaces the options of a wrapped dio': '''
void change() {
  View(d)..options = next;
}
''',
      'a cascade that writes the options of a wrapped dio': '''
void change() {
  View(d)
    ..options.baseUrl = 'https://new.example.test/v2'
    ..options.method = 'POST';
}
''',
      'a cascade on wrapped options': '''
void change() {
  Settings(opts)
    ..baseUrl = 'https://new.example.test/v2'
    ..method = 'POST';
}
''',
      'a cascade on the wrapped options of a dio': '''
void change() {
  Settings(d.options)
    ..baseUrl = 'https://new.example.test/v2'
    ..method = 'POST';
}
''',
      'a direct write to a wrapped dio': '''
void change() {
  View(d).options = next;
}
''',
      'a direct write to wrapped options': '''
void change() {
  Settings(opts).baseUrl = 'https://new.example.test/v2';
  Settings(opts).method = 'POST';
}
''',
      'a wrapper around a wrapper': '''
void change() {
  Outer(View(d))..options = next;
}
''',
      'a dio made from wrapped options and written later': '''
void change() {
  final e = Dio(Settings(opts));
  e.options.baseUrl = 'https://new.example.test/v2';
  e.options.method = 'POST';
}
''',
      'options replaced by wrapped options and written later': '''
void change() {
  final e = Dio();
  e.options = Settings(opts);
  e.options.baseUrl = 'https://new.example.test/v2';
  e.options.method = 'POST';
}
''',
    };
    for (final MapEntry(key: name, value: change) in aliased.entries) {
      test('$name changes the first dio and nothing else', () async {
        final result = await scan(change);
        expectChanged(result);
        expectControlKept(result);
      });
    }
  });

  group('a write whose wrapped object cannot be told', () {
    // 변수에 담은 wrapper는 별칭이고, 기본 생성자가 아닌 생성자는 무엇을 감싸는지
    // 모른다 — 어느 객체의 쓰기인지 모르는 쪽이다.
    final unknown = <String, String>{
      'a wrapped dio kept in a variable': '''
void change() {
  final v = View(d);
  v.options = next;
}
''',
      'wrapped options kept in a variable': '''
void change() {
  final s = Settings(opts);
  s.baseUrl = 'https://new.example.test/v2';
  s.method = 'POST';
}
''',
      'a cascade kept in a variable': '''
void change() {
  final v = View(d)..options = next;
  v.request('/later');
}
''',
      'a named constructor of the wrapper': '''
void change() {
  View.named(d)..options = next;
}
''',
      'a factory constructor of the wrapper': '''
void change() {
  View.made(d)..options = next;
}
''',
      'a named constructor of the options wrapper': '''
void change() {
  Settings.named(opts)
    ..baseUrl = 'https://new.example.test/v2'
    ..method = 'POST';
}
''',
      'the representation read back from the wrapper': '''
void change() {
  View(d).wrapped.options = next;
}
''',
    };
    for (final MapEntry(key: name, value: change) in unknown.entries) {
      test('$name changes the first dio', () async {
        expectChanged(await scan(change));
      });
    }
  });

  group('precision', () {
    test('a wrapper without a write keeps every base', () async {
      final result = await scan('''
Future<void> wrapped() => View(d).request('/wrapped');
final e = Dio(Settings(opts));
Future<void> second() => e.request('/second');
''');
      for (final symbol in ['run', 'wrapped', 'second']) {
        final fact = factIn(result, symbol);
        expect(fact['authority'], 'old.example.test', reason: symbol);
        expect(fact['method'], 'GET', reason: symbol);
        expect(fact['dynamic'], isFalse, reason: symbol);
      }
      expect(factIn(result, 'wrapped')['channel'], '/v1/wrapped');
      expectControlKept(result);
    });

    test('a call through a wrapped dio follows its write', () async {
      final result = await scan('''
Future<void> wrapped() => View(d).request('/wrapped');
void change() {
  View(d)..options = next;
}
''');
      final fact = factIn(result, 'wrapped');
      expect(fact.containsKey('authority'), isFalse);
      expect(fact['methodDynamic'], isTrue);
      expectChanged(result);
      expectControlKept(result);
    });

    test('a wrapped new dio is not read as the wrapper\'s argument', () async {
      // 감싼 새 dio의 설정은 그 dio의 것이다 — `View(…)`의 인자를 설정 객체로
      // 읽지 않는다.
      final result = await scan('''
Future<void> fresh() =>
    View(Dio(BaseOptions(baseUrl: 'https://fresh.example.test/v3')))
        .request('/fresh');
''');
      final fact = factIn(result, 'fresh');
      expect(fact['authority'], 'fresh.example.test');
      expect(fact['channel'], '/v3/fresh');
      expectControlKept(result);
    });
  });
}
