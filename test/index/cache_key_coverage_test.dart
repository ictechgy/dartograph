import 'dart:io';

import 'package:dartograph/dartograph.dart';
import 'package:dartograph/src/analysis/reachability_analyzer.dart';
import 'package:dartograph/src/index/analyzer_graph_index.dart';
import 'package:dartograph/src/index/bridge_index.dart';
import 'package:dartograph/src/index/incremental_cache.dart';
import 'package:test/test.dart';

/// 캐시 키와 증분 무효화가 분석이 실제로 읽는 파일을 덮는지 고정한다. 기준은 늘
/// 캐시 없는 새 분석이다 — 같은 입력에서 캐시 유무로 결과가 갈리면 안 된다.
void main() {
  late Directory sandbox;

  setUp(() async {
    sandbox = await Directory.systemTemp.createTemp('cache-coverage.');
    addTearDown(() => sandbox.delete(recursive: true));
  });

  Future<void> write(String path, String content) async {
    final file = File('${sandbox.path}/$path');
    await file.parent.create(recursive: true);
    await file.writeAsString(content);
  }

  Set<String> dead(AnalyzerGraphResult result) {
    final reachability = ReachabilityAnalyzer().analyze(
      result.graph.snapshot(),
      roots: result.retentionRoots,
    );
    return {for (final finding in reachability.deadDeclarations) finding.id};
  }

  Future<AnalyzerGraphResult> fresh(String root) =>
      AnalyzerGraphIndex(userCacheEnvironment: const {}).index(root);

  group('a build directory inside a source directory', () {
    setUp(() async {
      await write('app/pubspec.yaml', 'name: demo\n');
      await write('app/lib/build/service.dart', 'void oldName() {}\n');
      await write('app/lib/src/build/deep.dart', 'void deep() {}\n');
      // 패키지 루트의 build/는 산출물이다 — 분석 단위도 키 입력도 아니다.
      await write('app/build/out.dart', 'void artifact() {}\n');
    });

    test('is in the full-cache key', () async {
      final root = '${sandbox.path}/app';
      final cache = _MemoryCache();
      final index = AnalyzerGraphIndex(cache: cache);

      final first = await index.index(root);
      expect(dead(first), contains('project:lib/build/service.dart::oldName'));

      await write('app/lib/build/service.dart', 'void newName() {}\n');
      final second = await index.index(root);

      expect(dead(second), dead(await fresh(root)));
      expect(dead(second), contains('project:lib/build/service.dart::newName'));
      expect(
        dead(second),
        isNot(contains('project:lib/build/service.dart::oldName')),
      );
    });

    test('an added file changes the full-cache key', () async {
      final root = '${sandbox.path}/app';
      final index = AnalyzerGraphIndex(cache: _MemoryCache());
      await index.index(root);

      await write('app/lib/src/build/added.dart', 'void added() {}\n');

      expect(
        dead(await index.index(root)),
        contains('project:lib/src/build/added.dart::added'),
      );
    });

    test('is in the captured inputs that impact --before compares', () async {
      final capture = await captureAnalysisInputs('${sandbox.path}/app');

      expect(
        capture.projectFiles.keys,
        containsAll(['lib/build/service.dart', 'lib/src/build/deep.dart']),
      );
      expect(capture.projectFiles.keys, isNot(contains('build/out.dart')));

      await write('app/lib/build/service.dart', 'void newName() {}\n');
      final changed = await captureAnalysisInputs('${sandbox.path}/app');
      expect(changed.contentHash, isNot(capture.contentHash));
      expect(
        changed.projectFiles['lib/build/service.dart'],
        isNot(capture.projectFiles['lib/build/service.dart']),
      );
    });

    test('is scanned by bridges', () async {
      await write('app/lib/src/build/channel.dart', '''
import 'package:flutter/services.dart';

final channel = MethodChannel('nested/build');
''');
      await write('app/build/channel.dart', '''
import 'package:flutter/services.dart';

final channel = MethodChannel('artifact');
''');

      final channels = [
        for (final fact in indexBridges('${sandbox.path}/app').facts)
          if (fact['kind'] == 'channel-create') fact['channel'],
      ];

      expect(channels, ['nested/build']);
    });
  });

  test('a dependency is hashed where its packageUri points', () async {
    await write('app/pubspec.yaml', 'name: app\n');
    await write('app/.dart_tool/package_config.json', '''
{"configVersion": 2, "packages": [
  {"name": "app", "rootUri": "../", "packageUri": "lib/", "languageVersion": "3.11"},
  {"name": "dep", "rootUri": "../../dep/", "packageUri": "src/", "languageVersion": "3.11"}
]}
''');
    await write('dep/pubspec.yaml', 'name: dep\n');
    await write('dep/src/dep.dart', 'class Base {}\n');
    await write('app/lib/src/x.dart', '''
import 'package:dep/dep.dart';

class Local extends Base {
  void ping() {}
}
''');
    final root = '${sandbox.path}/app';
    final index = AnalyzerGraphIndex(cache: _MemoryCache());
    const ping = 'package:app/src/x.dart::Local.ping';

    final first = await index.index(root);
    expect(first.retentionRoots[ping], isNull);

    // 의존 패키지의 상위 타입에 같은 멤버가 생기면 재정의 계약이 된다.
    await write('dep/src/dep.dart', 'class Base {\n  void ping() {}\n}\n');
    final second = await index.index(root);

    expect(second.retentionRoots[ping], RetentionReason.overrideContract);
    expect(second.retentionRoots, (await fresh(root)).retentionRoots);
  });

  group('a barrel outside the analyzed units', () {
    Future<void> checkIncremental() async {
      final root = '${sandbox.path}/app';
      final cache = IncrementalCache('${sandbox.path}/facts');
      const ping = 'project:bin/main.dart::Local.ping';

      final first = await AnalyzerGraphIndex(incremental: cache).index(root);
      expect(first.retentionRoots[ping], isNull);

      await write(
        'app/lib/src/leaf.dart',
        'class Base {\n  void ping() {}\n}\n',
      );
      final second = await AnalyzerGraphIndex(incremental: cache).index(root);

      expect(second.retentionRoots[ping], RetentionReason.overrideContract);
      expect(second.retentionRoots, (await fresh(root)).retentionRoots);
      expect(dead(second), dead(await fresh(root)));
    }

    setUp(() async {
      await write('app/pubspec.yaml', 'name: demo\n');
      await write('app/lib/src/leaf.dart', 'class Base {}\n');
    });

    test(
      'in a non-standard directory still propagates a leaf change',
      () async {
        await write('app/tool/barrel.dart', "export '../lib/src/leaf.dart';\n");
        await write('app/bin/main.dart', '''
import '../tool/barrel.dart';

class Local extends Base {
  void ping() {}
}

void main() {
  print(Local());
}
''');
        await checkIncremental();
      },
    );

    test(
      'excluded by analysis options still propagates a leaf change',
      () async {
        await write(
          'app/analysis_options.yaml',
          'analyzer:\n  exclude:\n    - lib/barrel.dart\n',
        );
        await write('app/lib/barrel.dart', "export 'src/leaf.dart';\n");
        await write('app/bin/main.dart', '''
import '../lib/barrel.dart';

class Local extends Base {
  void ping() {}
}

void main() {
  print(Local());
}
''');
        await checkIncremental();
      },
    );
  });

  group('a relative import that leaves the package root', () {
    const limitation = 'cache-external-imports: 1 file(s) read through';

    setUp(() async {
      await write('app/pubspec.yaml', 'name: demo\n');
      await write('app/lib/src/things.dart', '''
class A {
  void run() {}
}

class B {
  void run() {}
}
''');
      await write('shared/factory.dart', '''
import '../app/lib/src/things.dart';

A makeThing() => A();
''');
      await write('app/bin/main.dart', '''
import '../../shared/factory.dart';

void main() {
  final value = makeThing();
  value.run();
}
''');
    });

    Future<void> retarget() => write('shared/factory.dart', '''
import '../app/lib/src/things.dart';

B makeThing() => B();
''');

    const aRun = 'project:lib/src/things.dart::A.run';
    const bRun = 'project:lib/src/things.dart::B.run';

    test('is reported and the result is not written to the cache', () async {
      final root = '${sandbox.path}/app';
      final cache = _MemoryCache();
      final index = AnalyzerGraphIndex(cache: cache);

      final first = await index.index(root);
      expect(
        first.limitationDetails.where((line) => line.startsWith(limitation)),
        hasLength(1),
      );
      expect(cache.writes, 0);
      expect(dead(first), contains(bRun));

      await retarget();
      final second = await index.index(root);

      expect(dead(second), contains(aRun));
      expect(dead(second), isNot(contains(bRun)));
    });

    test('is analyzed again on every incremental run', () async {
      final root = '${sandbox.path}/app';
      final cache = IncrementalCache('${sandbox.path}/facts');

      final first = await AnalyzerGraphIndex(incremental: cache).index(root);
      expect(dead(first), contains(bRun));

      await retarget();
      final second = await AnalyzerGraphIndex(incremental: cache).index(root);

      expect(dead(second), dead(await fresh(root)));
      expect(dead(second), contains(aRun));
      expect(
        second.limitationDetails.where((line) => line.startsWith(limitation)),
        hasLength(1),
      );
    });

    test(
      'a package without one keeps caching without the limitation',
      () async {
        await write('app/bin/main.dart', '''
import '../lib/src/things.dart';

void main() {
  A().run();
}
''');
        final cache = _MemoryCache();

        final result = await AnalyzerGraphIndex(
          cache: cache,
        ).index('${sandbox.path}/app');

        expect(
          result.limitationDetails.where(
            (line) => line.startsWith('cache-external-imports:'),
          ),
          isEmpty,
        );
        expect(cache.writes, greaterThan(0));
      },
    );
  });
}

/// 쓰기 수를 세는 메모리 캐시다.
final class _MemoryCache implements FactCache {
  final values = <String, String>{};
  int writes = 0;

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String payload) async {
    writes++;
    values[key] = payload;
  }
}
