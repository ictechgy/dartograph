import 'dart:io';

import 'package:dartograph/dartograph.dart';
import 'package:dartograph/src/index/analyzer_graph_index.dart';
import 'package:dartograph/src/index/incremental_cache.dart';
import 'package:test/test.dart';

/// 경로가 가리키는 곳이 캐시 키·증분 지문·입력 캡처에 똑같이 드는지 고정한다.
///
/// 링크의 대상만 바꾸면, 두 대상이 모두 이미 열거된 파일일 때 파일 목록과 내용은
/// 그대로다. 달라지는 것은 그 경로의 import가 묶이는 선언뿐이다. 기준은 늘 캐시
/// 없는 새 분석이다. 이 배치들은 캐시를 쓰는 경우다 — 대응이 키에 들어 있으므로
/// 건너뛸 이유가 없다.
void main() {
  late Directory sandbox;

  setUp(() async {
    sandbox = await Directory.systemTemp.createTemp('cache-mapping.');
    addTearDown(() => sandbox.delete(recursive: true));
  });

  Future<void> write(String path, String content) async {
    final file = File('${sandbox.path}/$path');
    await file.parent.create(recursive: true);
    await file.writeAsString(content);
  }

  Future<void> point(String path, String target) async {
    final link = Link('${sandbox.path}/$path');
    if (FileSystemEntity.typeSync(link.path, followLinks: false) !=
        FileSystemEntityType.notFound) {
      await link.delete();
    }
    await link.parent.create(recursive: true);
    await link.create(target);
  }

  Future<AnalyzerGraphResult> fresh(String root) =>
      AnalyzerGraphIndex(userCacheEnvironment: const {}).index(root);

  const external = 'cache-external-imports:';
  const plain = 'class Base {}\n';
  const withPing = 'class Base {\n  void ping() {}\n}\n';
  const local = '''
class Local extends Base {
  void ping() {}
}
''';

  /// 배치 하나에서 세 지문을 모두 본다. [retarget]은 링크의 대상만 바꾼다.
  void everyFingerprint({
    required String ping,
    required String linkPath,
    required Future<void> Function() retarget,
    bool sameFiles = true,
  }) {
    test('changes the full-cache key', () async {
      final root = '${sandbox.path}/app';
      final cache = _MemoryCache();
      final index = AnalyzerGraphIndex(cache: cache);

      final first = await index.index(root);
      expect(first.retentionRoots[ping], isNull);
      expect(
        first.limitationDetails.where((line) => line.startsWith(external)),
        isEmpty,
      );
      expect(cache.writes, greaterThan(0));

      await retarget();
      final second = await index.index(root);

      expect(second.retentionRoots[ping], RetentionReason.overrideContract);
      expect(second.retentionRoots, (await fresh(root)).retentionRoots);
    });

    test('invalidates the incremental facts', () async {
      final root = '${sandbox.path}/app';
      final cache = IncrementalCache('${sandbox.path}/facts');

      final first = await AnalyzerGraphIndex(incremental: cache).index(root);
      expect(first.retentionRoots[ping], isNull);

      await retarget();
      final second = await AnalyzerGraphIndex(incremental: cache).index(root);

      expect(second.retentionRoots[ping], RetentionReason.overrideContract);
      expect(second.retentionRoots, (await fresh(root)).retentionRoots);
    });

    test('changes the captured inputs that impact --before compares', () async {
      final root = '${sandbox.path}/app';
      final first = await captureAnalysisInputs(root);

      await retarget();
      final second = await captureAnalysisInputs(root);

      // 두 대상이 모두 열거된 배치에서는 어느 파일의 내용도 바뀌지 않는다.
      if (sameFiles) expect(second.projectFiles, first.projectFiles);
      expect(second.contentHash, isNot(first.contentHash));
      expect(first.projectLinks, contains(linkPath));
      expect(
        second.projectLinks[linkPath],
        isNot(first.projectLinks[linkPath]),
      );
    });

    test('the same layout captured twice has the same fingerprint', () async {
      final root = '${sandbox.path}/app';
      final first = await captureAnalysisInputs(root);
      final second = await captureAnalysisInputs(root);

      expect(second.contentHash, first.contentHash);
      expect(second.projectLinks, first.projectLinks);
      expect(second.externalHash, first.externalHash);
    });
  }

  group('a package root that package_config reaches through a link', () {
    // `a`와 `b`는 둘 다 앱 안이라 이미 열거된다. `.dep`가 어느 쪽인지는 설정
    // 바이트에도 파일 목록에도 없다.
    setUp(() async {
      await write('app/pubspec.yaml', 'name: app\n');
      await write('app/.dart_tool/package_config.json', '''
{"configVersion": 2, "packages": [
  {"name": "app", "rootUri": "../", "packageUri": "lib/", "languageVersion": "3.11"},
  {"name": "dep", "rootUri": "../.dep/", "packageUri": "lib/", "languageVersion": "3.11"}
]}
''');
      await write('app/a/pubspec.yaml', 'name: dep\n');
      await write('app/a/lib/base.dart', plain);
      await write('app/b/pubspec.yaml', 'name: dep\n');
      await write('app/b/lib/base.dart', withPing);
      await point('app/.dep', 'a');
      await write(
        'app/lib/src/x.dart',
        "import 'package:dep/base.dart';\n$local",
      );
    });

    everyFingerprint(
      ping: 'package:app/src/x.dart::Local.ping',
      linkPath: '.dep',
      retarget: () => point('app/.dep', 'b'),
    );
  });

  group('a library directory that is a link inside the package root', () {
    // 보이는 링크라 `dep/lib/base.dart`의 내용도 함께 바뀐다(대조군). 대응은 이
    // 경우에도 남는다.
    setUp(() async {
      await write('app/pubspec.yaml', 'name: app\n');
      await write('app/.dart_tool/package_config.json', '''
{"configVersion": 2, "packages": [
  {"name": "app", "rootUri": "../", "packageUri": "lib/", "languageVersion": "3.11"},
  {"name": "dep", "rootUri": "../dep/", "packageUri": "lib/", "languageVersion": "3.11"}
]}
''');
      await write('app/dep/pubspec.yaml', 'name: dep\n');
      await write('app/dep/a/base.dart', plain);
      await write('app/dep/b/base.dart', withPing);
      await point('app/dep/lib', 'a');
      await write(
        'app/lib/src/x.dart',
        "import 'package:dep/base.dart';\n$local",
      );
    });

    everyFingerprint(
      ping: 'package:app/src/x.dart::Local.ping',
      linkPath: 'dep/lib',
      retarget: () => point('app/dep/lib', 'b'),
      sameFiles: false,
    );
  });

  group('the library directory of the analyzed package that is a link', () {
    // 자기 패키지의 `packageUri`가 숨김 링크를 거친다. `a`와 `b`는 둘 다 이미
    // 열거되므로 `.generated`가 어느 쪽인지는 설정 바이트에도 파일 목록에도 없다.
    setUp(() async {
      await write('app/pubspec.yaml', 'name: app\n');
      await write('app/.dart_tool/package_config.json', '''
{"configVersion": 2, "packages": [
  {"name": "app", "rootUri": "../", "packageUri": "lib/src/.generated/", "languageVersion": "3.11"}
]}
''');
      await write('app/lib/src/a/base.dart', plain);
      await write('app/lib/src/b/base.dart', withPing);
      await point('app/lib/src/.generated', 'a');
      await write(
        'app/lib/src/x.dart',
        "import 'package:app/base.dart';\n$local",
      );
    });

    everyFingerprint(
      ping: 'project:lib/src/x.dart::Local.ping',
      linkPath: 'lib/src/.generated',
      retarget: () => point('app/lib/src/.generated', 'b'),
    );
  });

  group('a package root that is a link inside .dart_tool', () {
    // `dep: {path: .dart_tool/dep}`다. 생성된 설정 파일의 바이트는 비교에서 빼지만
    // 그 옆 링크가 가리키는 곳은 `package:dep/…`가 묶이는 파일을 정한다.
    setUp(() async {
      await write('app/pubspec.yaml', 'name: app\n');
      await write('app/.dart_tool/package_config.json', '''
{"configVersion": 2, "packages": [
  {"name": "app", "rootUri": "../", "packageUri": "lib/", "languageVersion": "3.11"},
  {"name": "dep", "rootUri": "dep/", "packageUri": "lib/", "languageVersion": "3.11"}
]}
''');
      await write('app/a/pubspec.yaml', 'name: dep\n');
      await write('app/a/lib/base.dart', plain);
      await write('app/b/pubspec.yaml', 'name: dep\n');
      await write('app/b/lib/base.dart', withPing);
      await point('app/.dart_tool/dep', '../a');
      await write(
        'app/lib/src/x.dart',
        "import 'package:dep/base.dart';\n$local",
      );
    });

    everyFingerprint(
      ping: 'package:app/src/x.dart::Local.ping',
      linkPath: '.dart_tool/dep',
      retarget: () => point('app/.dart_tool/dep', '../b'),
    );

    test('the generated configuration file itself is still not '
        'compared', () async {
      final root = '${sandbox.path}/app';
      final capture = await captureAnalysisInputs(root);

      expect(
        capture.projectFiles.keys.where(
          (path) => path.startsWith('.dart_tool/'),
        ),
        isEmpty,
      );
    });
  });

  group('a duplicate directory link the enumeration skips', () {
    // `aa -> a`와 `bb -> b`를 먼저 열었으므로 `zz`는 어느 쪽을 가리켜도 중복이라
    // 건너뛴다. 파일 목록은 `zz`의 대상과 무관하다.
    setUp(() async {
      await write('app/pubspec.yaml', 'name: demo\n');
      await write('app/lib/src/a/base.dart', plain);
      await write('app/lib/src/b/base.dart', withPing);
      await point('app/lib/src/aa', 'a');
      await point('app/lib/src/bb', 'b');
      await point('app/lib/src/zz', 'a');
      await write('app/lib/src/x.dart', "import 'zz/base.dart';\n$local");
    });

    everyFingerprint(
      ping: 'project:lib/src/x.dart::Local.ping',
      linkPath: 'lib/src/zz',
      retarget: () => point('app/lib/src/zz', 'b'),
    );
  });

  group('a duplicate directory link inside a local dependency', () {
    setUp(() async {
      await write('app/pubspec.yaml', 'name: app\n');
      await write('app/.dart_tool/package_config.json', '''
{"configVersion": 2, "packages": [
  {"name": "app", "rootUri": "../", "packageUri": "lib/", "languageVersion": "3.11"},
  {"name": "dep", "rootUri": "../../dep/", "packageUri": "lib/", "languageVersion": "3.11"}
]}
''');
      await write('dep/pubspec.yaml', 'name: dep\n');
      await write('dep/lib/a/base.dart', plain);
      await write('dep/lib/b/base.dart', withPing);
      await point('dep/lib/aa', 'a');
      await point('dep/lib/bb', 'b');
      await point('dep/lib/zz', 'a');
      await write(
        'app/lib/src/x.dart',
        "import 'package:dep/zz/base.dart';\n$local",
      );
    });

    const ping = 'package:app/src/x.dart::Local.ping';

    test('changes the full-cache key', () async {
      final root = '${sandbox.path}/app';
      final index = AnalyzerGraphIndex(cache: _MemoryCache());
      expect((await index.index(root)).retentionRoots[ping], isNull);

      await point('dep/lib/zz', 'b');
      final second = await index.index(root);

      expect(second.retentionRoots[ping], RetentionReason.overrideContract);
      expect(second.retentionRoots, (await fresh(root)).retentionRoots);
    });

    test('invalidates the incremental facts', () async {
      final root = '${sandbox.path}/app';
      final cache = IncrementalCache('${sandbox.path}/facts');
      final first = await AnalyzerGraphIndex(incremental: cache).index(root);
      expect(first.retentionRoots[ping], isNull);

      await point('dep/lib/zz', 'b');
      final second = await AnalyzerGraphIndex(incremental: cache).index(root);

      expect(second.retentionRoots[ping], RetentionReason.overrideContract);
      expect(second.retentionRoots, (await fresh(root)).retentionRoots);
    });

    test('is outside the project, so only the external fingerprint '
        'changes', () async {
      final root = '${sandbox.path}/app';
      final first = await captureAnalysisInputs(root);

      await point('dep/lib/zz', 'b');
      final second = await captureAnalysisInputs(root);

      expect(second.projectFiles, first.projectFiles);
      expect(second.projectLinks, first.projectLinks);
      expect(second.contentHash, isNot(first.contentHash));
      expect(second.externalHash, isNot(first.externalHash));
    });
  });

  test('two checkouts with the same links have the same fingerprint', () async {
    // 대응은 루트 기준 상대 경로로 적는다 — 놓인 자리가 달라도 같은 입력이다.
    for (final side in ['one', 'two']) {
      await write('$side/app/pubspec.yaml', 'name: demo\n');
      await write('$side/app/lib/src/a/base.dart', plain);
      await point('$side/app/lib/src/aa', 'a');
      await point('$side/app/lib/src/zz', 'a');
    }
    final one = await captureAnalysisInputs('${sandbox.path}/one/app');
    final two = await captureAnalysisInputs('${sandbox.path}/two/app');

    expect(one.projectLinks.keys, containsAll(['lib/src/aa', 'lib/src/zz']));
    expect(two.contentHash, one.contentHash);
    expect(two.projectLinks, one.projectLinks);
    expect(two.externalHash, one.externalHash);
  });

  test('a project without links has no link fingerprints', () async {
    await write('app/pubspec.yaml', 'name: demo\n');
    await write('app/lib/a.dart', plain);

    final capture = await captureAnalysisInputs('${sandbox.path}/app');

    expect(capture.projectLinks, isEmpty);
  });
}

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
