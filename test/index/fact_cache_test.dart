import 'dart:convert';
import 'dart:io';

import 'package:dartograph/src/core/fact_cache.dart';
import 'package:dartograph/src/core/retention_reason.dart';
import 'package:dartograph/src/export/graph_exporter.dart';
import 'package:dartograph/src/index/analyzer_graph_index.dart';
import 'package:dartograph/src/index/incremental_cache.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  test(
    'file fact cache round-trips payloads and rejects unsafe keys',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'dartograph-file-cache.',
      );
      addTearDown(() => directory.delete(recursive: true));
      final cache = FileFactCache(directory);
      final key = 'a' * 64;

      expect(await cache.read(key), isNull);
      await cache.write(key, '{"value":1}');
      expect(await cache.read(key), '{"value":1}');
      await cache.write(key, '{"value":2}');
      expect(await cache.read(key), '{"value":2}');
      await expectLater(cache.read('../outside'), throwsArgumentError);
      await expectLater(cache.write('../outside', 'bad'), throwsArgumentError);
    },
  );

  test(
    'file fact cache writes through an exclusive temp and reads regular '
    'files only',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'dartograph-file-cache.',
      );
      addTearDown(() => directory.delete(recursive: true));
      final cache = FileFactCache(directory);
      final key = 'b' * 64;
      // 예전의 고정 임시 이름 자리에 심어 둔 링크를 따라가 쓰지 않는다.
      final victim = File(p.join(directory.path, 'victim'));
      Link(
        p.join(directory.path, '$key.json.tmp.$pid'),
      ).createSync(victim.path);

      // 같은 키의 동시 쓰기가 임시 파일을 나눠 쓰지 않는다.
      await Future.wait([
        for (var index = 0; index < 8; index++)
          cache.write(key, '{"writer":$index}' * 2000),
      ]);

      expect(victim.existsSync(), isFalse);
      final stored = (await cache.read(key))!;
      expect(stored, matches(RegExp(r'^(\{"writer":(\d)\})(\1)+$')));
      expect(
        directory.listSync().map((entry) => p.basename(entry.path)).toSet(),
        {'$key.json', '$key.json.tmp.$pid'},
      );

      // 캐시 자리의 FIFO는 열기 전에 거부한다(쓰는 쪽이 없으면 영구 대기한다).
      final fifoKey = 'c' * 64;
      final made = await Process.run('mkfifo', [
        p.join(directory.path, '$fifoKey.json'),
      ]);
      expect(made.exitCode, 0, reason: '${made.stderr}');
      await expectLater(
        cache.read(fifoKey).timeout(const Duration(seconds: 10)),
        throwsFormatException,
      );
    },
    skip: Platform.isWindows ? 'the fixture uses POSIX links and FIFOs' : false,
  );

  test('default cache location is outside the analyzed project', () async {
    final root = await Directory.systemTemp.createTemp(
      'dartograph-untrusted-project.',
    );
    addTearDown(() => root.delete(recursive: true));
    final cacheBase = p.join(root.parent.path, 'trusted-user-cache');

    final directory = defaultAnalyzerCacheDirectory(
      await root.resolveSymbolicLinks(),
      environment: {
        'HOME': cacheBase,
        'LOCALAPPDATA': cacheBase,
        'XDG_CACHE_HOME': cacheBase,
      },
    );

    expect(directory, isNotNull);
    expect(p.isWithin(root.path, directory!.path), isFalse);
    expect(p.basename(directory.path), matches(RegExp(r'^[a-f0-9]{64}$')));
  });

  test('user cache fact directories sit under the project cache', () async {
    final root = await Directory.systemTemp.createTemp(
      'dartograph-untrusted-project.',
    );
    addTearDown(() => root.delete(recursive: true));
    final cacheBase = p.join(root.parent.path, 'trusted-user-cache');
    final environment = {
      'HOME': cacheBase,
      'LOCALAPPDATA': cacheBase,
      'XDG_CACHE_HOME': cacheBase,
    };
    final canonical = await root.resolveSymbolicLinks();

    final single = defaultIncrementalCacheDirectory(
      canonical,
      aggregateWorkspace: false,
      environment: environment,
    )!;
    final aggregated = defaultIncrementalCacheDirectory(
      canonical,
      aggregateWorkspace: true,
      environment: environment,
    )!;

    // 두 모드는 설정 지문이 달라 한 파일을 공유하지 않는다.
    expect(p.basename(single.path), 'incremental');
    expect(p.basename(aggregated.path), 'incremental-workspace');
    for (final directory in [single, aggregated]) {
      expect(p.isWithin(root.path, directory.path), isFalse);
      expect(p.isWithin(cacheBase, directory.path), isTrue);
      expect(
        p.basename(p.dirname(directory.path)),
        matches(RegExp(r'^[a-f0-9]{64}$')),
      );
    }
    // 기준 변수가 없으면 위치를 정하지 않는다(호출자가 limitation을 단다).
    expect(
      defaultIncrementalCacheDirectory(
        canonical,
        aggregateWorkspace: false,
        environment: const {},
      ),
      isNull,
    );
    expect(
      () => AnalyzerGraphIndex(
        incremental: IncrementalCache(p.join(cacheBase, 'facts')),
        incrementalInUserCache: true,
      ),
      throwsArgumentError,
    );
  });

  test(
    'analyzer cache reuses, invalidates, and repairs facts safely',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'dartograph-analysis-cache.',
      );
      addTearDown(() => root.delete(recursive: true));
      await File('${root.path}/pubspec.yaml').writeAsString('''
name: cache_fixture
environment:
  sdk: ^3.11.0
''');
      await Directory('${root.path}/lib').create();
      final source = File('${root.path}/lib/cache_fixture.dart');
      await source.writeAsString('class First {}\n');
      final cache = _MemoryFactCache();
      final index = AnalyzerGraphIndex(cache: cache);

      final first = await index.index(root.path);
      final second = await index.index(root.path);
      // dup이 아닌 실행은 결과 항목만 읽는다. 분석 한 번은 결과 항목과 dup 토큰
      // 항목을 함께 쓴다([_MemoryFactCache]).
      expect(cache.readCount, 2);
      expect(cache.writeCount, 2);
      expect(
        GraphExporter.json(second.graph.snapshot()),
        GraphExporter.json(first.graph.snapshot()),
      );
      // 캐시 히트(=decode 왕복)도 정점 의미를 그대로 보존한다 — json 출력에
      // 실리지 않는 isLibrary까지 포함해 노드 동등성으로 고정한다.
      expect(second.graph.snapshot().nodes, first.graph.snapshot().nodes);
      expect(
        second.graph.node('project:lib/cache_fixture.dart')!.isLibrary,
        isTrue,
        reason: '라이브러리 정점은 생산·캐시 왕복 모두 isLibrary=true다',
      );

      await source.writeAsString('class First {}\nclass Second {}\n');
      final changed = await index.index(root.path);
      expect(cache.writeCount, 4);
      expect(
        changed.graph.nodes.keys,
        contains('project:lib/cache_fixture.dart::Second'),
      );

      // 바뀐 입력의 결과 항목(정점이 든 항목)을 망가뜨린다. 토큰 항목은 dup만 읽는다.
      final changedKey = cache.values.keys.lastWhere(
        (key) => cache.values[key]!.contains('"nodes"'),
      );
      final typeCorrupt = jsonDecode(cache.values[changedKey]!) as Map;
      typeCorrupt['limitationDetails'] = [1];
      cache.values[changedKey] = jsonEncode(typeCorrupt);
      final eagerlyRepaired = await index.index(root.path);
      expect(cache.writeCount, 6);
      expect(eagerlyRepaired.limitationDetails, everyElement(isA<String>()));

      for (final key in cache.values.keys.toList()) {
        cache.values[key] = '{';
      }
      final repaired = await index.index(root.path);
      expect(cache.writeCount, 8);
      expect(
        repaired.graph.nodes.keys,
        contains('project:lib/cache_fixture.dart::Second'),
      );

      final uncached = await AnalyzerGraphIndex(
        cache: _FailingFactCache(),
      ).index(root.path);
      expect(
        GraphExporter.json(uncached.graph.snapshot()),
        GraphExporter.json(repaired.graph.snapshot()),
      );
    },
  );

  test('path dependency contents invalidate analyzer facts', () async {
    final workspace = await Directory.systemTemp.createTemp(
      'dartograph-path-cache.',
    );
    addTearDown(() => workspace.delete(recursive: true));
    final dependency = Directory('${workspace.path}/dependency');
    final application = Directory('${workspace.path}/application');
    await Directory('${dependency.path}/lib').create(recursive: true);
    await Directory('${application.path}/lib').create(recursive: true);
    await File('${dependency.path}/pubspec.yaml').writeAsString('''
name: dependency
environment:
  sdk: ^3.11.0
''');
    final dependencySource = File('${dependency.path}/lib/dependency.dart');
    await dependencySource.writeAsString('''
class Framework {
  void callback() {}
}
''');
    await File('${application.path}/pubspec.yaml').writeAsString('''
name: application
environment:
  sdk: ^3.11.0
dependencies:
  dependency:
    path: ../dependency
''');
    await File('${application.path}/lib/main.dart').writeAsString('''
import 'package:dependency/dependency.dart';
class Application extends Framework {
  void callback() {}
}
''');
    final pubGet = await Process.run(Platform.resolvedExecutable, const [
      'pub',
      'get',
      '--offline',
    ], workingDirectory: application.path);
    expect(pubGet.exitCode, 0, reason: pubGet.stderr as String);
    final cache = _MemoryFactCache();
    final index = AnalyzerGraphIndex(cache: cache);
    final callbackId = 'package:application/main.dart::Application.callback';

    final first = await index.index(application.path);
    expect(first.retentionRoots[callbackId], RetentionReason.overrideContract);
    await dependencySource.writeAsString('''
class Framework {
  void renamed() {}
}
''');
    final second = await index.index(application.path);

    expect(second.retentionRoots[callbackId], isNull);
    expect(cache.writeCount, 4);
  });
  test('linked source contents invalidate analyzer facts', () async {
    final root = await Directory.systemTemp.createTemp(
      'dartograph-symlink-cache.',
    );
    addTearDown(() => root.delete(recursive: true));
    await File('${root.path}/pubspec.yaml').writeAsString('''
name: symlink_fixture
environment:
  sdk: ^3.11.0
''');
    await Directory('${root.path}/lib').create();
    // 링크 대상을 순회 대상 디렉터리(bin·example·integration_test·lib·test) 밖에
    // 두어야 대상 파일 자체는 캐시 입력으로 잡히지 않는다. analyzer는 링크 경로를
    // 그대로 분석하므로, 링크가 입력에서 빠지면 캐시만 낡은 사실을 돌려준다.
    await Directory('${root.path}/shared').create();
    final target = File('${root.path}/shared/shared.dart');
    await target.writeAsString('class Alpha {}\n');
    await Link('${root.path}/lib/shared.dart').create('../shared/shared.dart');
    await File('${root.path}/lib/main.dart').writeAsString('''
import 'shared.dart';
void main() {
  Alpha();
}
''');
    final cache = _MemoryFactCache();
    final index = AnalyzerGraphIndex(cache: cache);

    final first = await index.index(root.path);
    expect(
      first.graph.nodes.keys,
      isNot(contains('project:lib/shared.dart::Beta')),
    );

    await target.writeAsString('class Alpha {}\nclass Beta {}\n');
    final second = await index.index(root.path);

    expect(second.graph.nodes.keys, contains('project:lib/shared.dart::Beta'));
    expect(cache.writeCount, 4);
  });

  test('links escaping the package root are recorded as limitations', () async {
    final workspace = await Directory.systemTemp.createTemp(
      'dartograph-link-escape.',
    );
    addTearDown(() => workspace.delete(recursive: true));
    final outside = Directory('${workspace.path}/outside');
    final root = Directory('${workspace.path}/package');
    await outside.create();
    await root.create();
    await File('${root.path}/pubspec.yaml').writeAsString('''
name: escape_fixture
environment:
  sdk: ^3.11.0
''');
    await Directory('${root.path}/lib').create();
    await File('${outside.path}/thing.dart').writeAsString('class Alpha {}\n');
    await Link('${root.path}/lib/linked').create('../../outside');
    await File('${root.path}/lib/main.dart').writeAsString('void main() {}\n');

    final result = await AnalyzerGraphIndex(
      cache: _MemoryFactCache(),
    ).index(root.path);

    // 외부 대상의 내용은 프로젝트 ID의 노드로 올라가지 않지만, 경계를 넘은
    // 사실 자체는 limitation에 드러난다.
    expect(
      result.limitationDetails,
      contains(
        'symlink-escape: lib/linked resolves outside its package root; its '
        'contents are analyzed as project sources',
      ),
    );
  });

  test('content-locked dependency detection follows PUB_CACHE', () async {
    final workspace = await Directory.systemTemp.createTemp(
      'dartograph-pubcache.',
    );
    addTearDown(() => workspace.delete(recursive: true));
    final cache = Directory('${workspace.path}/pub-cache')..createSync();
    final hosted = Directory('${cache.path}/hosted/pub.dev/foo-1.2.3')
      ..createSync(recursive: true);
    final elsewhere = Directory('${workspace.path}/deps/foo')
      ..createSync(recursive: true);
    final environment = {'PUB_CACHE': cache.path};

    // 호출자는 심링크까지 해석한 의존 루트를 넘긴다 — 같은 형태로 검증한다.
    final resolvedHosted = hosted.resolveSymbolicLinksSync();
    expect(
      isContentLockedDependency(resolvedHosted, environment: environment),
      isTrue,
    );
    // 캐시 밖의 path dep는 같은 경로에서 내용이 변하므로 지문 대상이다.
    expect(
      isContentLockedDependency(elsewhere.path, environment: environment),
      isFalse,
    );
    // PUB_CACHE가 없으면 플랫폼 기본 위치만 본다 — 임의 경로는 false다.
    expect(
      isContentLockedDependency(
        hosted.path,
        environment: {'HOME': workspace.path},
      ),
      isFalse,
    );
  });

  test('linked directory contents invalidate analyzer facts', () async {
    final root = await Directory.systemTemp.createTemp(
      'dartograph-symlink-dir-cache.',
    );
    addTearDown(() => root.delete(recursive: true));
    await File('${root.path}/pubspec.yaml').writeAsString('''
name: symlink_dir_fixture
environment:
  sdk: ^3.11.0
''');
    await Directory('${root.path}/lib').create();
    // analyzer는 디렉터리 링크도 따라가 그 아래 소스를 분석 대상에 넣는다.
    // 대상 디렉터리를 순회 대상 밖에 두어, 링크를 따라가지 않으면 그 내용이
    // 캐시 입력에서 통째로 빠지게 만든다.
    await Directory('${root.path}/shared').create();
    final target = File('${root.path}/shared/thing.dart');
    await target.writeAsString('class Alpha {}\n');
    await Link('${root.path}/lib/linked').create('../shared');
    // 자기 디렉터리를 가리키는 링크로 순환 가드를 함께 고정한다. 가드가 없으면
    // 순회가 끝나지 않는다.
    await Link('${root.path}/shared/self').create('../shared');
    await File('${root.path}/lib/main.dart').writeAsString('void main() {}\n');
    final cache = _MemoryFactCache();
    final index = AnalyzerGraphIndex(cache: cache);

    final first = await index.index(root.path);
    expect(
      first.graph.nodes.keys,
      contains('project:lib/linked/thing.dart::Alpha'),
    );
    expect(
      first.graph.nodes.keys,
      isNot(contains('project:lib/linked/thing.dart::Beta')),
    );

    await target.writeAsString('class Alpha {}\nclass Beta {}\n');
    final second = await index.index(root.path);

    expect(
      second.graph.nodes.keys,
      contains('project:lib/linked/thing.dart::Beta'),
    );
    expect(cache.writeCount, 4);
  });

  test(
    'a second link to a linked directory invalidates the cached result',
    () async {
      // 두 번째 링크는 이미 연 디렉터리를 가리켜 열리지 않는다. 그래서 키가 훑는 파일
      // 목록은 그대로다. 그 경로가 키에 없으면 건너뛴 수가 0인 결과를 다시 쓴다.
      final created = await Directory.systemTemp.createTemp(
        'dartograph-duplicate-link-cache.',
      );
      addTearDown(() => created.delete(recursive: true));
      final root = Directory(created.resolveSymbolicLinksSync());
      await File('${root.path}/pubspec.yaml').writeAsString('''
name: duplicate_link_fixture
environment:
  sdk: ^3.11.0
''');
      await Directory('${root.path}/lib').create();
      await Directory('${root.path}/shared').create();
      await File(
        '${root.path}/shared/thing.dart',
      ).writeAsString('class A {}\n');
      await File(
        '${root.path}/lib/main.dart',
      ).writeAsString('void main() {}\n');
      await Link('${root.path}/lib/first').create('../shared');
      final cache = _MemoryFactCache();
      final index = AnalyzerGraphIndex(cache: cache);
      bool skipsOneLink(AnalyzerGraphResult result) =>
          result.limitationDetails.any(
            (detail) => detail.startsWith('symlink-duplicate-directories: 1 '),
          );

      final first = await index.index(root.path);
      expect(
        first.graph.nodes.keys,
        contains('project:lib/first/thing.dart::A'),
      );
      expect(skipsOneLink(first), isFalse);

      await Link('${root.path}/lib/second').create('../shared');
      final second = await index.index(root.path);

      expect(skipsOneLink(second), isTrue);
      expect(
        second.graph.nodes.keys,
        isNot(contains('project:lib/second/thing.dart::A')),
      );
      expect(cache.writeCount, 4);
    },
  );

  test('nested example dependencies invalidate analyzer facts', () async {
    final workspace = await Directory.systemTemp.createTemp(
      'dartograph-nested-package-cache.',
    );
    addTearDown(() => workspace.delete(recursive: true));
    final dependency = Directory('${workspace.path}/dependency');
    final application = Directory('${workspace.path}/application');
    final example = Directory('${application.path}/example');
    await Directory('${dependency.path}/lib').create(recursive: true);
    await Directory('${application.path}/lib').create(recursive: true);
    await Directory('${example.path}/lib').create(recursive: true);
    await File('${dependency.path}/pubspec.yaml').writeAsString('''
name: nested_dependency
environment:
  sdk: ^3.11.0
''');
    final dependencySource = File(
      '${dependency.path}/lib/nested_dependency.dart',
    );
    await dependencySource.writeAsString('''
class Framework {
  void callback() {}
}
''');
    await File('${application.path}/pubspec.yaml').writeAsString('''
name: application
environment:
  sdk: ^3.11.0
''');
    await File(
      '${application.path}/lib/application.dart',
    ).writeAsString('class Application {}\n');
    await File('${example.path}/pubspec.yaml').writeAsString('''
name: nested_example
environment:
  sdk: ^3.11.0
dependencies:
  nested_dependency:
    path: ../../dependency
''');
    await File('${example.path}/lib/main.dart').writeAsString('''
import 'package:nested_dependency/nested_dependency.dart';
class ExampleApplication extends Framework {
  void callback() {}
}
''');
    for (final package in [application, example]) {
      final pubGet = await Process.run(Platform.resolvedExecutable, const [
        'pub',
        'get',
        '--offline',
      ], workingDirectory: package.path);
      expect(pubGet.exitCode, 0, reason: pubGet.stderr as String);
    }
    final cache = _MemoryFactCache();
    final index = AnalyzerGraphIndex(cache: cache);
    const callbackId =
        'package:nested_example/main.dart::ExampleApplication.callback';

    final first = await index.index(application.path);
    expect(first.retentionRoots[callbackId], RetentionReason.overrideContract);
    await dependencySource.writeAsString('''
class Framework {
  void renamed() {}
}
''');
    final second = await index.index(application.path);

    expect(second.retentionRoots[callbackId], isNull);
    expect(cache.writeCount, 4);
  });

  test(
    'dart files outside the standard directories invalidate the cache',
    () async {
      // analyzer는 표준 5디렉터리(lib·bin·test·example·integration_test) 밖의
      // .dart도 import 클로저로 읽는다(tool/ 등). 키가 표준 디렉터리만 세면
      // 그 파일의 변경 후 낡은 해석이 재사용돼 limitation이 사라진다(실측
      // stale hit 재현 사례).
      final root = await Directory.systemTemp.createTemp(
        'dartograph-outside-dir-cache.',
      );
      addTearDown(() => root.delete(recursive: true));
      await File('${root.path}/pubspec.yaml').writeAsString('''
name: outside_dir_cache
environment:
  sdk: ^3.11.0
''');
      await Directory('${root.path}/lib').create();
      await Directory('${root.path}/test').create();
      await Directory('${root.path}/tool').create();
      await File(
        '${root.path}/lib/main.dart',
      ).writeAsString('void main() {}\n');
      await File('${root.path}/test/x_test.dart').writeAsString(
        "import '../tool/helper.dart';\nvoid useHelper() { print(helper()); }\n",
      );
      final helper = File('${root.path}/tool/helper.dart');
      await helper.writeAsString('int helper() => 1;\n');
      final cache = _MemoryFactCache();
      final index = AnalyzerGraphIndex(cache: cache);

      final first = await index.index(root.path);
      expect(
        first.limitationDetails,
        isNot(anyElement(contains('project:test/x_test.dart'))),
      );
      final writesAfterFirst = cache.writeCount;

      // tool/ 밖의 심볼을 rename하면 x_test.dart의 해석이 미해석 호출로 바뀐다.
      await helper.writeAsString('int helperRenamed() => 1;\n');
      final second = await index.index(root.path);

      // 키가 helper.dart를 커버하면 재분석(writeCount 증가)되고 한계가 나타난다.
      expect(cache.writeCount, writesAfterFirst + 2);
      expect(
        second.limitationDetails,
        anyElement(
          contains('source-unresolved-invocations: project:test/x_test.dart'),
        ),
      );
    },
  );
}

final class _FailingFactCache implements FactCache {
  @override
  Future<String?> read(String key) => throw FileSystemException('unreadable');

  @override
  Future<void> write(String key, String payload) =>
      throw FileSystemException('unwritable');
}

/// 읽기·쓰기 수를 세는 메모리 캐시다.
///
/// 분석 한 번은 결과 항목과 dup 토큰 항목 두 개를 쓴다 — [writeCount]는 분석
/// 수의 두 배다. dup이 아닌 색인은 결과 항목 하나만 읽는다.
final class _MemoryFactCache implements FactCache {
  final values = <String, String>{};
  var readCount = 0;
  var writeCount = 0;

  @override
  Future<String?> read(String key) async {
    readCount++;
    return values[key];
  }

  @override
  Future<void> write(String key, String payload) async {
    writeCount++;
    values[key] = payload;
  }
}
