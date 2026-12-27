import 'dart:io';

import 'package:dartograph/src/index/bridge_index.dart';
import 'package:test/test.dart';

/// case 본문에 들어오는 길과 `?.`가 건너뛰는 범위의 회귀다.
///
/// case 본문은 그 case의 guard가 참일 때만 시작하지 않는다. `continue 라벨`은
/// 패턴과 guard를 거치지 않고 본문으로 뛰고, 본문을 나눠 쓰는 앞 case는 자기
/// guard만 거친다. `?.`는 뒤따르는 선택자 사슬 전체(`f()(…)`의 인자 포함)를
/// 건너뛴다. 사례마다 따로 스캔한다.
void main() {
  List<String> invokes(BridgeIndexResult result) => [
    for (final fact in result.facts)
      if (fact['kind'] == 'method-invoke')
        '${fact['method']}@${fact['channel']}',
  ];

  Future<BridgeIndexResult> scan(String body) async {
    final root = await Directory.systemTemp.createTemp('bridge-entry.');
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

  group('the body of a labeled case', () {
    test('is entered by continue without running its guard', () async {
      // 입력 1은 `jump`, 입력 2는 `guard`로 호출한다.
      expectOpen(
        await scan('''
void run(int n) {
  var c = const MethodChannel('init');
  switch (n) {
    case 1:
      c = const MethodChannel('jump');
      continue target;
    target:
    case 2 when identical(c = const MethodChannel('guard'), c):
      c.invokeMethod('m');
  }
}
'''),
      );
    });

    test('is entered by a backward continue without running its '
        'guard', () async {
      expectOpen(
        await scan('''
void run(int n) {
  var c = const MethodChannel('init');
  switch (n) {
    again:
    case 1 when identical(c = const MethodChannel('guard'), c):
      c.invokeMethod('m');
    case 2:
      c = const MethodChannel('jump');
      continue again;
  }
}
'''),
      );
    });

    test('does not trust a field its guard wrote', () async {
      expectOpen(
        await scan('''
class Holder {
  MethodChannel ch = const MethodChannel('init');

  void run(int n) {
    switch (n) {
      case 1:
        this.ch = const MethodChannel('jump');
        continue target;
      target:
      case 2 when identical(this.ch = const MethodChannel('guard'), ch):
        ch.invokeMethod('m');
    }
  }
}
'''),
      );
    });

    test('keeps what the body itself assigns', () async {
      final result = await scan('''
void run(int n) {
  var c = const MethodChannel('init');
  switch (n) {
    case 1:
      c = const MethodChannel('jump');
      continue target;
    target:
    case 2 when identical(c = const MethodChannel('guard'), c):
      c = const MethodChannel('body');
      c.invokeMethod('m');
  }
}
''');
      expect(invokes(result), ['m@body']);
    });
  });

  group('a body shared by several cases', () {
    test('is entered through an earlier case without the later '
        'guard', () async {
      // 입력 1은 `first`, 입력 2는 `second`로 호출한다.
      expectOpen(
        await scan('''
void run(int n) {
  var c = const MethodChannel('init');
  switch (n) {
    case 1 when identical(c = const MethodChannel('first'), c):
    case 2 when identical(c = const MethodChannel('second'), c):
      c.invokeMethod('m');
  }
}
'''),
      );
    });

    test('keeps a channel no guard assigns', () async {
      final result = await scan('''
void run(int n) {
  var c = const MethodChannel('kept');
  switch (n) {
    case 1:
    case 2 when n > 0:
      c.invokeMethod('m');
  }
}
''');
      expect(invokes(result), ['m@kept']);
    });
  });

  group('controls', () {
    test('a guard that succeeded leaves its assignment to its own '
        'body', () async {
      final result = await scan('''
void run(int n) {
  var c = const MethodChannel('init');
  switch (n) {
    case 2 when identical(c = const MethodChannel('guard'), c):
      c.invokeMethod('m');
  }
}
''');
      expect(invokes(result), ['m@guard']);
    });
  });

  group('a call on the result of a null-aware chain', () {
    const holder = '''
class Box {
  void Function(Object) next() => (_) {};
  void Function(Object) Function(int) curried() => (_) => (_) {};
  void Function(Object)? slot;
  List<Object>? items;
}
''';

    test('may not evaluate its arguments', () async {
      // `x`가 null이면 `a`, 아니면 `b`로 호출한다.
      expectOpen(
        await scan('''
$holder
void run(Box? x) {
  var ch = const MethodChannel('a');
  x?.next()(ch = const MethodChannel('b'));
  ch.invokeMethod('m');
}
'''),
      );
    });

    test('may not evaluate the arguments of a later call either', () async {
      expectOpen(
        await scan('''
$holder
void run(Box? x) {
  var ch = const MethodChannel('a');
  x?.curried()(1)(ch = const MethodChannel('b'));
  ch.invokeMethod('m');
}
'''),
      );
    });

    test('stays null-shorted across a null assertion', () async {
      expectOpen(
        await scan('''
$holder
void run(Box? x) {
  var ch = const MethodChannel('a');
  x?.slot!(ch = const MethodChannel('b'));
  ch.invokeMethod('m');
}
'''),
      );
    });

    test('stays null-shorted across a null assertion before a '
        'method', () async {
      expectOpen(
        await scan('''
$holder
void run(Box? x) {
  var ch = const MethodChannel('a');
  x?.items!.add(ch = const MethodChannel('b'));
  ch.invokeMethod('m');
}
'''),
      );
    });

    test('always evaluates them when no selector is null-aware', () async {
      final result = await scan('''
$holder
void run(Box x) {
  var ch = const MethodChannel('a');
  x.next()(ch = const MethodChannel('kept'));
  ch.invokeMethod('m');
}
''');
      expect(invokes(result), ['m@kept']);
    });
  });
}
