import 'dart:io';

import 'package:dartograph/src/index/http_wrappers.dart';
import 'package:dartograph/src/index/route_call_index.dart';
import 'package:test/test.dart';

import '../support/route_fixture_support.dart';

/// 요청이 사실도 한계도 없이 빠지던 호출 모양의 회귀다.
void main() {
  Future<RouteCallIndexResult> scan(
    String source, {
    List<HttpWrapperDeclaration> wrappers = const [],
  }) async {
    final root = await Directory.systemTemp.createTemp('dartograph-route');
    addTearDown(() => root.delete(recursive: true));
    await writeRoutePackage(root, 'app', {'lib/a.dart': source});
    return indexRouteCalls(root.path, wrappers: wrappers);
  }

  String? coverage(RouteCallIndexResult result) => result.limitations
      .where((line) => line.startsWith('route-call-coverage:'))
      .firstOrNull;

  test('request functions used as values are counted', () async {
    final result = await scan('''
import 'package:dio/dio.dart';
import 'package:http/http.dart' as http;
import 'package:http/http.dart' show Request, get;

final dio = Dio();
void top() {
  final f = http.get;
  f(Uri.parse('https://h.example.test/tear'));
}
void bare() => run(get);
void method() => ['/m1'].forEach(dio.get);
void client(http.Client client) => run(client.get);
void constructed() => run(Request.new);
void run(Function f) {}
''');
    expect(result.facts, isEmpty);
    expect(coverage(result), contains('5 call site(s)'));
    expect(coverage(result), contains('(tear-off 5)'));
  });

  test('requests through a client that overrides the method are '
      'counted', () async {
    final result = await scan('''
import 'package:dio/dio.dart';
import 'package:http/http.dart' as http;

class AuthClient extends http.BaseClient {
  @override
  Future<http.Response> get(Uri url, {Map<String, String>? headers}) =>
      super.get(url);
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      throw UnimplementedError();
}

abstract class AppDio implements Dio {
  @override
  Future<Response<T>> get<T>(String path, {Object? data, Map<String, dynamic>? queryParameters, Options? options});
}

void http1() => AuthClient().get(Uri.parse('https://h.example.test/over'));
void dio1(AppDio dio) => dio.get('/x');
void inherited() => AuthClient().post(Uri.parse('https://h.example.test/kept'));
''');
    expect(coverage(result), contains('2 call site(s)'));
    expect(coverage(result), contains('(overridden client 2)'));
    // 재정의하지 않은 메서드는 라이브러리의 의미 그대로다.
    expect(
      result.facts.singleWhere((fact) => fact['method'] == 'POST')['channel'],
      '/kept',
    );
  });

  test('a wider static type does not hide the overriding client', () async {
    final result = await scan('''
import 'package:dio/dio.dart';
import 'package:http/http.dart' as http;

class Rewrite extends http.BaseClient {
  @override
  Future<http.Response> get(Uri url, {Map<String, String>? headers}) =>
      super.get(Uri.parse('https://h.example.test/replaced'));
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      throw UnimplementedError();
}

class Logging extends http.BaseClient {
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      throw UnimplementedError();
}

abstract class AppDio implements Dio {
  factory AppDio() => throw UnimplementedError();
  @override
  Future<Response<T>> get<T>(String path, {Object? data, Map<String, dynamic>? queryParameters, Options? options});
}

final http.Client top = Rewrite();
final http.Client plain = http.Client();
final http.Client logging = Logging();
final Dio dio = AppDio();

class Api {
  final http.Client field = Rewrite();
  void run() => field.get(Uri.parse('https://h.example.test/never/field'));
}

void topLevel() => top.get(Uri.parse('https://h.example.test/never/top'));
void local() {
  final http.Client client = Rewrite();
  client.get(Uri.parse('https://h.example.test/never/local'));
}
void either(bool test) {
  final http.Client client = test ? Rewrite() : http.Client();
  client.get(Uri.parse('https://h.example.test/never/either'));
}
void dioCall() => dio.get('/never/dio');

void inherited() => top.post(Uri.parse('https://h.example.test/kept/post'));
void other() => plain.get(Uri.parse('https://h.example.test/kept/plain'));
void sender() => logging.get(Uri.parse('https://h.example.test/kept/send'));
''');
    expect(
      [for (final fact in result.facts) fact['channel']],
      unorderedEquals([
        '/replaced', '/kept/post', '/kept/plain', '/kept/send', //
      ]),
    );
    expect(coverage(result), contains('5 call site(s)'));
    expect(coverage(result), contains('(overridden client 5)'));
  });

  test('look-alikes, comments and combinators are not counted', () async {
    final result = await scan('''
import 'package:http/http.dart' as http;
import 'package:http/http.dart' show get;

/// See [http.get] and [get].
class Cache {
  String get(String key) => key;
}
void run() {
  final f = Cache().get;
  f('k');
  Cache().get('k');
  http.get(Uri.parse('https://h.example.test/a'));
}
''');
    expect(result.facts.single['channel'], '/a');
    expect(coverage(result), isNull);
  });

  test('declared wrappers replace the tear-off in their body', () async {
    final result = await scan(
      '''
import 'package:http/http.dart' as http;

Future<void> call(String path) => retry(http.get, path);
Future<void> retry(Function f, String path) async {}
void run() => call('/users');
''',
      wrappers: parseHttpWrappers('''
{"format":"http-wrappers","version":1,"wrappers":[{"language":"dart",
"kind":"function","owner":"package:app/a.dart","name":"call",
"pathArg":{"index":0},"defaultMethod":"GET","pathAnchor":"base"}]}
'''),
    );
    expect(result.facts.single['channel'], '/users');
    expect(coverage(result), isNull);
  });
}
