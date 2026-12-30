import 'dart:io';

import 'package:dartograph/src/index/route_call_index.dart';
import 'package:test/test.dart';

import '../support/route_fixture_support.dart';

/// 빌드 설정(`-D` 정의, 조건부 import)에 따라 달라지는 값을 확정 경로·host로 내던
/// 경우의 회귀다. analyzer는 `-D`를 몰라 기본값으로 평가한다.
void main() {
  Future<RouteCallIndexResult> scan(Map<String, String> files) async {
    final root = await Directory.systemTemp.createTemp('dartograph-route');
    addTearDown(() => root.delete(recursive: true));
    await writeRoutePackage(root, 'app', files);
    return indexRouteCalls(root.path);
  }

  Map<String, Object?> factIn(RouteCallIndexResult result, String symbol) =>
      result.facts.singleWhere(
        (fact) =>
            (fact['symbol'] as Map<String, Object?>?)?['qualifiedName'] ==
            symbol,
      );

  void expectBase(
    RouteCallIndexResult result,
    String symbol,
    String? template,
  ) {
    final fact = factIn(result, symbol);
    expect(fact['channel'], template, reason: symbol);
    expect(fact['pathAnchor'], 'base', reason: symbol);
    expect(fact.containsKey('authority'), isFalse, reason: symbol);
  }

  Matcher counts(int count) =>
      contains(startsWith('route-environment-values: $count URL, '));

  final clean = isNot(contains(startsWith('route-environment-values:')));

  test('dart-define constants are values, not their defaults', () async {
    final result = await scan({
      'lib/a.dart': r'''
import 'package:dio/dio.dart';
import 'package:http/http.dart' as http;

const apiBase = String.fromEnvironment('API_BASE', defaultValue: 'https://dev.example.test/v1');
const versioned = '$apiBase/v2';
const isProd = bool.fromEnvironment('dart.vm.product');
const host = isProd ? 'https://prod.example.test/api' : 'https://dev.example.test/debug';
const hasKey = bool.hasEnvironment('KEY');
const keyed = hasKey ? 'https://a.example.test/a' : 'https://b.example.test/b';
const unset = String.fromEnvironment('API_X');
const fixed = 'https://fixed.example.test/v1';

Future<void> direct() => http.get(Uri.parse('$apiBase/users'));
Future<void> nested() => http.get(Uri.parse('$versioned/users'));
Future<void> chosen() => http.get(Uri.parse('$host/users'));
Future<void> present() => http.get(Uri.parse('$keyed/users'));
Future<void> empty() => http.get(Uri.parse('$unset/users'));
Future<void> client() => Dio(BaseOptions(baseUrl: apiBase)).get('/users');
Future<void> local() {
  const base = String.fromEnvironment('B', defaultValue: 'https://b.example.test/b');
  return http.get(Uri.parse('$base/users'));
}
Future<void> control() => http.get(Uri.parse('$fixed/users'));
''',
    });
    for (final symbol in [
      'direct', 'chosen', 'present', 'empty', 'client', 'local', //
    ]) {
      expectBase(result, symbol, '/users');
    }
    // 달라지는 조각만 값이다 — 뒤의 리터럴은 남는다.
    expectBase(result, 'nested', '/v2/users');
    expect(factIn(result, 'control')['channel'], '/v1/users');
    expect(factIn(result, 'control')['authority'], 'fixed.example.test');
    expect(result.limitations, counts(7));
  });

  test('constants of other packages that read the environment count', () async {
    final root = await Directory.systemTemp.createTemp('dartograph-route');
    addTearDown(() => root.delete(recursive: true));
    await writeRoutePackage(root, 'app', {
      'lib/a.dart': r'''
import 'package:http/http.dart' as http;
import 'package:foundation/foundation.dart';

const host = kReleaseMode ? 'https://p.example.test/p' : 'https://d.example.test/d';
const plain = kPlain ? 'https://p.example.test/p' : 'https://d.example.test/d';
Future<void> release() => http.get(Uri.parse('$host/users'));
Future<void> control() => http.get(Uri.parse('$plain/users'));
''',
      'vendor/foundation/lib/foundation.dart': '''
const bool kReleaseMode = bool.fromEnvironment('dart.vm.product');
const bool kPlain = true;
''',
    });
    final config = File('${root.path}/.dart_tool/package_config.json');
    config.writeAsStringSync(
      config.readAsStringSync().replaceFirst(
        '"packages":[',
        '"packages":[{"name":"foundation","rootUri":"../vendor/foundation/",'
            '"packageUri":"lib/","languageVersion":"3.11"},',
      ),
    );
    final result = await indexRouteCalls(root.path);
    expectBase(result, 'release', '/users');
    expect(factIn(result, 'control')['channel'], '/p/users');
    expect(result.limitations, counts(1));
  });

  test('retrofit and chopper annotations keep only build-independent '
      'fields', () async {
    final result = await scan({
      'lib/r.dart': '''
import 'package:retrofit/retrofit.dart';

const apiBase = String.fromEnvironment('API', defaultValue: 'https://dev.example.test/v1');
const mePath = String.fromEnvironment('ME', defaultValue: '/me');

@RestApi(baseUrl: apiBase)
abstract class Api {
  @GET('/me')
  Future<void> me();
}

@RestApi(baseUrl: 'https://fixed.example.test/v1')
abstract class Fixed {
  @GET('/me')
  Future<void> me();
  @GET(mePath)
  Future<void> env();
}

class ProjectApi extends RestApi {
  const ProjectApi()
    : super(
        baseUrl: const String.fromEnvironment(
          'P',
          defaultValue: 'https://p.example.test/p',
        ),
      );
}

@ProjectApi()
abstract class Custom {
  @GET('/me')
  Future<void> me();
}
''',
      'lib/c.dart': '''
import 'package:chopper/chopper.dart';

const apiBase = String.fromEnvironment('API', defaultValue: '/v1');

@ChopperApi(baseUrl: apiBase)
abstract class Service extends ChopperService {
  @Get(path: '/me')
  Future<void> me();
  @Get()
  Future<void> root();
}

@ChopperApi(baseUrl: '/v1')
abstract class Plain extends ChopperService {
  @Get(path: '/me')
  Future<void> me();
}
''',
    });
    expectBase(result, 'Api.me', '/me');
    expectBase(result, 'Custom.me', '/me');
    expectBase(result, 'Service.me', '/me');
    expect(factIn(result, 'Service.root')['dynamic'], isTrue);
    expect(factIn(result, 'Fixed.env')['dynamic'], isTrue);
    expect(factIn(result, 'Fixed.me')['channel'], '/v1/me');
    expect(factIn(result, 'Fixed.me')['authority'], 'fixed.example.test');
    expect(factIn(result, 'Plain.me')['channel'], '/v1/me');
    expect(result.limitations, counts(4));
  });

  test('declarations chosen by a conditional import are values', () async {
    const io = '''
import 'fixed.dart';
import 'package:http/http.dart' as http;
const base = 'https://io.example.test/io';
final uri = Uri.parse('https://io.example.test/io/uri');
class Config { static const base = 'https://io.example.test/io'; }
Future<void> inside() => http.get(Uri.parse('\$base/users'));
Future<void> insideFixed() => http.get(Uri.parse('\$fixed/users'));
''';
    final result = await scan({
      'lib/cfg_io.dart': io,
      'lib/cfg_web.dart': io
          .replaceAll('io.example.test/io', 'web.example.test/web')
          .replaceAll('inside', 'web'),
      'lib/fixed.dart': "const fixed = 'https://fixed.example.test/f';",
      'lib/cfg.dart': '''
export 'cfg_io.dart' if (dart.library.js_interop) 'cfg_web.dart';
export 'fixed.dart';
''',
      'lib/a.dart': r'''
import 'cfg_io.dart' if (dart.library.js_interop) 'cfg_web.dart';
import 'package:http/http.dart' as http;
Future<void> imported() => http.get(Uri.parse('$base/users'));
Future<void> member() => http.get(Uri.parse('${Config.base}/users'));
Future<void> held() => http.get(uri);
''',
      'lib/b.dart': r'''
import 'cfg.dart';
import 'package:http/http.dart' as http;
const wrapped = '$base/v1';
Future<void> exported() => http.get(Uri.parse('$base/users'));
Future<void> derived() => http.get(Uri.parse('$wrapped/users'));
Future<void> barrelFixed() => http.get(Uri.parse('$fixed/users'));
''',
      'lib/c.dart': r'''
import 'cfg_io.dart';
import 'package:http/http.dart' as http;
Future<void> plain() => http.get(Uri.parse('$base/users'));
''',
    });
    expectBase(result, 'imported', '/users');
    expectBase(result, 'member', '/users');
    expectBase(result, 'exported', '/users');
    expectBase(result, 'derived', '/v1/users');
    expect(factIn(result, 'held')['dynamic'], isTrue);
    // 조건 없이 가져온 선언과 그 라이브러리 안의 사용은 확정이다.
    expect(factIn(result, 'plain')['channel'], '/io/users');
    expect(factIn(result, 'inside')['channel'], '/io/users');
    expect(factIn(result, 'insideFixed')['channel'], '/f/users');
    expect(factIn(result, 'barrelFixed')['channel'], '/f/users');
    expect(result.limitations, counts(5));
  });

  test('two prefixes of one target are judged separately', () async {
    const io = '''
const url = 'https://io.example.test/ios';
class Config { static const url = 'https://io.example.test/ios'; }
''';
    final result = await scan({
      'lib/io.dart': io,
      'lib/web.dart': io.replaceAll(
        'io.example.test/ios',
        'web.example.test/web',
      ),
      'lib/a.dart': '''
import 'io.dart' if (dart.library.js_interop) 'web.dart' as cfg;
import 'io.dart' as fixed;
import 'package:http/http.dart' as http;
Future<void> chosen() => http.get(Uri.parse('\${cfg.url}/users'));
Future<void> chosenMember() => http.get(Uri.parse('\${cfg.Config.url}/users'));
Future<void> plain() => http.get(Uri.parse('\${fixed.url}/users'));
Future<void> plainMember() => http.get(Uri.parse('\${fixed.Config.url}/users'));
''',
    });
    expectBase(result, 'chosen', '/users');
    expectBase(result, 'chosenMember', '/users');
    for (final symbol in ['plain', 'plainMember']) {
      final fact = factIn(result, symbol);
      expect(fact['channel'], '/ios/users', reason: symbol);
      expect(fact['authority'], 'io.example.test', reason: symbol);
    }
    expect(result.limitations, counts(2));
  });

  test('constructors called without being written are followed', () async {
    const environment = '''
const String.fromEnvironment('BASE', defaultValue: 'https://dev.example.test/api')''';
    String source(String declarations) =>
        '''
import 'package:retrofit/retrofit.dart';
class EnvApi extends RestApi {
  const EnvApi() : super(baseUrl: $environment);
}
class FixedApi extends RestApi {
  const FixedApi() : super(baseUrl: 'https://fixed.example.test/v1');
}
mixin Tag {}
$declarations
@Api()
abstract class Client { @GET('/me') Future<void> load(); }
''';
    for (final (declaration, dependent) in [
      ('class Api extends EnvApi { const Api(); }', true),
      ('class Api extends EnvApi { const Api() : super(); }', true),
      ('class Api = EnvApi with Tag;', true),
      (
        'class Mid extends EnvApi { const Mid(); }\n'
            'class Api extends Mid { const Api(); }',
        true,
      ),
      (
        'class Real extends EnvApi implements Api { const Real(); }\n'
            'abstract class Api implements RestApi { const factory Api() = Real; }',
        true,
      ),
      ('class Api extends FixedApi { const Api(); }', false),
      ('class Api = FixedApi with Tag;', false),
    ]) {
      final result = await scan({'lib/a.dart': source(declaration)});
      final fact = factIn(result, 'Client.load');
      if (dependent) {
        expectBase(result, 'Client.load', '/me');
        expect(result.limitations, counts(1), reason: declaration);
      } else {
        expect(fact['channel'], '/v1/me', reason: declaration);
        expect(fact['authority'], 'fixed.example.test', reason: declaration);
        expect(result.limitations, clean, reason: declaration);
      }
    }
  });

  test('a shared constructor graph is judged once per constructor', () async {
    // 단계마다 두 생성자가 앞 단계의 두 생성자를 쓴다. 경로 수는 2^30이다.
    final source = StringBuffer('''
import 'package:http/http.dart' as http;
class A0 { const A0(); }
class B0 { const B0(); }
''');
    const depth = 30;
    for (var step = 1; step <= depth; step++) {
      for (final name in ['A', 'B']) {
        source.writeln(
          'class $name$step { const $name$step('
          '[Object a = const A${step - 1}(), Object b = const B${step - 1}()]); }',
        );
      }
    }
    source.write('''
class Config {
  const Config(this.url, [Object a = const A$depth()]);
  final String url;
}
const url = Config('x') == Config('y') ? '/never' : '/users';
Future<void> run() => http.get(Uri.parse('https://h.example.test\$url'));
''');
    final watch = Stopwatch()..start();
    final result = await scan({'lib/a.dart': source.toString()});
    expect(factIn(result, 'run')['channel'], '/users');
    expect(watch.elapsed, lessThan(const Duration(seconds: 20)));
  });

  test('build-independent projects report no environment limitation', () async {
    final result = await scan({
      'lib/a.dart': r'''
import 'package:http/http.dart' as http;
const debug = bool.fromEnvironment('DEBUG');
const base = 'https://h.example.test/v1';
Future<void> run() async {
  if (debug) print(base);
  await http.get(Uri.parse('$base/users'));
}
''',
    });
    expect(factIn(result, 'run')['channel'], '/v1/users');
    expect(result.limitations, clean);
  });

  test('many local variables in one function resolve in linear time', () async {
    Future<Duration> measure(int count) async {
      final source = StringBuffer(
        "import 'package:http/http.dart' as http;\nvoid run() {\n",
      );
      for (var index = 0; index < count; index++) {
        source
          ..writeln("  final u$index = '/p$index';")
          ..writeln(
            "  http.get(Uri.parse('https://h.example.test\$u$index'));",
          );
      }
      source.writeln('}');
      final watch = Stopwatch()..start();
      final result = await scan({'lib/a.dart': source.toString()});
      expect(
        {for (final fact in result.facts) fact['channel']},
        {for (var index = 0; index < count; index++) '/p$index'},
      );
      return watch.elapsed;
    }

    await measure(100);
    // 변수마다 본문을 다시 훑던 때는 8,000개에 28초가 걸렸다.
    expect(await measure(8000), lessThan(const Duration(seconds: 15)));
  });
}
