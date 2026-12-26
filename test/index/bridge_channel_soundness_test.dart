import 'dart:io';

import 'package:dartograph/src/index/bridge_index.dart';
import 'package:test/test.dart';

/// 기본 모드(`MethodChannel`)의 채널 변수 추적이 소스 순서상 마지막 대입을
/// 그대로 믿어 틀린 채널을 `dynamic: false`로 내던 경우의 회귀다.
void main() {
  // method-invoke 사실을 `method@channel`로 추출한다.
  List<String> invokes(BridgeIndexResult result) => [
    for (final fact in result.facts)
      if (fact['kind'] == 'method-invoke')
        '${fact['method']}@${fact['channel']}',
  ];

  Future<BridgeIndexResult> scan(String body) async {
    final root = await Directory.systemTemp.createTemp('bridge-sound.');
    addTearDown(() => root.delete(recursive: true));
    await File(
      '${root.path}/channel.dart',
    ).writeAsString("import 'package:flutter/services.dart';\n$body");
    return indexBridges(root.path);
  }

  Matcher unresolved(int count) => contains(
    startsWith('unresolved-receiver-invocations: $count invokeMethod call'),
  );

  final noneUnresolved = isNot(
    contains(startsWith('unresolved-receiver-invocations:')),
  );

  group('branches', () {
    test('a reassignment in one branch leaves the channel unproven', () async {
      final result = await scan('''
void afterIf(bool x) {
  var c = const MethodChannel('alpha');
  if (x) {
    c = const MethodChannel('beta');
  }
  c.invokeMethod('m1');
}

void afterElse(bool x) {
  var c = const MethodChannel('alpha');
  if (x) {
  } else {
    c = const MethodChannel('beta');
  }
  c.invokeMethod('m2');
}

void afterSwitch(int n) {
  var c = const MethodChannel('s0');
  switch (n) {
    case 1:
      c = const MethodChannel('s1');
    case 2:
      c = const MethodChannel('s2');
  }
  c.invokeMethod('m3');
}

void afterConditional(bool x) {
  var c = const MethodChannel('alpha');
  x ? c = const MethodChannel('beta') : null;
  c.invokeMethod('m4');
}

void afterTry() {
  var c = const MethodChannel('alpha');
  try {
    risky();
    c = const MethodChannel('beta');
  } catch (_) {}
  c.invokeMethod('m5');
}

void risky() {}
''');
      expect(invokes(result), isEmpty);
      expect(result.limitations, unresolved(5));
    });

    test('branches that agree and straight-line writes stay proven', () async {
      final result = await scan('''
void agree(bool x) {
  var c = const MethodChannel('alpha');
  if (x) {
    c = const MethodChannel('beta');
    c.invokeMethod('inside');
  } else {
    c = const MethodChannel('beta');
  }
  c.invokeMethod('after');
}

void straight() {
  var c = const MethodChannel('alpha');
  c.invokeMethod('first');
  c = const MethodChannel('beta');
  c.invokeMethod('second');
}
''');
      expect(invokes(result), [
        'inside@beta',
        'after@beta',
        'first@alpha',
        'second@beta',
      ]);
      expect(result.limitations, noneUnresolved);
    });
  });

  group('closures and loops', () {
    test(
      'a write inside a local function is not a value at its definition',
      () async {
        final result = await scan('''
void run() {
  var ch = const MethodChannel('x');
  void setChannel() {
    ch = const MethodChannel('y');
  }
  ch.invokeMethod('after');
  setChannel();
  ch.invokeMethod('later');
}
''');
        // 호출 전에는 x, 호출 뒤에는 y다 — 어느 쪽도 y·x 하나로 확정하지 않는다.
        expect(invokes(result), isEmpty);
        expect(result.limitations, unresolved(2));
      },
    );

    test('a closure reads the captured variable at call time', () async {
      final result = await scan('''
Future<void> closureOrder() async {
  var ch = const MethodChannel('chan/a');
  Future<void> later() async {
    await ch.invokeMethod('one');
  }
  ch = const MethodChannel('chan/b');
  await later();
}

Future<void> neverReassigned() async {
  final ch = const MethodChannel('chan/c');
  Future<void> later() async {
    await ch.invokeMethod('two');
  }
  await later();
}
''');
      expect(invokes(result), ['two@chan/c']);
      expect(result.limitations, unresolved(1));
    });

    test('a write later in a loop body reaches the next iteration', () async {
      final result = await scan('''
void loop(List<int> items) {
  var ch = const MethodChannel('x');
  for (final item in items) {
    ch.invokeMethod('each');
    ch = const MethodChannel('y');
    ch.invokeMethod('same-iteration');
  }
  ch.invokeMethod('after');
}

void whileLoop(bool Function() more) {
  var ch = const MethodChannel('x');
  while (more()) {
    ch.invokeMethod('each');
    ch = const MethodChannel('y');
  }
}
''');
      expect(invokes(result), ['same-iteration@y']);
      expect(result.limitations, unresolved(3));
    });

    test(
      'pattern assignment and for-in targets invalidate the channel',
      () async {
        final result = await scan('''
void byPattern() {
  var ch = const MethodChannel('a');
  var n = 0;
  (ch, n) = (const MethodChannel('b'), 1);
  ch.invokeMethod('pattern');
  print(n);
}

void byForIn(List<MethodChannel> all) {
  var ch = const MethodChannel('a');
  for (ch in all) {
    ch.invokeMethod('each');
  }
  ch.invokeMethod('after');
}
''');
        expect(invokes(result), isEmpty);
        expect(result.limitations, unresolved(3));
      },
    );
  });

  group('fields and top-level variables', () {
    test('a this.field write is the value inside that method only', () async {
      final result = await scan('''
class Store {
  var ch = const MethodChannel('front');

  void save() {
    this.ch = const MethodChannel('back');
    ch.invokeMethod('save');
  }

  void load() {
    ch.invokeMethod('load');
  }
}
''');
      // save 안에서는 방금 쓴 back, load는 어느 메서드가 먼저 불렸는지 모른다.
      expect(invokes(result), ['save@back']);
      expect(result.limitations, unresolved(1));
    });

    test(
      'a field or top-level variable another function rewrites is unproven',
      () async {
        final result = await scan('''
var top = const MethodChannel('top-a');

void swapTop() {
  top = const MethodChannel('top-b');
}

void useTop() {
  top.invokeMethod('top');
}

class Holder {
  var ch = const MethodChannel('field-a');

  void use() {
    ch.invokeMethod('field');
  }

  void swap() {
    ch = const MethodChannel('field-b');
  }
}
''');
        expect(invokes(result), isEmpty);
        expect(result.limitations, unresolved(2));
      },
    );

    test('final and never-rewritten variables stay proven', () async {
      final result = await scan('''
final top = const MethodChannel('top');
var quiet = const MethodChannel('quiet');

class Holder {
  static const shared = MethodChannel('shared');
  final own = const MethodChannel('own');
  var mutable = const MethodChannel('mutable');

  void use() {
    top.invokeMethod('a');
    quiet.invokeMethod('b');
    shared.invokeMethod('c');
    own.invokeMethod('d');
    mutable.invokeMethod('e');
  }
}
''');
      expect(invokes(result), [
        'a@top',
        'b@quiet',
        'c@shared',
        'd@own',
        'e@mutable',
      ]);
      expect(result.limitations, noneUnresolved);
    });

    test(
      'a field written once is that value regardless of member order',
      () async {
        final result = await scan('''
class Plugin {
  void go() {
    _body.invokeMethod('body');
    _list.invokeMethod('list');
  }

  Plugin() : _list = const MethodChannel('from-initializer') {
    _body = const MethodChannel('from-body');
  }

  late final MethodChannel _body;
  final MethodChannel _list;
}

class Twice {
  late MethodChannel ch;

  Twice() {
    ch = const MethodChannel('first');
  }

  void reset() {
    ch = const MethodChannel('second');
  }

  void go() {
    ch.invokeMethod('twice');
  }
}

class Injected {
  Injected(this.ch);
  final MethodChannel ch;

  void go() {
    ch.invokeMethod('injected');
  }
}
''');
        expect(invokes(result), ['body@from-body', 'list@from-initializer']);
        expect(result.limitations, unresolved(2));
      },
    );
  });
}
