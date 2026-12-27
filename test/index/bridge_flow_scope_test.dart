import 'dart:io';

import 'package:dartograph/src/index/bridge_index.dart';
import 'package:test/test.dart';

/// 선언의 스코프와 null-aware 키가 건너뛰는 값 식의 회귀다.
///
/// case 본문은 저마다 스코프가 있어 한 case에서 선언한 이름·상수는 다른 case와
/// switch 뒤에서 보이지 않는다. 블록이 아닌 자리의 선언문도 그 문장만의 스코프다.
/// `{?key: value}`는 키가 null이면 값 식을 계산하지 않는다. 사례마다 따로
/// 스캔한다. 주석에 적은 실제 값은 같은 모양의 Dart 프로그램을 실행해 확인했다.
void main() {
  List<String> invokes(BridgeIndexResult result) => [
    for (final fact in result.facts)
      if (fact['kind'] == 'method-invoke')
        '${fact['method']}@${fact['channel']}',
  ];

  Future<BridgeIndexResult> scan(String body) async {
    final root = await Directory.systemTemp.createTemp('bridge-scope.');
    addTearDown(() => root.delete(recursive: true));
    await File(
      '${root.path}/channel.dart',
    ).writeAsString("import 'package:flutter/services.dart';\n$body");
    return indexBridges(root.path);
  }

  Matcher unresolved(int count) => contains(
    startsWith('unresolved-receiver-invocations: $count invokeMethod call'),
  );

  void expectOpen(BridgeIndexResult result) {
    expect(invokes(result), isEmpty);
    expect(result.limitations, unresolved(1));
  }

  group('a constant declared in a case body', () {
    test('is not seen by the case a continue jumps to', () async {
      // 입력 1과 2 모두 `outer`로 호출한다.
      final result = await scan('''
const name = 'outer';

void run(int n) {
  switch (n) {
    case 1:
      const name = 'inner';
      const MethodChannel(name).invokeMethod('first');
      continue target;
    target:
    case 2:
      const MethodChannel(name).invokeMethod('second');
  }
}
''');
      expect(invokes(result), ['first@inner', 'second@outer']);
    });

    test('is not seen by a later case', () async {
      final result = await scan('''
const name = 'outer';

void run(int n) {
  switch (n) {
    case 1:
      const name = 'inner';
      const MethodChannel(name).invokeMethod('first');
    case 2:
      const MethodChannel(name).invokeMethod('second');
    default:
      const MethodChannel(name).invokeMethod('other');
  }
}
''');
      expect(invokes(result), ['first@inner', 'second@outer', 'other@outer']);
    });

    test('is not seen after the switch', () async {
      final result = await scan('''
const name = 'outer';

void run(int n) {
  switch (n) {
    case 1:
      const name = 'inner';
      const MethodChannel(name).invokeMethod('first');
  }
  const MethodChannel(name).invokeMethod('after');
}
''');
      expect(invokes(result), ['first@inner', 'after@outer']);
    });

    test('is the one an earlier case declared when each declares its '
        'own', () async {
      final result = await scan('''
void run(int n) {
  switch (n) {
    case 1:
      const name = 'one';
      const MethodChannel(name).invokeMethod('first');
    case 2:
      const name = 'two';
      const MethodChannel(name).invokeMethod('second');
  }
}
''');
      expect(invokes(result), ['first@one', 'second@two']);
    });
  });

  group('a channel variable declared in a case body', () {
    test('does not hide the outer variable in a later case', () async {
      final result = await scan('''
const c = MethodChannel('outer');

void run(int n) {
  switch (n) {
    case 1:
      const c = MethodChannel('inner');
      c.invokeMethod('first');
    case 2:
      c.invokeMethod('second');
  }
  c.invokeMethod('after');
}
''');
      expect(invokes(result), ['first@inner', 'second@outer', 'after@outer']);
    });

    test('does not carry its value through a continue', () async {
      // `target`의 `c`는 바깥 상수다 — case 1의 지역 변수 값(`again`)이 아니다.
      final result = await scan('''
const c = MethodChannel('outer');

void run(int n) {
  switch (n) {
    case 1:
      var c = const MethodChannel('inner');
      c = const MethodChannel('again');
      c.invokeMethod('first');
      continue target;
    target:
    case 2:
      c.invokeMethod('second');
  }
}
''');
      expect(invokes(result), isNot(contains('second@again')));
      expect(invokes(result), isNot(contains('second@inner')));
      expect(invokes(result), contains('first@again'));
    });

    test('a write to a variable declared outside the switch is still '
        'carried', () async {
      // 입력 1은 `jump`, 입력 2는 `init`으로 호출한다.
      expectOpen(
        await scan('''
void run(int n) {
  var c = const MethodChannel('init');
  switch (n) {
    case 1:
      c = const MethodChannel('jump');
      continue target;
    target:
    case 2:
      c.invokeMethod('m');
  }
}
'''),
      );
    });
  });

  group('a declaration that is the whole body of a statement', () {
    test('of an if is not seen after it', () async {
      final result = await scan('''
const name = 'outer';

void run(bool flag) {
  if (flag) const name = 'inner';
  const MethodChannel(name).invokeMethod('m');
}
''');
      expect(invokes(result), ['m@outer']);
    });

    test('of a loop is not seen after it', () async {
      final result = await scan('''
const name = 'outer';

void run() {
  for (var i = 0; i < 1; i++) const name = 'inner';
  const MethodChannel(name).invokeMethod('m');
}
''');
      expect(invokes(result), ['m@outer']);
    });

    test('with a label in a block belongs to the block', () async {
      // 라벨 붙은 선언문은 블록의 문장이다 — 뒤 문장에서 `inner`다.
      final result = await scan('''
const name = 'outer';

void run() {
  // ignore: unused_label
  l:
  const name = 'inner';
  const MethodChannel(name).invokeMethod('m');
}
''');
      expect(invokes(result), ['m@inner']);
    });
  });

  group('a null-aware map key', () {
    test('may skip the value expression', () async {
      // `key`가 null이면 `a`, 아니면 `b`로 호출한다.
      expectOpen(
        await scan('''
void run(String? key) {
  var ch = const MethodChannel('a');
  <String, MethodChannel>{?key: (ch = const MethodChannel('b'))};
  ch.invokeMethod('m');
}
'''),
      );
    });

    test('may skip a field write in the value expression', () async {
      expectOpen(
        await scan('''
class Holder {
  MethodChannel ch = const MethodChannel('a');

  void run(String? key) {
    <String, MethodChannel>{?key: (this.ch = const MethodChannel('b'))};
    ch.invokeMethod('m');
  }
}
'''),
      );
    });

    test('always evaluates the key itself', () async {
      final result = await scan('''
void run() {
  var ch = const MethodChannel('a');
  <MethodChannel, int>{?(ch = const MethodChannel('b')): 1};
  ch.invokeMethod('m');
}
''');
      expect(invokes(result), ['m@b']);
    });

    test('keeps a value that both paths agree on', () async {
      final result = await scan('''
void run(String? key) {
  var ch = const MethodChannel('a');
  <String, MethodChannel>{?key: (ch = const MethodChannel('a'))};
  ch.invokeMethod('m');
}
''');
      expect(invokes(result), ['m@a']);
    });
  });

  group('controls', () {
    test('a plain map entry always evaluates its value', () async {
      final result = await scan('''
void run(String key) {
  var ch = const MethodChannel('a');
  <String, MethodChannel>{key: (ch = const MethodChannel('b'))};
  ch.invokeMethod('m');
}
''');
      expect(invokes(result), ['m@b']);
    });

    test('a null-aware value is always evaluated', () async {
      final result = await scan('''
void run(String key) {
  var ch = const MethodChannel('a');
  <String, MethodChannel>{key: ?(ch = const MethodChannel('b'))};
  ch.invokeMethod('m');
}
''');
      expect(invokes(result), ['m@b']);
    });

    test('a null-aware list element is always evaluated', () async {
      final result = await scan('''
void run() {
  var ch = const MethodChannel('a');
  <MethodChannel>[?(ch = const MethodChannel('b'))];
  ch.invokeMethod('m');
}
''');
      expect(invokes(result), ['m@b']);
    });

    test('a case wrapped in a block is read as before', () async {
      final result = await scan('''
const name = 'outer';

void run(int n) {
  switch (n) {
    case 1:
      {
        const name = 'inner';
        const MethodChannel(name).invokeMethod('first');
      }
    case 2:
      const MethodChannel(name).invokeMethod('second');
  }
}
''');
      expect(invokes(result), ['first@inner', 'second@outer']);
    });
  });
}
