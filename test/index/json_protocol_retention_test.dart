import 'dart:convert';
import 'dart:io';

import 'package:dartograph/dartograph.dart';
import 'package:dartograph/src/cli/dartograph_cli.dart';
import 'package:dartograph/src/index/analyzer_graph_index.dart';
import 'package:test/test.dart';

/// `jsonEncode`가 SDK 안에서 부르는 `toJson()`을 미도달로 보고하던 경우의 회귀다.
void main() {
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('json-protocol.');
    await File(
      '${root.path}/pubspec.yaml',
    ).writeAsString('name: app\nenvironment:\n  sdk: ^3.11.0\n');
    final source = File('${root.path}/bin/main.dart');
    await source.parent.create();
    await source.writeAsString('''
import 'dart:convert';

class LiveUser {
  LiveUser(this.name);
  final String name;
  Map<String, Object?> toJson({bool deep = false}) => {'name': name, 'tag': tag()};
  String tag() => 'x';
  String unused() => 'y';
}

mixin Encodes {
  Object toJson() => 'mixed';
}

class Mixed with Encodes {}

abstract class Contract {
  Object toJson();
}

class Generic {
  Object toJson(Object Function(Object) encode) => encode(this);
}

class Statics {
  static Object toJson() => 's';
}

class Plain {}

extension PlainJson on Plain {
  Object toJson() => 'e';
}

class NeverBuilt {
  Object toJson() => 'n';
}

void main() {
  print(jsonEncode([LiveUser('a'), Mixed()]));
  print([Generic, Statics, Plain, Contract]);
}
''');
    await Directory('${root.path}/.dart_tool').create();
    await File('${root.path}/.dart_tool/package_config.json').writeAsString(
      jsonEncode({
        'configVersion': 2,
        'packages': [
          {
            'name': 'app',
            'rootUri': '../',
            'packageUri': 'lib/',
            'languageVersion': '3.11',
          },
        ],
      }),
    );
  });
  tearDown(() => root.delete(recursive: true));

  Future<(int, Map<String, Object?>)> run(List<String> arguments) async {
    final output = StringBuffer();
    final code = await runDartograph(
      [...arguments, '--format', 'json', root.path],
      output: output,
      error: StringBuffer(),
    );
    return (code, jsonDecode(output.toString()) as Map<String, Object?>);
  }

  String id(String name) => 'project:bin/main.dart::$name';

  Set<String> findings(Map<String, Object?> report) => {
    for (final finding in report['findings']! as List)
      ((finding as Map)['id'] as String).split('::').last,
  };

  test('toJson() implementations the encoder can call are roots', () async {
    final result = await AnalyzerGraphIndex().index(root.path);
    expect(
      {
        for (final entry in result.retentionRoots.entries)
          if (entry.value == RetentionReason.jsonProtocol) entry.key,
      },
      {id('LiveUser.toJson'), id('Encodes.toJson'), id('NeverBuilt.toJson')},
    );
  });

  test('dead keeps what toJson() uses and still reports the rest', () async {
    final (_, report) = await run(['dead']);
    expect(findings(report), {
      'LiveUser.unused',
      'Contract.toJson',
      'Generic.toJson',
      'Statics.toJson',
      'PlainJson',
      'PlainJson.toJson',
    });
  });

  test('--report-override-only lists types nothing instantiates', () async {
    final (code, report) = await run(['dead', '--report-override-only']);
    expect(code, 0);
    expect(findings(report), {'NeverBuilt', 'NeverBuilt.toJson'});
    expect(
      ((report['findings']! as List).first as Map)['reason'],
      'retained only by toJson() of otherwise unreached types',
    );
  });

  test('impact says the encoder calls are not graph edges', () async {
    bool limited(Map<String, Object?> report) =>
        (report['limitations']! as List).any(
          (line) => (line as String).startsWith('json-protocol-callers: 1 '),
        );
    final (_, direct) = await run([
      'impact',
      '--symbol',
      id('LiveUser.toJson'),
    ]);
    expect(limited(direct), isTrue);
    final (_, through) = await run(['impact', '--symbol', id('LiveUser.tag')]);
    expect(limited(through), isTrue);
    final (_, control) = await run([
      'impact',
      '--symbol',
      id('LiveUser.unused'),
    ]);
    expect(limited(control), isFalse);
  });

  group('conditional roots', () {
    Future<void> write(String path, String content) async {
      final file = File('${root.path}/$path');
      await file.parent.create(recursive: true);
      await file.writeAsString(content);
    }

    Map<String, Object?> evidence(Map<String, Object?> report, String name) {
      final finding = (report['findings']! as List).cast<Map>().singleWhere(
        (finding) => finding['id'] == id(name),
      );
      return {
        'reason': finding['reason'],
        'roots': (finding['evidence'] as Map)['retentionRootsChecked'],
      };
    }

    const unused = '''
class Base {}
class U extends Base { Object toJson() => 1; }
void main() {}
''';

    test('the reported root is the toJson() that retains it', () async {
      await write('bin/main.dart', unused);
      final (_, report) = await run(['dead', '--report-override-only']);
      expect(findings(report), {'Base', 'U', 'U.toJson'});
      for (final name in ['Base', 'U', 'U.toJson']) {
        expect(evidence(report, name), {
          'reason': 'retained only by toJson() of otherwise unreached types',
          'roots': [id('U.toJson')],
        }, reason: name);
      }
    });

    for (final configuration in [
      "retained_names: ['U.toJson']",
      "retained_files: ['bin/main.dart']",
    ]) {
      test(
        'configured retention stays unconditional: $configuration',
        () async {
          await write('bin/main.dart', unused);
          await write('dartograph.yaml', '$configuration\n');
          final cache = Directory('${root.path}/.cache');
          // 두 번째 실행은 캐시에서 읽는다.
          for (final arguments in [
            <String>[],
            ['--incremental', cache.path],
            ['--incremental', cache.path],
          ]) {
            final (code, report) = await run([
              'dead',
              '--report-override-only',
              ...arguments,
            ]);
            expect(code, 0);
            expect(findings(report), isEmpty, reason: '$arguments');
            expect(
              report['limitations'],
              contains(startsWith('retention-config: ')),
              reason: '$arguments',
            );
          }
        },
      );
    }

    test('--report-test-only lists models only tests build', () async {
      await write('lib/models.dart', '''
class OnlyT { Object toJson() => Used(); }
class Used {}
class OnlyP { int p() => 1; }
class Live { Object toJson() => LivePart(); }
class LivePart {}
class Never { Object toJson() => 1; }
''');
      await write('bin/main.dart', '''
import 'package:app/models.dart';
void main() => print(Live());
''');
      await write('test/a_test.dart', '''
import 'package:app/models.dart';
void main() { print(OnlyT()); print(OnlyP().p()); }
''');
      final (_, report) = await run(['dead', '--report-test-only']);
      expect(findings(report), {
        'OnlyT', 'OnlyT.toJson', 'Used', 'OnlyP', 'OnlyP.p', //
      });
    });
  });

  test('the public reasons can be listed in a switch', () {
    // 공개 enum이다. 값을 더하면 이 switch가 컴파일되지 않는다. 그때 CHANGELOG에
    // 소스 호환성 변경으로 적고 새 값은 끝에 둔다(배포한 값의 index를 지킨다).
    int position(RetentionReason reason) => switch (reason) {
      RetentionReason.mainEntryPoint => 0,
      RetentionReason.publicApi => 1,
      RetentionReason.overrideContract => 2,
      RetentionReason.visibleForTesting => 3,
      RetentionReason.generatedCode => 4,
      RetentionReason.vmEntryPoint => 5,
      RetentionReason.pluginEntryPoint => 6,
      RetentionReason.inlineIgnore => 7,
      RetentionReason.externalBinding => 8,
      RetentionReason.buildRunner => 9,
      RetentionReason.configuredRetention => 10,
      RetentionReason.conditionalConfiguration => 11,
      RetentionReason.jsonProtocol => 12,
    };
    for (final reason in RetentionReason.values) {
      expect(position(reason), reason.index, reason: reason.name);
    }
  });
}
