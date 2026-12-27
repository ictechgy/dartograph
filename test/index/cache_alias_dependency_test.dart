import 'dart:io';

import 'package:dartograph/dartograph.dart';
import 'package:dartograph/src/index/analyzer_graph_index.dart';
import 'package:dartograph/src/index/incremental_cache.dart';
import 'package:test/test.dart';

/// 같은 파일을 여러 링크 별칭으로 읽을 때 증분 무효화가 실제 파일로 이어지는지
/// 고정한다.
///
/// `lib/src/aa -> a`와 `lib/src/zz -> a`가 있으면 열거는 `a`와 먼저 연 `aa`만
/// 유닛으로 삼고 `zz`는 중복이라 건너뛴다. `zz/base.dart`로 import한 유닛은 그
/// 경로의 유닛이 없어, 바뀐 `a/base.dart`와 경로 이름으로는 이어지지 않는다.
/// 링크의 대상은 그대로다 — 바뀌는 것은 파일 내용뿐이다. 기준은 늘 캐시 없는 새
/// 분석이다.
void main() {
  late Directory sandbox;
  late String root;

  setUp(() async {
    sandbox = await Directory.systemTemp.createTemp('cache-alias.');
    addTearDown(() => sandbox.delete(recursive: true));
    root = '${sandbox.path}/app';
  });

  Future<void> write(String path, String content) async {
    final file = File('${sandbox.path}/$path');
    await file.parent.create(recursive: true);
    await file.writeAsString(content);
  }

  Future<void> point(String path, String target) async {
    final link = Link('${sandbox.path}/$path');
    await link.parent.create(recursive: true);
    await link.create(target);
  }

  Future<AnalyzerGraphResult> fresh() =>
      AnalyzerGraphIndex(userCacheEnvironment: const {}).index(root);

  Future<AnalyzerGraphResult> incremental() => AnalyzerGraphIndex(
    incremental: IncrementalCache('${sandbox.path}/facts'),
  ).index(root);

  const plain = 'class Base {}\n';
  const withPing = 'class Base {\n  void ping() {}\n}\n';
  const local = '''
class Local extends Base {
  void ping() {}
}
''';
  const ping = 'project:lib/src/x.dart::Local.ping';

  /// 캐시를 채운 뒤 [change]를 하고, 증분 결과가 새 분석과 같은지 본다.
  Future<AnalyzerGraphResult> afterChange(
    Future<void> Function() change,
  ) async {
    final first = await incremental();
    expect(first.retentionRoots, (await fresh()).retentionRoots);
    await change();
    final second = await incremental();
    expect(second.retentionRoots, (await fresh()).retentionRoots);
    return second;
  }

  group('a file imported through a duplicate directory link', () {
    setUp(() async {
      await write('app/pubspec.yaml', 'name: demo\n');
      await write('app/lib/src/a/base.dart', plain);
      await point('app/lib/src/aa', 'a');
      await point('app/lib/src/zz', 'a');
    });

    test('re-resolves the importer when the real file changes', () async {
      await write('app/lib/src/x.dart', "import 'zz/base.dart';\n$local");

      final second = await afterChange(
        () => write('app/lib/src/a/base.dart', withPing),
      );

      expect(second.retentionRoots[ping], RetentionReason.overrideContract);
    });

    test('re-resolves the importer when the real file changes '
        'back', () async {
      await write('app/lib/src/a/base.dart', withPing);
      await write('app/lib/src/x.dart', "import 'zz/base.dart';\n$local");

      final second = await afterChange(
        () => write('app/lib/src/a/base.dart', plain),
      );

      expect(second.retentionRoots[ping], isNull);
    });

    test('re-resolves the importer when the real file is removed', () async {
      await write('app/lib/src/a/base.dart', withPing);
      await write('app/lib/src/x.dart', "import 'zz/base.dart';\n$local");

      final second = await afterChange(
        () => File('${sandbox.path}/app/lib/src/a/base.dart').delete(),
      );

      expect(second.retentionRoots[ping], isNull);
    });

    test('re-resolves an importer of the importer too', () async {
      // `mid.dart`는 실제 경로로, `x.dart`는 건너뛴 별칭으로 읽는다.
      await write(
        'app/lib/src/a/mid.dart',
        "import 'base.dart';\n\nclass Mid extends Base {}\n",
      );
      await write('app/lib/src/x.dart', '''
import 'zz/mid.dart';

class Local extends Mid {
  void ping() {}
}
''');

      final second = await afterChange(
        () => write('app/lib/src/a/base.dart', withPing),
      );

      expect(second.retentionRoots[ping], RetentionReason.overrideContract);
    });

    test('re-resolves an importer that reads through an export', () async {
      await write('app/lib/src/a/barrel.dart', "export 'base.dart';\n");
      await write('app/lib/src/x.dart', "import 'zz/barrel.dart';\n$local");

      final second = await afterChange(
        () => write('app/lib/src/a/base.dart', withPing),
      );

      expect(second.retentionRoots[ping], RetentionReason.overrideContract);
    });

    test('the alias that was opened first is matched as before', () async {
      await write('app/lib/src/x.dart', "import 'aa/base.dart';\n$local");

      final second = await afterChange(
        () => write('app/lib/src/a/base.dart', withPing),
      );

      expect(second.retentionRoots[ping], RetentionReason.overrideContract);
    });

    test('an unrelated change keeps the importer reused', () async {
      await write('app/lib/src/x.dart', "import 'zz/base.dart';\n$local");
      await write('app/lib/src/other.dart', 'class Other {}\n');
      final cache = IncrementalCache('${sandbox.path}/facts');
      await AnalyzerGraphIndex(incremental: cache).index(root);

      await write('app/lib/src/other.dart', 'class Other {\n  int n = 0;\n}\n');
      final second = await AnalyzerGraphIndex(incremental: cache).index(root);

      // 다시 해석한 것은 바뀐 파일 하나다.
      expect(cache.stats.resolvedFiles, 1);
      expect(second.retentionRoots, (await fresh()).retentionRoots);
    });
  });

  group('aliases of a directory outside the source directories', () {
    setUp(() async {
      await write('app/pubspec.yaml', 'name: demo\n');
      await write('app/shared/a/base.dart', plain);
      await point('app/lib/src/aa', '../../shared/a');
      await point('app/lib/src/zz', '../../shared/a');
      await write('app/lib/src/x.dart', "import 'zz/base.dart';\n$local");
    });

    test('re-resolve the importer when the real file changes', () async {
      final second = await afterChange(
        () => write('app/shared/a/base.dart', withPing),
      );

      expect(second.retentionRoots[ping], RetentionReason.overrideContract);
    });
  });
}
