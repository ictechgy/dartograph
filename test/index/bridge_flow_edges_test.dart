import 'dart:io';

import 'package:dartograph/src/index/bridge_index.dart';
import 'package:test/test.dart';

/// 채널 변수의 흐름 추적이 놓치던 경로의 회귀다. 빈 switch, 같은 클래스의
/// getter, `finally`·`catch`·`when`·`continue`, 루프를 도는 호출을 다룬다.
void main() {
  List<String> invokes(BridgeIndexResult result) => [
    for (final fact in result.facts)
      if (fact['kind'] == 'method-invoke')
        '${fact['method']}@${fact['channel']}',
  ];

  List<Object?> auxChannels(BridgeIndexResult result) => [
    for (final fact in result.facts)
      if (fact['kind'] == 'message-send' || fact['kind'] == 'stream-listen')
        fact['channel'],
  ];

  Future<BridgeIndexResult> scan(
    String body, {
    bool messages = false,
    bool events = false,
  }) async {
    final root = await Directory.systemTemp.createTemp('bridge-edges.');
    addTearDown(() => root.delete(recursive: true));
    await File(
      '${root.path}/channel.dart',
    ).writeAsString("import 'package:flutter/services.dart';\n$body");
    return indexBridges(root.path, messages: messages, events: events);
  }

  Matcher unresolved(int count) => contains(
    startsWith('unresolved-receiver-invocations: $count invokeMethod call'),
  );

  final noneUnresolved = isNot(
    contains(startsWith('unresolved-receiver-invocations:')),
  );

  /// 세 채널 종류로 같은 본문을 돌린다. [proven]은 확정돼야 하는 채널
  /// 이름이고 [open]은 미해석으로 남아야 하는 호출 수다.
  void everyChannelKind(
    String name,
    String body, {
    required List<String> proven,
    required int open,
  }) {
    String source(String type, String use) =>
        body.replaceAll('TYPE', type).replaceAll('USE', use);

    test('$name (MethodChannel)', () async {
      final result = await scan(
        source('MethodChannel', "ch.invokeMethod('m')"),
      );
      expect(invokes(result), [for (final channel in proven) 'm@$channel']);
      expect(result.limitations, open == 0 ? noneUnresolved : unresolved(open));
    });

    test('$name (EventChannel)', () async {
      final result = await scan(
        source('EventChannel', 'ch.receiveBroadcastStream()'),
        events: true,
      );
      expect(auxChannels(result), proven);
      expect(
        result.limitations,
        open == 0
            ? isNot(contains(startsWith('unresolved-stream-listens:')))
            : contains(startsWith('unresolved-stream-listens: $open ')),
      );
    });

    test('$name (BasicMessageChannel)', () async {
      final result = await scan(
        source('BasicMessageChannel<Object?>', 'ch.send(null)'),
        messages: true,
      );
      expect(auxChannels(result), proven);
      expect(
        result.limitations,
        open == 0
            ? isNot(contains(startsWith('unresolved-basic-message-sends:')))
            : contains(startsWith('unresolved-basic-message-sends: $open ')),
      );
    });
  }

  group('a switch without cases', () {
    test('is skipped instead of failing the scan', () async {
      final result = await scan('''
int nothing(Never x) => switch (x) {};

void statement(Never x) {
  switch (x) {}
}

void call() {
  var c = const MethodChannel('alpha');
  c.invokeMethod('m');
}
''');
      expect(invokes(result), ['m@alpha']);
      expect(result.limitations, noneUnresolved);
    });
  });

  group('a member the class declares itself', () {
    test('shadows a top-level constant of the same name', () async {
      final result = await scan('''
const name = 'outer';

class Getter {
  Getter() {
    ch = MethodChannel(name);
  }

  late final MethodChannel ch;

  String get name => 'actual';

  void call() => ch.invokeMethod('getter');
}

class StaticGetter {
  StaticGetter() {
    ch = MethodChannel(name);
  }

  late final MethodChannel ch;

  static String get name => 'actual';

  void call() => ch.invokeMethod('static');
}

class Field {
  Field() {
    ch = MethodChannel(name);
  }

  late final MethodChannel ch;

  final String name = 'actual';

  void call() => ch.invokeMethod('field');
}
''');
      // 값을 모르는 채널은 소스 표기와 `dynamic: true`로 남는다.
      expect(invokes(result), ['getter@name', 'static@name', 'field@name']);
      expect(result.facts.map((fact) => fact['dynamic']), everyElement(isTrue));
      expect(result.facts.where((fact) => fact['channel'] == 'outer'), isEmpty);
    });

    test('an inherited getter does not shadow it', () async {
      // Dart에서 어휘 범위(최상위 포함)는 상속 멤버보다 먼저다.
      final result = await scan('''
const name = 'outer';

class Base {
  String get name => 'inherited';
}

class Derived extends Base {
  Derived() {
    ch = MethodChannel(name);
  }

  late final MethodChannel ch;

  void call() => ch.invokeMethod('m');
}

class Plain {
  Plain() {
    ch = MethodChannel(name);
  }

  late final MethodChannel ch;

  void call() => ch.invokeMethod('n');
}
''');
      expect(invokes(result), ['m@outer', 'n@outer']);
      expect(result.limitations, noneUnresolved);
    });
  });

  group('try and finally', () {
    everyChannelKind(
      'a finally write replaces what the try block wrote',
      '''
class Holder {
  TYPE ch = TYPE('init');

  void field() {
    ch = TYPE('a');
    try {
      ch = TYPE('b');
    } finally {
      ch = TYPE('c');
    }
    USE;
  }

  void unknown(TYPE replacement) {
    ch = TYPE('a');
    try {
      ch = TYPE('b');
    } finally {
      ch = replacement;
    }
    USE;
  }
}

void local() {
  var ch = TYPE('a');
  try {
    ch = TYPE('b');
  } finally {
    ch = TYPE('d');
  }
  USE;
}

void unknownLocal(TYPE replacement) {
  var ch = TYPE('a');
  try {
    ch = TYPE('b');
  } finally {
    ch = replacement;
  }
  USE;
}
''',
      proven: ['c', 'd'],
      open: 2,
    );

    everyChannelKind(
      'a catch block may see any value the try block wrote',
      '''
void mightThrow() {}

void restored() {
  var ch = TYPE('a');
  try {
    ch = TYPE('b');
    mightThrow();
    ch = TYPE('a');
  } catch (_) {
    USE;
  }
}

void afterRestore() {
  var ch = TYPE('a');
  try {
    ch = TYPE('b');
    mightThrow();
    ch = TYPE('a');
  } catch (_) {}
  USE;
}

void untouched() {
  var ch = TYPE('kept');
  try {
    mightThrow();
  } catch (_) {
    USE;
  }
}
''',
      // `afterRestore`도 예외가 나면 빈 catch를 지나 b로 남는다.
      proven: ['kept'],
      open: 2,
    );
  });

  group('a guard that fails', () {
    test('has already run its assignment for the next arm', () async {
      final result = await scan('''
void statement(Object o) {
  var c = MethodChannel('a');
  switch (o) {
    case int() when (c = MethodChannel('d')).name == 'never':
      break;
    default:
      c.invokeMethod('m1');
  }
}

String expression(Object o) {
  var c = MethodChannel('a');
  return switch (o) {
    int() when (c = MethodChannel('d')).name == 'never' => 'no',
    _ => '\${c.invokeMethod('m2')}',
  };
}

void ifCase(Object o) {
  var c = MethodChannel('a');
  if (o case int() when (c = MethodChannel('d')).name == 'never') {
  } else {
    c.invokeMethod('m3');
  }
}

void after(Object o) {
  var c = MethodChannel('a');
  switch (o) {
    case int() when (c = MethodChannel('d')).name == 'never':
      break;
    default:
  }
  c.invokeMethod('m4');
}

void plainGuard(Object o, bool ok) {
  var c = MethodChannel('kept');
  switch (o) {
    case int() when ok:
      break;
    default:
      c.invokeMethod('m5');
  }
}
''');
      expect(invokes(result), ['m5@kept']);
      expect(result.limitations, unresolved(4));
    });
  });

  group('continue', () {
    test('reaches a for updater with the value before the write', () async {
      final result = await scan('''
void updater() {
  var ch = MethodChannel('a');
  var first = true;
  for (var i = 0; i < 2; i++, ch.invokeMethod('m1')) {
    if (first) {
      first = false;
      continue;
    }
    ch = MethodChannel('b');
  }
}

void doCondition() {
  var ch = MethodChannel('a');
  var first = true;
  do {
    if (first) {
      first = false;
      continue;
    }
    ch = MethodChannel('b');
  } while (ch.invokeMethod('m2') == null);
}

void noContinue() {
  var ch = MethodChannel('a');
  for (var i = 0; i < 2; i++, ch.invokeMethod('m3')) {
    ch = MethodChannel('b');
  }
}
''');
      expect(invokes(result), ['m3@b']);
      expect(result.limitations, unresolved(2));
    });

    test('a break out of a labeled block or a switch arm skips the '
        'rest', () async {
      final result = await scan('''
void labeled(bool early) {
  var ch = MethodChannel('a');
  block:
  {
    if (early) break block;
    ch = MethodChannel('b');
  }
  ch.invokeMethod('m1');
}

void arm(int n, bool early) {
  var ch = MethodChannel('a');
  switch (n) {
    case 1:
      if (early) break;
      ch = MethodChannel('b');
    default:
      ch = MethodChannel('b');
  }
  ch.invokeMethod('m2');
}

void lastStatement(int n) {
  var ch = MethodChannel('kept');
  var other = MethodChannel('a');
  switch (n) {
    case 1:
      other = MethodChannel('b');
      break;
    default:
  }
  ch.invokeMethod('m3');
  other.invokeMethod('m4');
}
''');
      expect(invokes(result), ['m3@kept']);
      expect(result.limitations, unresolved(3));
    });
  });

  group('a loop body that calls out', () {
    everyChannelKind(
      'meets the field as the previous iteration left it',
      '''
class Holder {
  TYPE ch = TYPE('init');

  void update() {
    ch = TYPE('b');
  }

  void loop() {
    ch = TYPE('a');
    for (var i = 0; i < 2; i++) {
      USE;
      update();
    }
  }

  void whileLoop(bool Function() more) {
    ch = TYPE('a');
    while (more()) {
      USE;
      update();
    }
  }

  Future<void> awaited(List<Future<void>> pending) async {
    ch = TYPE('a');
    for (final one in pending) {
      USE;
      await one;
    }
  }

  void quiet(List<int> items) {
    ch = TYPE('quiet');
    for (final item in items) {
      USE;
    }
  }
}
''',
      proven: ['quiet'],
      open: 3,
    );

    everyChannelKind(
      'and a cascade on this writes the field',
      '''
class Holder {
  TYPE ch = TYPE('init');

  void cascade() {
    ch = TYPE('a');
    this..ch = TYPE('b');
    USE;
  }

  void other(Holder that) {
    ch = TYPE('a');
    that.ch = TYPE('b');
    USE;
  }
}
''',
      proven: ['b'],
      open: 1,
    );
  });
}
