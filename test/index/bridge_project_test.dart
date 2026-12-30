import 'dart:io';

import 'package:dartograph/src/index/bridge_index.dart';
import 'package:test/test.dart';

/// 채널을 선언한 파일 밖의 코드가 결과에 닿는 경우다 — services를 import하지 않은
/// 파일의 호출, 하위 타입의 재정의, 다른 파일의 대입.
void main() {
  const services = "import 'package:flutter/services.dart';\n";

  Future<BridgeIndexResult> scan(
    Map<String, String> files, {
    bool messages = false,
    bool events = false,
  }) async {
    final root = await Directory.systemTemp.createTemp('bridge-project.');
    addTearDown(() => root.delete(recursive: true));
    for (final MapEntry(:key, :value) in {
      'pubspec.yaml': 'name: app\n',
      ...files,
    }.entries) {
      final file = File('${root.path}/$key');
      await file.parent.create(recursive: true);
      await file.writeAsString(value);
    }
    return indexBridges(root.path, messages: messages, events: events);
  }

  List<String> calls(BridgeIndexResult result) => [
    for (final fact in result.facts)
      if (fact['kind'] != 'channel-create')
        '${fact['method'] ?? fact['kind']}@${fact['channel']}',
  ];

  Matcher unresolved(int count) =>
      contains(startsWith('unresolved-receiver-invocations: $count '));
  final noneUnresolved = isNot(
    contains(
      anyOf(
        startsWith('unresolved-receiver-invocations:'),
        startsWith('unresolved-basic-message-sends:'),
        startsWith('unresolved-stream-listens:'),
      ),
    ),
  );

  group('calls in files that do not import Flutter services', () {
    test('a channel constant of another file is counted', () async {
      final result = await scan({
        'lib/channels.dart':
            "${services}const kCh = MethodChannel('shared');\n"
            "class Channels { static const p = MethodChannel('p'); }",
        'lib/use.dart':
            "import 'channels.dart';\n"
            "Future<void> save() => kCh.invokeMethod('save');\n"
            "Future<void> load() => Channels.p.invokeListMethod('load');",
      });
      expect(calls(result), isEmpty);
      expect(result.limitations, unresolved(2));
    });

    test('other methods and declarations are not counted', () async {
      final result = await scan({
        'lib/use.dart':
            'class Api { void invokeMethod(String name) {} }\n'
            "void run(Api api) { api.toString(); print('invokeMethod'); }",
      });
      expect(result.limitations, noneUnresolved);
    });

    test('send counts only next to a project message channel', () async {
      final files = {
        'lib/channels.dart':
            "${services}const kCh = BasicMessageChannel<Object?>("
            "'m', StandardMessageCodec());",
        'lib/api.dart': "export 'channels.dart';",
        'lib/use.dart':
            "import 'package:app/api.dart';\nvoid go() => kCh.send('x');",
        'lib/mail.dart': "void go(dynamic mailer) => mailer.send('x');",
      };
      final result = await scan(files, messages: true);
      expect(
        result.limitations,
        contains(startsWith('unresolved-basic-message-sends: 1 ')),
      );
      final control = await scan(files..remove('lib/use.dart'), messages: true);
      expect(control.limitations, noneUnresolved);
    });

    test('receiveBroadcastStream is counted', () async {
      final result = await scan({
        'lib/channels.dart': "${services}const kCh = EventChannel('e');",
        'lib/use.dart':
            "import 'channels.dart';\n"
            'final stream = kCh.receiveBroadcastStream();',
      }, events: true);
      expect(calls(result), isEmpty);
      expect(
        result.limitations,
        contains(startsWith('unresolved-stream-listens: 1 ')),
      );
    });
  });

  group('overridden channel fields', () {
    const base =
        "${services}class A { final ch = const MethodChannel('base'); "
        "void run() => ch.invokeMethod('go'); }\n";

    test('a subtype in the same file leaves the channel unproven', () async {
      final result = await scan({
        'lib/a.dart':
            '${base}class B extends A { '
            "@override final ch = const MethodChannel('derived'); }",
      });
      expect(calls(result), isEmpty);
      expect(result.limitations, unresolved(1));
    });

    test('a getter of an indirect subtype in another file counts', () async {
      final result = await scan({
        'lib/a.dart': base,
        'lib/b.dart': "import 'a.dart';\nclass B extends A {}",
        'lib/c.dart':
            "import 'b.dart';\nclass C extends B { @override get ch => other; }",
      });
      expect(calls(result), isEmpty);
      expect(result.limitations, unresolved(1));
    });

    test('event channels and their names follow the same rule', () async {
      final result = await scan({
        'lib/a.dart':
            "${services}class A { final ch = const EventChannel('base'); "
            'void run() => ch.receiveBroadcastStream(); }\n'
            'class B extends A { @override get ch => other; }',
      }, events: true);
      expect(calls(result), isEmpty);
      expect(
        result.limitations,
        contains(startsWith('unresolved-stream-listens: 1 ')),
      );
    });

    test('fields nothing overrides keep their channel', () async {
      final result = await scan({
        'lib/a.dart':
            '${base}class B extends A { void more() {} }\n'
            "class S { static const ch = MethodChannel('static'); "
            "void run() => ch.invokeMethod('go'); }\n"
            'class T extends S { get ch => other; }\n'
            "class P { final _ch = const MethodChannel('private'); "
            "void run() => _ch.invokeMethod('go'); }",
        // `_ch`는 다른 라이브러리의 이름이고, `A`는 이 파일의 다른 타입이다.
        'lib/b.dart':
            "import 'a.dart' hide A;\n"
            'class Q extends P { get _ch => other; }\n'
            'class A {}\nclass Z extends A { get ch => other; }',
      });
      expect(calls(result), ['go@base', 'go@static', 'go@private']);
      expect(result.limitations, noneUnresolved);
    });

    test('a test double changes tests only', () async {
      final result = await scan({
        'lib/a.dart': base,
        'test/a_test.dart':
            "import 'package:app/a.dart';\n"
            'class Fake extends A { @override get ch => other; }\n'
            'void main() { Mut().ch = other; }',
      });
      expect(calls(result), ['go@base']);
    });
  });

  group('channels written from another file', () {
    const mutable =
        "${services}class Mut { MethodChannel mch = const MethodChannel('m'); "
        "void run() => mch.invokeMethod('go'); }\n"
        "MethodChannel top = const MethodChannel('t');\n"
        "void run() => top.invokeMethod('top');\n";

    test('field and top-level writes leave the channel unproven', () async {
      for (final (writer, expected) in [
        ('void w(Mut m) { m.mch = other; }', ['top@t']),
        ('class N extends Mut { void w() { mch = other; } }', ['top@t']),
        ('extension on Mut { void w() { mch = other; } }', ['top@t']),
        ('void w() { top = other; }', ['go@m']),
      ]) {
        final result = await scan({
          'lib/a.dart': mutable,
          'lib/w.dart': "import 'a.dart';\n$writer",
        });
        expect(calls(result), expected, reason: writer);
        expect(result.limitations, unresolved(1), reason: writer);
      }
      final prefixed = await scan({
        'lib/a.dart': mutable,
        'lib/w.dart': "import 'a.dart' as a;\nvoid w() { a.top = other; }",
      });
      expect(calls(prefixed), ['go@m']);
    });

    test('unrelated writes keep the channel', () async {
      final result = await scan({
        'lib/a.dart':
            '$mutable'
            "class Own { MethodChannel _ch = const MethodChannel('o'); "
            "void run() => _ch.invokeMethod('own'); }\n"
            "class Fin { final fin = const MethodChannel('f'); "
            "void run() => fin.invokeMethod('fin'); }",
        'lib/w.dart':
            'var top = 0;\n'
            'class Other { var mch = 1; var _ch = 1; '
            'void w(Other o) { mch = 2; top = 1; o._ch = 3; } }\n'
            'void w(dynamic d) { d.fin = 1; }',
      });
      expect(calls(result), ['go@m', 'top@t', 'own@o', 'fin@f']);
      expect(result.limitations, noneUnresolved);
    });

    test('a prefixed write reaches past a same-named declaration', () async {
      for (final (declaration, value) in [
        ("const top = MethodChannel('b');", 'top'),
        ("const other = MethodChannel('b');", 'other'),
      ]) {
        final result = await scan({
          'lib/a.dart': mutable,
          'lib/w.dart':
              "${services}import 'a.dart' as a;\n$declaration\n"
              'void w() { a.top = $value; }',
        });
        expect(calls(result), ['go@m'], reason: declaration);
        expect(result.limitations, unresolved(1), reason: declaration);
      }
      final elsewhere = await scan({
        'lib/a.dart': mutable,
        'lib/c.dart': 'var top = 0;',
        'lib/w.dart': "import 'c.dart' as c;\nvoid w() { c.top = 1; }",
      });
      expect(calls(elsewhere), ['go@m', 'top@t']);
      expect(elsewhere.limitations, noneUnresolved);
    });

    test('a bare write counts only where it can name the channel', () async {
      for (final (writer, reaches) in [
        ('int f() { var top = 1; top = 2; return top; }', false),
        ('void f() { top = other; }', false),
        (
          "import 'a.dart';\nint f() { var top = 1; top = 2; return top; }",
          false,
        ),
        ("import 'a.dart';\nvoid f(Object? top) { top = 1; }", false),
        (
          "import 'a.dart';\nvoid f((int, int) p) { var (top, _) = p; top = 1; }",
          false,
        ),
        ("import 'a.dart' show Mut;\nvoid f() { top = other; }", false),
        ("import 'a.dart';\nvoid f() { top = other; }", true),
        (
          "import 'a.dart';\nvoid f() { { var top = 1; top = 2; } top = other; }",
          true,
        ),
        ("import 'a.dart';\nvoid f() { (top, _) = (other, 1); }", true),
        ("import 'barrel.dart';\nvoid f() { top = other; }", true),
      ]) {
        final result = await scan({
          'lib/a.dart': mutable,
          'lib/barrel.dart': "export 'a.dart';",
          'lib/w.dart': writer,
        });
        expect(calls(result), ['go@m', if (!reaches) 'top@t'], reason: writer);
        expect(
          result.limitations,
          reaches ? unresolved(1) : noneUnresolved,
          reason: writer,
        );
      }
    });
  });

  group('files named by a URI', () {
    test('a file named in another script keeps its message sends', () async {
      for (final name in ['channel.dart', '채널.dart', 'my channel.dart']) {
        final result = await scan({
          'lib/$name':
              "${services}const c = BasicMessageChannel<Object?>('q', "
              'StandardMessageCodec());',
          'lib/use.dart': "import '$name';\nvoid f() => c.send('a');",
        }, messages: true);
        expect(
          result.limitations,
          contains(startsWith('unresolved-basic-message-sends: 1 ')),
          reason: name,
        );
      }
    });

    test('a send through a conditional import is counted once', () async {
      const channel =
          "${services}const c = BasicMessageChannel<Object?>('q', "
          'StandardMessageCodec());';
      for (final directive in [
        "import 'ch.dart';",
        "import 'ch.dart' if (dart.library.js_interop) 'other.dart';",
        "import 'none.dart' if (dart.library.js_interop) 'other.dart';",
      ]) {
        final result = await scan({
          'lib/ch.dart': channel,
          'lib/other.dart': channel,
          'lib/none.dart': 'const c = 1;',
          'lib/use.dart': "$directive\nvoid f() => c.send('a');",
        }, messages: true);
        expect(
          result.limitations,
          contains(startsWith('unresolved-basic-message-sends: 1 ')),
          reason: directive,
        );
      }
      final unrelated = await scan({
        'lib/ch.dart': channel,
        'lib/none.dart': 'const c = 1;',
        'lib/use.dart':
            "import 'none.dart' if (dart.library.io) 'none.dart';\n"
            "void f() => c.send('a');",
      }, messages: true);
      expect(unrelated.limitations, noneUnresolved);
    });
  });

  group('type hierarchies are read in near-linear time', () {
    // 필드마다 모든 자손의 조상을 다시 훑던 때는 사슬 400단에 5초가 걸렸다.
    Future<BridgeIndexResult> timed(Map<String, String> files) async {
      final watch = Stopwatch()..start();
      final result = await scan(files);
      expect(watch.elapsed, lessThan(const Duration(seconds: 10)));
      return result;
    }

    test('deep chain of channel fields', () async {
      const depth = 1500;
      final source = StringBuffer(services);
      for (var index = 0; index < depth; index++) {
        source.writeln(
          'class T$index ${index == 0 ? '' : 'extends T${index - 1} '}{ '
          "final ch$index = const MethodChannel('c$index'); "
          "void run$index() => ch$index.invokeMethod('go'); }",
        );
      }
      source.writeln(
        'class Last extends T${depth - 1} { @override final ch0 = other; }',
      );
      final result = await timed({'lib/a.dart': source.toString()});
      expect(calls(result), [
        for (var index = 1; index < depth; index++) 'go@c$index',
      ]);
      expect(result.limitations, unresolved(1));
    });

    test('many same-named types with an outside supertype', () async {
      const count = 800;
      final result = await timed({
        for (var index = 0; index < count; index++)
          'lib/p$index.dart':
              "${services}import 'package:ext/ext.dart' as ext;\n"
              "class Page extends ext.Page { final ch = const MethodChannel('c$index'); "
              "void run() => ch.invokeMethod('go'); }",
      });
      expect(
        result.facts.where((fact) => fact['kind'] == 'channel-create'),
        hasLength(count),
      );
    });
  });
}
