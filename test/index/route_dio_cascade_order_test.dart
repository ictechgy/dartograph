import 'dart:io';

import 'package:dartograph/src/index/route_call_index.dart';
import 'package:test/test.dart';

import '../support/route_fixture_support.dart';

/// cascade 절 안의 dio 호출이 그 호출보다 **앞선** 절만 반영한 설정으로 읽히는지
/// 본다.
///
/// `Dio(old)..request('/early')..options = next..request('/orders')`의 두 호출은
/// 수신 객체가 같은 `Dio(old)`지만, 실행 시점의 설정이 다르다. 사례마다 따로
/// 스캔한다. 모든 입력은 같은 머리말로 시작하고, 요청 경로로 사실을 가린다.
void main() {
  const prelude = '''
import 'package:dio/dio.dart';

final old = BaseOptions(baseUrl: 'https://old.example.test/v1');
final next = BaseOptions(baseUrl: 'https://new.example.test/v2', method: 'POST');
BaseOptions make() => BaseOptions();
''';

  Future<RouteCallIndexResult> scan(String body) async {
    final root = await Directory.systemTemp.createTemp('dartograph-route');
    addTearDown(() => root.delete(recursive: true));
    await writeRoutePackage(root, 'app', {'lib/a.dart': '$prelude\n$body'});
    return indexRouteCalls(root.path);
  }

  /// 요청 경로가 [path]로 끝나는 사실이다.
  Map<String, Object?> factFor(RouteCallIndexResult result, String path) =>
      result.facts.singleWhere(
        (fact) => (fact['channel'] as String?)?.endsWith(path) ?? false,
      );

  void expectOld(RouteCallIndexResult result, String path) {
    final fact = factFor(result, path);
    expect(fact['channel'], '/v1$path');
    expect(fact['authority'], 'old.example.test');
    expect(fact['method'], 'GET');
    expect(fact['dynamic'], isFalse);
  }

  void expectNew(RouteCallIndexResult result, String path) {
    final fact = factFor(result, path);
    expect(fact['channel'], '/v2$path');
    expect(fact['authority'], 'new.example.test');
    expect(fact['method'], 'POST');
    expect(fact['dynamic'], isFalse);
  }

  void expectUnknown(RouteCallIndexResult result, String path) {
    final fact = factFor(result, path);
    expect(fact['channel'], path);
    expect(fact['pathAnchor'], 'base');
    expect(fact.containsKey('authority'), isFalse);
    expect(fact['method'], isNull);
    expect(fact['methodDynamic'], isTrue);
  }

  group('a call that is a cascade section', () {
    test('after the options were replaced reads the new options', () async {
      final result = await scan('''
void run() {
  Dio(old)
    ..request('/early')
    ..options = next
    ..request('/orders');
}
''');
      expectOld(result, '/early');
      expectNew(result, '/orders');
    });

    test('before the replacement keeps the options it started with', () async {
      final result = await scan('''
void run() {
  Dio(old)
    ..request('/early')
    ..options = next;
}
''');
      expectOld(result, '/early');
    });

    test('after a write to the options content reads that write', () async {
      final result = await scan('''
void run() {
  Dio(BaseOptions(baseUrl: 'https://old.example.test/v1'))
    ..request('/early')
    ..options.baseUrl = 'https://new.example.test/v2'
    ..options.method = 'POST'
    ..request('/orders');
}
''');
      expectOld(result, '/early');
      expectNew(result, '/orders');
    });

    test('reads the replacement when the section goes on after the '
        'call', () async {
      final result = await scan('''
void run() {
  Dio(old)
    ..options = next
    ..request('/orders').then((_) {});
}
''');
      expectNew(result, '/orders');
    });

    test('is unknown after a replacement that cannot be read', () async {
      final result = await scan('''
void run() {
  Dio(old)
    ..request('/early')
    ..options = make()
    ..request('/orders');
}
''');
      expectOld(result, '/early');
      expectUnknown(result, '/orders');
    });

    test('is unknown after a compound assignment', () async {
      final result = await scan('''
void run() {
  Dio(old)
    ..options.baseUrl += '/more'
    ..request('/orders');
}
''');
      expectUnknown(result, '/orders');
    });

    test('is unknown when a cascade that wraps another replaces the '
        'options', () async {
      // 바깥 cascade의 대상이 생성식이 아니라 또 다른 cascade다 — 어느 dio의
      // 설정을 바꾸는지 따라가지 않고 모른다고 둔다.
      final result = await scan('''
void run() {
  (Dio(old)..request('/early'))
    ..request('/middle')
    ..options = next
    ..request('/orders');
}
''');
      expectUnknown(result, '/early');
      expectUnknown(result, '/middle');
      expectUnknown(result, '/orders');
    });

    test('reads the inner cascade when one wraps another', () async {
      final result = await scan('''
void run() {
  (Dio(old)
        ..request('/early')
        ..options = next)
    ..request('/orders');
}
''');
      expectOld(result, '/early');
      expectNew(result, '/orders');
    });

    test('does not take a write to another object for its own', () async {
      final result = await scan('''
void run() {
  Dio(old)
    ..interceptors.add(Interceptor())
    ..request('/orders');
}
''');
      expectOld(result, '/orders');
    });
  });

  group('controls', () {
    test('a call on the whole cascade reads every section', () async {
      final result = await scan('''
void run() {
  (Dio(old)..options = next).request('/orders');
}
''');
      expectNew(result, '/orders');
    });

    test('a variable that holds the cascade reads every section', () async {
      final result = await scan('''
void run() {
  final e = Dio(old)
    ..request('/early')
    ..options = next
    ..request('/orders');
  e.request('/late');
}
''');
      expectOld(result, '/early');
      expectNew(result, '/orders');
      expectNew(result, '/late');
    });

    test('a cascade on a variable that replaces its options is '
        'unknown', () async {
      final result = await scan('''
final d = Dio(old);

void run() {
  d
    ..request('/early')
    ..options = next
    ..request('/orders');
}
''');
      expectUnknown(result, '/early');
      expectUnknown(result, '/orders');
    });
  });
}
