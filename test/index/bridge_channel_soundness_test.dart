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

  Future<BridgeIndexResult> scan(
    String body, {
    bool messages = false,
    bool events = false,
  }) async {
    final root = await Directory.systemTemp.createTemp('bridge-sound.');
    addTearDown(() => root.delete(recursive: true));
    await File(
      '${root.path}/channel.dart',
    ).writeAsString("import 'package:flutter/services.dart';\n$body");
    return indexBridges(root.path, messages: messages, events: events);
  }

  // 보조 채널 사실(`message-send`·`stream-listen`)의 채널 이름이다.
  List<Object?> auxChannels(BridgeIndexResult result) => [
    for (final fact in result.facts)
      if (fact['kind'] == 'message-send' || fact['kind'] == 'stream-listen')
        fact['channel'],
  ];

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

    test(
      'a single write is read in the scope of the write, not of the class',
      () async {
        final result = await scan('''
const name = 'top';
const fixed = 'fixed';

class ByInitializer {
  ByInitializer(String name) : ch = MethodChannel(name);
  final MethodChannel ch;
  void go() => ch.invokeMethod('initializer');
}

class ByBody {
  ByBody(String name) {
    this.ch = MethodChannel(name);
  }
  late final MethodChannel ch;
  void go() => ch.invokeMethod('body');
}

class ByLocal {
  late final MethodChannel ch;
  void init() {
    const name = 'local';
    ch = MethodChannel(name);
  }
  void go() => ch.invokeMethod('local');
}

class ByConstant {
  ByConstant(String other) : ch = MethodChannel(fixed);
  final MethodChannel ch;
  void go() => ch.invokeMethod('constant');
}
''');
        // 매개변수·지역 변수에 가려지지 않는 상수만 승격한다.
        expect(invokes(result), ['constant@fixed']);
        expect(result.limitations, unresolved(3));
      },
    );
  });

  group('exception paths', () {
    const body = '''
void caught() {
  var ch = MAKE('a');
  try {
    throw 1;
  } catch (_) {
    ch = MAKE('b');
  }
  USE;
}

void bothAgree() {
  var ch = MAKE('a');
  try {
    ch = MAKE('same');
  } catch (_) {
    ch = MAKE('same');
  }
  USE;
}

void insideFinally(void Function() risky) {
  var ch = MAKE('a');
  try {
    risky();
    ch = MAKE('b');
  } catch (_) {
    ch = MAKE('c');
  } finally {
    USE;
  }
}

void afterFinally(void Function() risky) {
  var ch = MAKE('a');
  try {
    risky();
  } catch (_) {
    ch = MAKE('b');
  } finally {
    ch = MAKE('final');
  }
  USE;
}

void untouched(void Function() risky) {
  var ch = MAKE('kept');
  try {
    risky();
  } catch (_) {
    print('failed');
  } finally {
    print('done');
  }
  USE;
}
''';

    String source(String make, String use) =>
        body.replaceAll('MAKE', make).replaceAll('USE', use);

    test('MethodChannel', () async {
      final result = await scan(
        source('MethodChannel', "ch.invokeMethod('m')"),
      );
      expect(invokes(result), ['m@same', 'm@final', 'm@kept']);
      expect(result.limitations, unresolved(2));
    });

    test('EventChannel', () async {
      final result = await scan(
        source('EventChannel', 'ch.receiveBroadcastStream()'),
        events: true,
      );
      expect(auxChannels(result), ['same', 'final', 'kept']);
      expect(
        result.limitations,
        contains(startsWith('unresolved-stream-listens: 2 ')),
      );
    });

    test('BasicMessageChannel', () async {
      final result = await scan(
        source('BasicMessageChannel<Object?>', 'ch.send(null)'),
        messages: true,
      );
      expect(auxChannels(result), ['same', 'final', 'kept']);
      expect(
        result.limitations,
        contains(startsWith('unresolved-basic-message-sends: 2 ')),
      );
    });
  });

  group('expressions that may not run', () {
    test('a switch expression arm does not leak its assignment', () async {
      final result = await scan('''
void afterSwitch(int n) {
  var c = const MethodChannel('s0');
  final picked = switch (n) {
    1 => c = const MethodChannel('s1'),
    _ => null,
  };
  c.invokeMethod('after');
  print(picked);
}

void insideArm(int n) {
  var c = const MethodChannel('s0');
  final picked = switch (n) {
    1 => c = const MethodChannel('s1'),
    _ => c.invokeMethod('second-arm'),
  };
  print(picked);
}

void sameInEveryArm(int n) {
  var c = const MethodChannel('s0');
  final picked = switch (n) {
    1 => c = const MethodChannel('all'),
    _ => c = const MethodChannel('all'),
  };
  c.invokeMethod('agreed');
  print(picked);
}
''');
      expect(invokes(result), ['second-arm@s0', 'agreed@all']);
      expect(result.limitations, unresolved(1));
    });

    test('short-circuit operands and collection if are conditional', () async {
      final result = await scan('''
void afterAnd(bool x) {
  var c = const MethodChannel('a');
  final done = x && (c = const MethodChannel('b')) != null;
  c.invokeMethod('and');
  print(done);
}

void afterIfNull(MethodChannel? given) {
  var c = const MethodChannel('a');
  final used = given ?? (c = const MethodChannel('b'));
  c.invokeMethod('if-null');
  print(used);
}

void afterCollectionIf(bool x) {
  var c = const MethodChannel('a');
  final made = [if (x) c = const MethodChannel('b')];
  c.invokeMethod('collection-if');
  print(made);
}
''');
      expect(invokes(result), isEmpty);
      expect(result.limitations, unresolved(3));
    });
  });

  group('for loop updaters', () {
    test('run after the body, not before the first iteration', () async {
      final result = await scan('''
void updated() {
  var c = const MethodChannel('first');
  for (var i = 0; i < 2; i++, c = const MethodChannel('later')) {
    c.invokeMethod('in-body');
  }
  c.invokeMethod('after');
}

void initialized() {
  MethodChannel c;
  for (c = const MethodChannel('init'); ; ) {
    c.invokeMethod('from-init');
    break;
  }
}

void initializedThenChanged() {
  MethodChannel c;
  for (c = const MethodChannel('init'); ; ) {
    c.invokeMethod('first-or-later');
    c = const MethodChannel('later');
  }
}

class Looping {
  MethodChannel ch = const MethodChannel('field');

  void run() {
    this.ch = const MethodChannel('a');
    for (var i = 0; i < 2; i++) {
      ch.invokeMethod('this-write');
      this.ch = const MethodChannel('b');
    }
  }
}
''');
      expect(invokes(result), ['from-init@init']);
      expect(result.limitations, unresolved(4));
    });
  });

  group('a mutable field across a call', () {
    const body = '''
class Holder {
  TYPE ch = MAKE('init');

  void update() {
    ch = MAKE('b');
  }

  void use() {
    ch = MAKE('a');
    update();
    USE;
  }

  Future<void> useAfterAwait(Future<void> pending) async {
    ch = MAKE('a');
    await pending;
    USE;
  }

  void useDirectly() {
    ch = MAKE('direct');
    USE;
  }
}

TYPE top = MAKE('init');

void updateTop() {
  top = MAKE('b');
}

void useTop() {
  top = MAKE('a');
  updateTop();
  TOPUSE;
}

class Stable {
  late final TYPE ch;

  void init(void Function() other) {
    ch = MAKE('stable');
    other();
    USE;
  }
}

void local(void Function() other) {
  var ch = MAKE('local');
  other();
  USE;
}
''';

    String source(String type, String make, String use) => body
        .replaceAll('TOPUSE', use.replaceFirst('ch.', 'top.'))
        .replaceAll('TYPE', type)
        .replaceAll('MAKE', make)
        .replaceAll('USE', use);

    test('MethodChannel', () async {
      final result = await scan(
        source('MethodChannel', 'MethodChannel', "ch.invokeMethod('m')"),
      );
      // 호출·await 사이가 없는 쓰기, 단일 쓰기 필드, 지역 변수는 그대로다.
      expect(invokes(result), ['m@direct', 'm@stable', 'm@local']);
      expect(result.limitations, unresolved(3));
    });

    test('EventChannel', () async {
      final result = await scan(
        source('EventChannel', 'EventChannel', 'ch.receiveBroadcastStream()'),
        events: true,
      );
      expect(auxChannels(result), ['direct', 'local']);
      expect(
        result.limitations,
        contains(startsWith('unresolved-stream-listens: 4 ')),
      );
    });

    test('BasicMessageChannel', () async {
      final result = await scan(
        source(
          'BasicMessageChannel<Object?>',
          'BasicMessageChannel<Object?>',
          'ch.send(null)',
        ),
        messages: true,
      );
      expect(auxChannels(result), ['direct', 'local']);
      expect(
        result.limitations,
        contains(startsWith('unresolved-basic-message-sends: 4 ')),
      );
    });
  });
}
