import 'dart:convert';
import 'dart:io';

import 'package:dartograph/src/cli/changed_files.dart';
import 'package:dartograph/src/cli/dartograph_cli.dart';
import 'package:dartograph/src/cli/mcp_server.dart';
import 'package:dartograph/src/index/analyzer_graph_index.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory workspace;
  late Directory before;
  late Directory current;

  void write(Directory root, String path, String content) {
    File(p.join(root.path, path))
      ..createSync(recursive: true)
      ..writeAsStringSync(content);
  }

  setUp(() async {
    workspace = await Directory.systemTemp.createTemp('impact-change.');
    before = Directory(p.join(workspace.path, 'before'))..createSync();
    current = Directory(p.join(workspace.path, 'current'))..createSync();
    for (final root in [before, current]) {
      write(
        root,
        'pubspec.yaml',
        'name: change_example\nenvironment:\n  sdk: ^3.11.0\n',
      );
      write(
        root,
        'lib/caller.dart',
        "import 'api.dart';\nint caller() => api();\n",
      );
      write(
        root,
        'test/api_test.dart',
        "import '../lib/caller.dart';\nvoid main() { caller(); }\n",
      );
    }
    write(before, 'lib/api.dart', 'int api() => 1;\n');
  });
  tearDown(() => workspace.delete(recursive: true));

  Future<Map<String, Object?>> impact({IndexPackage? index}) async {
    final output = StringBuffer();
    final error = StringBuffer();
    final status = await runDartograph(
      ['impact', '--before', before.path, '--format', 'json', current.path],
      output: output,
      error: error,
      indexPackage: index,
    );
    expect(status, 0, reason: error.toString());
    return jsonDecode(output.toString()) as Map<String, Object?>;
  }

  test(
    'deleted API keeps historical caller and connected test with separate current graph',
    () async {
      final result = await impact();
      expect(result['mode'], 'before-current');
      expect(result['status'], 'incomplete');
      final historical = result['historical'] as Map<String, Object?>;
      final currentResult = result['current'] as Map<String, Object?>;
      final impacts = (historical['impacted'] as List)
          .cast<Map<String, Object?>>();
      expect(
        impacts.any((item) => (item['id'] as String).endsWith('::caller')),
        isTrue,
      );
      expect(
        (historical['tests'] as List).single['source'],
        'test/api_test.dart',
      );
      expect(currentResult['impacted'], isEmpty);
      expect((result['changes'] as List).single['kind'], 'deleted');
      expect((currentResult['limitations'] as List).isNotEmpty, isTrue);
    },
  );

  test(
    'a generated file in a hidden directory under lib/build is compared',
    () async {
      write(current, 'lib/api.dart', 'int api() => 1;\n');
      const generated = 'lib/build/.generated/m.g.dart';
      write(before, generated, 'class Base {}\n');
      write(current, generated, 'class Base {\n  void ping() {}\n}\n');
      final result = await impact();
      expect(
        (result['changes'] as List).map(
          (entry) => '${entry['kind']}:${entry['path']}',
        ),
        ['modified:$generated'],
      );
      expect(
        (result['limitations'] as List).where(
          (line) =>
              (line as String).startsWith('external-inputs-not-compared:'),
        ),
        isEmpty,
      );
    },
  );

  // 경로 중간에 `lib`가 있어도 비교 대상 파일 집합에 없으면 비교하지 못한다.
  for (final (generated, import) in [
    (
      'tool/lib/build/.generated/m.g.dart',
      '../tool/lib/build/.generated/m.g.dart',
    ),
    ('lib/.dart_tool/m.g.dart', '.dart_tool/m.g.dart'),
  ]) {
    test('a change in $generated is reported as not compared', () async {
      for (final root in [before, current]) {
        write(root, 'lib/api.dart', 'int api() => 1;\n');
        write(
          root,
          'lib/local.dart',
          "import '$import';\n\nclass Local extends Base {\n  void ping() {}\n}\n",
        );
      }
      write(before, generated, 'class Base {}\n');
      write(current, generated, 'class Base {\n  void ping() {}\n}\n');
      final result = await impact();
      expect(result['changes'], isEmpty);
      expect(
        (result['limitations'] as List).where(
          (line) =>
              (line as String).startsWith('external-inputs-not-compared:'),
        ),
        hasLength(1),
      );
      for (final side in ['historical', 'current']) {
        final limits = (result[side] as Map)['limitations'] as List;
        expect(
          limits.where(
            (line) => (line as String).startsWith('cache-external-imports:'),
          ),
          hasLength(1),
          reason: side,
        );
      }
    });
  }

  test('a hidden link retargeted between two compared files is reported as '
      'not compared', () async {
    for (final root in [before, current]) {
      write(root, 'lib/api.dart', 'int api() => 1;\n');
      write(root, 'lib/src/a.dart', 'class Base {}\n');
      write(root, 'lib/src/b.dart', 'class Base {\n  void ping() {}\n}\n');
      write(
        root,
        'lib/src/x.dart',
        "import '.generated/base.dart';\n\n"
            'class Local extends Base {\n  void ping() {}\n}\n',
      );
      Directory(p.join(root.path, 'lib/src/.generated')).createSync();
    }
    Link(
      p.join(before.path, 'lib/src/.generated/base.dart'),
    ).createSync('../a.dart');
    Link(
      p.join(current.path, 'lib/src/.generated/base.dart'),
    ).createSync('../b.dart');
    final result = await impact();
    expect(result['changes'], isEmpty);
    expect(
      (result['limitations'] as List).where(
        (line) => (line as String).startsWith('external-inputs-not-compared:'),
      ),
      hasLength(1),
    );
  });

  test('a change in a local dependency file outside the enumeration is '
      'reported as not compared', () async {
    String side(String name, String base) {
      void put(String path, String content) =>
          File(p.join(workspace.path, name, path))
            ..createSync(recursive: true)
            ..writeAsStringSync(content);
      put('app/pubspec.yaml', 'name: app\nenvironment:\n  sdk: ^3.11.0\n');
      put('app/.dart_tool/package_config.json', '''
{"configVersion": 2, "packages": [
  {"name": "app", "rootUri": "../", "packageUri": "lib/", "languageVersion": "3.11"},
  {"name": "dep", "rootUri": "../../dep/", "packageUri": "lib/", "languageVersion": "3.11"}
]}
''');
      put('dep/pubspec.yaml', 'name: dep\n');
      put('dep/lib/barrel.dart', "export '.dart_tool/m.g.dart';\n");
      put('dep/lib/.dart_tool/m.g.dart', base);
      put(
        'app/lib/src/x.dart',
        "import 'package:dep/barrel.dart';\n\n"
            'class Local extends Base {\n  void ping() {}\n}\n',
      );
      return p.join(workspace.path, name, 'app');
    }

    final old = side('old', 'class Base {}\n');
    final now = side('now', 'class Base {\n  void ping() {}\n}\n');
    final output = StringBuffer();
    final error = StringBuffer();
    final status = await runDartograph(
      ['impact', '--before', old, '--format', 'json', now],
      output: output,
      error: error,
    );
    expect(status, 0, reason: error.toString());
    final result = jsonDecode(output.toString()) as Map<String, Object?>;
    expect(result['changes'], isEmpty);
    expect(
      (result['limitations'] as List).where(
        (line) => (line as String).startsWith('external-inputs-not-compared:'),
      ),
      hasLength(1),
    );
  });

  group('a path whose target changed between the snapshots', () {
    // 두 대상이 모두 이미 비교되는 파일이라 어느 파일의 내용도 다르지 않다.
    Future<Map<String, Object?>> compare(String old, String now) async {
      final output = StringBuffer();
      final error = StringBuffer();
      final status = await runDartograph(
        ['impact', '--before', old, '--format', 'json', now],
        output: output,
        error: error,
      );
      expect(status, 0, reason: error.toString());
      return jsonDecode(output.toString()) as Map<String, Object?>;
    }

    void put(String name, String path, String content) =>
        File(p.join(workspace.path, name, path))
          ..createSync(recursive: true)
          ..writeAsStringSync(content);

    String contentHash(Map<String, Object?> result, String side) =>
        (result[side] as Map)['analysis']['input']['contentHash'] as String;

    void expectRetargeted(Map<String, Object?> result, String path) {
      final changes = (result['changes'] as List).cast<Map<String, Object?>>();
      expect(changes.map((change) => change['path']), [path]);
      expect(changes.single['kind'], 'modified');
      expect(changes.single['seedReason'], 'changed-link-target');
      expect(
        changes.single['beforeHash'],
        isNot(changes.single['currentHash']),
      );
      expect(
        contentHash(result, 'historical'),
        isNot(contentHash(result, 'current')),
      );
    }

    test('a package root link in package_config is listed', () async {
      String side(String name, String target) {
        put(
          name,
          'app/pubspec.yaml',
          'name: app\nenvironment:\n  sdk: ^3.11.0\n',
        );
        put(name, 'app/.dart_tool/package_config.json', '''
{"configVersion": 2, "packages": [
  {"name": "app", "rootUri": "../", "packageUri": "lib/", "languageVersion": "3.11"},
  {"name": "dep", "rootUri": "../.dep/", "packageUri": "lib/", "languageVersion": "3.11"}
]}
''');
        put(name, 'app/a/pubspec.yaml', 'name: dep\n');
        put(name, 'app/a/lib/base.dart', 'class Base {}\n');
        put(name, 'app/b/pubspec.yaml', 'name: dep\n');
        put(name, 'app/b/lib/base.dart', 'class Base {\n  void ping() {}\n}\n');
        put(
          name,
          'app/lib/src/x.dart',
          "import 'package:dep/base.dart';\n\n"
              'class Local extends Base {\n  void ping() {}\n}\n',
        );
        Link(p.join(workspace.path, name, 'app/.dep')).createSync(target);
        return p.join(workspace.path, name, 'app');
      }

      expectRetargeted(
        await compare(side('old', 'a'), side('now', 'b')),
        '.dep',
      );
    });

    test('a duplicate directory link is listed', () async {
      String side(String name, String target) {
        put(
          name,
          'app/pubspec.yaml',
          'name: app\nenvironment:\n  sdk: ^3.11.0\n',
        );
        put(name, 'app/lib/src/a/base.dart', 'class Base {}\n');
        put(
          name,
          'app/lib/src/b/base.dart',
          'class Base {\n  void ping() {}\n}\n',
        );
        put(
          name,
          'app/lib/src/x.dart',
          "import 'zz/base.dart';\n\n"
              'class Local extends Base {\n  void ping() {}\n}\n',
        );
        final source = p.join(workspace.path, name, 'app/lib/src');
        Link(p.join(source, 'aa')).createSync('a');
        Link(p.join(source, 'bb')).createSync('b');
        Link(p.join(source, 'zz')).createSync(target);
        return p.join(workspace.path, name, 'app');
      }

      expectRetargeted(
        await compare(side('old', 'a'), side('now', 'b')),
        'lib/src/zz',
      );
    });

    test('a package root link inside .dart_tool is listed', () async {
      // `dep: {path: .dart_tool/dep}`다. 생성된 설정 파일의 바이트는 비교하지
      // 않지만 그 옆 링크의 대상은 비교한다.
      String side(String name, String target) {
        put(
          name,
          'app/pubspec.yaml',
          'name: app\nenvironment:\n  sdk: ^3.11.0\n',
        );
        put(name, 'app/.dart_tool/package_config.json', '''
{"configVersion": 2, "packages": [
  {"name": "app", "rootUri": "../", "packageUri": "lib/", "languageVersion": "3.11"},
  {"name": "dep", "rootUri": "dep/", "packageUri": "lib/", "languageVersion": "3.11"}
]}
''');
        put(name, 'app/a/pubspec.yaml', 'name: dep\n');
        put(name, 'app/a/lib/base.dart', 'class Base {}\n');
        put(name, 'app/b/pubspec.yaml', 'name: dep\n');
        put(name, 'app/b/lib/base.dart', 'class Base {\n  void ping() {}\n}\n');
        put(
          name,
          'app/lib/src/x.dart',
          "import 'package:dep/base.dart';\n\n"
              'class Local extends Base {\n  void ping() {}\n}\n',
        );
        Link(
          p.join(workspace.path, name, 'app/.dart_tool/dep'),
        ).createSync(target);
        return p.join(workspace.path, name, 'app');
      }

      expectRetargeted(
        await compare(side('old', '../a'), side('now', '../b')),
        '.dart_tool/dep',
      );
    });

    test('the library directory link of the analyzed package is '
        'listed', () async {
      String side(String name, String target) {
        put(
          name,
          'app/pubspec.yaml',
          'name: app\nenvironment:\n  sdk: ^3.11.0\n',
        );
        put(name, 'app/.dart_tool/package_config.json', '''
{"configVersion": 2, "packages": [
  {"name": "app", "rootUri": "../", "packageUri": "lib/src/.generated/", "languageVersion": "3.11"}
]}
''');
        put(name, 'app/lib/src/a/base.dart', 'class Base {}\n');
        put(
          name,
          'app/lib/src/b/base.dart',
          'class Base {\n  void ping() {}\n}\n',
        );
        put(
          name,
          'app/lib/src/x.dart',
          "import 'package:app/base.dart';\n\n"
              'class Local extends Base {\n  void ping() {}\n}\n',
        );
        Link(
          p.join(workspace.path, name, 'app/lib/src/.generated'),
        ).createSync(target);
        return p.join(workspace.path, name, 'app');
      }

      expectRetargeted(
        await compare(side('old', 'a'), side('now', 'b')),
        'lib/src/.generated',
      );
    });

    test('a generated configuration that differs only in bytes is not a '
        'change', () async {
      String side(String name, String generated) {
        put(
          name,
          'app/pubspec.yaml',
          'name: app\nenvironment:\n  sdk: ^3.11.0\n',
        );
        put(name, 'app/.dart_tool/package_config.json', '''
{"configVersion": 2, "generated": "$generated", "packages": [
  {"name": "app", "rootUri": "../", "packageUri": "lib/", "languageVersion": "3.11"},
  {"name": "dep", "rootUri": "dep/", "packageUri": "lib/", "languageVersion": "3.11"}
]}
''');
        put(name, 'app/a/pubspec.yaml', 'name: dep\n');
        put(name, 'app/a/lib/base.dart', 'class Base {}\n');
        put(
          name,
          'app/lib/src/x.dart',
          "import 'package:dep/base.dart';\n\nclass Local extends Base {}\n",
        );
        Link(
          p.join(workspace.path, name, 'app/.dart_tool/dep'),
        ).createSync('../a');
        return p.join(workspace.path, name, 'app');
      }

      final result = await compare(
        side('old', '2026-12-26T00:00:00.000Z'),
        side('now', '2026-12-27T00:00:00.000Z'),
      );
      expect(result['changes'], isEmpty);
    });

    test('the same links on both sides are not a change', () async {
      String side(String name) {
        put(
          name,
          'app/pubspec.yaml',
          'name: app\nenvironment:\n  sdk: ^3.11.0\n',
        );
        put(name, 'app/lib/src/a/base.dart', 'class Base {}\n');
        final source = p.join(workspace.path, name, 'app/lib/src');
        Link(p.join(source, 'aa')).createSync('a');
        Link(p.join(source, 'zz')).createSync('a');
        return p.join(workspace.path, name, 'app');
      }

      final result = await compare(side('old'), side('now'));
      expect(result['changes'], isEmpty);
      expect(contentHash(result, 'historical'), contentHash(result, 'current'));
    });
  });

  group('a local dependency outside the analysis root', () {
    Future<Map<String, Object?>> compare(String oldBase, String newBase) async {
      String side(String name, String base) {
        void put(String path, String content) =>
            File(p.join(workspace.path, name, path))
              ..createSync(recursive: true)
              ..writeAsStringSync(content);
        put('app/pubspec.yaml', 'name: app\nenvironment:\n  sdk: ^3.11.0\n');
        put('app/.dart_tool/package_config.json', '''
{"configVersion": 2, "packages": [
  {"name": "app", "rootUri": "../", "packageUri": "lib/", "languageVersion": "3.11"},
  {"name": "dep", "rootUri": "../../dep/", "packageUri": "lib/", "languageVersion": "3.11"}
]}
''');
        put('dep/pubspec.yaml', 'name: dep\n');
        put('dep/lib/base.dart', base);
        put(
          'app/lib/src/x.dart',
          "import 'package:dep/base.dart';\n\n"
              'class Local extends Base {\n  void ping() {}\n}\n',
        );
        return p.join(workspace.path, name, 'app');
      }

      final output = StringBuffer();
      final error = StringBuffer();
      final status = await runDartograph(
        [
          'impact',
          '--before',
          side('old', oldBase),
          '--format',
          'json',
          side('now', newBase),
        ],
        output: output,
        error: error,
      );
      expect(status, 0, reason: error.toString());
      return jsonDecode(output.toString()) as Map<String, Object?>;
    }

    Iterable<Object?> notCompared(Map<String, Object?> result) =>
        (result['limitations'] as List).where(
          (line) =>
              (line as String).startsWith('external-inputs-not-compared:'),
        );

    test('that differs is reported as not compared', () async {
      // 의존의 파일은 키와 지문에 들지만 변경 목록은 프로젝트 안 경로만 싣는다.
      final result = await compare(
        'class Base {}\n',
        'class Base {\n  void ping() {}\n}\n',
      );
      expect(result['changes'], isEmpty);
      expect(notCompared(result), hasLength(1));
    });

    test('that is the same on both sides adds no limitation', () async {
      final result = await compare('class Base {}\n', 'class Base {}\n');
      expect(result['changes'], isEmpty);
      expect(notCompared(result), isEmpty);
    });
  });

  test('a snapshot reading a file outside the compared set says so', () async {
    write(current, 'lib/api.dart', 'int api() => 1;\n');
    File(
      p.join(workspace.path, 'shared.dart'),
    ).writeAsStringSync('int shared() => 1;\n');
    write(
      current,
      'lib/outside.dart',
      "import '../../shared.dart';\nint outside() => shared();\n",
    );
    final result = await impact();
    expect(
      (result['limitations'] as List).where(
        (line) => (line as String).startsWith('external-inputs-not-compared:'),
      ),
      hasLength(1),
    );
    final currentLimits = (result['current'] as Map)['limitations'] as List;
    expect(
      currentLimits.where(
        (line) => (line as String).startsWith('cache-external-imports:'),
      ),
      hasLength(1),
    );
  });

  test(
    'rename keeps old and new file identities; body-only edits change content identity',
    () async {
      write(current, 'lib/renamed.dart', 'int api() => 2;\n');
      final result = await impact();
      expect(
        (result['changes'] as List).map(
          (entry) => '${entry['kind']}:${entry['path']}',
        ),
        ['deleted:lib/api.dart', 'added:lib/renamed.dart'],
      );
      final history = result['historical'] as Map;
      final now = result['current'] as Map;
      expect(
        history['analysis']['input']['contentHash'],
        isNot(now['analysis']['input']['contentHash']),
      );
      expect(
        history['changed']['symbols'],
        contains('project:lib/api.dart::api'),
      );
      expect(
        now['changed']['symbols'],
        contains('project:lib/renamed.dart::api'),
      );
    },
  );

  test('source mutation while indexing remains stale', () async {
    final result = await impact(
      index: (root) async {
        final indexed = await AnalyzerGraphIndex().index(root);
        if (p.equals(root, current.path)) {
          write(current, 'lib/late.dart', 'void lateEdit() {}\n');
        }
        return indexed;
      },
    );
    expect(result['status'], 'stale');
    expect(
      (result['current'] as Map)['analysis']['input']['freshness'],
      'stale',
    );
  });

  test(
    'prepared package barrel edits seed the observed library and importers',
    () async {
      for (final root in [before, current]) {
        write(root, 'lib/a.dart', 'int api() => 1;\n');
        write(root, 'lib/b.dart', 'int api() => 2;\n');
        // 정렬상 먼저 오는 빈 part도 라이브러리의 소스를 바꾸면 안 된다.
        write(root, 'lib/aaa_part.dart', "part of 'api.dart';\n");
        final prepared = await Process.run(Platform.resolvedExecutable, [
          'pub',
          'get',
          '--offline',
        ], workingDirectory: root.path);
        expect(prepared.exitCode, 0, reason: prepared.stderr.toString());
      }
      write(
        before,
        'lib/api.dart',
        "export 'a.dart';\npart 'aaa_part.dart';\n",
      );
      write(
        current,
        'lib/api.dart',
        "export 'b.dart';\npart 'aaa_part.dart';\n",
      );
      final result = await impact();
      for (final side in ['historical', 'current']) {
        final report = result[side] as Map;
        expect(
          report['changed']['libraries'],
          contains('package:change_example/api.dart'),
        );
        expect(report['changed']['unattributedSources'], isEmpty);
        expect(
          (report['impacted'] as List).map((item) => item['id']),
          contains('package:change_example/caller.dart'),
        );
        expect(
          (report['tests'] as List).map((item) => item['source']),
          contains('test/api_test.dart'),
        );
      }
      expect(result['status'], 'incomplete');
      final changedList = File(p.join(workspace.path, 'changes.json'))
        ..writeAsStringSync(jsonEncode(['lib/api.dart']));
      final output = StringBuffer();
      expect(
        await runDartograph([
          'impact',
          '--changed',
          changedList.path,
          '--format',
          'json',
          current.path,
        ], output: output),
        0,
      );
      final legacy = jsonDecode(output.toString()) as Map;
      expect(
        legacy['changed']['libraries'],
        contains('package:change_example/api.dart'),
      );
      expect(legacy['changed']['unattributedSources'], isEmpty);
    },
  );

  test(
    'MCP exposes separate captures and enforces the beforeRoot boundary',
    () async {
      final output = StringBuffer();
      await runMcpServer(
        input: Stream.fromIterable([
          jsonEncode({
            'jsonrpc': '2.0',
            'id': 1,
            'method': 'tools/call',
            'params': {
              'name': impactToolName,
              'arguments': {
                'packageRoot': current.path,
                'beforeRoot': before.path,
              },
            },
          }),
          jsonEncode({
            'jsonrpc': '2.0',
            'id': 2,
            'method': 'tools/call',
            'params': {
              'name': impactToolName,
              'arguments': {
                'packageRoot': current.path,
                'beforeRoot': workspace.parent.path,
              },
            },
          }),
        ]),
        output: output,
        error: StringBuffer(),
        allowedRootBase: workspace.path,
        indexPackage: (root) => AnalyzerGraphIndex().index(root),
        environment: const {},
      );
      final replies = output
          .toString()
          .trim()
          .split('\n')
          .map((line) => jsonDecode(line) as Map)
          .toList();
      final text = replies.first['result']['content'][0]['text'] as String;
      final result = jsonDecode(text.substring(text.indexOf('\n'))) as Map;
      expect(result['mode'], 'before-current');
      expect(
        result['historical']['analysis']['input']['freshness'],
        'content-checked',
      );
      expect(result['current']['analysis']['status'], 'incomplete');
      expect(replies.last['result']['isError'], isTrue);
      expect(
        replies.last['result']['content'][0]['text'],
        contains('beforeRoot must be an existing directory within'),
      );
    },
  );

  test(
    'Git change collection preserves deleted and renamed old paths',
    () async {
      Future<void> git(List<String> args) async {
        final result = await Process.run(
          'git',
          args,
          workingDirectory: before.path,
        );
        expect(result.exitCode, 0, reason: result.stderr.toString());
      }

      await git(['init', '-q']);
      await git([
        '-c',
        'user.name=Fixture',
        '-c',
        'user.email=fixture@example.invalid',
        'add',
        '.',
      ]);
      await git([
        '-c',
        'user.name=Fixture',
        '-c',
        'user.email=fixture@example.invalid',
        'commit',
        '-qm',
        'before',
      ]);
      File(
        p.join(before.path, 'lib/api.dart'),
      ).renameSync(p.join(before.path, 'lib/renamed.dart'));
      final changed = await ChangedFiles.since('HEAD', before.path);
      expect(
        changed,
        contains(p.join(before.resolveSymbolicLinksSync(), 'lib', 'api.dart')),
      );
      expect(
        changed,
        contains(
          p.join(before.resolveSymbolicLinksSync(), 'lib', 'renamed.dart'),
        ),
      );
    },
  );
}
