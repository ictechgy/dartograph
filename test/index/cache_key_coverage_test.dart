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

  group('a file a local dependency re-exports from outside its library', () {
    const limitation = 'cache-external-imports: 1 file(s) read through';
    const ping = 'package:app/src/x.dart::Local.ping';

    setUp(() async {
      await write('app/pubspec.yaml', 'name: app\n');
      await write('app/.dart_tool/package_config.json', '''
{"configVersion": 2, "packages": [
  {"name": "app", "rootUri": "../", "packageUri": "lib/", "languageVersion": "3.11"},
  {"name": "dep", "rootUri": "../../dep/", "packageUri": "lib/", "languageVersion": "3.11"}
]}
''');
      await write('dep/pubspec.yaml', 'name: dep\n');
      // `package:` 라이브러리의 상대 URI는 패키지 밖으로 나가지 못한다 — 패키지
      // 밖 파일은 `file:` URI로 읽는다.
      final shared = Uri.file('${sandbox.path}/shared/base.dart');
      await write('dep/lib/barrel.dart', "export '$shared';\n");
      await write('shared/base.dart', 'class Base {}\n');
      await write('app/lib/src/x.dart', '''
import 'package:dep/barrel.dart';

class Local extends Base {
  void ping() {}
}
''');
    });

    Future<void> addPing() =>
        write('shared/base.dart', 'class Base {\n  void ping() {}\n}\n');

    test('is reported and the result is not written to the cache', () async {
      final root = '${sandbox.path}/app';
      final cache = _MemoryCache();
      final index = AnalyzerGraphIndex(cache: cache);

      final first = await index.index(root);
      expect(first.retentionRoots[ping], isNull);
      expect(
        first.limitationDetails.where((line) => line.startsWith(limitation)),
        hasLength(1),
      );
      expect(cache.writes, 0);

      await addPing();
      final second = await index.index(root);

      expect(second.retentionRoots[ping], RetentionReason.overrideContract);
      expect(second.retentionRoots, (await fresh(root)).retentionRoots);
    });

    test('is analyzed again on every incremental run', () async {
      final root = '${sandbox.path}/app';
      final cache = IncrementalCache('${sandbox.path}/facts');

      final first = await AnalyzerGraphIndex(incremental: cache).index(root);
      expect(first.retentionRoots[ping], isNull);

      await addPing();
      final second = await AnalyzerGraphIndex(incremental: cache).index(root);

      expect(second.retentionRoots[ping], RetentionReason.overrideContract);
      expect(second.retentionRoots, (await fresh(root)).retentionRoots);
      expect(
        second.limitationDetails.where((line) => line.startsWith(limitation)),
        hasLength(1),
      );
    });

    test('a dependency that stays inside its library keeps caching', () async {
      await write('dep/lib/barrel.dart', "export 'src/base.dart';\n");
      await write('dep/lib/src/base.dart', 'class Base {}\n');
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
    });
  });

  group('a generated file in a hidden directory under a source build', () {
    const generated = 'lib/build/.generated/m.g.dart';
    const ping = 'project:lib/src/x.dart::Local.ping';

    setUp(() async {
      await write('app/pubspec.yaml', 'name: demo\n');
      await write('app/$generated', 'class Base {}\n');
      await write('app/lib/src/x.dart', '''
import '../build/.generated/m.g.dart';

class Local extends Base {
  void ping() {}
}
''');
    });

    Future<void> addPing() =>
        write('app/$generated', 'class Base {\n  void ping() {}\n}\n');

    test('is in the full-cache key', () async {
      final root = '${sandbox.path}/app';
      final cache = _MemoryCache();
      final index = AnalyzerGraphIndex(cache: cache);

      final first = await index.index(root);
      expect(first.retentionRoots[ping], isNull);
      expect(
        first.limitationDetails.where(
          (line) => line.startsWith('cache-external-imports:'),
        ),
        isEmpty,
      );
      expect(cache.writes, greaterThan(0));

      await addPing();
      final second = await index.index(root);

      expect(second.retentionRoots[ping], RetentionReason.overrideContract);
      expect(second.retentionRoots, (await fresh(root)).retentionRoots);
    });

    test('invalidates the incremental facts of its importers', () async {
      final root = '${sandbox.path}/app';
      final cache = IncrementalCache('${sandbox.path}/facts');

      await AnalyzerGraphIndex(incremental: cache).index(root);
      await addPing();
      final second = await AnalyzerGraphIndex(incremental: cache).index(root);

      expect(second.retentionRoots[ping], RetentionReason.overrideContract);
    });

    test('is in the captured inputs that impact --before compares', () async {
      final root = '${sandbox.path}/app';
      final before = await captureAnalysisInputs(root);
      expect(before.projectFiles, contains(generated));

      await addPing();
      final after = await captureAnalysisInputs(root);

      expect(
        after.projectFiles[generated],
        isNot(before.projectFiles[generated]),
      );
    });
  });

  // 열거가 건너뛴 자리인데 경로 중간에 소스 디렉터리 이름(`lib`)이 있는 파일이다.
  // 키에 들었는지는 열거 결과와 대조해야 안다.
  for (final (name, generated, import) in [
    (
      'under a lib directory outside the source directories',
      'tool/lib/build/.generated/m.g.dart',
      '../../tool/lib/build/.generated/m.g.dart',
    ),
    (
      'in a .dart_tool directory inside lib',
      'lib/.dart_tool/m.g.dart',
      '../.dart_tool/m.g.dart',
    ),
  ]) {
    group('a generated file $name', () {
      const limitation = 'cache-external-imports:';
      const ping = 'project:lib/src/x.dart::Local.ping';

      setUp(() async {
        await write('app/pubspec.yaml', 'name: demo\n');
        await write('app/$generated', 'class Base {}\n');
        await write('app/lib/src/x.dart', '''
import '$import';

class Local extends Base {
  void ping() {}
}
''');
      });

      Future<void> addPing() =>
          write('app/$generated', 'class Base {\n  void ping() {}\n}\n');

      test('is not in the key, so the result is not cached', () async {
        final root = '${sandbox.path}/app';
        final capture = await captureAnalysisInputs(root);
        expect(capture.projectFiles.keys, isNot(contains(generated)));
        final cache = _MemoryCache();
        final index = AnalyzerGraphIndex(cache: cache);

        final first = await index.index(root);
        expect(first.retentionRoots[ping], isNull);
        expect(
          first.limitationDetails.where((line) => line.startsWith(limitation)),
          hasLength(1),
        );
        expect(cache.writes, 0);

        await addPing();
        final second = await index.index(root);

        expect(second.retentionRoots[ping], RetentionReason.overrideContract);
        expect(second.retentionRoots, (await fresh(root)).retentionRoots);
      });

      test('is read again on every incremental run', () async {
        final root = '${sandbox.path}/app';
        final cache = IncrementalCache('${sandbox.path}/facts');

        final first = await AnalyzerGraphIndex(incremental: cache).index(root);
        expect(first.retentionRoots[ping], isNull);

        await addPing();
        final second = await AnalyzerGraphIndex(incremental: cache).index(root);

        expect(second.retentionRoots[ping], RetentionReason.overrideContract);
        expect(second.retentionRoots, (await fresh(root)).retentionRoots);
        expect(
          second.limitationDetails.where((line) => line.startsWith(limitation)),
          hasLength(1),
        );
      });
    });
  }

  // 숨김 자리의 링크는 키가 열거하지 않는다. 가리키는 대상이 둘 다 키에 든
  // 파일이어도 링크가 어느 쪽을 가리키는지는 키에 없다 — 대상만 바꾸면 키는
  // 그대로인데 분석 결과가 달라진다.
  for (final directoryLink in [false, true]) {
    final kind = directoryLink ? 'directory' : 'file';
    group('a hidden $kind link whose targets are both in the key', () {
      const limitation = 'cache-external-imports:';
      const ping = 'project:lib/src/x.dart::Local.ping';
      const plain = 'class Base {}\n';
      const withPing = 'class Base {\n  void ping() {}\n}\n';

      Future<void> point(String target) async {
        final link = Link(
          directoryLink
              ? '${sandbox.path}/app/lib/src/.generated'
              : '${sandbox.path}/app/lib/src/.generated/base.dart',
        );
        if (FileSystemEntity.typeSync(link.path, followLinks: false) !=
            FileSystemEntityType.notFound) {
          await link.delete();
        }
        await link.parent.create(recursive: true);
        await link.create(target);
      }

      Future<void> pointAtPlain() => point(directoryLink ? 'a' : '../a.dart');
      Future<void> pointAtPing() => point(directoryLink ? 'b' : '../b.dart');

      setUp(() async {
        await write('app/pubspec.yaml', 'name: demo\n');
        if (directoryLink) {
          await write('app/lib/src/a/base.dart', plain);
          await write('app/lib/src/b/base.dart', withPing);
        } else {
          await write('app/lib/src/a.dart', plain);
          await write('app/lib/src/b.dart', withPing);
        }
        await pointAtPlain();
        await write('app/lib/src/x.dart', '''
import '.generated/base.dart';

class Local extends Base {
  void ping() {}
}
''');
      });

      test('is outside the key, so the result is not cached', () async {
        final root = '${sandbox.path}/app';
        final capture = await captureAnalysisInputs(root);
        expect(
          capture.projectFiles.keys,
          isNot(contains('lib/src/.generated/base.dart')),
        );
        final cache = _MemoryCache();
        final index = AnalyzerGraphIndex(cache: cache);

        final first = await index.index(root);
        expect(first.retentionRoots[ping], isNull);
        expect(
          first.limitationDetails.where((line) => line.startsWith(limitation)),
          hasLength(1),
        );
        expect(cache.writes, 0);

        await pointAtPing();
        final second = await index.index(root);

        expect(second.retentionRoots[ping], RetentionReason.overrideContract);
        expect(second.retentionRoots, (await fresh(root)).retentionRoots);
      });

      test('is read again on every incremental run', () async {
        final root = '${sandbox.path}/app';
        final cache = IncrementalCache('${sandbox.path}/facts');

        final first = await AnalyzerGraphIndex(incremental: cache).index(root);
        expect(first.retentionRoots[ping], isNull);

        await pointAtPing();
        final second = await AnalyzerGraphIndex(incremental: cache).index(root);

        expect(second.retentionRoots[ping], RetentionReason.overrideContract);
        expect(second.retentionRoots, (await fresh(root)).retentionRoots);
        expect(
          second.limitationDetails.where((line) => line.startsWith(limitation)),
          hasLength(1),
        );
      });
    });
  }

  test('a visible link to a file in the key keeps caching', () async {
    // 보이는 자리의 링크는 그 경로로 열거되고 내용이 키에 든다(대조군).
    await write('app/pubspec.yaml', 'name: demo\n');
    await write('app/lib/src/a.dart', 'class Base {}\n');
    await write('app/lib/src/b.dart', 'class Base {\n  void ping() {}\n}\n');
    final link = Link('${sandbox.path}/app/lib/src/base.dart');
    await link.create('a.dart');
    await write('app/lib/src/x.dart', '''
import 'base.dart';

class Local extends Base {
  void ping() {}
}
''');
    const ping = 'project:lib/src/x.dart::Local.ping';
    final root = '${sandbox.path}/app';
    final cache = _MemoryCache();
    final index = AnalyzerGraphIndex(cache: cache);

    final first = await index.index(root);
    expect(first.retentionRoots[ping], isNull);
    expect(
      first.limitationDetails.where(
        (line) => line.startsWith('cache-external-imports:'),
      ),
      isEmpty,
    );
    expect(cache.writes, greaterThan(0));

    await link.delete();
    await link.create('b.dart');
    final second = await index.index(root);

    expect(second.retentionRoots[ping], RetentionReason.overrideContract);
    expect(second.retentionRoots, (await fresh(root)).retentionRoots);
  });

  // 로컬 경로 의존의 `package:` 파일도 키가 열거한 파일이어야 한다. 키는 의존의
  // 라이브러리 디렉터리를 순회하지만 `.dart_tool` 같은 자리는 건너뛴다.
  for (final (name, files, import) in [
    (
      'imported directly',
      {'lib/.dart_tool/m.g.dart': 'class Base {}\n'},
      'package:dep/.dart_tool/m.g.dart',
    ),
    (
      're-exported by its barrel',
      {
        'lib/.dart_tool/m.g.dart': 'class Base {}\n',
        'lib/barrel.dart': "export '.dart_tool/m.g.dart';\n",
      },
      'package:dep/barrel.dart',
    ),
    (
      'that is a part of its barrel',
      {
        'lib/.dart_tool/m.g.dart':
            "part of '../barrel.dart';\n\nclass Base {}\n",
        'lib/barrel.dart': "part '.dart_tool/m.g.dart';\n",
      },
      'package:dep/barrel.dart',
    ),
  ]) {
    group('a file of a local dependency outside the enumeration, $name', () {
      const limitation = 'cache-external-imports: 1 file(s) read through';
      const ping = 'package:app/src/x.dart::Local.ping';

      setUp(() async {
        await write('app/pubspec.yaml', 'name: app\n');
        await write('app/.dart_tool/package_config.json', '''
{"configVersion": 2, "packages": [
  {"name": "app", "rootUri": "../", "packageUri": "lib/", "languageVersion": "3.11"},
  {"name": "dep", "rootUri": "../../dep/", "packageUri": "lib/", "languageVersion": "3.11"}
]}
''');
        await write('dep/pubspec.yaml', 'name: dep\n');
        for (final MapEntry(key: path, value: content) in files.entries) {
          await write('dep/$path', content);
        }
        await write('app/lib/src/x.dart', '''
import '$import';

class Local extends Base {
  void ping() {}
}
''');
      });

      Future<void> addPing() => write(
        'dep/lib/.dart_tool/m.g.dart',
        files['lib/.dart_tool/m.g.dart']!.replaceFirst(
          'class Base {}',
          'class Base {\n  void ping() {}\n}',
        ),
      );

      test('is reported and the result is not written to the cache', () async {
        final root = '${sandbox.path}/app';
        final cache = _MemoryCache();
        final index = AnalyzerGraphIndex(cache: cache);

        final first = await index.index(root);
        expect(first.retentionRoots[ping], isNull);
        expect(
          first.limitationDetails.where((line) => line.startsWith(limitation)),
          hasLength(1),
        );
        expect(cache.writes, 0);

        await addPing();
        final second = await index.index(root);

        expect(second.retentionRoots[ping], RetentionReason.overrideContract);
        expect(second.retentionRoots, (await fresh(root)).retentionRoots);
      });

      test('is analyzed again on every incremental run', () async {
        final root = '${sandbox.path}/app';
        final cache = IncrementalCache('${sandbox.path}/facts');

        final first = await AnalyzerGraphIndex(incremental: cache).index(root);
        expect(first.retentionRoots[ping], isNull);

        await addPing();
        final second = await AnalyzerGraphIndex(incremental: cache).index(root);

        expect(second.retentionRoots[ping], RetentionReason.overrideContract);
        expect(second.retentionRoots, (await fresh(root)).retentionRoots);
        expect(
          second.limitationDetails.where((line) => line.startsWith(limitation)),
          hasLength(1),
        );
      });
    });
  }

  test(
    'a local dependency reached through a linked root keeps caching',
    () async {
      // rootUri가 링크를 거쳐도 그 라이브러리 디렉터리의 파일은 키에 든다(대조군).
      await write('app/pubspec.yaml', 'name: app\n');
      await write('app/.dart_tool/package_config.json', '''
{"configVersion": 2, "packages": [
  {"name": "app", "rootUri": "../", "packageUri": "lib/", "languageVersion": "3.11"},
  {"name": "dep", "rootUri": "../../linked/", "packageUri": "lib/", "languageVersion": "3.11"}
]}
''');
      await write('real/pubspec.yaml', 'name: dep\n');
      await write('real/lib/barrel.dart', "export 'src/base.dart';\n");
      await write('real/lib/src/base.dart', 'class Base {}\n');
      await Link('${sandbox.path}/linked').create('real');
      await write('app/lib/src/x.dart', '''
import 'package:dep/barrel.dart';

class Local extends Base {
  void ping() {}
}
''');
      const ping = 'package:app/src/x.dart::Local.ping';
      final root = '${sandbox.path}/app';
      final cache = _MemoryCache();
      final index = AnalyzerGraphIndex(cache: cache);

      final first = await index.index(root);
      expect(first.retentionRoots[ping], isNull);
      expect(
        first.limitationDetails.where(
          (line) => line.startsWith('cache-external-imports:'),
        ),
        isEmpty,
      );
      expect(cache.writes, greaterThan(0));

      await write(
        'real/lib/src/base.dart',
        'class Base {\n  void ping() {}\n}\n',
      );
      final second = await index.index(root);

      expect(second.retentionRoots[ping], RetentionReason.overrideContract);
      expect(second.retentionRoots, (await fresh(root)).retentionRoots);
    },
  );

  group('the build directory of a package nested in a source directory', () {
    setUp(() async {
      await write('app/pubspec.yaml', 'name: demo\n');
      await write('app/lib/demo.dart', 'void demo() {}\n');
      await write('app/example/pubspec.yaml', 'name: demo_example\n');
      await write('app/example/lib/main.dart', 'void main() {}\n');
      await write('app/example/lib/build/kept.dart', 'void kept() {}\n');
      await write('app/example/build/out.dart', '''
import 'package:flutter/services.dart';

final channel = MethodChannel('artifact');

void artifact() {}
''');
      await write('app/example/lib/build/channel.dart', '''
import 'package:flutter/services.dart';

final channel = MethodChannel('nested/source');
''');
    });

    test('is build output for the key and the captured inputs', () async {
      final capture = await captureAnalysisInputs('${sandbox.path}/app');

      expect(capture.projectFiles, isNot(contains('example/build/out.dart')));
      expect(capture.projectFiles, contains('example/lib/build/kept.dart'));
      expect(capture.projectFiles, contains('example/lib/main.dart'));
    });

    test('is not an analysis unit', () async {
      final result = await fresh('${sandbox.path}/app');
      final sources = {
        for (final node in result.graph.nodes.values) ?node.sourceUri,
      };

      expect(sources, isNot(contains('project:example/build/out.dart')));
      expect(sources, contains('project:example/lib/build/kept.dart'));
    });

    test('is not scanned by bridges', () async {
      final channels = [
        for (final fact in indexBridges('${sandbox.path}/app').facts)
          if (fact['kind'] == 'channel-create') fact['channel'],
      ];

      expect(channels, ['nested/source']);
    });

    test('is build output when the nested package is scanned itself', () async {
      // 이름이 `example`이어도 pubspec이 있으면 패키지 루트다 — 부모에서 내려왔을
      // 때와 같은 파일을 읽어야 한다.
      final root = '${sandbox.path}/app/example';
      final capture = await captureAnalysisInputs(root);

      expect(capture.projectFiles, isNot(contains('build/out.dart')));
      expect(capture.projectFiles, contains('lib/build/kept.dart'));
      expect(
        [
          for (final fact in indexBridges(root).facts)
            if (fact['kind'] == 'channel-create') fact['channel'],
        ],
        ['nested/source'],
      );
      final sources = {
        for (final node in (await fresh(root)).graph.nodes.values)
          ?node.sourceUri,
      };
      expect(sources, isNot(contains('project:build/out.dart')));
    });

    test('a source directory scanned on its own keeps its build', () async {
      // pubspec이 없는 `lib`를 직접 스캔하면 그 안의 build는 소스다.
      final channels = [
        for (final fact in indexBridges(
          '${sandbox.path}/app/example/lib',
        ).facts)
          if (fact['kind'] == 'channel-create') fact['channel'],
      ];

      expect(channels, ['nested/source']);
    });

    test('a file imported from it is outside the cache key', () async {
      await write('app/example/lib/main.dart', '''
import '../build/out.dart';

void main() => artifact();
''');
      final cache = _MemoryCache();

      final result = await AnalyzerGraphIndex(
        cache: cache,
      ).index('${sandbox.path}/app');

      expect(
        result.limitationDetails.where(
          (line) => line.startsWith('cache-external-imports: 1 file(s)'),
        ),
        hasLength(1),
      );
      expect(cache.writes, 0);
    });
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
