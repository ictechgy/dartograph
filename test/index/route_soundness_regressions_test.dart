import 'dart:io';

import 'package:dartograph/src/index/http_wrappers.dart';
import 'package:dartograph/src/index/route_call_index.dart';
import 'package:test/test.dart';

import '../support/route_fixture_support.dart';

/// `routes --role client`가 증명하지 못한 값을 정적 사실로 내던 경우의 회귀다.
/// 각 사례는 예전에 `dynamic: false`로 틀린 경로·host·동사를 냈다.
void main() {
  Future<RouteCallIndexResult> scan(
    Map<String, String> files, {
    List<HttpWrapperDeclaration> wrappers = const [],
    bool includeTests = false,
  }) async {
    final root = await Directory.systemTemp.createTemp('dartograph-route');
    addTearDown(() => root.delete(recursive: true));
    await writeRoutePackage(root, 'app', files);
    return indexRouteCalls(
      root.path,
      wrappers: wrappers,
      includeTests: includeTests,
    );
  }

  Map<String, Object?> factIn(RouteCallIndexResult result, String symbol) =>
      result.facts.singleWhere(
        (fact) =>
            (fact['symbol'] as Map<String, Object?>?)?['qualifiedName'] ==
            symbol,
      );

  group('value resolution', () {
    test(
      'declarations that interpolate each other stay within a budget',
      () async {
        final repeated = List.filled(40, r'${a0}').join();
        final source = StringBuffer()
          ..writeln("import 'package:http/http.dart' as http;")
          ..writeln("final a0 = '/x';");
        for (var index = 1; index <= 6; index++) {
          source.writeln(
            "final a$index = '${repeated.replaceAll('a0', 'a${index - 1}')}';",
          );
        }
        source
          ..writeln('Future<void> run() => http.get(Uri.parse(a6));')
          ..writeln(
            "Future<void> small() => http.get(Uri.parse('https://h.test\$a0'));",
          );
        final watch = Stopwatch()..start();
        final result = await scan({'lib/a.dart': source.toString()});
        expect(watch.elapsed, lessThan(const Duration(seconds: 60)));
        expect(factIn(result, 'run')['dynamic'], isTrue);
        // 예산 안의 식은 그대로 푼다.
        expect(factIn(result, 'small')['channel'], '/x');
        expect(
          result.limitations,
          contains(startsWith('route-value-budget: 1 URL expression(s)')),
        );
      },
    );

    test('pattern assignment and for-in writes drop the initializer', () async {
      final result = await scan({
        'lib/a.dart': r'''
import 'package:http/http.dart' as http;

Future<void> byPattern() async {
  var url = 'https://old.example.test/v1/items';
  (url,) = ('https://new.example.test/v2/items',);
  await http.get(Uri.parse(url));
}

Future<void> byNestedPattern() async {
  var url = 'https://old.example.test/v1/items';
  var count = 0;
  [(url, count)] = [('https://new.example.test/v2/items', 1)];
  await http.get(Uri.parse(url));
  print(count);
}

Future<void> byForIn() async {
  var url = 'https://old.example.test/v1/items';
  for (url in ['https://new.example.test/v2/items']) {
    await http.get(Uri.parse(url));
  }
}

Future<void> shadowed() async {
  final url = 'https://old.example.test/v1/items';
  for (final url in ['https://new.example.test/v2/items']) {
    print(url);
  }
  await http.get(Uri.parse(url));
}
''',
      });
      for (final symbol in ['byPattern', 'byNestedPattern', 'byForIn']) {
        final fact = factIn(result, symbol);
        expect(fact['dynamic'], isTrue, reason: symbol);
        expect(fact['channel'], isNull, reason: symbol);
        expect(fact.containsKey('authority'), isFalse, reason: symbol);
      }
      // 같은 이름의 새 루프 변수는 바깥 변수를 쓰지 않는다.
      final kept = factIn(result, 'shadowed');
      expect(kept['channel'], '/v1/items');
      expect(kept['authority'], 'old.example.test');
    });

    test(
      'an instance final field overridden in the project is not proven',
      () async {
        final result = await scan({
          'lib/a.dart': r'''
import 'package:http/http.dart' as http;

class Config {
  final url = 'https://old.example.test/v1';
  Future<void> load() => http.get(Uri.parse('$url/items'));
}

class Production extends Config {
  @override
  String get url => 'https://new.example.test/v2';
}

class Fixed {
  final url = 'https://fixed.example.test/v1';
  static const origin = 'https://static.example.test';
  Future<void> load() => http.get(Uri.parse('$url/items'));
  Future<void> loadStatic() => http.get(Uri.parse('$origin/items'));
}

Future<void> byOverride(Config env) => http.get(Uri.parse(env.url));
''',
          'lib/b.dart': r'''
import 'a.dart';

class Staging implements Fixed {
  @override
  Future<void> load() async {}
  @override
  Future<void> loadStatic() async {}
  @override
  final url = 'https://staging.example.test/v3';
}
''',
        });
        final overridden = factIn(result, 'byOverride');
        expect(overridden['dynamic'], isTrue);
        expect(overridden.containsKey('authority'), isFalse);
        final inherited = factIn(result, 'Config.load');
        expect(inherited['channel'], '/items');
        expect(inherited['pathAnchor'], 'base');
        expect(inherited.containsKey('authority'), isFalse);
        // 다른 파일의 구현 타입이 재정의해도 같다.
        final implemented = factIn(result, 'Fixed.load');
        expect(implemented['pathAnchor'], 'base');
        expect(implemented.containsKey('authority'), isFalse);
        // static 상수는 재정의할 수 없다.
        final fixed = factIn(result, 'Fixed.loadStatic');
        expect(fixed['channel'], '/items');
        expect(fixed['authority'], 'static.example.test');
      },
    );

    test('an instance final field nobody overrides stays proven', () async {
      final result = await scan({
        'lib/a.dart': r'''
import 'package:http/http.dart' as http;

class Api {
  final origin = 'https://api.example.test/v1';
  Future<void> load() => http.get(Uri.parse('$origin/items'));
}
''',
      });
      final fact = factIn(result, 'Api.load');
      expect(fact['channel'], '/v1/items');
      expect(fact['authority'], 'api.example.test');
    });
  });

  group('dio configuration', () {
    void expectUnknownBase(Map<String, Object?> fact, String path) {
      expect(fact['channel'], path);
      expect(fact['pathAnchor'], 'base');
      expect(fact.containsKey('authority'), isFalse);
    }

    test('a write through an alias drops the literal base and verb', () async {
      final result = await scan({
        'lib/a.dart': '''
import 'package:dio/dio.dart';

Future<void> run() async {
  final d = Dio(BaseOptions(baseUrl: 'https://old.example.test/v1'));
  final other = d;
  other.options.baseUrl = 'https://new.example.test/v2';
  other.options.method = 'POST';
  await d.request('/orders');
}
''',
      });
      final fact = factIn(result, 'run');
      expectUnknownBase(fact, '/orders');
      expect(fact['method'], isNull);
      expect(fact['methodDynamic'], isTrue);
    });

    test(
      'a write through a new for-in variable drops the base and verb',
      () async {
        final result = await scan({
          'lib/a.dart': '''
import 'package:dio/dio.dart';

Future<void> run() async {
  final d = Dio(BaseOptions(baseUrl: 'https://old.example.test/v1'));
  for (final e in [d]) {
    e.options.baseUrl = 'https://new.example.test/v2';
    e.options.method = 'POST';
  }
  await d.request('/orders');
}
''',
        });
        expectUnknownBase(factIn(result, 'run'), '/orders');
        expect(factIn(result, 'run')['method'], isNull);
        expect(factIn(result, 'run')['methodDynamic'], isTrue);
      },
    );

    test('a write through a for-in pattern variable drops the base', () async {
      final result = await scan({
        'lib/a.dart': '''
import 'package:dio/dio.dart';

Future<void> byPattern() async {
  final d = Dio(BaseOptions(baseUrl: 'https://old.example.test/v1'));
  for (final (e, _) in [(d, 1)]) {
    e.options.baseUrl = 'https://new.example.test/v2';
  }
  await d.get('/orders');
}
''',
      });
      expectUnknownBase(factIn(result, 'byPattern'), '/orders');
    });

    test('a write through a dynamic receiver drops the literal base', () async {
      final result = await scan({
        'lib/a.dart': '''
import 'package:dio/dio.dart';

Future<void> run() async {
  final d = Dio(BaseOptions(baseUrl: 'https://old.example.test/v1'));
  for (final dynamic e in <Object>[d]) {
    e.options.baseUrl = 'https://new.example.test/v2';
  }
  await d.get('/orders');
}
''',
      });
      expectUnknownBase(factIn(result, 'run'), '/orders');
    });

    test(
      'a dio written only through its own variable keeps the rest',
      () async {
        final result = await scan({
          'lib/a.dart': '''
import 'package:dio/dio.dart';

final kept = Dio(BaseOptions(baseUrl: 'https://kept.example.test/v1'));

Future<void> own() async {
  final d = Dio(BaseOptions(baseUrl: 'https://old.example.test/v1'));
  d.options.baseUrl = 'https://new.example.test/v2';
  await d.get('/orders');
}

Future<void> other() => kept.get('/items');
''',
        });
        expectUnknownBase(factIn(result, 'own'), '/orders');
        // 자기 객체를 혼자 가진 변수의 쓰기는 다른 dio를 건드리지 않는다.
        final other = factIn(result, 'other');
        expect(other['channel'], '/v1/items');
        expect(other['authority'], 'kept.example.test');
      },
    );

    test(
      'a dio field replaced by a mixin or inherited getter is not proven',
      () async {
        final result = await scan({
          'lib/a.dart': '''
import 'package:dio/dio.dart';

class BaseApi {
  final Dio dio = Dio(BaseOptions(baseUrl: 'https://old.example.test/v1'));
  Future<void> load() => dio.get('/items');
}

mixin Replacement {
  Dio get dio => Dio(BaseOptions(baseUrl: 'https://new.example.test/v2'));
}

class RealApi extends BaseApi with Replacement {}

class Config {
  final Dio client = Dio(BaseOptions(baseUrl: 'https://old.example.test/v1'));
}

class Other {
  Dio get client => Dio(BaseOptions(baseUrl: 'https://new.example.test/v2'));
}

class Actual extends Other implements Config {}

Future<void> viaInterface(Config config) => config.client.get('/items');

class AliasBase {
  final Dio http = Dio(BaseOptions(baseUrl: 'https://old.example.test/v1'));
  Future<void> load() => http.get('/items');
}

mixin AliasReplacement {
  Dio get http => Dio(BaseOptions(baseUrl: 'https://new.example.test/v2'));
}

class AliasApi = AliasBase with AliasReplacement;

class Plain {
  final Dio dio = Dio(BaseOptions(baseUrl: 'https://plain.example.test/v1'));
  Future<void> load() => dio.get('/items');
}

class PlainChild extends Plain {}
''',
        });
        for (final symbol in [
          'BaseApi.load',
          'viaInterface',
          'AliasBase.load',
        ]) {
          expectUnknownBase(factIn(result, symbol), '/items');
        }
        // 재정의하지 않는 하위 타입은 필드를 그대로 물려받는다.
        final plain = factIn(result, 'Plain.load');
        expect(plain['channel'], '/v1/items');
        expect(plain['authority'], 'plain.example.test');
      },
    );

    test(
      'an override in an excluded test does not change product facts',
      () async {
        const files = {
          'lib/api.dart': '''
import 'package:dio/dio.dart';

class Api {
  final Dio dio = Dio(BaseOptions(baseUrl: 'https://prod.example.test/v1'));
  Future<void> load() => dio.get('/items');
}
''',
          'test/fake_test.dart': '''
import 'package:app/api.dart';
import 'package:dio/dio.dart';

class FakeApi extends Api {
  @override
  Dio get dio => Dio(BaseOptions(baseUrl: 'https://fake.example.test'));
}

void main() {}
''',
        };
        final product = factIn(await scan(files), 'Api.load');
        expect(product['channel'], '/v1/items');
        expect(product['authority'], 'prod.example.test');
        // 테스트를 포함하면 Fake도 같은 프로그램의 일부다.
        final included = factIn(
          await scan(files, includeTests: true),
          'Api.load',
        );
        expectUnknownBase(included, '/items');
      },
    );

    test('a value after a base URL with a query claims no path', () async {
      final result = await scan({
        'lib/a.dart': r'''
import 'package:dio/dio.dart';

Future<void> run(String p) =>
    Dio(BaseOptions(baseUrl: 'https://h.example.test/v1?q=')).get('$p/items');
''',
      });
      final fact = factIn(result, 'run');
      expect(fact['dynamic'], isTrue);
      expect(fact['channel'], isNull);
      expect(fact.containsKey('authority'), isFalse);
    });

    test('a write through a helper parameter drops the literal base', () async {
      final result = await scan({
        'lib/a.dart': '''
import 'package:dio/dio.dart';

void configure(Dio d) {
  d.options.baseUrl = 'https://b.example.test/v2';
}

Future<void> viaHelper() async {
  final dio = Dio(BaseOptions(baseUrl: 'https://a.example.test/v1'));
  configure(dio);
  await dio.get('/users');
}
''',
      });
      expectUnknownBase(factIn(result, 'viaHelper'), '/users');
    });

    test('a write through an options alias drops the literal base', () async {
      final result = await scan({
        'lib/a.dart': '''
import 'package:dio/dio.dart';

final dio = Dio(BaseOptions(baseUrl: 'https://a.example.test/v1'));

Future<void> viaOptions() async {
  final o = dio.options;
  o.baseUrl = 'https://b.example.test/v2';
  await dio.get('/alias');
}
''',
      });
      expectUnknownBase(factIn(result, 'viaOptions'), '/alias');
    });

    test(
      'a write through a BaseOptions parameter drops the literal base',
      () async {
        final result = await scan({
          'lib/a.dart': '''
import 'package:dio/dio.dart';

final opts = BaseOptions(baseUrl: 'https://api.example.test/a');
final dio = Dio(opts);

void tweak(BaseOptions o) {
  o.baseUrl = 'https://api.example.test/b';
}

Future<void> run() async {
  tweak(opts);
  await dio.get('/things');
}
''',
        });
        expectUnknownBase(factIn(result, 'run'), '/things');
      },
    );

    test('a write through an injected field drops the literal base', () async {
      final result = await scan({
        'lib/a.dart': '''
import 'package:dio/dio.dart';

final shared = Dio(BaseOptions(baseUrl: 'https://a.example.test/v1'));

class Repo {
  Repo(this.client);
  final Dio client;
  void useStaging() {
    client.options.baseUrl = 'https://staging.example.test';
  }
}

Future<void> run() async {
  Repo(shared).useStaging();
  await shared.get('/users');
}
''',
      });
      expectUnknownBase(factIn(result, 'run'), '/users');
    });

    test('two dios sharing one BaseOptions lose the base on a write', () async {
      final result = await scan({
        'lib/a.dart': '''
import 'package:dio/dio.dart';

final opts = BaseOptions(baseUrl: 'https://a.example.test/v1');
final first = Dio(opts);
final second = Dio(opts);

Future<void> run() async {
  first.options.baseUrl = 'https://b.example.test/v2';
  await second.get('/users');
}
''',
      });
      expectUnknownBase(factIn(result, 'run'), '/users');
    });

    test(
      'a write through the variable that owns a fresh dio stays local',
      () async {
        // 새 생성식만 담긴 변수의 쓰기는 그 변수만 무효화한다(대조군).
        final result = await scan({
          'lib/a.dart': '''
import 'package:dio/dio.dart';

final changed = Dio(BaseOptions(baseUrl: 'https://a.example.test/v1'));
final untouched = Dio(BaseOptions(baseUrl: 'https://b.example.test/v2'));

void configure() {
  changed.options.baseUrl = 'https://c.example.test/v3';
}

Future<void> first() => changed.get('/users');
Future<void> second() => untouched.get('/users');
''',
        });
        expectUnknownBase(factIn(result, 'first'), '/users');
        final kept = factIn(result, 'second');
        expect(kept['channel'], '/v2/users');
        expect(kept['authority'], 'b.example.test');
      },
    );

    test('a dynamic receiver replacing options drops the base', () async {
      final result = await scan({
        'lib/a.dart': '''
import 'package:dio/dio.dart';

Future<void> run() async {
  final d = Dio(BaseOptions(baseUrl: 'https://old.example.test/v1'));
  for (final dynamic e in <Object>[d]) {
    e.options = BaseOptions(
      baseUrl: 'https://new.example.test/v2',
      method: 'POST',
    );
  }
  await d.request('/orders');
}
''',
      });
      final fact = factIn(result, 'run');
      expectUnknownBase(fact, '/orders');
      expect(fact['method'], isNull);
      expect(fact['methodDynamic'], isTrue);
    });

    // 사례마다 따로 스캔한다 — 한 사례가 켠 "누구의 것인지 모르는 쓰기"가 다른
    // 사례의 누락을 가리면 안 된다.
    test('a field assigned through its receiver is an alias', () async {
      final result = await scan({
        'lib/a.dart': '''
import 'package:dio/dio.dart';

class Box {
  Dio client = Dio();
}

Future<void> run(Box box) async {
  final d = Dio(BaseOptions(baseUrl: 'https://old.example.test/v1'));
  box.client = d;
  box.client.options.baseUrl = 'https://new.example.test/v2';
  box.client.options.method = 'POST';
  await d.request('/orders');
}
''',
      });
      final fact = factIn(result, 'run');
      expectUnknownBase(fact, '/orders');
      expect(fact['method'], isNull);
      expect(fact['methodDynamic'], isTrue);
    });

    test('a field assigned in a cascade is an alias', () async {
      final result = await scan({
        'lib/a.dart': '''
import 'package:dio/dio.dart';

class Crate {
  Dio client = Dio();
}

Future<void> byCascade(Crate crate) async {
  final d = Dio(BaseOptions(baseUrl: 'https://old.example.test/v1'));
  crate..client = d;
  crate.client.options.baseUrl = 'https://new.example.test/v2';
  await d.get('/orders');
}
''',
      });
      expectUnknownBase(factIn(result, 'byCascade'), '/orders');
    });

    test('a field assigned through a dynamic receiver is an alias', () async {
      final result = await scan({
        'lib/a.dart': '''
import 'package:dio/dio.dart';

class Shelf {
  Dio holder = Dio();
}

Future<void> byDynamic(Shelf shelf, dynamic same) async {
  final d = Dio(BaseOptions(baseUrl: 'https://old.example.test/v1'));
  same.holder = d;
  shelf.holder.options.baseUrl = 'https://new.example.test/v2';
  await d.get('/orders');
}
''',
      });
      expectUnknownBase(factIn(result, 'byDynamic'), '/orders');
    });

    test(
      'a write through a field that a subtype replaces reaches the other dio',
      () async {
        const shared = '''
import 'package:dio/dio.dart';

final d = Dio(BaseOptions(baseUrl: 'https://old.example.test/v1'));

Future<void> run() => d.request('/orders');
''';
        final byClass = await scan({
          'lib/a.dart':
              '''
$shared
class A {
  final Dio x = Dio();

  void change() {
    x.options.baseUrl = 'https://new.example.test/v2';
    x.options.method = 'POST';
  }
}

class B extends A {
  @override
  Dio get x => d;
}
''',
        });
        final byMixin = await scan({
          'lib/a.dart':
              '''
$shared
class A {
  final Dio x = Dio();

  void change() {
    x.options.baseUrl = 'https://new.example.test/v2';
    x.options.method = 'POST';
  }
}

mixin Replacement {
  Dio get x => d;
}

class B extends A with Replacement {}
''',
        });
        for (final result in [byClass, byMixin]) {
          final fact = factIn(result, 'run');
          expectUnknownBase(fact, '/orders');
          expect(fact['method'], isNull);
          expect(fact['methodDynamic'], isTrue);
        }
        // 재정의하는 하위 타입이 없으면 그 필드의 dio만 바뀐다(대조군).
        final plain = await scan({
          'lib/a.dart':
              '''
$shared
class A {
  final Dio x = Dio();

  void change() {
    x.options.baseUrl = 'https://new.example.test/v2';
  }
}

class B extends A {}
''',
        });
        final kept = factIn(plain, 'run');
        expect(kept['channel'], '/v1/orders');
        expect(kept['authority'], 'old.example.test');
        expect(kept['method'], 'GET');
      },
    );

    test(
      'a cascade on a second dio writes the options both dios share',
      () async {
        final result = await scan({
          'lib/a.dart': '''
import 'package:dio/dio.dart';

final clean = Dio(BaseOptions(baseUrl: 'https://clean.example.test/v1'));

Future<void> run() async {
  final opts = BaseOptions(baseUrl: 'https://old.example.test/v1');
  final d = Dio(opts);
  Dio(opts)
    ..options.baseUrl = 'https://new.example.test/v2'
    ..options.method = 'POST';
  await d.request('/orders');
}

Future<void> control() => clean.request('/orders');
''',
        });
        final fact = factIn(result, 'run');
        expectUnknownBase(fact, '/orders');
        expect(fact['method'], isNull);
        expect(fact['methodDynamic'], isTrue);
        // 설정을 나누지 않는 dio는 그대로다(대조군).
        final kept = factIn(result, 'control');
        expect(kept['channel'], '/v1/orders');
        expect(kept['authority'], 'clean.example.test');
        expect(kept['method'], 'GET');
      },
    );

    test(
      'a cascade on a project subclass may write options it shares',
      () async {
        final result = await scan({
          'lib/a.dart': '''
import 'package:dio/dio.dart';

class AppDio extends DioForNative {
  AppDio() : super(shared);
}

final shared = BaseOptions(baseUrl: 'https://old.example.test/v1');
final viaShared = Dio(shared);

void configure() {
  AppDio()..options.baseUrl = 'https://new.example.test/v2';
}

Future<void> other() => viaShared.get('/orders');
''',
        });
        // 프로젝트 하위 타입의 생성자는 설정을 누구와 나눠 쓰는지 모른다.
        expectUnknownBase(factIn(result, 'other'), '/orders');
      },
    );

    test('a callback inside a cascade still counts as a write', () async {
      final result = await scan({
        'lib/a.dart': '''
import 'package:dio/dio.dart';

class Box {
  void run(void Function() body) => body();
}

Future<void> run() async {
  final d = Dio(BaseOptions(baseUrl: 'https://old.example.test/v1'));
  Box()..run(() {
    d.options.baseUrl = 'https://new.example.test/v2';
    d.options.method = 'POST';
  });
  await d.request('/orders');
}
''',
      });
      final fact = factIn(result, 'run');
      expectUnknownBase(fact, '/orders');
      expect(fact['method'], isNull);
      expect(fact['methodDynamic'], isTrue);
    });

    test('the first setup of a fresh dio is read from its cascade', () async {
      // 인라인 BaseOptions로 방금 만든 dio의 cascade는 초기 설정이다(대조군).
      final result = await scan({
        'lib/a.dart': '''
import 'package:dio/dio.dart';

final plain = Dio()..options.baseUrl = 'https://a.example.test/v1';
final inline = Dio(BaseOptions(method: 'POST'))
  ..options.baseUrl = 'https://b.example.test/v2';
final untouched = Dio(BaseOptions(baseUrl: 'https://c.example.test/v3'));

Future<void> first() => plain.get('/users');
Future<void> second() => inline.request('/users');
Future<void> third() => untouched.get('/users');
''',
      });
      final first = factIn(result, 'first');
      expect(first['channel'], '/v1/users');
      expect(first['authority'], 'a.example.test');
      final second = factIn(result, 'second');
      expect(second['channel'], '/v2/users');
      expect(second['authority'], 'b.example.test');
      expect(second['method'], 'POST');
      final third = factIn(result, 'third');
      expect(third['channel'], '/v3/users');
      expect(third['authority'], 'c.example.test');
    });

    test('a project BaseOptions or Options subclass is not read', () async {
      final result = await scan({
        'lib/a.dart': '''
import 'package:dio/dio.dart';

class Customized extends BaseOptions {
  Customized({String? baseUrl})
    : super(baseUrl: 'https://new.example.test/v2', method: 'POST');
}

class Forced extends Options {
  Forced({String? method}) : super(method: 'DELETE');
}

Future<void> custom() =>
    Dio(Customized(baseUrl: 'https://old.example.test/v1')).request('/orders');

Future<void> forced() => Dio(
  BaseOptions(baseUrl: 'https://api.example.test'),
).request('/orders', options: Forced(method: 'GET'));

Future<void> plain() => Dio(
  BaseOptions(baseUrl: 'https://api.example.test'),
).request('/orders', options: Options(method: 'put'));
''',
      });
      final custom = factIn(result, 'custom');
      expectUnknownBase(custom, '/orders');
      expect(custom['methodDynamic'], isTrue);
      final forced = factIn(result, 'forced');
      expect(forced['channel'], '/orders');
      expect(forced['methodDynamic'], isTrue);
      expect(factIn(result, 'plain')['method'], 'PUT');
    });

    test('a base URL with a query claims no joined path', () async {
      final result = await scan({
        'lib/a.dart': '''
import 'package:dio/dio.dart';

Future<void> run() =>
    Dio(BaseOptions(baseUrl: 'https://a.example.test/v1?version=2')).get('/items');
''',
      });
      final fact = factIn(result, 'run');
      expect(fact['dynamic'], isTrue);
      expect(fact['channel'], isNull);
      expect(result.limitations, isEmpty);
    });

    test('a path rewrite leaves no prefix or authority', () async {
      final result = await scan({
        'lib/a.dart': '''
import 'package:dio/dio.dart';

void rewrite(RequestOptions opts) {
  opts.path = 'https://new.example.test/v3/orders';
}

Future<void> run() =>
    Dio(BaseOptions(baseUrl: 'https://old.example.test/v1')).get('/items');
''',
      });
      final fact = factIn(result, 'run');
      expect(fact['dynamic'], isTrue);
      expect(fact['channel'], isNull);
      expect(fact.containsKey('channelPrefix'), isFalse);
      expect(fact.containsKey('authority'), isFalse);
    });

    test('writes in excluded tests do not change product facts', () async {
      const files = {
        'lib/api.dart': '''
import 'package:dio/dio.dart';

final api = Dio(BaseOptions(baseUrl: 'https://host.example.test/api', method: 'POST'));

class Rewrite extends Interceptor {}

Future<void> serve() => api.request('/op');
''',
        'test/demo_test.dart': '''
import 'package:app/api.dart';
import 'package:dio/dio.dart';

void rewrite(RequestOptions options) {
  options.path = '/mock';
}

void main() {
  api.options.baseUrl = 'https://mock.example.test';
}
''',
      };
      final product = factIn(await scan(files), 'serve');
      expect(product['channel'], '/api/op');
      expect(product['method'], 'POST');
      expect(product['authority'], 'host.example.test');
      expect(product['pathAnchor'], 'root');
      // 테스트를 포함하면 그 쓰기도 같은 프로그램의 일부다.
      final withTests = await scan(files, includeTests: true);
      final included = factIn(withTests, 'serve');
      expect(included['dynamic'], isTrue);
      expect(included.containsKey('authority'), isFalse);
    });
  });

  group('uri forms', () {
    test('a host-only literal followed by a value is dynamic', () async {
      final result = await scan({
        'lib/a.dart': r'''
import 'package:http/http.dart' as http;

const origin = 'https://api.example.test';

Future<void> control(String p) => http.get(Uri.parse('https://api.example.test$p'));
Future<void> viaConstant(String path) => http.get(Uri.parse('$origin$path'));
Future<void> rooted(String id) => http.get(Uri.parse('$origin/users/$id'));
''',
      });
      for (final symbol in ['control', 'viaConstant']) {
        final fact = factIn(result, symbol);
        expect(fact['dynamic'], isTrue, reason: symbol);
        expect(fact['channel'], isNull, reason: symbol);
      }
      final rooted = factIn(result, 'rooted');
      expect(rooted['channel'], '/users/{}');
      expect(rooted['authority'], 'api.example.test');
    });

    test('Uri.parse range arguments are not read as the whole URL', () async {
      final result = await scan({
        'lib/a.dart': '''
import 'package:dio/dio.dart';
import 'package:http/http.dart' as http;

Future<void> ranged() =>
    http.get(Uri.parse('https://api.example.test/one/two', 0, 28));
Future<void> rangedDio() =>
    Dio().getUri(Uri.parse('https://api.example.test/one/two', 0, 28));
Future<void> whole() => http.get(Uri.parse('https://api.example.test/one/two'));
''',
      });
      for (final symbol in ['ranged', 'rangedDio']) {
        final fact = factIn(result, symbol);
        expect(fact['dynamic'], isTrue, reason: symbol);
        expect(fact['channel'], isNull, reason: symbol);
      }
      expect(factIn(result, 'whole')['channel'], '/one/two');
    });

    test('a Uri.https path starting with // keeps the given host', () async {
      final result = await scan({
        'lib/a.dart': '''
import 'package:http/http.dart' as http;

Future<void> run() => http.get(Uri.https('host.example.test', '//cdn/path'));
''',
      });
      final fact = factIn(result, 'run');
      expect(fact['authority'], isNot('cdn'));
      expect(fact['channel'], isNot('/path'));
    });

    test('a value before // proves neither host nor path', () async {
      final result = await scan({
        'lib/a.dart': r'''
import 'package:http/http.dart' as http;

Future<void> run(String base) => http.get(Uri.parse('$base//v2/items'));
''',
      });
      final fact = factIn(result, 'run');
      expect(fact['dynamic'], isTrue);
      expect(fact.containsKey('authority'), isFalse);
    });
  });

  test('a mutable static field is not a methodEnum case', () async {
    const send = HttpWrapperDeclaration(
      position: 0,
      language: 'dart',
      kind: 'function',
      owner: 'package:app/a.dart',
      name: 'send',
      pathArg: WrapperArgument(index: 0),
      methodArg: WrapperArgument(label: 'method'),
      methodEnum: {'choose': 'GET', 'fixed': 'PUT'},
      pathAnchor: 'root',
    );
    final result = await scan(
      {
        'lib/a.dart': '''
class Method {
  static String choose = 'GET';
  static const fixed = 'put-value';
}

Future<void> send(String path, {String method = 'GET'}) async {}

Future<void> mutable() {
  Method.choose = 'POST';
  return send('/items', method: Method.choose);
}

Future<void> constant() => send('/items', method: Method.fixed);
''',
      },
      wrappers: [send],
    );
    final mutable = factIn(result, 'mutable');
    expect(mutable['method'], isNull);
    expect(mutable['methodDynamic'], isTrue);
    expect(factIn(result, 'constant')['method'], 'PUT');
  });
}
