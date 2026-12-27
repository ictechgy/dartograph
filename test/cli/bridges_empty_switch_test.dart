import 'dart:convert';
import 'dart:io';

import 'package:dartograph/src/cli/dartograph_cli.dart';
import 'package:test/test.dart';

/// case가 없는 switch는 유효한 Dart다(`Never` 값은 arm 없이도 망라된다).
/// 그 한 줄 때문에 패키지 전체의 `bridges`가 종료 2로 끝나던 회귀를 막는다.
void main() {
  test('bridges keeps the facts of a file that holds a switch without '
      'cases', () async {
    final root = await Directory.systemTemp.createTemp('dartograph-switch.');
    addTearDown(() => root.delete(recursive: true));
    await Directory('${root.path}/lib').create();
    await File('${root.path}/lib/api.dart').writeAsString('''
import 'package:flutter/services.dart';

int nothing(Never x) => switch (x) {};

void statement(Never x) {
  switch (x) {}
}

class Api {
  final channel = const MethodChannel('example/battery');

  Future<void> read() => channel.invokeMethod('getLevel');
}
''');
    final output = StringBuffer();
    final error = StringBuffer();

    final status = await runDartograph(
      ['bridges', '--format', 'json', root.path],
      output: output,
      error: error,
      now: () => DateTime.utc(2026, 12, 27),
    );

    expect(error.toString(), isEmpty);
    expect(status, ExitStatus.success.code);
    final document = jsonDecode(output.toString()) as Map<String, Object?>;
    expect(document['facts'], [
      {
        'channel': 'example/battery',
        'dynamic': false,
        'kind': 'channel-create',
        'location': {'column': 19, 'line': 10, 'path': 'lib/api.dart'},
        'symbol': {'qualifiedName': 'Api'},
      },
      {
        'channel': 'example/battery',
        'dynamic': false,
        'kind': 'method-invoke',
        'location': {'column': 34, 'line': 12, 'path': 'lib/api.dart'},
        'method': 'getLevel',
        'symbol': {'qualifiedName': 'Api.read'},
      },
    ]);
    expect(
      document['limitations'],
      isNot(contains(startsWith('unresolved-receiver-invocations:'))),
    );
  });
}
