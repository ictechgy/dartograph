import 'dart:io';

import 'package:dartograph/src/index/bridge_index.dart';
import 'package:test/test.dart';

/// 채널 변수의 흐름 추적이 놓치던 경로의 회귀다. 선언 머리가 들이는 이름, 실패한
/// guard의 호출, case 사이의 `continue`, 별칭 수신자를 거친 필드 쓰기, 실행되지
/// 않을 수 있는 인자, `yield`를 다룬다.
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
    final root = await Directory.systemTemp.createTemp('bridge-jumps.');
    addTearDown(() => root.delete(recursive: true));
    await File(
      '${root.path}/channel.dart',
    ).writeAsString("import 'package:flutter/services.dart';\n$body");
    return indexBridges(root.path, messages: messages, events: events);
  }

  Matcher unresolved(int count) => contains(
    startsWith('unresolved-receiver-invocations: $count invokeMethod call'),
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
      expect(result.limitations, unresolved(open));
    });

    test('$name (EventChannel)', () async {
      final result = await scan(
        source('EventChannel', 'ch.receiveBroadcastStream()'),
        events: true,
      );
      expect(auxChannels(result), proven);
      expect(
        result.limitations,
        contains(startsWith('unresolved-stream-listens: $open ')),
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
        contains(startsWith('unresolved-basic-message-sends: $open ')),
      );
    });
  }

  group('a name the declaration header introduces', () {
    test('shadows a top-level constant in an extension type', () async {
      final result = await scan('''
const name = 'outer';

extension type Wrapped(String name) {
  void run() {
    final ch = MethodChannel(name);
    ch.invokeMethod('wrapped');
  }
}

extension type Stored(String name) {
  static final ch = MethodChannel(name);

  void run() => ch.invokeMethod('stored');
}
''');
      // 값을 모르는 채널은 소스 표기와 `dynamic: true`로 남는다.
      expect(invokes(result), ['wrapped@name', 'stored@name']);
      expect(result.facts.map((fact) => fact['dynamic']), everyElement(isTrue));
      expect(result.facts.where((fact) => fact['channel'] == 'outer'), isEmpty);
    });

    test('a representation of another name does not shadow it', () async {
      final result = await scan('''
const name = 'outer';

extension type Wrapped(String other) {
  void run() {
    final ch = MethodChannel(name);
    ch.invokeMethod('m');
  }
}
''');
      expect(invokes(result), ['m@outer']);
    });
  });

  group('a guard that fails after calling out', () {
    everyChannelKind(
      'leaves the field unknown for the next arm',
      '''
class Holder {
  TYPE ch = TYPE('init');

  bool replace() {
    ch = TYPE('b');
    return false;
  }

  void statement(Object o) {
    ch = TYPE('a');
    switch (o) {
      case _ when replace():
        break;
      default:
        USE;
    }
  }

  int expression(Object o) {
    ch = TYPE('a');
    return switch (o) {
      _ when replace() => 0,
      _ => (USE).hashCode,
    };
  }

  Future<void> awaited(Object o, Future<bool> wait) async {
    ch = TYPE('a');
    switch (o) {
      case _ when await wait:
        break;
      default:
        USE;
    }
  }

  void quiet(Object o) {
    ch = TYPE('quiet');
    switch (o) {
      case int n when n > 0:
        break;
      default:
        USE;
    }
  }
}
''',
      proven: ['quiet'],
      open: 3,
    );
  });

  group('continue to a labeled case', () {
    everyChannelKind(
      'enters the case with what the jumping case wrote',
      '''
class Holder {
  TYPE ch = TYPE('init');

  void update() {
    ch = TYPE('b');
  }

  void viaCall(int n) {
    ch = TYPE('a');
    switch (n) {
      case 1:
        update();
        continue target;
      target:
      case 2:
        USE;
    }
  }
}

void forward(int n) {
  var ch = TYPE('a');
  switch (n) {
    case 1:
      ch = TYPE('b');
      continue target;
    target:
    case 2:
      USE;
  }
}

void backward(int n) {
  var ch = TYPE('a');
  switch (n) {
    again:
    case 1:
      USE;
    case 2:
      ch = TYPE('b');
      continue again;
  }
}

void plain(int n) {
  var ch = TYPE('kept');
  switch (n) {
    case 1:
      USE;
    default:
  }
}
''',
      proven: ['kept'],
      open: 3,
    );
  });

  group('a field written through another receiver', () {
    everyChannelKind(
      'is unknown where a loop comes back or a finally block ends',
      '''
class Holder {
  TYPE ch = TYPE('init');

  void loop() {
    final same = this;
    ch = TYPE('a');
    for (var i = 0; i < 2; i++) {
      USE;
      same.ch = TYPE('b');
    }
  }

  void cascade() {
    final same = this;
    ch = TYPE('a');
    var i = 0;
    while (i++ < 2) {
      USE;
      same..ch = TYPE('b');
    }
  }

  void afterFinally() {
    final same = this;
    ch = TYPE('a');
    try {
      ch = TYPE('b');
    } finally {
      same.ch = TYPE('c');
    }
    USE;
  }

  void afterLabel(bool early) {
    final same = this;
    ch = TYPE('a');
    block:
    {
      same.ch = TYPE('b');
      if (early) break block;
      ch = TYPE('a');
    }
    USE;
  }

  void untouched() {
    ch = TYPE('kept');
    for (var i = 0; i < 2; i++) {
      USE;
    }
  }
}
''',
      proven: ['kept'],
      open: 4,
    );
  });

  group('code that may not run or that pauses', () {
    test('an argument after a null-aware selector may not be '
        'evaluated', () async {
      final result = await scan('''
void call(Sink<Object>? maybe) {
  var ch = MethodChannel('a');
  maybe?.add(ch = MethodChannel('b'));
  ch.invokeMethod('m1');
}

void chained(List<Sink<Object>>? maybe) {
  var ch = MethodChannel('a');
  maybe?.first.add(ch = MethodChannel('b'));
  ch.invokeMethod('m2');
}

void index(List<Object>? maybe) {
  var ch = MethodChannel('a');
  maybe?[(ch = MethodChannel('b')).hashCode];
  ch.invokeMethod('m3');
}

void cascade(Sink<Object>? maybe) {
  var ch = MethodChannel('a');
  maybe?..add(ch = MethodChannel('b'));
  ch.invokeMethod('m4');
}

void assigned(Object? slot, List<Object>? maybe) {
  var ch = MethodChannel('a');
  slot ??= ch = MethodChannel('b');
  ch.invokeMethod('m5');
  var other = MethodChannel('a');
  maybe?.length = (other = MethodChannel('b')).hashCode;
  other.invokeMethod('m6');
}

void always(Sink<Object> sure) {
  var ch = MethodChannel('a');
  sure.add(ch = MethodChannel('kept'));
  ch.invokeMethod('m7');
}
''');
      expect(invokes(result), ['m7@kept']);
      expect(result.limitations, unresolved(6));
    });

    test('a generator may resume after other code wrote the field', () async {
      final result = await scan('''
class Holder {
  MethodChannel ch = MethodChannel('init');

  Iterable<int> steps() sync* {
    ch = MethodChannel('a');
    yield 1;
    ch.invokeMethod('m1');
  }

  Iterable<int> looped() sync* {
    ch = MethodChannel('a');
    for (var i = 0; i < 2; i++) {
      ch.invokeMethod('m2');
      yield i;
    }
  }

  Iterable<int> before() sync* {
    ch = MethodChannel('kept');
    ch.invokeMethod('m3');
    yield 1;
  }
}
''');
      expect(invokes(result), ['m3@kept']);
      expect(result.limitations, unresolved(2));
    });
  });
}
