import 'dart:io';

import 'package:dartograph/src/index/route_call_index.dart';
import 'package:test/test.dart';

import '../support/route_fixture_support.dart';

/// dio 클라이언트의 신원과 그 `BaseOptions` 객체의 공유를 따로 따지는지 본다.
///
/// 사례마다 따로 스캔한다 — 한 스캔에 여러 사례를 넣으면 한 사례가 켠 "누구의
/// 것인지 모르는 쓰기"가 다른 사례의 누락을 가린다. 모든 입력은 같은 머리말로
/// 시작한다: `opts`를 쓰는 `d`와, 아무와도 설정을 나누지 않는 대조군 `clean`이다.
/// 각 사례의 `change`를 실행하면 `d.request('/orders')`는 실제로
/// `POST https://new.example.test/v2/orders`가 된다.
void main() {
  const prelude = '''
import 'package:dio/dio.dart';

final opts = BaseOptions(baseUrl: 'https://old.example.test/v1');
final d = Dio(opts);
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

  group('a write through a dio that shares the options object', () {
    // 설정 객체가 누구와 연결됐는지 따라갈 수 있는 경우다. `d`와 `opts`만
    // 무효화하고 `clean`은 남긴다.
    final local = <String, String>{
      'a dio made from another dio\'s options': '''
void change() {
  final e = Dio(d.options);
  e.options.baseUrl = 'https://new.example.test/v2';
  e.options.method = 'POST';
}
''',
      'options assigned from the shared variable': '''
void change() {
  final e = Dio();
  e.options = opts;
  e.options.baseUrl = 'https://new.example.test/v2';
  e.options.method = 'POST';
}
''',
      'options assigned from another dio': '''
void change() {
  final e = Dio();
  e.options = d.options;
  e.options.baseUrl = 'https://new.example.test/v2';
  e.options.method = 'POST';
}
''',
      'a cascade that attaches the shared variable first': '''
void change() {
  Dio()
    ..options = opts
    ..options.baseUrl = 'https://new.example.test/v2'
    ..options.method = 'POST';
}
''',
      'a cascade that attaches another dio\'s options first': '''
void change() {
  Dio()
    ..options = d.options
    ..options.baseUrl = 'https://new.example.test/v2'
    ..options.method = 'POST';
}
''',
      'a cascade kept in a variable and written later': '''
void change() {
  final e = Dio()..options = d.options;
  e.options.baseUrl = 'https://new.example.test/v2';
  e.options.method = 'POST';
}
''',
      'a chain of dios made from each other\'s options': '''
void change() {
  final e = Dio(d.options);
  final f = Dio(e.options);
  f.options.baseUrl = 'https://new.example.test/v2';
  f.options.method = 'POST';
}
''',
      'a cascade on a variable that attaches the shared variable': '''
void change() {
  final e = Dio();
  e
    ..options = opts
    ..options.baseUrl = 'https://new.example.test/v2'
    ..options.method = 'POST';
}
''',
    };
    for (final MapEntry(key: name, value: change) in local.entries) {
      test('$name changes the first dio and nothing else', () async {
        final result = await scan(change);
        expectChanged(result);
        expectControlKept(result);
      });
    }
  });

  group('a write whose owner cannot be told', () {
    // 누구의 설정인지 모르는 쓰기다. 모든 리터럴 base를 버린다(대조군도 잃는다).
    final unknown = <String, String>{
      'a project subclass that passes the shared variable to super': '''
class AppDio extends DioForNative {
  AppDio() : super(opts);
}

void change() {
  final e = AppDio();
  e.options.baseUrl = 'https://new.example.test/v2';
  e.options.method = 'POST';
}
''',
      'a receiver typed by a type parameter bounded by Dio': '''
void replace<T extends Dio>(T e) {
  e.options = BaseOptions(baseUrl: 'https://new.example.test/v2', method: 'POST');
}

void change() => replace(d);
''',
      'a receiver typed by a type parameter bounded by BaseOptions': '''
void tweak<T extends BaseOptions>(T o) {
  o.baseUrl = 'https://new.example.test/v2';
  o.method = 'POST';
}

void change() => tweak(d.options);
''',
      'a receiver typed by a type parameter bounded by another one': '''
void replace<T extends Dio, S extends T>(S e) {
  e.options = BaseOptions(baseUrl: 'https://new.example.test/v2', method: 'POST');
}

void change() => replace<Dio, Dio>(d);
''',
      'a dio made from an alias of the shared variable': '''
void change() {
  final same = opts;
  final e = Dio(same);
  e.options.baseUrl = 'https://new.example.test/v2';
  e.options.method = 'POST';
}
''',
      'a dio made from a constructor parameter': '''
class Api {
  Api(BaseOptions o) : client = Dio(o);
  final Dio client;
}

void change() {
  final api = Api(opts);
  api.client.options.baseUrl = 'https://new.example.test/v2';
  api.client.options.method = 'POST';
}
''',
      'a dio made from options of unknown origin': '''
BaseOptions pick() => opts;

void change() {
  final e = Dio(pick());
  e.options.baseUrl = 'https://new.example.test/v2';
  e.options.method = 'POST';
}
''',
      'an extension that replaces options on its own receiver': '''
extension Reset on Dio {
  void reset() {
    options = BaseOptions(baseUrl: 'https://new.example.test/v2', method: 'POST');
  }
}

void change() => d.reset();
''',
      'an extension that writes its own receiver\'s base': '''
extension Tweak on BaseOptions {
  void tweak() {
    baseUrl = 'https://new.example.test/v2';
    method = 'POST';
  }
}

void change() => d.options.tweak();
''',
      'a receiver typed as the mixin that declares baseUrl': '''
void tweak(OptionsMixin o) {
  o.baseUrl = 'https://new.example.test/v2';
}

void change() {
  tweak(d.options);
  d.options.method = 'POST';
}
''',
      'a project subclass whose options getter returns the shared variable': '''
class AppDio extends DioForNative {
  AppDio() : super(opts);

  @override
  BaseOptions get options => opts;
}

void change() {
  AppDio()
    ..options = BaseOptions()
    ..options.baseUrl = 'https://new.example.test/v2'
    ..options.method = 'POST';
}
''',
      'a project subclass whose getter ignores the options it was given': '''
class AppDio extends DioForNative {
  @override
  BaseOptions get options => d.options;
}

void change() {
  AppDio()
    ..options = BaseOptions(baseUrl: 'https://other.example.test')
    ..options.baseUrl = 'https://new.example.test/v2'
    ..options.method = 'POST';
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
    test('sharing without a write keeps every base', () async {
      final result = await scan('''
void change() {
  final e = Dio(d.options);
  final f = Dio()..options = opts;
  e.interceptors;
  f.interceptors;
}
''');
      final fact = factIn(result, 'run');
      expect(fact['channel'], '/v1/orders');
      expect(fact['authority'], 'old.example.test');
      expect(fact['method'], 'GET');
      expectControlKept(result);
    });

    test('a write to a dio that owns its options stays with it', () async {
      final result = await scan('''
final own = Dio(BaseOptions(baseUrl: 'https://own.example.test/v1'));

void change() {
  own.options.baseUrl = 'https://new.example.test/v2';
  final fresh = Dio()..options = BaseOptions(method: 'POST');
  fresh.options.baseUrl = 'https://new.example.test/v2';
}

Future<void> viaOwn() => own.request('/orders');
''');
      final own = factIn(result, 'viaOwn');
      expect(own['channel'], '/orders');
      expect(own.containsKey('authority'), isFalse);
      final fact = factIn(result, 'run');
      expect(fact['channel'], '/v1/orders');
      expect(fact['authority'], 'old.example.test');
      expectControlKept(result);
    });
  });
}
